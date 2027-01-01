import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'hongguo_playback_routes.dart';

/// Local HTTP Range raw-byte cache server chuẩn TikTok/MDL cho Feed:
/// - Chạy toàn bộ HTTP loopback server, TLS upstream, RAM/Disk LRU trong **background Isolate**
///   để tách hẳn I/O & buffer khỏi Main UI Isolate Flutter (không giật FPS lúc vuốt).
/// - Hỗ trợ **zero-wait streaming pass-through** (ngay khi gói TCP 16KB đầu tiên từ CDN về tới
///   là đẩy thẳng sang mpv mà không chờ gom đủ 512KB) kết hợp **read-ahead 1 chunk** song song.
/// - Hỗ trợ **đa URL dự phòng (`backupUrls`) + host cooldown** giống `AVMDLNetScheduler`,
///   tự đổi sang `backupUrl` ngay trong cùng request nếu CDN chính trả 403/5xx/timeout.
/// - Hỗ trợ **`preconnect`** làm ấm DNS/TCP/TLS trước khi lướt & tải song song chunk 1..N.
class FeedByteCacheServer {
  FeedByteCacheServer._();

  static final FeedByteCacheServer instance = FeedByteCacheServer._();

  static const int chunkSize = 512 * 1024; // 512 KB
  /// Ngưỡng tải trước gọn cho <= 720P (512 KB đủ moov + 3-4s đầu).
  static const int fastPreloadBytes = 512 * 1024; // 512 KB
  static const int standbyPreloadBytes = 1024 * 1024; // 1.0 MB cho N+1 (<= 720P)
  static const int defaultPreloadBytes = 1536 * 1024; // 1.5 MB (3 chunk: chuẩn 1080P khởi đầu + test)
  static const int hdStandbyPreloadBytes = 2048 * 1024; // 2.0 MB (4 chunk) cho N+1 ở 1080P/auto
  static const int hdAheadPreloadBytes = 1024 * 1024; // 1.0 MB (2 chunk) cho N+2..N+4 ở 1080P/auto
  static const int maxRamBytes = 48 * 1024 * 1024; // 48 MB hot RAM LRU (đủ giữ 1080P + N+1..N+3)
  static const int maxDiskBytes = 200 * 1024 * 1024; // 200 MB disk temp LRU
  static const int _maxRegistrations = 80;

  /// Tính ngân sách nạp trước theo độ phân giải ưu tiên:
  /// - 1080P / auto (bitrate cao): đợi đủ 1.5MB trước khi mở standby N+1, bù lên 2.0MB ở nền, N+2..N+4 nạp 1.0MB.
  /// - <= 720P: giữ mức gọn 512KB / 1.0MB / 512KB.
  static ({
    int standbyInitialBytes,
    int standbyTargetBytes,
    int aheadBytes,
  }) resolvePreloadBudget(String preferredQuality) {
    final lower = preferredQuality.trim().toLowerCase();
    final isHighBitrate =
        lower.isEmpty ||
        lower == 'auto' ||
        lower == '1080' ||
        lower == '1080p' ||
        (int.tryParse(lower.replaceAll('p', '')) ?? 1080) >= 1080;
    if (isHighBitrate) {
      return const (
        standbyInitialBytes: defaultPreloadBytes,
        standbyTargetBytes: hdStandbyPreloadBytes,
        aheadBytes: hdAheadPreloadBytes,
      );
    }
    return const (
      standbyInitialBytes: fastPreloadBytes,
      standbyTargetBytes: standbyPreloadBytes,
      aheadBytes: fastPreloadBytes,
    );
  }

  Isolate? _workerIsolate;
  ReceivePort? _mainReceivePort;
  StreamSubscription<dynamic>? _mainPortSub;
  SendPort? _workerSendPort;
  int? _port;
  Future<void>? _startFuture;
  int _nextReqId = 1;
  final Map<int, Completer<dynamic>> _pendingRpc = <int, Completer<dynamic>>{};

  /// Cho phép unit test ghi đè thư mục cache disk.
  @visibleForTesting
  Directory? testCacheDirectoryOverride;

  /// Cho phép unit test dùng mock HTTP upstream trên 127.0.0.1.
  @visibleForTesting
  bool allowLoopbackUpstreamForTesting = false;

  bool get isRunning => _workerSendPort != null && _port != null;
  int? get port => _port;

  static bool isCacheableUrl(String url) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    if (lower.startsWith('http://127.0.0.1:') ||
        lower.startsWith('http://localhost:')) {
      return false;
    }
    if (lower.contains('.m3u8')) {
      return false;
    }
    return true;
  }

  /// Tạo ID duy nhất theo rendition (host + path) để tránh trộn chunk giữa các độ phân giải khác nhau,
  /// đồng thời tái sử dụng được cache kể cả khi CDN đổi chữ ký query string.
  static String buildStreamId({
    required String url,
    String? cacheKeyHint,
  }) {
    final uri = Uri.tryParse(url);
    final stablePath = uri != null
        ? '${uri.host}${uri.path}'
        : url.split('?').first;
    final raw = '${cacheKeyHint ?? ''}|$stablePath';
    return md5.convert(utf8.encode(raw)).toString();
  }

  Future<String?> _resolveCacheDirPath() async {
    if (testCacheDirectoryOverride != null) {
      if (!testCacheDirectoryOverride!.existsSync()) {
        testCacheDirectoryOverride!.createSync(recursive: true);
      }
      return testCacheDirectoryOverride!.path;
    }
    try {
      final tempDir = await getTemporaryDirectory();
      final dir = Directory(
        '${tempDir.path}${Platform.pathSeparator}feed_byte_cache',
      );
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      return dir.path;
    } catch (_) {
      return null;
    }
  }

  Future<void> ensureStarted() async {
    if (_workerSendPort != null && _port != null) return;
    if (_startFuture != null) return _startFuture!;

    final future = () async {
      final cacheDirPath = await _resolveCacheDirPath();
      final mainPort = ReceivePort();
      final readyCompleter = Completer<void>();

      final sub = mainPort.listen((dynamic message) {
        if (message is! Map) return;
        final type = message['type'] as String?;
        switch (type) {
          case 'ready':
            _port = message['port'] as int?;
            _workerSendPort = message['sendPort'] as SendPort?;
            if (!readyCompleter.isCompleted) {
              readyCompleter.complete();
            }
          case 'startupError':
            if (!readyCompleter.isCompleted) {
              readyCompleter.completeError(
                StateError('FeedByteCacheServer isolate error: ${message['error']}'),
              );
            }
          case 'reply':
            final reqId = message['reqId'] as int?;
            if (reqId != null) {
              final completer = _pendingRpc.remove(reqId);
              if (completer != null && !completer.isCompleted) {
                completer.complete(message['result']);
              }
            }
          case 'hostFailed':
            final url = message['url'] as String?;
            if (url != null && url.isNotEmpty) {
              HongguoPlaybackRoutes.instance.markFailed(url);
            }
          case 'hostHealthy':
            final url = message['url'] as String?;
            if (url != null && url.isNotEmpty) {
              HongguoPlaybackRoutes.instance.markHealthy(url);
            }
          case 'log':
            final text = message['message'] as String?;
            if (text != null && text.isNotEmpty) {
              debugPrint('[FeedByteCacheServer] $text');
            }
        }
      });

      _mainReceivePort = mainPort;
      _mainPortSub = sub;

      final isolate = await Isolate.spawn<_WorkerInitConfig>(
        _feedByteCacheIsolateEntry,
        _WorkerInitConfig(
          replyPort: mainPort.sendPort,
          cacheDirPath: cacheDirPath,
          allowLoopbackUpstream: allowLoopbackUpstreamForTesting,
        ),
        debugName: 'FeedByteCacheServerIsolate',
      );
      _workerIsolate = isolate;

      await readyCompleter.future.timeout(const Duration(seconds: 10));
    }();

    _startFuture = future;
    try {
      await future;
    } catch (_) {
      await _shutdownWorker();
      rethrow;
    } finally {
      if (identical(_startFuture, future)) {
        _startFuture = null;
      }
    }
  }

  List<String> _buildCandidateUrls(String url, List<String> backupUrls) {
    final result = <String>[];
    final seen = <String>{};
    for (final raw in <String>[url, ...backupUrls]) {
      final clean = raw.trim();
      if (clean.isEmpty) continue;
      if (!allowLoopbackUpstreamForTesting && !isCacheableUrl(clean)) continue;
      if (seen.add(clean)) {
        result.add(clean);
      }
    }
    if (result.isEmpty && url.trim().isNotEmpty) {
      result.add(url.trim());
    }
    return HongguoPlaybackRoutes.instance.orderUrls(result);
  }

  String registerStream({
    required String url,
    List<String> backupUrls = const <String>[],
    Map<String, String> headers = const <String, String>{},
    String? cacheKeyHint,
  }) {
    final sendPort = _workerSendPort;
    final currentPort = _port;
    if (sendPort == null || currentPort == null) {
      throw StateError('FeedByteCacheServer chưa khởi động');
    }
    final streamId = buildStreamId(url: url, cacheKeyHint: cacheKeyHint);
    final candidates = _buildCandidateUrls(url, backupUrls);
    sendPort.send(<String, dynamic>{
      'type': 'register',
      'streamId': streamId,
      'urls': candidates,
      'headers': Map<String, String>.from(headers),
    });
    return 'http://127.0.0.1:$currentPort/s/$streamId';
  }

  /// Đăng ký stream và đợi worker Isolate xác nhận (~0.1ms) để tránh hoàn toàn race condition
  /// khi `mpv` kết nối tức thì ngay dòng tiếp theo.
  Future<String> registerStreamReady({
    required String url,
    List<String> backupUrls = const <String>[],
    Map<String, String> headers = const <String, String>{},
    String? cacheKeyHint,
  }) async {
    await ensureStarted();
    final sendPort = _workerSendPort;
    final currentPort = _port;
    if (sendPort == null || currentPort == null) {
      throw StateError('FeedByteCacheServer chưa khởi động');
    }
    final streamId = buildStreamId(url: url, cacheKeyHint: cacheKeyHint);
    final candidates = _buildCandidateUrls(url, backupUrls);
    await _sendRpc(<String, dynamic>{
      'type': 'register',
      'streamId': streamId,
      'urls': candidates,
      'headers': Map<String, String>.from(headers),
    });
    return 'http://127.0.0.1:$currentPort/s/$streamId';
  }

  /// Làm ấm kết nối DNS + TCP + TLS (keep-alive) tới CDN host trên worker Isolate
  /// giống `AVMDLDataLoaderConfigure.enablePreconnect`.
  Future<void> preconnect(
    String url, {
    Map<String, String> headers = const <String, String>{},
  }) async {
    if (!allowLoopbackUpstreamForTesting && !isCacheableUrl(url)) return;
    try {
      await ensureStarted();
      _workerSendPort?.send(<String, dynamic>{
        'type': 'preconnect',
        'url': url,
        'headers': Map<String, String>.from(headers),
      });
    } catch (_) {}
  }

  /// Tải trước [maxBytes] đầu tiên (mặc định 1.5MB = 3 chunk 512KB) vào RAM + Disk cache
  /// trên background Isolate (chunk 0 trước, sau đó chunk 1..N song song).
  Future<void> preloadFirstBytes({
    required String url,
    List<String> backupUrls = const <String>[],
    Map<String, String> headers = const <String, String>{},
    String? cacheKeyHint,
    int maxBytes = defaultPreloadBytes,
    CancelToken? cancelToken,
  }) async {
    if (!allowLoopbackUpstreamForTesting && !isCacheableUrl(url)) return;
    if (cancelToken?.isCancelled == true) return;
    await ensureStarted();
    if (cancelToken?.isCancelled == true) return;

    final streamId = buildStreamId(url: url, cacheKeyHint: cacheKeyHint);
    final candidates = _buildCandidateUrls(url, backupUrls);
    final reqId = _nextReqId++;
    final completer = Completer<dynamic>();
    _pendingRpc[reqId] = completer;

    if (cancelToken != null) {
      unawaited(
        cancelToken.whenCancel.then((_) {
          _workerSendPort?.send(<String, dynamic>{
            'type': 'cancelPreload',
            'opId': reqId,
          });
        }),
      );
    }

    _workerSendPort?.send(<String, dynamic>{
      'type': 'preload',
      'reqId': reqId,
      'opId': reqId,
      'streamId': streamId,
      'urls': candidates,
      'headers': Map<String, String>.from(headers),
      'maxBytes': maxBytes,
    });

    await completer.future;
  }

  Future<dynamic> _sendRpc(Map<String, dynamic> payload) {
    final sendPort = _workerSendPort;
    if (sendPort == null) return Future<dynamic>.value(null);
    final reqId = _nextReqId++;
    final completer = Completer<dynamic>();
    _pendingRpc[reqId] = completer;
    payload['reqId'] = reqId;
    sendPort.send(payload);
    return completer.future;
  }

  /// Giải phóng RAM cache trên worker Isolate (chủ yếu dùng cho test hoặc dọn bộ nhớ khi cần).
  Future<void> clearRamCache() async {
    if (_workerSendPort == null) return;
    await _sendRpc(<String, dynamic>{'type': 'clearRam'});
  }

  Future<void> _shutdownWorker() async {
    final sendPort = _workerSendPort;
    _workerSendPort = null;
    _port = null;
    _startFuture = null;

    if (sendPort != null) {
      try {
        final reqId = _nextReqId++;
        final completer = Completer<dynamic>();
        _pendingRpc[reqId] = completer;
        sendPort.send(<String, dynamic>{'type': 'stop', 'reqId': reqId});
        await completer.future.timeout(const Duration(seconds: 2));
      } catch (_) {}
    }

    for (final completer in _pendingRpc.values) {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    }
    _pendingRpc.clear();

    await _mainPortSub?.cancel();
    _mainPortSub = null;
    _mainReceivePort?.close();
    _mainReceivePort = null;
    _workerIsolate?.kill(priority: Isolate.immediate);
    _workerIsolate = null;
  }

  @visibleForTesting
  Future<void> stopForTesting() async {
    await _shutdownWorker();
  }
}

class _WorkerInitConfig {
  final SendPort replyPort;
  final String? cacheDirPath;
  final bool allowLoopbackUpstream;

  const _WorkerInitConfig({
    required this.replyPort,
    required this.cacheDirPath,
    required this.allowLoopbackUpstream,
  });
}

void _feedByteCacheIsolateEntry(_WorkerInitConfig config) {
  final worker = _FeedByteCacheWorker(config);
  unawaited(worker.start());
}

class _WorkerStreamRegistration {
  final String streamId;
  List<String> candidateUrls;
  Map<String, String> headers;
  int? totalLength;
  DateTime lastAccess;

  _WorkerStreamRegistration({
    required this.streamId,
    required this.candidateUrls,
    required this.headers,
  }) : lastAccess = DateTime.now();

  String get primaryUrl => candidateUrls.isNotEmpty ? candidateUrls.first : '';

  void touch() => lastAccess = DateTime.now();
}

/// Tác vụ tải 1 chunk hỗ trợ vừa stream pass-through trực tiếp TCP packet cho mpv,
/// vừa gom đủ bytes để lưu RAM/Disk LRU cache.
class _StreamableChunkTask {
  final List<Uint8List> receivedParts = <Uint8List>[];
  final StreamController<Uint8List> _packetStream =
      StreamController<Uint8List>.broadcast();
  final Completer<Uint8List?> _doneCompleter = Completer<Uint8List?>();
  final Completer<int?> _totalLengthCompleter = Completer<int?>();

  bool isDone = false;
  bool succeeded = false;
  bool upstreamNoRangeLarge = false;
  int lastHttpErrorStatus = 0;

  Stream<Uint8List> get stream => _packetStream.stream;
  Future<Uint8List?> get future => _doneCompleter.future;
  Future<int?> get totalLengthFuture => _totalLengthCompleter.future;

  void notifyTotalLength(int? len) {
    if (!_totalLengthCompleter.isCompleted) {
      _totalLengthCompleter.complete(len);
    }
  }

  void addPacket(Uint8List packet) {
    if (isDone || packet.isEmpty) return;
    receivedParts.add(packet);
    if (!_packetStream.isClosed) {
      _packetStream.add(packet);
    }
  }

  void finishSuccess(Uint8List fullBytes) {
    if (isDone) return;
    isDone = true;
    succeeded = true;
    notifyTotalLength(null);
    if (!_packetStream.isClosed) {
      _packetStream.close();
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete(fullBytes);
    }
  }

  void finishFailure({
    int httpErrorStatus = 0,
    bool noRangeLarge = false,
  }) {
    if (isDone) return;
    isDone = true;
    succeeded = false;
    lastHttpErrorStatus = httpErrorStatus;
    upstreamNoRangeLarge = noRangeLarge;
    notifyTotalLength(null);
    if (!_packetStream.isClosed) {
      _packetStream.close();
    }
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete(null);
    }
  }
}

class _FeedByteCacheWorker {
  static const int _chunkSize = FeedByteCacheServer.chunkSize;
  static const int _defaultPreloadBytes = FeedByteCacheServer.defaultPreloadBytes;
  static const int _maxRamBytes = FeedByteCacheServer.maxRamBytes;
  static const int _maxDiskBytes = FeedByteCacheServer.maxDiskBytes;
  static const int _maxRegistrations = FeedByteCacheServer._maxRegistrations;
  static const Duration _hostCooldownDuration = Duration(minutes: 5);
  static const Duration _preconnectCooldown = Duration(seconds: 25);

  final _WorkerInitConfig _config;
  final ReceivePort _commandPort = ReceivePort();
  HttpServer? _server;
  HttpClient? _httpClient;
  Directory? _cacheDir;
  bool _hasScheduledPrune = false;
  bool _stopped = false;

  final LinkedHashMap<String, _WorkerStreamRegistration> _registrations =
      LinkedHashMap<String, _WorkerStreamRegistration>();
  final Map<String, List<Completer<_WorkerStreamRegistration?>>>
      _waitingRegistrations =
      <String, List<Completer<_WorkerStreamRegistration?>>>{};
  final LinkedHashMap<String, Uint8List> _ramChunks =
      LinkedHashMap<String, Uint8List>();
  int _ramBytes = 0;

  final Map<String, _StreamableChunkTask> _inFlightChunks =
      <String, _StreamableChunkTask>{};
  final Set<int> _cancelledPreloads = <int>{};
  final Map<String, DateTime> _hostCooldownUntil = <String, DateTime>{};
  final Map<String, DateTime> _lastPreconnectByHost = <String, DateTime>{};

  _FeedByteCacheWorker(this._config);

  Future<void> start() async {
    try {
      if (_config.cacheDirPath != null && _config.cacheDirPath!.isNotEmpty) {
        final dir = Directory(_config.cacheDirPath!);
        if (!dir.existsSync()) {
          await dir.create(recursive: true);
        }
        _cacheDir = dir;
      }

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server = server;
      server.listen(
        _handleHttpRequest,
        onError: (Object e) {
          _config.replyPort.send(<String, dynamic>{
            'type': 'log',
            'message': 'Server error: $e',
          });
        },
      );

      _commandPort.listen(_handleCommand);
      _scheduleDiskPrune();

      _config.replyPort.send(<String, dynamic>{
        'type': 'ready',
        'port': server.port,
        'sendPort': _commandPort.sendPort,
      });
    } catch (e) {
      _config.replyPort.send(<String, dynamic>{
        'type': 'startupError',
        'error': e.toString(),
      });
    }
  }

  HttpClient _ensureHttpClient() {
    final existing = _httpClient;
    if (existing != null) return existing;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 30)
      ..maxConnectionsPerHost = 8
      ..autoUncompress = false;
    _httpClient = client;
    return client;
  }

  void _handleCommand(dynamic raw) {
    if (raw is! Map) return;
    final type = raw['type'] as String?;
    final reqId = raw['reqId'] as int?;

    switch (type) {
      case 'register':
        final streamId = raw['streamId'] as String;
        final urls = (raw['urls'] as List<dynamic>).cast<String>();
        final headers = (raw['headers'] as Map<dynamic, dynamic>)
            .map((k, v) => MapEntry(k.toString(), v.toString()));
        _registerStream(streamId: streamId, urls: urls, headers: headers);
        if (reqId != null) {
          _reply(reqId, true);
        }
      case 'preconnect':
        final url = raw['url'] as String? ?? '';
        final headers = (raw['headers'] as Map<dynamic, dynamic>?)
                ?.map((k, v) => MapEntry(k.toString(), v.toString())) ??
            const <String, String>{};
        unawaited(_preconnectHost(url, headers));
      case 'cancelPreload':
        final opId = raw['opId'] as int?;
        if (opId != null) {
          _cancelledPreloads.add(opId);
        }
      case 'preload':
        final opId = raw['opId'] as int? ?? -1;
        final streamId = raw['streamId'] as String;
        final urls = (raw['urls'] as List<dynamic>).cast<String>();
        final headers = (raw['headers'] as Map<dynamic, dynamic>)
            .map((k, v) => MapEntry(k.toString(), v.toString()));
        final maxBytes = raw['maxBytes'] as int? ?? _defaultPreloadBytes;
        unawaited(
          _runPreload(
            opId: opId,
            streamId: streamId,
            urls: urls,
            headers: headers,
            maxBytes: maxBytes,
          ).whenComplete(() {
            _cancelledPreloads.remove(opId);
            if (reqId != null) _reply(reqId, true);
          }),
        );
      case 'clearRam':
        _ramChunks.clear();
        _ramBytes = 0;
        if (reqId != null) _reply(reqId, true);
      case 'stop':
        unawaited(
          _stop().whenComplete(() {
            if (reqId != null) _reply(reqId, true);
          }),
        );
    }
  }

  void _reply(int reqId, dynamic result) {
    _config.replyPort.send(<String, dynamic>{
      'type': 'reply',
      'reqId': reqId,
      'result': result,
    });
  }

  Future<void> _stop() async {
    if (_stopped) return;
    _stopped = true;
    _registrations.clear();
    _ramChunks.clear();
    _ramBytes = 0;
    for (final waiters in _waitingRegistrations.values) {
      for (final c in waiters) {
        if (!c.isCompleted) c.complete(null);
      }
    }
    _waitingRegistrations.clear();
    for (final task in _inFlightChunks.values) {
      task.finishFailure();
    }
    _inFlightChunks.clear();
    _httpClient?.close(force: true);
    _httpClient = null;
    final server = _server;
    _server = null;
    if (server != null) {
      await server.close(force: true);
    }
    _commandPort.close();
  }

  _WorkerStreamRegistration _registerStream({
    required String streamId,
    required List<String> urls,
    required Map<String, String> headers,
  }) {
    final cleanUrls = <String>[];
    final seen = <String>{};
    for (final u in urls) {
      final t = u.trim();
      if (t.isNotEmpty && seen.add(t)) {
        cleanUrls.add(t);
      }
    }
    final existing = _registrations.remove(streamId);
    late final _WorkerStreamRegistration reg;
    if (existing != null) {
      if (cleanUrls.isNotEmpty) {
        existing.candidateUrls = cleanUrls;
      }
      if (headers.isNotEmpty) {
        existing.headers = headers;
      }
      existing.touch();
      _registrations[streamId] = existing;
      reg = existing;
    } else {
      reg = _WorkerStreamRegistration(
        streamId: streamId,
        candidateUrls: cleanUrls,
        headers: headers,
      );
      _registrations[streamId] = reg;
      while (_registrations.length > _maxRegistrations) {
        _registrations.remove(_registrations.keys.first);
      }
    }

    final waiters = _waitingRegistrations.remove(streamId);
    if (waiters != null) {
      for (final c in waiters) {
        if (!c.isCompleted) c.complete(reg);
      }
    }
    return reg;
  }

  Future<_WorkerStreamRegistration?> _awaitRegistration(String streamId) async {
    final existing = _registrations[streamId];
    if (existing != null) return existing;
    final completer = Completer<_WorkerStreamRegistration?>();
    _waitingRegistrations
        .putIfAbsent(streamId, () => <Completer<_WorkerStreamRegistration?>>[])
        .add(completer);
    try {
      return await completer.future.timeout(const Duration(milliseconds: 200));
    } catch (_) {
      _waitingRegistrations[streamId]?.remove(completer);
      return _registrations[streamId];
    }
  }

  String _hostKey(String url) => Uri.tryParse(url)?.host.toLowerCase() ?? '';

  void _markHostFailed(String url) {
    final host = _hostKey(url);
    if (host.isEmpty) return;
    _hostCooldownUntil[host] = DateTime.now().add(_hostCooldownDuration);
    _config.replyPort.send(<String, dynamic>{
      'type': 'hostFailed',
      'url': url,
    });
  }

  void _markHostHealthy(String url) {
    final host = _hostKey(url);
    if (host.isEmpty) return;
    _hostCooldownUntil.remove(host);
    _config.replyPort.send(<String, dynamic>{
      'type': 'hostHealthy',
      'url': url,
    });
  }

  bool _isHostCooled(String url) {
    final host = _hostKey(url);
    if (host.isEmpty) return false;
    final until = _hostCooldownUntil[host];
    if (until == null) return false;
    if (!DateTime.now().isBefore(until)) {
      _hostCooldownUntil.remove(host);
      return false;
    }
    return true;
  }

  List<String> _orderCandidateUrls(List<String> candidates) {
    if (candidates.length <= 1) return candidates;
    final healthy = <String>[];
    final cooled = <String>[];
    for (final u in candidates) {
      if (_isHostCooled(u)) {
        cooled.add(u);
      } else {
        healthy.add(u);
      }
    }
    return <String>[...healthy, ...cooled];
  }

  Future<void> _preconnectHost(
    String url,
    Map<String, String> headers,
  ) async {
    if (_stopped || url.isEmpty) return;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return;
    final host = uri.host.toLowerCase();
    final now = DateTime.now();
    final last = _lastPreconnectByHost[host];
    if (last != null && now.difference(last) < _preconnectCooldown) return;
    _lastPreconnectByHost[host] = now;

    try {
      final client = _ensureHttpClient();
      final req = await client
          .headUrl(uri)
          .timeout(const Duration(seconds: 5));
      headers.forEach((k, v) {
        final lk = k.toLowerCase();
        if (lk != 'range' && lk != 'host') {
          req.headers.set(k, v);
        }
      });
      final res = await req.close().timeout(const Duration(seconds: 5));
      await res.drain<void>();
    } catch (_) {}
  }

  /// Tải trước chunk 0 trước (để biết totalLength & làm ấm kết nối),
  /// sau đó kéo song song (tối đa 2 luồng) các chunk 1..N.
  Future<void> _runPreload({
    required int opId,
    required String streamId,
    required List<String> urls,
    required Map<String, String> headers,
    required int maxBytes,
  }) async {
    if (_stopped || _cancelledPreloads.contains(opId)) return;
    final reg = _registerStream(
      streamId: streamId,
      urls: urls,
      headers: headers,
    );
    final chunksToFetch = math.max(1, (maxBytes + _chunkSize - 1) ~/ _chunkSize);

    // 1. Luôn tải chunk 0 trước để biết totalLength + moov header nhanh nhất
    final chunk0 = await _getOrFetchChunkBytes(reg, 0);
    if (chunk0 == null ||
        chunk0.isEmpty ||
        _stopped ||
        _cancelledPreloads.contains(opId)) {
      return;
    }

    if (chunksToFetch <= 1) return;

    // 2. Kéo song song các chunk tiếp theo (tối đa 2 chunk đồng thời để không nghẽn băng thông active)
    final remaining = <int>[];
    for (var idx = 1; idx < chunksToFetch; idx++) {
      final totalLen = reg.totalLength;
      if (totalLen != null && idx * _chunkSize >= totalLen) break;
      remaining.add(idx);
    }

    const int parallelLimit = 2;
    for (var i = 0; i < remaining.length; i += parallelLimit) {
      if (_stopped || _cancelledPreloads.contains(opId)) return;
      final batch = remaining.sublist(
        i,
        math.min(i + parallelLimit, remaining.length),
      );
      await Future.wait(batch.map((idx) => _getOrFetchChunkBytes(reg, idx)));
    }
  }

  String _chunkCacheKey(String streamId, int chunkIndex) =>
      '$streamId:$chunkIndex';

  File _chunkFile(Directory dir, String streamId, int chunkIndex) => File(
        '${dir.path}${Platform.pathSeparator}${streamId}_$chunkIndex.chk',
      );

  File _metaFile(Directory dir, String streamId) =>
      File('${dir.path}${Platform.pathSeparator}$streamId.meta');

  Uint8List? _getRamChunk(String key) {
    final value = _ramChunks.remove(key);
    if (value != null) {
      _ramChunks[key] = value;
    }
    return value;
  }

  void _putRamChunk(String key, Uint8List data) {
    final prev = _ramChunks.remove(key);
    if (prev != null) {
      _ramBytes -= prev.length;
    }
    _ramChunks[key] = data;
    _ramBytes += data.length;
    while (_ramBytes > _maxRamBytes && _ramChunks.length > 1) {
      final oldestKey = _ramChunks.keys.first;
      final removed = _ramChunks.remove(oldestKey);
      if (removed != null) {
        _ramBytes -= removed.length;
      }
    }
  }

  Future<int?> _readDiskTotalLength(String streamId) async {
    final dir = _cacheDir;
    if (dir == null) return null;
    try {
      final meta = _metaFile(dir, streamId);
      if (!meta.existsSync()) return null;
      final text = (await meta.readAsString()).trim();
      final len = int.tryParse(text);
      return (len != null && len > 0) ? len : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeDiskTotalLength(String streamId, int totalLength) async {
    final dir = _cacheDir;
    if (dir == null) return;
    try {
      await _metaFile(dir, streamId).writeAsString(totalLength.toString());
    } catch (_) {}
  }

  Future<Uint8List?> _readDiskChunk(
    String streamId,
    int chunkIndex, {
    int? expectedLength,
  }) async {
    final dir = _cacheDir;
    if (dir == null) return null;
    try {
      final file = _chunkFile(dir, streamId, chunkIndex);
      if (!file.existsSync()) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      if (expectedLength != null && bytes.length != expectedLength) {
        try {
          await file.delete();
        } catch (_) {}
        return null;
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  void _writeDiskChunkAsync(String streamId, int chunkIndex, Uint8List data) {
    unawaited(() async {
      final dir = _cacheDir;
      if (dir == null || _stopped) return;
      try {
        final file = _chunkFile(dir, streamId, chunkIndex);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsBytes(data, flush: false);
        await tmp.rename(file.path);
        _scheduleDiskPrune();
      } catch (_) {}
    }());
  }

  void _scheduleDiskPrune() {
    if (_hasScheduledPrune || _stopped) return;
    _hasScheduledPrune = true;
    Future<void>.delayed(const Duration(seconds: 3), () async {
      _hasScheduledPrune = false;
      if (!_stopped) {
        await _pruneDiskCacheIfNeeded();
      }
    });
  }

  Future<void> _pruneDiskCacheIfNeeded() async {
    final dir = _cacheDir;
    if (dir == null || !dir.existsSync()) return;
    try {
      final entries = <({File file, int size, DateTime modified})>[];
      var totalBytes = 0;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        try {
          final stat = await entity.stat();
          totalBytes += stat.size;
          entries.add((file: entity, size: stat.size, modified: stat.modified));
        } catch (_) {}
      }
      if (totalBytes <= _maxDiskBytes) return;
      entries.sort((a, b) => a.modified.compareTo(b.modified));
      final targetBytes = (_maxDiskBytes * 0.78).round();
      for (final entry in entries) {
        if (totalBytes <= targetBytes) break;
        try {
          await entry.file.delete();
          totalBytes -= entry.size;
        } catch (_) {}
      }
    } catch (_) {}
  }

  int? _expectedChunkLength(int chunkIndex, int? totalLength) {
    if (totalLength == null || totalLength <= 0) return null;
    final start = chunkIndex * _chunkSize;
    if (start >= totalLength) return 0;
    return math.min(_chunkSize, totalLength - start);
  }

  Future<Uint8List?> _getOrFetchChunkBytes(
    _WorkerStreamRegistration reg,
    int chunkIndex,
  ) async {
    final key = _chunkCacheKey(reg.streamId, chunkIndex);
    final ramHit = _getRamChunk(key);
    if (ramHit != null) {
      reg.totalLength ??= await _readDiskTotalLength(reg.streamId);
      return ramHit;
    }

    final existingTask = _inFlightChunks[key];
    if (existingTask != null) {
      return existingTask.future;
    }

    reg.totalLength ??= await _readDiskTotalLength(reg.streamId);
    final expected = _expectedChunkLength(chunkIndex, reg.totalLength);
    if (expected == 0) return Uint8List(0);

    final diskHit = await _readDiskChunk(
      reg.streamId,
      chunkIndex,
      expectedLength: expected,
    );
    if (diskHit != null) {
      _putRamChunk(key, diskHit);
      return diskHit;
    }

    final task = _startUpstreamChunkTask(reg, chunkIndex, key);
    return task.future;
  }

  void _triggerReadAheadIfNeeded(
    _WorkerStreamRegistration reg,
    int nextChunkIdx,
    int lastChunkIdx, {
    int lookaheadChunks = 2,
  }) {
    if (_stopped) return;
    final totalLen = reg.totalLength;
    for (var step = 0; step < lookaheadChunks; step++) {
      final targetIdx = nextChunkIdx + step;
      if (targetIdx > lastChunkIdx) break;
      if (totalLen != null && targetIdx * _chunkSize >= totalLen) break;
      final nextKey = _chunkCacheKey(reg.streamId, targetIdx);
      if (_ramChunks.containsKey(nextKey) ||
          _inFlightChunks.containsKey(nextKey)) {
        continue;
      }
      unawaited(_getOrFetchChunkBytes(reg, targetIdx));
    }
  }

  _StreamableChunkTask _startUpstreamChunkTask(
    _WorkerStreamRegistration reg,
    int chunkIndex,
    String key,
  ) {
    final existing = _inFlightChunks[key];
    if (existing != null) return existing;

    final task = _StreamableChunkTask();
    _inFlightChunks[key] = task;
    unawaited(
      _executeUpstreamChunkTask(reg, chunkIndex, key, task).whenComplete(() {
        if (identical(_inFlightChunks[key], task)) {
          _inFlightChunks.remove(key);
        }
      }),
    );
    return task;
  }

  Future<void> _executeUpstreamChunkTask(
    _WorkerStreamRegistration reg,
    int chunkIndex,
    String key,
    _StreamableChunkTask task,
  ) async {
    final start = chunkIndex * _chunkSize;
    final end = reg.totalLength != null
        ? math.min(start + _chunkSize - 1, reg.totalLength! - 1)
        : (start + _chunkSize - 1);
    if (end < start) {
      task.finishSuccess(Uint8List(0));
      return;
    }

    final candidates = _orderCandidateUrls(reg.candidateUrls);
    final client = _ensureHttpClient();
    var lastErrorStatus = 0;
    var sawNoRangeLarge = false;

    for (final candidateUrl in candidates) {
      if (_stopped) {
        task.finishFailure();
        return;
      }
      var startedStreamingBody = false;
      try {
        final req = await client
            .getUrl(Uri.parse(candidateUrl))
            .timeout(const Duration(seconds: 8));
        reg.headers.forEach((k, v) {
          final lk = k.toLowerCase();
          if (lk != 'range' && lk != 'host') {
            req.headers.set(k, v);
          }
        });
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
        final res = await req.close().timeout(const Duration(seconds: 10));

        if (res.statusCode == HttpStatus.partialContent) {
          final contentRange = res.headers.value(HttpHeaders.contentRangeHeader);
          final parsedTotal = _parseTotalFromContentRange(contentRange);
          if (parsedTotal != null && parsedTotal > 0) {
            if (reg.totalLength != parsedTotal) {
              reg.totalLength = parsedTotal;
              unawaited(_writeDiskTotalLength(reg.streamId, parsedTotal));
            }
          }
          task.notifyTotalLength(reg.totalLength);
          _markHostHealthy(candidateUrl);

          final expectedLen = _expectedChunkLength(chunkIndex, reg.totalLength);
          final builder = BytesBuilder(copy: false);
          var receivedBytes = 0;
          startedStreamingBody = true;

          await for (final rawChunk in res) {
            if (_stopped) break;
            if (rawChunk.isEmpty) continue;
            var packet = rawChunk is Uint8List
                ? rawChunk
                : Uint8List.fromList(rawChunk);
            if (expectedLen != null && receivedBytes + packet.length > expectedLen) {
              final remaining = expectedLen - receivedBytes;
              if (remaining <= 0) continue;
              packet = Uint8List.sublistView(packet, 0, remaining);
            }
            receivedBytes += packet.length;
            builder.add(packet);
            task.addPacket(packet);
          }

          final data = builder.takeBytes();
          if (data.isEmpty) {
            task.finishFailure();
            return;
          }
          if (expectedLen != null && data.length != expectedLen) {
            task.finishFailure();
            return;
          }
          _putRamChunk(key, data);
          _writeDiskChunkAsync(reg.streamId, chunkIndex, data);
          task.finishSuccess(data);
          return;
        }

        if (res.statusCode == HttpStatus.ok) {
          final contentLen = res.contentLength;
          if (contentLen > 0 && contentLen <= _defaultPreloadBytes) {
            final fullBytes = await _collectBytes(res);
            reg.totalLength = fullBytes.length;
            unawaited(_writeDiskTotalLength(reg.streamId, fullBytes.length));
            task.notifyTotalLength(reg.totalLength);
            _markHostHealthy(candidateUrl);

            var offset = 0;
            var idx = 0;
            Uint8List? requested;
            while (offset < fullBytes.length) {
              final sliceEnd = math.min(offset + _chunkSize, fullBytes.length);
              final slice = Uint8List.fromList(
                fullBytes.sublist(offset, sliceEnd),
              );
              final cKey = _chunkCacheKey(reg.streamId, idx);
              _putRamChunk(cKey, slice);
              _writeDiskChunkAsync(reg.streamId, idx, slice);
              if (idx == chunkIndex) {
                requested = slice;
              }
              offset = sliceEnd;
              idx++;
            }
            if (requested != null) {
              task.addPacket(requested);
              task.finishSuccess(requested);
            } else {
              task.finishFailure();
            }
            return;
          }
          sawNoRangeLarge = true;
          await res.drain<void>();
          continue;
        }

        lastErrorStatus = res.statusCode;
        await res.drain<void>();
        if (res.statusCode == HttpStatus.forbidden ||
            res.statusCode == HttpStatus.notFound ||
            res.statusCode == HttpStatus.gone ||
            res.statusCode >= 500) {
          _markHostFailed(candidateUrl);
          continue;
        }
      } catch (_) {
        _markHostFailed(candidateUrl);
        if (startedStreamingBody) {
          task.finishFailure();
          return;
        }
      }
    }

    task.finishFailure(
      httpErrorStatus: lastErrorStatus,
      noRangeLarge: sawNoRangeLarge,
    );
  }

  static int? _parseTotalFromContentRange(String? header) {
    if (header == null || !header.contains('/')) return null;
    final totalStr = header.split('/').last.trim();
    if (totalStr == '*') return null;
    return int.tryParse(totalStr);
  }

  static Future<Uint8List> _collectBytes(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Streaming pass-through 1 chunk từ [_StreamableChunkTask] thẳng vào [response]
  /// ngay khi từng gói TCP về tới (cắt đúng phạm vi `[sliceStart, sliceEnd)`).
  Future<bool> _pipeStreamableTaskToResponse(
    _StreamableChunkTask task,
    HttpResponse response, {
    required int sliceStart,
    required int sliceEnd,
  }) async {
    final expectedToEmit = sliceEnd - sliceStart;
    if (expectedToEmit <= 0) return true;

    final doneCompleter = Completer<bool>();
    var cursor = 0;
    var emitted = 0;
    var aborted = false;

    void emitPacket(Uint8List packet) {
      if (aborted || packet.isEmpty) return;
      final pktStart = cursor;
      final pktEnd = cursor + packet.length;
      cursor = pktEnd;
      if (pktEnd <= sliceStart || pktStart >= sliceEnd) return;
      final overlapStart = math.max(pktStart, sliceStart);
      final overlapEnd = math.min(pktEnd, sliceEnd);
      if (overlapEnd <= overlapStart) return;
      final slice = (overlapStart == pktStart && overlapEnd == pktEnd)
          ? packet
          : Uint8List.sublistView(
              packet,
              overlapStart - pktStart,
              overlapEnd - pktStart,
            );
      try {
        response.add(slice);
        emitted += slice.length;
      } catch (_) {
        aborted = true;
      }
    }

    StreamSubscription<Uint8List>? sub;
    if (!task.isDone) {
      sub = task.stream.listen(
        (Uint8List packet) {
          emitPacket(packet);
          if (aborted && !doneCompleter.isCompleted) {
            doneCompleter.complete(false);
          }
        },
        onDone: () {
          if (!doneCompleter.isCompleted) {
            doneCompleter.complete(
              !aborted && task.succeeded && emitted == expectedToEmit,
            );
          }
        },
        onError: (_) {
          if (!doneCompleter.isCompleted) {
            doneCompleter.complete(false);
          }
        },
      );
    }

    final snapshot = List<Uint8List>.from(task.receivedParts);
    for (final part in snapshot) {
      emitPacket(part);
      if (aborted) break;
    }

    if (aborted) {
      await sub?.cancel();
      return false;
    }

    if (task.isDone) {
      await sub?.cancel();
      return task.succeeded && emitted == expectedToEmit;
    }

    final ok = await doneCompleter.future;
    await sub?.cancel();
    return ok;
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    final response = request.response;
    try {
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        await response.close();
        return;
      }

      final segments = request.uri.pathSegments;
      if (segments.length != 2 || segments[0] != 's') {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }

      final streamId = segments[1];
      final reg = await _awaitRegistration(streamId);
      if (reg == null) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      reg.touch();

      // Đảm bảo biết totalLength (nếu cold: mở chunk 0 và CHỈ đợi header Content-Range, không đợi đủ 512KB!)
      reg.totalLength ??= await _readDiskTotalLength(streamId);
      _StreamableChunkTask? initialChunk0Task;
      if (reg.totalLength == null) {
        final key0 = _chunkCacheKey(streamId, 0);
        final ram0 = _getRamChunk(key0);
        if (ram0 == null) {
          initialChunk0Task = _startUpstreamChunkTask(reg, 0, key0);
          await initialChunk0Task.totalLengthFuture;
        }
        if (reg.totalLength == null) {
          final task = initialChunk0Task;
          if (task != null) {
            await task.future;
          }
          if (reg.totalLength == null) {
            if (task != null &&
                !task.upstreamNoRangeLarge &&
                (task.lastHttpErrorStatus == HttpStatus.forbidden ||
                    task.lastHttpErrorStatus == HttpStatus.notFound ||
                    task.lastHttpErrorStatus == HttpStatus.gone)) {
              response.statusCode = task.lastHttpErrorStatus;
              await response.close();
              return;
            }
            if (reg.primaryUrl.isNotEmpty) {
              response.statusCode = HttpStatus.found;
              response.headers.set(HttpHeaders.locationHeader, reg.primaryUrl);
              await response.close();
              return;
            }
            response.statusCode = HttpStatus.badGateway;
            await response.close();
            return;
          }
        }
      }

      final totalLength = reg.totalLength!;
      if (request.method == 'HEAD') {
        response.statusCode = HttpStatus.ok;
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        response.headers.set(
          HttpHeaders.contentLengthHeader,
          totalLength.toString(),
        );
        await response.close();
        return;
      }

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      var start = 0;
      var end = totalLength - 1;
      var isPartial = false;

      if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
        final spec = rangeHeader.substring(6).split(',').first.trim();
        final parts = spec.split('-');
        if (parts.length == 2) {
          if (parts[0].isEmpty && parts[1].isNotEmpty) {
            final suffix = int.tryParse(parts[1]) ?? 0;
            start = math.max(0, totalLength - suffix);
            end = totalLength - 1;
          } else {
            start = int.tryParse(parts[0]) ?? 0;
            end = parts[1].isNotEmpty
                ? math.min(
                    int.tryParse(parts[1]) ?? (totalLength - 1),
                    totalLength - 1,
                  )
                : (totalLength - 1);
          }
          isPartial = true;
        }
      }

      if (start < 0 || start >= totalLength || end < start) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$totalLength',
        );
        await response.close();
        return;
      }

      final contentLength = end - start + 1;
      response.bufferOutput = false;
      response.statusCode =
          isPartial ? HttpStatus.partialContent : HttpStatus.ok;
      response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
      response.headers.set(
        HttpHeaders.contentLengthHeader,
        contentLength.toString(),
      );
      if (isPartial) {
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$totalLength',
        );
      }

      final firstChunk = start ~/ _chunkSize;
      final lastChunk = end ~/ _chunkSize;

      for (var chunkIdx = firstChunk; chunkIdx <= lastChunk; chunkIdx++) {
        final chunkStart = chunkIdx * _chunkSize;
        final expectedLen = _expectedChunkLength(chunkIdx, totalLength) ?? 0;
        if (expectedLen <= 0) break;

        final sliceStart = math.max(0, start - chunkStart);
        final sliceEnd = math.min(expectedLen, end - chunkStart + 1);
        if (sliceEnd <= sliceStart) break;

        final key = _chunkCacheKey(streamId, chunkIdx);

        // 1. RAM hit (0ms)
        var cachedBytes = _getRamChunk(key);

        // 2. Disk hit (chỉ khi không có in-flight task)
        if (cachedBytes == null && !_inFlightChunks.containsKey(key)) {
          cachedBytes = await _readDiskChunk(
            streamId,
            chunkIdx,
            expectedLength: expectedLen,
          );
          if (cachedBytes != null) {
            _putRamChunk(key, cachedBytes);
          }
        }

        // Bật read-ahead gối đầu 1 chunk kế tiếp trong khi phục vụ chunk hiện tại
        _triggerReadAheadIfNeeded(reg, chunkIdx + 1, lastChunk);

        if (cachedBytes != null) {
          final slice = (sliceStart == 0 && sliceEnd == cachedBytes.length)
              ? cachedBytes
              : Uint8List.sublistView(cachedBytes, sliceStart, sliceEnd);
          try {
            response.add(slice);
            await response.flush();
          } catch (_) {
            return;
          }
        } else {
          // 3. Cache miss -> streaming pass-through trực tiếp từng gói TCP từ CDN ra mpv (KHÔNG chờ đủ 512KB!)
          final task = (chunkIdx == 0 && initialChunk0Task != null)
              ? initialChunk0Task
              : _startUpstreamChunkTask(reg, chunkIdx, key);
          final ok = await _pipeStreamableTaskToResponse(
            task,
            response,
            sliceStart: sliceStart,
            sliceEnd: sliceEnd,
          );
          if (!ok) {
            return;
          }
          try {
            await response.flush();
          } catch (_) {
            return;
          }
        }
      }

      try {
        await response.close();
      } catch (_) {}
    } catch (_) {
      try {
        await response.close();
      } catch (_) {}
    }
  }
}
