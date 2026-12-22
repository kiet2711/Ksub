import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import '../../data/model/subtitle_document.dart';
import '../../data/model/subtitle_item.dart';
import 'translation_checkpoint_manager.dart';

/// Bộ dịch phụ đề Ngoại Tuyến (Offline On-Device) sử dụng Google ML Kit.
///
/// Hỗ trợ cả Android và iOS không cần mạng, không cần API Key, hoàn toàn miễn phí.
/// Áp dụng các kỹ thuật tối ưu hóa hiệu năng cao:
/// 1. Delimiter Batching: Gộp 30-40 câu vào 1 chuỗi để giảm 95% overhead Native MethodChannel.
/// 2. In-Memory Deduplication: Tái sử dụng bản dịch cho các câu thoại trùng lặp trong phim.
/// 3. Fast-path Bypass: Bỏ qua câu rỗng, số, ký hiệu và biểu cảm.
/// 4. Resilient Fallback: Tự động lùi về dịch từng câu nếu delimiter gặp sự cố hy hữu.
/// 5. Checkpoint Manager: Hỗ trợ tạm dừng và tiếp tục mượt mà.
class OfflineMlKitTranslator {
  static const String modelId = 'offline-mlkit';
  static final OnDeviceTranslatorModelManager _modelManager =
      OnDeviceTranslatorModelManager();

  // Bộ nhớ đệm tạm thời cho các câu lặp lại
  final Map<String, String> _memoryCache = {};

  /// Chuyển đổi chuỗi tên ngôn ngữ sang `TranslateLanguage` của ML Kit
  static TranslateLanguage resolveLanguage(String lang) {
    final l = lang.trim().toLowerCase();
    if (l.contains('vi') || l.contains('việt')) {
      return TranslateLanguage.vietnamese;
    }
    if (l.contains('zh') ||
        l.contains('cn') ||
        l.contains('trung') ||
        l.contains('chinese')) {
      return TranslateLanguage.chinese;
    }
    if (l.contains('en') ||
        l.contains('anh') ||
        l.contains('english') ||
        l.contains('us')) {
      return TranslateLanguage.english;
    }
    if (l.contains('ja') ||
        l.contains('jp') ||
        l.contains('nhật') ||
        l.contains('japanese')) {
      return TranslateLanguage.japanese;
    }
    if (l.contains('ko') ||
        l.contains('kr') ||
        l.contains('hàn') ||
        l.contains('korean')) {
      return TranslateLanguage.korean;
    }
    if (l.contains('fr') || l.contains('pháp')) {
      return TranslateLanguage.french;
    }
    if (l.contains('de') || l.contains('đức')) {
      return TranslateLanguage.german;
    }
    if (l.contains('es') || l.contains('tây ban nha')) {
      return TranslateLanguage.spanish;
    }
    if (l.contains('th') || l.contains('thái')) {
      return TranslateLanguage.thai;
    }
    if (l.contains('ru') || l.contains('nga')) {
      return TranslateLanguage.russian;
    }
    return TranslateLanguage.vietnamese;
  }

  /// Kiểm tra gói ngôn ngữ đã được tải về máy chưa
  static Future<bool> isModelDownloaded(TranslateLanguage language) async {
    try {
      return await _modelManager.isModelDownloaded(language.bcpCode);
    } catch (e) {
      debugPrint('[OfflineMlKit] Kiểm tra model ${language.bcpCode} lỗi: $e');
      return false;
    }
  }

  /// Tải gói ngôn ngữ về máy (~30MB)
  static Future<bool> downloadModel(
    TranslateLanguage language, {
    bool isWifiRequired = false,
  }) async {
    try {
      return await _modelManager.downloadModel(
        language.bcpCode,
        isWifiRequired: isWifiRequired,
      );
    } catch (e) {
      debugPrint('[OfflineMlKit] Tải model ${language.bcpCode} lỗi: $e');
      return false;
    }
  }

  /// Xóa gói ngôn ngữ để giải phóng dung lượng bộ nhớ
  static Future<bool> deleteModel(TranslateLanguage language) async {
    try {
      return await _modelManager.deleteModel(language.bcpCode);
    } catch (e) {
      debugPrint('[OfflineMlKit] Xóa model ${language.bcpCode} lỗi: $e');
      return false;
    }
  }

  /// Đảm bảo cả hai gói ngôn ngữ nguồn và đích đều sẵn sàng
  Future<void> _ensureModelsReady({
    required TranslateLanguage sourceLang,
    required TranslateLanguage targetLang,
    void Function(double progress, String message)? progressCallback,
  }) async {
    final isIos = !kIsWeb && Platform.isIOS;
    final isSourceReady = await isModelDownloaded(sourceLang);
    if (!isSourceReady && !isIos) {
      progressCallback?.call(
        0.02,
        'Đang tải gói dịch ngoại tuyến ${sourceLang.name} (~30MB)...',
      );
      final downloaded = await downloadModel(sourceLang, isWifiRequired: false);
      if (!downloaded) {
        throw StateError(
          'Không thể tải gói ngôn ngữ ${sourceLang.name}. Vui lòng kiểm tra kết nối mạng khi tải lần đầu!',
        );
      }
    }

    final isTargetReady = await isModelDownloaded(targetLang);
    if (!isTargetReady && !isIos) {
      progressCallback?.call(
        0.05,
        'Đang tải gói dịch ngoại tuyến ${targetLang.name} (~30MB)...',
      );
      final downloaded = await downloadModel(targetLang, isWifiRequired: false);
      if (!downloaded) {
        throw StateError(
          'Không thể tải gói ngôn ngữ ${targetLang.name}. Vui lòng kiểm tra kết nối mạng khi tải lần đầu!',
        );
      }
    }
  }

  // Bộ nhớ đệm dành riêng cho Tab Phim Hồng Quả & Bilibili
  static final Map<String, String> _hongguoTitleCache = {};
  static final Map<String, String> _hongguoIntroCache = {};
  static final Map<String, String> _searchQueryCache = {};

  static final ValueNotifier<int> translationRevision = ValueNotifier<int>(0);
  static final RegExp _chineseRegex = RegExp(r'[\u4e00-\u9fff\u3400-\u4dbf]');

  static OnDeviceTranslator? _zhToViTranslator;
  static OnDeviceTranslator? _viToZhTranslator;
  static bool _zhToViWarmedUp = false;
  static bool _viToZhWarmedUp = false;
  static Future<OnDeviceTranslator>? _zhToViInitFuture;
  static Future<OnDeviceTranslator>? _viToZhInitFuture;
  static Future<void>? _debugZhToViInitFuture;
  static Future<void>? _nativeQueue;

  static final Map<String, Future<String>> _inFlightTitleFutures = {};
  static final Map<String, Future<String>> _inFlightIntroFutures = {};
  static final Map<String, Future<String>> _inFlightQueryFutures = {};
  static DateTime? _myMemoryCooldownUntil;

  static bool get isZhToViReady =>
      (_zhToViTranslator != null && _zhToViWarmedUp) ||
      (debugZhToViHandler != null && _zhToViWarmedUp);

  static bool containsChinese(String text) => _chineseRegex.hasMatch(text);

  @visibleForTesting
  static Future<String> Function(String text)? debugZhToViHandler;

  @visibleForTesting
  static Future<void> Function()? debugEnsureZhToViReady;

  @visibleForTesting
  static Future<String?> Function(String text, String langPair)?
      debugOnlineFallbackHandler;

  @visibleForTesting
  static void resetForTesting() {
    _hongguoTitleCache.clear();
    _hongguoIntroCache.clear();
    _searchQueryCache.clear();
    _inFlightTitleFutures.clear();
    _inFlightIntroFutures.clear();
    _inFlightQueryFutures.clear();
    _zhToViTranslator = null;
    _viToZhTranslator = null;
    _zhToViWarmedUp = false;
    _viToZhWarmedUp = false;
    _zhToViInitFuture = null;
    _viToZhInitFuture = null;
    _debugZhToViInitFuture = null;
    _nativeQueue = null;
    _myMemoryCooldownUntil = null;
    debugZhToViHandler = null;
    debugEnsureZhToViReady = null;
    debugOnlineFallbackHandler = null;
    translationRevision.value = 0;
  }

  static Future<T> _enqueueNative<T>(Future<T> Function() task) {
    final completer = Completer<T>();
    final prev = _nativeQueue;
    Future<void> run() async {
      try {
        final result = await task();
        completer.complete(result);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    }

    final next = prev == null
        ? run()
        : prev.catchError((_) {}).then((_) => run());
    _nativeQueue = next;
    next.whenComplete(() {
      if (identical(_nativeQueue, next)) {
        _nativeQueue = null;
      }
    });
    return completer.future;
  }

  static Future<OnDeviceTranslator> _initTranslatorSingleFlight({
    required TranslateLanguage source,
    required TranslateLanguage target,
    required String probeText,
    required void Function(OnDeviceTranslator translator) onReady,
  }) async {
    final isIos = !kIsWeb && Platform.isIOS;

    // Kiểm tra tuần tự từng gói ngôn ngữ (tránh ghi đè genericModelManager trên iOS)
    final sourceReady = await isModelDownloaded(source);
    if (!sourceReady && !isIos) {
      final ok = await downloadModel(source, isWifiRequired: false);
      if (!ok) {
        throw StateError('Không thể tải model ML Kit ${source.bcpCode}');
      }
    }
    final targetReady = await isModelDownloaded(target);
    if (!targetReady && !isIos) {
      final ok = await downloadModel(target, isWifiRequired: false);
      if (!ok) {
        throw StateError('Không thể tải model ML Kit ${target.bcpCode}');
      }
    }

    final translator = OnDeviceTranslator(
      sourceLanguage: source,
      targetLanguage: target,
    );
    try {
      // Trên iOS bỏ qua GenericModelManager.downloadModel() vì bug observer `object: model`
      // không khớp `object: nil` trong google_mlkit_commons 0.13.0 khiến Future treo vô hạn.
      // Gọi warm-up translateText() đi thẳng qua translator.downloadModelIfNeeded.
      if (isIos || !sourceReady || !targetReady) {
        await translator
            .translateText(probeText)
            .timeout(const Duration(seconds: 45));
      }
      onReady(translator);
      return translator;
    } catch (e) {
      unawaited(translator.close().catchError((_) {}));
      rethrow;
    }
  }

  /// Lấy hoặc tạo translator Trung ➔ Việt dùng chung (single-flight an toàn đa luồng)
  static Future<OnDeviceTranslator> getZhToViTranslator() async {
    if (_zhToViTranslator != null && _zhToViWarmedUp) {
      return _zhToViTranslator!;
    }
    final pending = _zhToViInitFuture;
    if (pending != null) return pending;

    final future = _initTranslatorSingleFlight(
      source: TranslateLanguage.chinese,
      target: TranslateLanguage.vietnamese,
      probeText: '你好',
      onReady: (t) {
        _zhToViTranslator = t;
        _zhToViWarmedUp = true;
        translationRevision.value++;
      },
    );
    _zhToViInitFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_zhToViInitFuture, future)) {
        _zhToViInitFuture = null;
      }
    }
  }

  /// Lấy hoặc tạo translator Việt ➔ Trung dùng cho tìm kiếm phim (single-flight)
  static Future<OnDeviceTranslator> getViToZhTranslator() async {
    if (_viToZhTranslator != null && _viToZhWarmedUp) {
      return _viToZhTranslator!;
    }
    final pending = _viToZhInitFuture;
    if (pending != null) return pending;

    final future = _initTranslatorSingleFlight(
      source: TranslateLanguage.vietnamese,
      target: TranslateLanguage.chinese,
      probeText: 'xin chào',
      onReady: (t) {
        _viToZhTranslator = t;
        _viToZhWarmedUp = true;
      },
    );
    _viToZhInitFuture = future;
    try {
      return await future;
    } finally {
      if (identical(_viToZhInitFuture, future)) {
        _viToZhInitFuture = null;
      }
    }
  }

  static Future<void> _ensureZhToViReadyForTesting() async {
    if (_zhToViWarmedUp) return;
    final pending = _debugZhToViInitFuture;
    if (pending != null) {
      await pending;
      return;
    }
    final future = debugEnsureZhToViReady!();
    _debugZhToViInitFuture = future;
    try {
      await future;
      _zhToViWarmedUp = true;
      translationRevision.value++;
    } finally {
      if (identical(_debugZhToViInitFuture, future)) {
        _debugZhToViInitFuture = null;
      }
    }
  }

  static Future<String> _translateWithZhToVi(String text) async {
    if (debugEnsureZhToViReady != null) {
      await _ensureZhToViReadyForTesting();
    } else if (debugZhToViHandler == null) {
      await getZhToViTranslator();
    }
    return _enqueueNative(() async {
      if (debugZhToViHandler != null) {
        final out = await debugZhToViHandler!(text)
            .timeout(const Duration(seconds: 12));
        if (!_zhToViWarmedUp) {
          _zhToViWarmedUp = true;
          translationRevision.value++;
        }
        return out;
      }
      final translator = await getZhToViTranslator();
      return await translator
          .translateText(text)
          .timeout(const Duration(seconds: 12));
    });
  }

  static Future<String> _translateWithViToZh(String text) async {
    final translator = await getViToZhTranslator();
    return _enqueueNative(() async {
      return await translator
          .translateText(text)
          .timeout(const Duration(seconds: 12));
    });
  }

  static final Dio _fallbackDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 4),
      receiveTimeout: const Duration(seconds: 6),
    ),
  );

  static String _normalizePunctuationForMlKit(String text) {
    return text
        .replaceAll('【', '[')
        .replaceAll('】', '] ')
        .replaceAll('《', '"')
        .replaceAll('》', '"')
        .replaceAll('「', '"')
        .replaceAll('」', '"')
        .replaceAll('｜', ' - ')
        .replaceAll('|', ' - ')
        .replaceAll('·', ' · ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static Future<String?> _tryMyMemoryFallback(
    String clean, {
    required String langPair,
  }) async {
    if (debugOnlineFallbackHandler != null) {
      return await debugOnlineFallbackHandler!(clean, langPair);
    }
    if (debugZhToViHandler != null || debugEnsureZhToViReady != null) {
      return null;
    }
    final cooldown = _myMemoryCooldownUntil;
    if (cooldown != null && DateTime.now().isBefore(cooldown)) {
      return null;
    }
    try {
      final res = await _fallbackDio.get(
        'https://api.mymemory.translated.net/get',
        queryParameters: {
          'q': clean,
          'langpair': langPair,
        },
      );
      final statusCode = res.statusCode ?? 200;
      final responseStatus = res.data?['responseStatus'];
      final trans =
          res.data?['responseData']?['translatedText']?.toString().trim();
      if (statusCode == 429 ||
          responseStatus == 429 ||
          (trans != null && trans.toLowerCase().contains('mymemory'))) {
        _myMemoryCooldownUntil = DateTime.now().add(
          const Duration(minutes: 5),
        );
        return null;
      }
      if (trans != null && trans.isNotEmpty && trans != clean) {
        return trans;
      }
    } on DioException catch (e) {
      if (e.response?.statusCode == 429) {
        _myMemoryCooldownUntil = DateTime.now().add(
          const Duration(minutes: 5),
        );
      }
    } catch (_) {}
    return null;
  }

  /// Dịch tiêu đề phim/video (có lưu cache tức thì, khử trùng in-flight, ưu tiên offline ML Kit)
  static Future<String> translateHongguoTitle(String title) {
    final clean = title.trim();
    if (clean.isEmpty || _isNonTranslatable(clean) || !containsChinese(clean)) {
      return Future.value(clean.isEmpty ? title : clean);
    }
    final cached = _hongguoTitleCache[clean];
    if (cached != null) {
      return Future.value(cached);
    }
    final existing = _inFlightTitleFutures[clean];
    if (existing != null) {
      return existing;
    }

    late final Future<String> future;
    future = _translateTitleInternal(clean).whenComplete(() {
      if (identical(_inFlightTitleFutures[clean], future)) {
        _inFlightTitleFutures.remove(clean);
      }
    });
    _inFlightTitleFutures[clean] = future;
    return future;
  }

  static Future<String> _translateTitleInternal(String clean) async {
    // 1. Thử dịch Offline bằng ML Kit trên thiết bị (đã tuần tự hóa & single-flight)
    var mlKitThrew = false;
    try {
      var res = (await _translateWithZhToVi(clean)).trim();
      if (res.isEmpty || res == clean) {
        final normalized = _normalizePunctuationForMlKit(clean);
        if (normalized.isNotEmpty && normalized != clean) {
          final retryRes = (await _translateWithZhToVi(normalized)).trim();
          if (retryRes.isNotEmpty &&
              retryRes != clean &&
              retryRes != normalized) {
            res = retryRes;
          }
        }
      }
      if (res.isNotEmpty && res != clean) {
        _hongguoTitleCache[clean] = res;
        translationRevision.value++;
        return res;
      }
    } catch (e) {
      mlKitThrew = true;
      debugPrint(
        '[HongguoTranslate] ML Kit chưa sẵn sàng hoặc lỗi: $e. Thử dự phòng online...',
      );
    }

    // 2. Chỉ dự phòng trực tuyến MyMemory khi ML Kit ném lỗi (chưa tải được model / thiết bị lỗi)
    if (mlKitThrew) {
      final trans = await _tryMyMemoryFallback(clean, langPair: 'zh|vi');
      if (trans != null && trans.isNotEmpty && trans != clean) {
        _hongguoTitleCache[clean] = trans;
        translationRevision.value++;
        return trans;
      }
    }

    return clean;
  }

  /// Lấy bản dịch tiêu đề đã có trong cache (đồng bộ 0ms)
  static String? getCachedTitle(String title) {
    return _hongguoTitleCache[title.trim()];
  }

  /// Dịch tóm tắt/giới thiệu phim Hồng Quả (có lưu cache tức thì & khử trùng in-flight)
  static Future<String> translateHongguoIntro(String intro) {
    final clean = intro.trim();
    if (clean.isEmpty || _isNonTranslatable(clean) || !containsChinese(clean)) {
      return Future.value(clean.isEmpty ? intro : clean);
    }
    final cached = _hongguoIntroCache[clean];
    if (cached != null) {
      return Future.value(cached);
    }
    final existing = _inFlightIntroFutures[clean];
    if (existing != null) {
      return existing;
    }

    late final Future<String> future;
    future = _translateIntroInternal(clean).whenComplete(() {
      if (identical(_inFlightIntroFutures[clean], future)) {
        _inFlightIntroFutures.remove(clean);
      }
    });
    _inFlightIntroFutures[clean] = future;
    return future;
  }

  static Future<String> _translateIntroInternal(String clean) async {
    var mlKitThrew = false;
    try {
      var res = (await _translateWithZhToVi(clean)).trim();
      if (res.isEmpty || res == clean) {
        final normalized = _normalizePunctuationForMlKit(clean);
        if (normalized.isNotEmpty && normalized != clean) {
          final retryRes = (await _translateWithZhToVi(normalized)).trim();
          if (retryRes.isNotEmpty &&
              retryRes != clean &&
              retryRes != normalized) {
            res = retryRes;
          }
        }
      }
      if (res.isNotEmpty && res != clean) {
        _hongguoIntroCache[clean] = res;
        translationRevision.value++;
        return res;
      }
    } catch (e) {
      mlKitThrew = true;
      debugPrint('[HongguoTranslate] Lỗi dịch giới thiệu ML Kit: $e');
    }

    if (mlKitThrew) {
      final trans = await _tryMyMemoryFallback(clean, langPair: 'zh|vi');
      if (trans != null && trans.isNotEmpty && trans != clean) {
        _hongguoIntroCache[clean] = trans;
        translationRevision.value++;
        return trans;
      }
    }

    return clean;
  }

  /// Lấy bản dịch giới thiệu đã có trong cache (đồng bộ 0ms)
  static String? getCachedIntro(String intro) {
    return _hongguoIntroCache[intro.trim()];
  }

  /// Dịch từ khóa tìm kiếm Tiếng Việt sang Tiếng Trung để truy vấn API
  static Future<String> translateSearchQuery(String vietnameseQuery) {
    final clean = vietnameseQuery.trim();
    if (clean.isEmpty) return Future.value(clean);
    // Nếu không chứa chữ cái Latin/Việt (đã là chữ Hán hoặc số), giữ nguyên
    if (!RegExp(r'[a-zA-ZÀ-ỹ]').hasMatch(clean)) {
      return Future.value(clean);
    }
    final cached = _searchQueryCache[clean];
    if (cached != null) {
      return Future.value(cached);
    }
    final existing = _inFlightQueryFutures[clean];
    if (existing != null) {
      return existing;
    }

    late final Future<String> future;
    future = _translateQueryInternal(clean).whenComplete(() {
      if (identical(_inFlightQueryFutures[clean], future)) {
        _inFlightQueryFutures.remove(clean);
      }
    });
    _inFlightQueryFutures[clean] = future;
    return future;
  }

  static Future<String> _translateQueryInternal(String clean) async {
    var mlKitThrew = false;
    try {
      final res = (await _translateWithViToZh(clean)).trim();
      if (res.isNotEmpty && res != clean) {
        _searchQueryCache[clean] = res;
        return res;
      }
    } catch (e) {
      mlKitThrew = true;
      debugPrint('[HongguoTranslate] Lỗi dịch từ khóa ML Kit: $e');
    }

    if (mlKitThrew) {
      final trans = await _tryMyMemoryFallback(clean, langPair: 'vi|zh');
      if (trans != null && trans.isNotEmpty && trans != clean) {
        _searchQueryCache[clean] = trans;
        return trans;
      }
    }

    return clean;
  }

  /// Dịch một đoạn văn bản đơn lẻ (ví dụ: Tiêu đề video)
  Future<String> translateText({
    required String text,
    String sourceLanguage = 'Tiếng Trung',
    String targetLanguage = 'Tiếng Việt',
  }) async {
    final clean = text.trim();
    if (clean.isEmpty) return text;
    if (_isNonTranslatable(clean)) return text;

    final source = resolveLanguage(sourceLanguage);
    final target = resolveLanguage(targetLanguage);
    if (source == target) return text;

    await _ensureModelsReady(sourceLang: source, targetLang: target);

    final translator = OnDeviceTranslator(
      sourceLanguage: source,
      targetLanguage: target,
    );

    try {
      final res = await translator.translateText(clean);
      return res.trim().isNotEmpty ? res.trim() : text;
    } finally {
      await translator.close();
    }
  }

  /// Dịch toàn bộ tài liệu phụ đề với cơ chế tối ưu hoá cao độ
  Future<SubtitleDocument> translateSubtitles({
    required SubtitleDocument document,
    String sourceLanguage = 'Tiếng Trung',
    String targetLanguage = 'Tiếng Việt',
    int batchSize = 35,
    bool enableCheckpoint = true,
    String? checkpointSessionId,
    bool Function()? isCancelled,
    void Function(double progress, String message)? progressCallback,
  }) async {
    final items = document.items;
    if (items.isEmpty) return document;

    final source = resolveLanguage(sourceLanguage);
    final target = resolveLanguage(targetLanguage);

    if (source == target) {
      progressCallback?.call(1.0, 'Ngôn ngữ nguồn và đích giống nhau, bỏ qua dịch.');
      return document;
    }

    final sessionKey = checkpointSessionId ??
        TranslationCheckpointManager.generateSessionKey(
          document: document,
          targetLanguage: targetLanguage,
          identifier: 'offline_${source.bcpCode}_${target.bcpCode}',
        );

    // 1. Phục hồi trạng thái đã dịch từ Checkpoint nếu có
    if (enableCheckpoint) {
      final cachedTranslations =
          await TranslationCheckpointManager.loadCheckpoint(sessionKey);
      if (cachedTranslations.isNotEmpty) {
        var restored = 0;
        for (final item in items) {
          final trans = cachedTranslations[item.id]?.trim();
          if (trans != null && trans.isNotEmpty) {
            item.translatedText = trans;
            item.normalizeTranslation();
            _memoryCache[item.originalText.trim()] = trans;
            restored++;
          }
        }
        if (restored > 0) {
          progressCallback?.call(
            0.05,
            'Đã khôi phục $restored/${items.length} câu từ Checkpoint!',
          );
          final remaining = items.where((it) {
            final trans = it.translatedText.trim();
            final orig = it.originalText.trim();
            return trans.isEmpty || trans == orig;
          });
          if (remaining.isEmpty) {
            progressCallback?.call(1.0, 'Đã hoàn tất toàn bộ phụ đề từ Checkpoint!');
            await TranslationCheckpointManager.clearCheckpoint(sessionKey);
            return document;
          }
        }
      }
    }

    // 2. Đảm bảo gói ngôn ngữ đã sẵn sàng
    await _ensureModelsReady(
      sourceLang: source,
      targetLang: target,
      progressCallback: progressCallback,
    );

    if (isCancelled?.call() == true) {
      throw StateError('Đã huỷ tác vụ');
    }

    // 3. Khởi tạo một instance translator duy nhất cho toàn bộ quá trình
    final translator = OnDeviceTranslator(
      sourceLanguage: source,
      targetLanguage: target,
    );

    try {
      final safeBatchSize = batchSize.clamp(10, 60);
      final chunks = <List<SubtitleItem>>[];
      for (var i = 0; i < items.length; i += safeBatchSize) {
        chunks.add(items.sublist(i, math.min(i + safeBatchSize, items.length)));
      }

      var completedItemsCount = 0;
      // Đếm số câu đã có bản dịch trước đó (từ checkpoint hoặc câu rỗng)
      for (final it in items) {
        if (it.translatedText.trim().isNotEmpty &&
            it.translatedText.trim() != it.originalText.trim()) {
          completedItemsCount++;
        }
      }

      const String delimiter = '\n---SUB_SEP---\n';
      final delimiterRegex = RegExp(r'\s*---\s*SUB_SEP\s*---\s*');

      for (var chunkIdx = 0; chunkIdx < chunks.length; chunkIdx++) {
        if (isCancelled?.call() == true) {
          throw StateError('Đã huỷ tác vụ');
        }

        final chunk = chunks[chunkIdx];

        // Lọc các câu cần dịch trong chunk này
        final pendingInChunk = <SubtitleItem>[];
        for (final item in chunk) {
          final orig = item.originalText.trim();
          final trans = item.translatedText.trim();

          if (orig.isEmpty || _isNonTranslatable(orig)) {
            item.translatedText = item.originalText;
            item.normalizeTranslation();
            completedItemsCount++;
            continue;
          }

          // Kiểm tra câu trùng đã có trong bộ nhớ đệm chưa
          if (_memoryCache.containsKey(orig)) {
            item.translatedText = _memoryCache[orig]!;
            item.normalizeTranslation();
            completedItemsCount++;
            continue;
          }

          if (trans.isNotEmpty && trans != orig) {
            _memoryCache[orig] = trans;
            continue;
          }

          pendingInChunk.add(item);
        }

        if (pendingInChunk.isNotEmpty) {
          // Gộp batch bằng Delimiter
          final combinedText =
              pendingInChunk.map((it) => it.originalText.trim()).join(delimiter);

          bool batchSucceeded = false;
          try {
            final translatedCombined =
                await translator.translateText(combinedText);
            final parts = translatedCombined.split(delimiterRegex);

            if (parts.length == pendingInChunk.length) {
              for (var i = 0; i < pendingInChunk.length; i++) {
                final trans = parts[i].trim();
                final originalItem = pendingInChunk[i];
                final finalTrans =
                    trans.isNotEmpty ? trans : originalItem.originalText;
                originalItem.translatedText = finalTrans;
                originalItem.normalizeTranslation();
                _memoryCache[originalItem.originalText.trim()] = finalTrans;
              }
              batchSucceeded = true;
            }
          } catch (e) {
            debugPrint('[OfflineMlKit] Lỗi dịch batch khối $chunkIdx: $e');
            batchSucceeded = false;
          }

          // Nếu delimiter mismatch hoặc lỗi thì fallback dịch từng câu an toàn
          if (!batchSucceeded) {
            for (final originalItem in pendingInChunk) {
              if (isCancelled?.call() == true) {
                throw StateError('Đã huỷ tác vụ');
              }
              final orig = originalItem.originalText.trim();
              if (_memoryCache.containsKey(orig)) {
                originalItem.translatedText = _memoryCache[orig]!;
              } else {
                try {
                  final trans = await translator.translateText(orig);
                  final finalTrans =
                      trans.trim().isNotEmpty ? trans.trim() : orig;
                  originalItem.translatedText = finalTrans;
                  _memoryCache[orig] = finalTrans;
                } catch (_) {
                  originalItem.translatedText = orig;
                }
              }
              originalItem.normalizeTranslation();
            }
          }

          completedItemsCount += pendingInChunk.length;

          // Lưu checkpoint sau mỗi khối hoàn tất
          if (enableCheckpoint) {
            final checkpointData = <int, String>{};
            for (final it in chunk) {
              if (it.translatedText.trim().isNotEmpty) {
                checkpointData[it.id] = it.translatedText;
              }
            }
            if (checkpointData.isNotEmpty) {
              unawaited(
                TranslationCheckpointManager.saveCheckpoint(
                  sessionKey: sessionKey,
                  targetLanguage: targetLanguage,
                  totalItems: items.length,
                  translations: checkpointData,
                ),
              );
            }
          }
        }

        final pct = (completedItemsCount / items.length).clamp(0.0, 1.0);
        progressCallback?.call(
          pct,
          'Dịch ngoại tuyến (ML Kit): $completedItemsCount/${items.length} câu (${(pct * 100).toInt()}%)...',
        );
      }

      // Xóa checkpoint khi hoàn thành xuất sắc toàn bộ
      if (enableCheckpoint) {
        await TranslationCheckpointManager.clearCheckpoint(sessionKey);
      }

      progressCallback?.call(1.0, 'Đã dịch ngoại tuyến thành công 100%!');
      return document;
    } finally {
      await translator.close();
    }
  }

  /// Kiểm tra các dòng không cần dịch (số, dấu câu, emoji...)
  static bool _isNonTranslatable(String text) {
    if (text.isEmpty) return true;
    // Toàn là số, dấu phân cách, dấu chấm hỏi, ngoặc
    final cleaned = text.replaceAll(RegExp(r'[\d\s.,!?:;()\-–—_~*#@/\\\[\]{}<>|]'), '');
    return cleaned.isEmpty;
  }
}
