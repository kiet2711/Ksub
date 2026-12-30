import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../data/model/subtitle_document.dart';
import 'tinyasr_model_manager.dart';
import 'tinyasr_models.dart';
import 'tinyasr_srt_builder.dart';

typedef TinyAsrNativeTranscribeFn = Future<TinyAsrTranscriptionResult> Function({
  required String mediaPath,
  required String asrPath,
  required String vadPath,
  required String language,
  required int beam,
  String? contextTitle,
  String? contextDescription,
  String? contextCaption,
  void Function(TinyAsrProgress progress)? onProgress,
});

typedef TinyAsrNativeDetectLangFn = Future<TinyAsrLanguageDetectionResult> Function({
  required String mediaPath,
  required String lidPath,
  required String vadPath,
  required String candidates,
});

class TinyAsrAvailability {
  final bool available;
  final int version;
  final int perfCores;

  const TinyAsrAvailability({
    required this.available,
    this.version = 0,
    this.perfCores = 0,
  });
}

/// Dịch vụ STT Offline cục bộ chạy TinyASR trên iOS (native Swift + `libtinyasr.a` + Apple GCD).
class TinyAsrSttService {
  static const MethodChannel _methodChannel = MethodChannel(
    'com.ksub.app/tinyasr',
  );
  static const EventChannel _progressChannel = EventChannel(
    'com.ksub.app/tinyasr_progress',
  );

  static final TinyAsrSttService instance = TinyAsrSttService();

  final TinyAsrModelManager modelManager;
  @visibleForTesting
  final TinyAsrNativeTranscribeFn? transcribeOverride;
  @visibleForTesting
  final TinyAsrNativeDetectLangFn? detectLangOverride;
  @visibleForTesting
  final Future<TinyAsrAvailability> Function()? availabilityOverride;

  CancelToken? _activeDownloadCancel;

  TinyAsrSttService({
    TinyAsrModelManager? modelManager,
    this.transcribeOverride,
    this.detectLangOverride,
    this.availabilityOverride,
  }) : modelManager = modelManager ?? TinyAsrModelManager.instance;

  Future<TinyAsrAvailability> checkAvailability() async {
    if (availabilityOverride != null) {
      return availabilityOverride!();
    }
    if (!Platform.isIOS) {
      return const TinyAsrAvailability(available: false);
    }
    try {
      final res = await _methodChannel.invokeMapMethod<String, dynamic>(
        'isAvailable',
      );
      return TinyAsrAvailability(
        available: res?['available'] == true,
        version: (res?['version'] as num?)?.toInt() ?? 0,
        perfCores: (res?['perfCores'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return const TinyAsrAvailability(available: false);
    }
  }

  Future<void> cancelActive() async {
    try {
      _activeDownloadCancel?.cancel('Cancelled by user');
    } catch (_) {}
    _activeDownloadCancel = null;
    if (!Platform.isIOS && transcribeOverride == null) return;
    try {
      await _methodChannel.invokeMethod<dynamic>('cancel');
    } catch (_) {}
  }

  Future<void> unloadModels() async {
    if (!Platform.isIOS) return;
    try {
      await _methodChannel.invokeMethod<dynamic>('unloadModels');
    } catch (_) {}
  }

  /// Nhận diện tệp video/audio cục bộ thành [SubtitleDocument] chuẩn SRT.
  Future<SubtitleDocument> transcribeToSubtitleDocument({
    required String mediaPath,
    String sourceLanguage = 'zh-CN',
    String? contextTitle,
    String? contextDescription,
    String? contextCaption,
    int beam = 4,
    bool autoDownloadModel = true,
    TinyAsrSrtConfig srtConfig = const TinyAsrSrtConfig(),
    bool Function()? isCancelled,
    void Function(double progress, String message)? onProgress,
  }) async {
    if (isCancelled?.call() == true) {
      throw StateError('Đã huỷ tác vụ');
    }

    final availability = await checkAvailability();
    if (!availability.available) {
      throw UnsupportedError(
        Platform.isIOS
            ? 'TinyASR chưa sẵn sàng trong bản build iOS này (thiếu libtinyasr.a).'
            : 'TinyASR Local hiện ưu tiên hỗ trợ trên iOS. Vui lòng chọn CapCut STT hoặc Gemini Audio trên nền tảng này.',
      );
    }

    final downloadCancel = CancelToken();
    _activeDownloadCancel = downloadCancel;

    try {
      var resolvedSourceLang = sourceLanguage.trim();

      // 1. Nếu chọn Tự nhận diện ngôn ngữ ('auto'): dùng tinylid + Silero VAD
      if (resolvedSourceLang.isEmpty ||
          resolvedSourceLang.toLowerCase() == 'auto') {
        onProgress?.call(0.04, 'Đang chuẩn bị nhận diện ngôn ngữ (TinyLID)...');
        final hasLid = await modelManager.isLidInstalled();
        final hasVad = await modelManager.isVadInstalled();
        if ((!hasLid || !hasVad) && !autoDownloadModel) {
          throw StateError(
            'Chưa tải model nhận diện ngôn ngữ TinyLID. Hãy tải trong Cài đặt → TinyASR.',
          );
        }
        final vadFile = await modelManager.ensureVadReady(
          cancelToken: downloadCancel,
        );
        final lidFile = await modelManager.ensureLidReady(
          onProgress: (p) {
            onProgress?.call(
              (0.04 + p * 0.06).clamp(0.04, 0.10),
              'Đang tải TinyLID (${(p * 100).round()}%)...',
            );
          },
          cancelToken: downloadCancel,
        );

        if (isCancelled?.call() == true) throw StateError('Đã huỷ tác vụ');
        onProgress?.call(0.11, 'TinyLID đang nghe để tự động nhận diện ngôn ngữ...');

        final candidates = TinyAsrCatalog.buildLidCandidatesCsv();
        final det = await _invokeDetectLanguage(
          mediaPath: mediaPath,
          lidPath: lidFile.path,
          vadPath: vadFile.path,
          candidates: candidates,
        );
        if (det.detected && det.language.isNotEmpty) {
          resolvedSourceLang = det.language;
          final pct = (det.confidence * 100).round();
          onProgress?.call(
            0.14,
            'TinyLID phát hiện ngôn ngữ: ${det.language.toUpperCase()} ($pct%).',
          );
        } else {
          resolvedSourceLang = 'zh-Hans';
          onProgress?.call(
            0.14,
            'Không xác định rõ ngôn ngữ, tạm dùng tiếng Trung (zh-Hans)...',
          );
        }
      }

      // 2. Xác định gói model `.tzf` tương ứng và tự động tải nếu chưa có
      final target = TinyAsrCatalog.resolveForLanguage(resolvedSourceLang);
      final pack = target.pack;
      final tinyLangCode = target.langCode;

      final alreadyInstalled =
          await modelManager.isPackInstalled(pack.id) &&
          await modelManager.isVadInstalled();

      if (!alreadyInstalled && !autoDownloadModel) {
        throw StateError(
          'Chưa tải gói ngôn ngữ "${pack.displayName}". Hãy tải trong Cài đặt → TinyASR.',
        );
      }

      if (isCancelled?.call() == true) throw StateError('Đã huỷ tác vụ');
      final files = await modelManager.ensurePackReady(
        pack,
        onProgress: (p, status) {
          if (!alreadyInstalled) {
            onProgress?.call((0.10 + p * 0.25).clamp(0.10, 0.35), status);
          }
        },
        cancelToken: downloadCancel,
      );

      if (isCancelled?.call() == true) throw StateError('Đã huỷ tác vụ');

      final startProgress = alreadyInstalled ? 0.15 : 0.36;
      final span = 0.94 - startProgress;
      onProgress?.call(
        startProgress,
        'TinyASR Local ($tinyLangCode) đang nghe & tách phụ đề offline...',
      );

      final result = await _invokeTranscribeFile(
        mediaPath: mediaPath,
        asrPath: files.asrFile.path,
        vadPath: files.vadFile.path,
        language: tinyLangCode,
        beam: beam.clamp(1, 8),
        contextTitle: contextTitle,
        contextDescription: contextDescription,
        contextCaption: contextCaption,
        onProgress: (p) {
          if (isCancelled?.call() == true) {
            unawaited(cancelActive());
            return;
          }
          final mapped = (startProgress + p.progress * span).clamp(
            startProgress,
            0.94,
          );
          final pct = (p.progress * 100).round();
          final msg = p.stage == 'loading_model'
              ? 'Đang nạp model TinyASR (${pack.displayName})...'
              : 'TinyASR Local [$tinyLangCode] $pct% (${p.wordCount} từ)...';
          onProgress?.call(mapped, msg);
        },
      );

      if (isCancelled?.call() == true) throw StateError('Đã huỷ tác vụ');

      onProgress?.call(0.96, 'Đang gom ${result.words.length} từ thành file SRT...');
      final doc = TinyAsrSrtBuilder.buildFromWords(
        result.words,
        language: result.language.isNotEmpty ? result.language : tinyLangCode,
        config: srtConfig,
      );

      final rtf = result.elapsedMs > 0 && result.durationSec > 0
          ? (result.durationSec / (result.elapsedMs / 1000.0))
          : 0.0;
      debugPrint(
        '[TinyASR] Hoàn tất ${doc.size} câu (${result.words.length} từ, lang=${result.language}) '
        'trong ${result.elapsedMs}ms (${rtf.toStringAsFixed(1)}x realtime, ${result.perfCores} P-cores)',
      );

      onProgress?.call(
        1.0,
        'TinyASR Local hoàn tất: ${doc.size} câu phụ đề (${(result.elapsedMs / 1000).toStringAsFixed(1)}s).',
      );
      return doc;
    } finally {
      if (identical(_activeDownloadCancel, downloadCancel)) {
        _activeDownloadCancel = null;
      }
    }
  }

  Future<TinyAsrLanguageDetectionResult> _invokeDetectLanguage({
    required String mediaPath,
    required String lidPath,
    required String vadPath,
    required String candidates,
  }) async {
    if (detectLangOverride != null) {
      return detectLangOverride!(
        mediaPath: mediaPath,
        lidPath: lidPath,
        vadPath: vadPath,
        candidates: candidates,
      );
    }
    final res = await _methodChannel.invokeMapMethod<String, dynamic>(
      'detectLanguage',
      <String, dynamic>{
        'mediaPath': mediaPath,
        'lidPath': lidPath,
        'vadPath': vadPath,
        'candidates': candidates,
        'maxSeconds': 60.0,
      },
    );
    return TinyAsrLanguageDetectionResult(
      detected: res?['detected'] == true,
      language: (res?['language'] ?? '').toString(),
      confidence: (res?['confidence'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Future<TinyAsrTranscriptionResult> _invokeTranscribeFile({
    required String mediaPath,
    required String asrPath,
    required String vadPath,
    required String language,
    required int beam,
    String? contextTitle,
    String? contextDescription,
    String? contextCaption,
    void Function(TinyAsrProgress progress)? onProgress,
  }) async {
    if (transcribeOverride != null) {
      return transcribeOverride!(
        mediaPath: mediaPath,
        asrPath: asrPath,
        vadPath: vadPath,
        language: language,
        beam: beam,
        contextTitle: contextTitle,
        contextDescription: contextDescription,
        contextCaption: contextCaption,
        onProgress: onProgress,
      );
    }

    StreamSubscription<dynamic>? progressSub;
    if (onProgress != null) {
      progressSub = _progressChannel.receiveBroadcastStream().listen(
        (event) {
          if (event is Map) {
            onProgress(TinyAsrProgress.fromMap(event));
          }
        },
        onError: (_) {},
      );
    }

    try {
      final res = await _methodChannel.invokeMapMethod<String, dynamic>(
        'transcribeFile',
        <String, dynamic>{
          'mediaPath': mediaPath,
          'asrPath': asrPath,
          'vadPath': vadPath,
          'language': language,
          'beam': beam,
          if (contextTitle != null && contextTitle.trim().isNotEmpty)
            'contextTitle': contextTitle.trim(),
          if (contextDescription != null &&
              contextDescription.trim().isNotEmpty)
            'contextDescription': contextDescription.trim(),
          if (contextCaption != null && contextCaption.trim().isNotEmpty)
            'contextCaption': contextCaption.trim(),
        },
      );
      if (res == null) {
        throw StateError('TinyASR không trả về dữ liệu nhận diện.');
      }
      final rawWords = res['words'];
      final words = <TinyAsrWord>[];
      if (rawWords is List) {
        for (final item in rawWords) {
          if (item is Map) {
            words.add(TinyAsrWord.fromMap(item));
          }
        }
      }
      return TinyAsrTranscriptionResult(
        words: words,
        language: (res['language'] ?? language).toString(),
        durationSec: (res['durationSec'] as num?)?.toDouble() ?? 0.0,
        elapsedMs: (res['elapsedMs'] as num?)?.toInt() ?? 0,
        perfCores: (res['perfCores'] as num?)?.toInt() ?? 0,
      );
    } on PlatformException catch (e) {
      if (e.code == 'CANCELLED') {
        throw StateError('Đã huỷ tác vụ');
      }
      throw StateError(e.message ?? 'Lỗi TinyASR native (${e.code})');
    } finally {
      await progressSub?.cancel();
    }
  }
}
