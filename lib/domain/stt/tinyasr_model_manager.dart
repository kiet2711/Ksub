import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'tinyasr_models.dart';

/// Quản lý giải nén asset tích hợp sẵn, tải về (hỗ trợ HTTP Range Resume),
/// kiểm tra và dọn dẹp các gói model TinyASR cục bộ.
class TinyAsrModelManager {
  TinyAsrModelManager._();

  static final TinyAsrModelManager instance = TinyAsrModelManager._();

  /// Tăng mỗi khi có gói model được tải xong hoặc xóa để UI các tab tự làm mới.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  final Map<String, Future<File>> _inFlightDownloads = <String, Future<File>>{};
  final Map<String, double> _activeProgress = <String, double>{};
  final Map<String, bool> _bundledAssetCache = <String, bool>{};
  Set<String>? _assetManifestKeys;

  @visibleForTesting
  Directory? testStorageDirectoryOverride;

  @visibleForTesting
  Dio? testDioOverride;

  /// Dùng trong unit test khi muốn kiểm thử luồng tải HTTP cho VAD/LID thay vì giải nén từ asset.
  @visibleForTesting
  bool testDisableBundledAssets = false;

  Dio _createDio() {
    if (testDioOverride != null) return testDioOverride!;
    return Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 25),
        receiveTimeout: const Duration(minutes: 3),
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

  Future<bool> _hasBundledAsset(String assetPath) async {
    if (testDisableBundledAssets) return false;
    final cached = _bundledAssetCache[assetPath];
    if (cached != null) return cached;
    try {
      _assetManifestKeys ??= (await AssetManifest.loadFromAssetBundle(
        rootBundle,
      )).listAssets().toSet();
      final ok = _assetManifestKeys!.contains(assetPath);
      _bundledAssetCache[assetPath] = ok;
      return ok;
    } catch (_) {
      try {
        final data = await rootBundle.load(assetPath);
        final ok = data.lengthInBytes > 1024;
        _bundledAssetCache[assetPath] = ok;
        return ok;
      } catch (_) {
        _bundledAssetCache[assetPath] = false;
        return false;
      }
    }
  }

  Future<bool> isVadBundled() => _hasBundledAsset(TinyAsrCatalog.vadAssetPath);

  Future<bool> isLidBundled() => _hasBundledAsset(TinyAsrCatalog.lidAssetPath);

  Future<File?> _extractBundledAsset({
    required String assetPath,
    required File target,
    required int minUnpackedBytes,
  }) async {
    if (testDisableBundledAssets) return null;
    try {
      final data = await rootBundle.load(assetPath);
      if (data.lengthInBytes <= 1024) return null;
      _bundledAssetCache[assetPath] = true;

      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final isGzip = bytes.length >= 2 && bytes[0] == 0x1F && bytes[1] == 0x8B;
      final unpacked = isGzip ? gzip.decode(bytes) : bytes;
      if (unpacked.length < minUnpackedBytes) return null;

      final tmp = File('${target.path}.asset.tmp');
      if (await tmp.exists()) await tmp.delete();
      await tmp.writeAsBytes(unpacked, flush: true);
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
      return target;
    } catch (_) {
      _bundledAssetCache[assetPath] = false;
      return null;
    }
  }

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
    if (await _isValidFile(f, minBytes: 512 * 1024)) return true;
    return isVadBundled();
  }

  Future<bool> isLidInstalled() async {
    final f = await getModelFile(TinyAsrCatalog.lidLocalFileName);
    if (await _isValidFile(f, minBytes: 1024 * 1024)) return true;
    return isLidBundled();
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
        if (entity is File &&
            !entity.path.endsWith('.part') &&
            !entity.path.endsWith('.tmp')) {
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
    final extracted = await _extractBundledAsset(
      assetPath: TinyAsrCatalog.vadAssetPath,
      target: target,
      minUnpackedBytes: 512 * 1024,
    );
    if (extracted != null) {
      onProgress?.call(1.0);
      revision.value++;
      return extracted;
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
    final extracted = await _extractBundledAsset(
      assetPath: TinyAsrCatalog.lidAssetPath,
      target: target,
      minUnpackedBytes: 1024 * 1024,
    );
    if (extracted != null) {
      onProgress?.call(1.0);
      revision.value++;
      return extracted;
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

    if (hasPack) {
      onProgress?.call(1.0, 'Đã sẵn sàng model ${pack.displayName}');
      return (
        asrFile: await getModelFile(pack.localFileName),
        vadFile: vadFile,
      );
    }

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

  int _parseTotalBytesFromHeaders(
    Headers headers, {
    required int statusCode,
    required int startOffset,
    required int fallbackExpected,
  }) {
    if (statusCode == 206) {
      final range = headers.value(HttpHeaders.contentRangeHeader);
      if (range != null) {
        final m = RegExp(r'/(\d+)$').firstMatch(range.trim());
        if (m != null) {
          final parsed = int.tryParse(m.group(1)!);
          if (parsed != null && parsed > 0) return parsed;
        }
      }
      final cl = int.tryParse(headers.value(Headers.contentLengthHeader) ?? '');
      if (cl != null && cl > 0) return startOffset + cl;
    } else {
      final cl = int.tryParse(headers.value(Headers.contentLengthHeader) ?? '');
      if (cl != null && cl > 0) return cl;
    }
    return fallbackExpected;
  }

  Future<bool> _downloadUrlWithResume({
    required Dio dio,
    required String url,
    required File gzPart,
    required String localFileName,
    required int expectedCompressedBytes,
    void Function(double progress)? onProgress,
    CancelToken? cancelToken,
  }) async {
    const maxAttempts = 6;
    var lastProgressNotifyMs = 0;

    void reportProgress(int received, int total) {
      final denom = total > 0 ? total : expectedCompressedBytes;
      final frac = denom > 0
          ? (received / denom).clamp(0.0, 1.0) * 0.88
          : 0.0;
      _activeProgress[localFileName] = frac;
      onProgress?.call(frac);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (nowMs - lastProgressNotifyMs >= 120) {
        lastProgressNotifyMs = nowMs;
        revision.value++;
      }
    }

    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (cancelToken?.isCancelled == true) {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(path: url),
          reason: 'Cancelled by user',
        );
      }

      var existingBytes = await gzPart.exists() ? await gzPart.length() : 0;
      final headers = existingBytes > 0
          ? <String, dynamic>{'Range': 'bytes=$existingBytes-'}
          : null;

      try {
        final response = await dio.get<ResponseBody>(
          url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: headers,
            validateStatus: (code) =>
                code != null && (code == 200 || code == 206 || code == 416),
          ),
        );

        final statusCode = response.statusCode ?? 200;
        if (statusCode == 416) {
          if (existingBytes > 1024) {
            return true;
          }
          if (await gzPart.exists()) await gzPart.delete();
          continue;
        }

        final isResume = statusCode == 206 && existingBytes > 0;
        final startOffset = isResume ? existingBytes : 0;
        final totalBytes = _parseTotalBytesFromHeaders(
          response.headers,
          statusCode: statusCode,
          startOffset: startOffset,
          fallbackExpected: expectedCompressedBytes,
        );

        final body = response.data;
        if (body == null) {
          throw StateError('Empty stream body from $url');
        }

        var received = startOffset;
        final sink = gzPart.openWrite(
          mode: isResume ? FileMode.append : FileMode.write,
        );
        try {
          await for (final chunk in body.stream) {
            if (cancelToken?.isCancelled == true) {
              throw DioException.requestCancelled(
                requestOptions: RequestOptions(path: url),
                reason: 'Cancelled by user',
              );
            }
            sink.add(chunk);
            received += chunk.length;
            reportProgress(received, totalBytes);
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        final finalSize = await gzPart.exists() ? await gzPart.length() : 0;
        if (totalBytes > 0 && finalSize < totalBytes) {
          // Kết nối bị đóng sớm giữa chừng -> tiếp tục vòng lặp để tải nối tiếp bằng HTTP Range
          if (attempt < maxAttempts - 1) {
            await Future<void>.delayed(Duration(milliseconds: 250 * (attempt + 1)));
            continue;
          }
          throw StateError(
            'Tải chưa hoàn tất ($finalSize / $totalBytes bytes) từ $url',
          );
        }

        if (finalSize > 1024) {
          reportProgress(finalSize, totalBytes > 0 ? totalBytes : finalSize);
          revision.value++;
          return true;
        }
      } on DioException catch (e) {
        if (CancelToken.isCancel(e) || cancelToken?.isCancelled == true) {
          rethrow;
        }
        final code = e.response?.statusCode;
        // Lỗi vĩnh viễn (404/403/410) -> bỏ qua nguồn này ngay, chuyển sang mirror kế tiếp
        if (code == 404 || code == 403 || code == 410) {
          rethrow;
        }
        if (attempt >= maxAttempts - 1) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
      } catch (_) {
        if (cancelToken?.isCancelled == true) rethrow;
        if (attempt >= maxAttempts - 1) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 300 * (attempt + 1)));
      }
    }

    return false;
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
          // Xóa file tạm khi chuyển sang mirror khác để tránh ghép lệch 2 bản gzip khác nhau
          if (await gzPart.exists()) await gzPart.delete();
          final ok = await _downloadUrlWithResume(
            dio: dio,
            url: url,
            gzPart: gzPart,
            localFileName: localFileName,
            expectedCompressedBytes: expectedCompressedBytes,
            onProgress: onProgress,
            cancelToken: cancelToken,
          );
          if (ok && await gzPart.exists() && await gzPart.length() > 1024) {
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

      // Giải nén luồng GZip sang file tạm để tránh tốn RAM gấp đôi kích thước model.
      // Nếu CDN/proxy đã tự giải nén sẵn (không bắt đầu bằng magic 0x1F 0x8B), dùng thẳng file tải về.
      final headerBytes = await gzPart.openRead(0, 2).fold<List<int>>(
        <int>[],
        (acc, chunk) => acc..addAll(chunk),
      );
      final isGzip =
          headerBytes.length >= 2 &&
          headerBytes[0] == 0x1F &&
          headerBytes[1] == 0x8B;

      if (await tmpUnpacked.exists()) await tmpUnpacked.delete();
      if (isGzip) {
        final sink = tmpUnpacked.openWrite();
        try {
          await gzPart.openRead().transform(gzip.decoder).pipe(sink);
        } finally {
          try {
            await sink.close();
          } catch (_) {}
        }
      } else {
        await gzPart.rename(tmpUnpacked.path);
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
