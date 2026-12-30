import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'tinyasr_models.dart';

/// Quản lý tải về, giải nén `.gz`, kiểm tra và dọn dẹp các gói model TinyASR cục bộ.
class TinyAsrModelManager {
  TinyAsrModelManager._();

  static final TinyAsrModelManager instance = TinyAsrModelManager._();

  /// Tăng mỗi khi có gói model được tải xong hoặc xóa để UI các tab tự làm mới.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final Map<String, Future<File>> _inFlightDownloads = <String, Future<File>>{};
  final Map<String, double> _activeProgress = <String, double>{};

  @visibleForTesting
  Directory? testStorageDirectoryOverride;

  @visibleForTesting
  Dio? testDioOverride;

  Dio _createDio() {
    if (testDioOverride != null) return testDioOverride!;
    return Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 25),
        receiveTimeout: const Duration(minutes: 5),
        followRedirects: true,
        maxRedirects: 5,
      ),
    );
  }

  /// Tiến trình tải hiện tại (0..1) của 1 file local (vd `'zh.tzf'`), `null` nếu không đang tải.
  double? activeDownloadProgress(String localFileName) =>
      _activeProgress[localFileName];

  bool isDownloading(String localFileName) =>
      _inFlightDownloads.containsKey(localFileName);

  Future<Directory> getModelsDirectory() async {
    if (testStorageDirectoryOverride != null) {
      if (!await testStorageDirectoryOverride!.exists()) {
        await testStorageDirectoryOverride!.create(recursive: true);
      }
      return testStorageDirectoryOverride!;
    }
    final support = await getApplicationSupportDirectory();
    final dir = Directory(
      '${support.path}${Platform.pathSeparator}tinyasr_models',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> getModelFile(String localFileName) async {
    final dir = await getModelsDirectory();
    return File('${dir.path}${Platform.pathSeparator}$localFileName');
  }

  Future<bool> _isValidFile(File file, {int minBytes = 64 * 1024}) async {
    if (!await file.exists()) return false;
    try {
      return (await file.length()) >= minBytes;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isVadInstalled() async {
    final f = await getModelFile(TinyAsrCatalog.vadLocalFileName);
    return _isValidFile(f, minBytes: 512 * 1024);
  }

  Future<bool> isLidInstalled() async {
    final f = await getModelFile(TinyAsrCatalog.lidLocalFileName);
    return _isValidFile(f, minBytes: 1024 * 1024);
  }

  Future<bool> isPackInstalled(String packId) async {
    final pack = TinyAsrCatalog.findPackById(packId);
    if (pack == null) return false;
    final f = await getModelFile(pack.localFileName);
    return _isValidFile(f, minBytes: 5 * 1024 * 1024);
  }

  Future<Set<String>> getInstalledPackIds() async {
    final dir = await getModelsDirectory();
    if (!await dir.exists()) return <String>{};
    final fileSizes = <String, int>{};
    try {
      for (final entity in dir.listSync()) {
        if (entity is File) {
          final name = entity.uri.pathSegments.isNotEmpty
              ? entity.uri.pathSegments.last
              : entity.path.split(Platform.pathSeparator).last;
          fileSizes[name] = entity.statSync().size;
        }
      }
    } catch (_) {
      return <String>{};
    }

    final installed = <String>{};
    for (final pack in TinyAsrCatalog.packs) {
      final size = fileSizes[pack.localFileName] ?? 0;
      if (size >= 5 * 1024 * 1024) {
        installed.add(pack.id);
      }
    }
    return installed;
  }

  Future<int> getTotalInstalledBytes() async {
    final dir = await getModelsDirectory();
    if (!await dir.exists()) return 0;
    var total = 0;
    try {
      for (final entity in dir.listSync()) {
        if (entity is File && !entity.path.endsWith('.part') && !entity.path.endsWith('.tmp')) {
          total += entity.statSync().size;
        }
      }
    } catch (_) {}
    return total;
  }

  Future<File> ensureVadReady({
    void Function(double progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final target = await getModelFile(TinyAsrCatalog.vadLocalFileName);
    if (await _isValidFile(target, minBytes: 512 * 1024)) {
      onProgress?.call(1.0);
      return target;
    }
    return _downloadAndGunzip(
      gzFileName: TinyAsrCatalog.vadGzFileName,
      localFileName: TinyAsrCatalog.vadLocalFileName,
      expectedCompressedBytes: TinyAsrCatalog.vadCompressedBytes,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  Future<File> ensureLidReady({
    void Function(double progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final target = await getModelFile(TinyAsrCatalog.lidLocalFileName);
    if (await _isValidFile(target, minBytes: 1024 * 1024)) {
      onProgress?.call(1.0);
      return target;
    }
    return _downloadAndGunzip(
      gzFileName: TinyAsrCatalog.lidGzFileName,
      localFileName: TinyAsrCatalog.lidLocalFileName,
      expectedCompressedBytes: TinyAsrCatalog.lidCompressedBytes,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  /// Đảm bảo cả `silero_vad.onnx` lẫn file `.tzf` của [pack] đã sẵn sàng trên máy.
  Future<({File asrFile, File vadFile})> ensurePackReady(
    TinyAsrModelPack pack, {
    void Function(double progress, String status)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final hasVad = await isVadInstalled();
    final hasPack = await isPackInstalled(pack.id);
    if (hasVad && hasPack) {
      onProgress?.call(1.0, 'Đã sẵn sàng model ${pack.displayName}');
      return (
        asrFile: await getModelFile(pack.localFileName),
        vadFile: await getModelFile(TinyAsrCatalog.vadLocalFileName),
      );
    }

    final vadFile = await ensureVadReady(
      onProgress: (p) {
        if (!hasVad) {
          onProgress?.call(
            (p * 0.12).clamp(0.0, 0.12),
            'Đang tải bộ lọc giọng nói Silero VAD (${(p * 100).round()}%)...',
          );
        }
      },
      cancelToken: cancelToken,
    );

    final baseOffset = hasVad ? 0.0 : 0.12;
    final span = 1.0 - baseOffset;
    final asrFile = await _downloadAndGunzip(
      gzFileName: pack.gzFileName,
      localFileName: pack.localFileName,
      expectedCompressedBytes: pack.compressedBytes,
      onProgress: (p) {
        final pct = (p * 100).round();
        final label = p >= 0.90
            ? 'Đang giải nén model ${pack.displayName}...'
            : 'Đang tải model ${pack.displayName} ($pct%)...';
        onProgress?.call((baseOffset + p * span).clamp(0.0, 1.0), label);
      },
      cancelToken: cancelToken,
    );

    return (asrFile: asrFile, vadFile: vadFile);
  }

  Future<void> deletePack(String packId) async {
    final pack = TinyAsrCatalog.findPackById(packId);
    if (pack == null) return;
    final f = await getModelFile(pack.localFileName);
    if (await f.exists()) {
      await f.delete();
    }
    revision.value++;
  }

  Future<void> deleteLid() async {
    final f = await getModelFile(TinyAsrCatalog.lidLocalFileName);
    if (await f.exists()) {
      await f.delete();
    }
    revision.value++;
  }

  Future<void> deleteAllModels() async {
    final dir = await getModelsDirectory();
    if (await dir.exists()) {
      for (final entity in dir.listSync()) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    }
    revision.value++;
  }

  Future<File> _downloadAndGunzip({
    required String gzFileName,
    required String localFileName,
    required int expectedCompressedBytes,
    void Function(double progress)? onProgress,
    CancelToken? cancelToken,
  }) {
    final existing = _inFlightDownloads[localFileName];
    if (existing != null) {
      return existing;
    }

    final future = _doDownloadAndGunzip(
      gzFileName: gzFileName,
      localFileName: localFileName,
      expectedCompressedBytes: expectedCompressedBytes,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
    _inFlightDownloads[localFileName] = future;
    future.whenComplete(() {
      _inFlightDownloads.remove(localFileName);
      _activeProgress.remove(localFileName);
      revision.value++;
    });
    return future;
  }

  Future<File> _doDownloadAndGunzip({
    required String gzFileName,
    required String localFileName,
    required int expectedCompressedBytes,
    void Function(double progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    final target = await getModelFile(localFileName);
    final gzPart = File('${target.path}.gz.part');
    final tmpUnpacked = File('${target.path}.tmp');
    final dio = _createDio();

    try {
      final urls = TinyAsrCatalog.downloadUrlsFor(gzFileName);
      Object? lastError;
      var downloaded = false;

      for (final url in urls) {
        try {
          if (await gzPart.exists()) await gzPart.delete();
          await dio.download(
            url,
            gzPart.path,
            cancelToken: cancelToken,
            onReceiveProgress: (received, total) {
              final denom = total > 0 ? total : expectedCompressedBytes;
              final frac = denom > 0
                  ? (received / denom).clamp(0.0, 1.0) * 0.88
                  : 0.0;
              _activeProgress[localFileName] = frac;
              onProgress?.call(frac);
              revision.value++;
            },
          );
          if (await gzPart.exists() && await gzPart.length() > 1024) {
            downloaded = true;
            break;
          }
        } catch (e) {
          lastError = e;
          if (cancelToken?.isCancelled == true) rethrow;
        }
      }

      if (!downloaded) {
        throw StateError(
          'Không thể tải $gzFileName từ HuggingFace/GitHub: $lastError',
        );
      }

      _activeProgress[localFileName] = 0.92;
      onProgress?.call(0.92);
      revision.value++;

      // Giải nén luồng GZip sang file tạm để tránh tốn RAM gấp đôi kích thước model
      if (await tmpUnpacked.exists()) await tmpUnpacked.delete();
      final sink = tmpUnpacked.openWrite();
      try {
        await gzPart.openRead().transform(gzip.decoder).pipe(sink);
      } finally {
        try {
          await sink.close();
        } catch (_) {}
      }

      if (await target.exists()) {
        await target.delete();
      }
      await tmpUnpacked.rename(target.path);
      try {
        if (await gzPart.exists()) await gzPart.delete();
      } catch (_) {}

      _activeProgress[localFileName] = 1.0;
      onProgress?.call(1.0);
      return target;
    } catch (_) {
      try {
        if (await gzPart.exists()) await gzPart.delete();
      } catch (_) {}
      try {
        if (await tmpUnpacked.exists()) await tmpUnpacked.delete();
      } catch (_) {}
      rethrow;
    }
  }

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
