import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../domain/ai/ai_model_registry.dart';
import '../model/subtitle_document.dart';
import '../model/subtitle_item.dart';

/// Client gọi Groq Audio Transcriptions API (`/openai/v1/audio/transcriptions`)
/// cho hai model Whisper (`whisper-large-v3-turbo`, `whisper-large-v3`) để xuất
/// phụ đề có timestamp (`verbose_json` segment granularities) chuyển sang SRT.
class GroqSttClient {
  static const String endpointUrl =
      'https://api.groq.com/openai/v1/audio/transcriptions';

  /// Giới hạn upload an toàn dưới ngưỡng 25 MB của Groq Free tier.
  static const int safeMaxUploadBytes = 22 * 1024 * 1024;

  final Dio dio;

  GroqSttClient({Dio? dio})
    : dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 30),
              sendTimeout: const Duration(seconds: 120),
              receiveTimeout: const Duration(seconds: 180),
            ),
          );

  /// Chuẩn hóa mã ngôn ngữ (vd `zh-CN` -> `zh`, `en-US` -> `en`) sang ISO-639-1
  /// theo chuẩn tham số `language` của Groq Whisper; `auto`/rỗng trả về `null`.
  static String? normalizeLanguageCode(String rawLanguage) {
    final trimmed = rawLanguage.trim().toLowerCase();
    if (trimmed.isEmpty || trimmed == 'auto') return null;

    final primary = trimmed.split(RegExp(r'[-_]')).first;
    switch (primary) {
      case 'chi':
      case 'zho':
      case 'cmn':
      case 'yue':
        return 'zh';
      case 'vie':
        return 'vi';
      case 'eng':
        return 'en';
      case 'jpn':
        return 'ja';
      case 'kor':
        return 'ko';
      default:
        return RegExp(r'^[a-z]{2}$').hasMatch(primary) ? primary : null;
    }
  }

  /// Trích xuất gợi ý thời gian chờ từ header `retry-after` hoặc thông điệp lỗi Groq 429.
  static Duration? parseRetryAfter(Object error) {
    if (error is DioException) {
      final headerVal = error.response?.headers.value('retry-after')?.trim();
      if (headerVal != null && headerVal.isNotEmpty) {
        final sec = double.tryParse(headerVal);
        if (sec != null && sec > 0) {
          return Duration(milliseconds: (sec * 1000).ceil());
        }
      }
    }

    final text = error.toString();
    final secMatch = RegExp(
      r'try again in\s+(?:(\d+)m)?(\d+(?:\.\d+)?)s',
      caseSensitive: false,
    ).firstMatch(text);
    if (secMatch != null) {
      final mins = int.tryParse(secMatch.group(1) ?? '0') ?? 0;
      final secs = double.tryParse(secMatch.group(2) ?? '0') ?? 0;
      final totalMs = (mins * 60 * 1000) + (secs * 1000).ceil();
      if (totalMs > 0) {
        return Duration(milliseconds: totalMs);
      }
    }
    return null;
  }

  /// Kiểm tra xem lỗi 429 là hết hạn mức ngày (RPD / ASPD) hay giới hạn phút (RPM).
  static bool isDailyQuotaError(Object error) {
    final msg = error.toString().toLowerCase();
    return msg.contains('per day') ||
        msg.contains('rpd') ||
        msg.contains('daily limit');
  }

  /// Kiểm tra lỗi 413 Payload Too Large (file vượt ngưỡng upload của Groq).
  static bool isPayloadTooLargeError(Object error) {
    if (error is DioException && error.response?.statusCode == 413) {
      return true;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('http 413') ||
        msg.contains('payload too large') ||
        msg.contains('maximum content size');
  }

  Future<SubtitleDocument> transcribeAudioFile({
    required File audioFile,
    required String apiKey,
    String modelId = AiModelRegistry.groqWhisperTurbo,
    String language = 'zh-CN',
    int timeOffsetMs = 0,
    int fallbackDurationMs = 0,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() == true) {
      throw StateError('Đã huỷ tác vụ');
    }

    final cleanKey = apiKey.trim();
    if (cleanKey.isEmpty) {
      throw ArgumentError('Groq API Key không được rỗng');
    }
    if (!await audioFile.exists()) {
      throw StateError('Không tìm thấy file âm thanh để gửi Groq STT: ${audioFile.path}');
    }
    final fileSize = await audioFile.length();
    if (fileSize <= 0) {
      throw StateError('File âm thanh rỗng: ${audioFile.path}');
    }

    final effectiveModel = AiModelRegistry.normalizeGroqSttModelId(modelId);
    final normalizedLang = normalizeLanguageCode(language);
    final fileName = _safeFileName(audioFile.path);

    final fields = <String, dynamic>{
      'file': await MultipartFile.fromFile(audioFile.path, filename: fileName),
      'model': effectiveModel,
      'response_format': 'verbose_json',
      'timestamp_granularities[]': 'segment',
      'temperature': '0',
      'language': ?normalizedLang,
    };
    final formData = FormData.fromMap(fields);

    final cancelToken = CancelToken();
    try {
      final response = await dio.post<String>(
        endpointUrl,
        data: formData,
        cancelToken: cancelToken,
        options: Options(
          headers: <String, dynamic>{
            'Authorization': 'Bearer $cleanKey',
          },
          responseType: ResponseType.plain,
        ),
      );

      if (isCancelled?.call() == true) {
        throw StateError('Đã huỷ tác vụ');
      }

      return parseResponseToDocument(
        response.data ?? '',
        timeOffsetMs: timeOffsetMs,
        fallbackDurationMs: fallbackDurationMs,
      );
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final detail = e.response?.data ?? e.message ?? 'Lỗi kết nối Groq STT';
      throw GroqSttApiException(
        message: 'Groq STT lỗi${status == null ? '' : ' HTTP $status'}: $detail',
        statusCode: status,
        retryAfter: parseRetryAfter(e),
        isDailyLimit: isDailyQuotaError(detail),
        cause: e,
      );
    }
  }

  /// Chuyển kết quả `verbose_json` (hoặc fallback SRT/text) sang [SubtitleDocument] chuẩn Ksub.
  static SubtitleDocument parseResponseToDocument(
    dynamic rawData, {
    int timeOffsetMs = 0,
    int fallbackDurationMs = 0,
  }) {
    if (rawData == null) return SubtitleDocument();

    dynamic parsed = rawData;
    if (rawData is String) {
      final trimmed = rawData.trim();
      if (trimmed.isEmpty) return SubtitleDocument();

      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        try {
          parsed = jsonDecode(trimmed);
        } catch (_) {
          parsed = trimmed;
        }
      } else if (trimmed.contains('-->')) {
        final srtDoc = SubtitleDocument.parseSrt(trimmed);
        return timeOffsetMs == 0 ? srtDoc : srtDoc.shiftedBy(timeOffsetMs);
      } else {
        final dur = fallbackDurationMs > 0 ? fallbackDurationMs : 2000;
        return SubtitleDocument([
          SubtitleItem(
            id: 1,
            startMs: timeOffsetMs < 0 ? 0 : timeOffsetMs,
            endMs: (timeOffsetMs < 0 ? 0 : timeOffsetMs) + dur,
            originalText: trimmed,
            translatedText: '',
          ),
        ]);
      }
    }

    if (parsed is Map) {
      final items = <SubtitleItem>[];
      final segments = parsed['segments'];
      if (segments is List && segments.isNotEmpty) {
        for (final seg in segments) {
          if (seg is! Map) continue;
          final text = _cleanSegmentText(seg['text']?.toString() ?? '');
          if (text.isEmpty) continue;

          final rawStartSec = (seg['start'] as num?)?.toDouble() ?? 0.0;
          final rawEndSec = (seg['end'] as num?)?.toDouble() ?? rawStartSec;

          final startMs = ((rawStartSec * 1000).round() + timeOffsetMs).clamp(
            0,
            0x7fffffff,
          );
          var endMs = ((rawEndSec * 1000).round() + timeOffsetMs).clamp(
            0,
            0x7fffffff,
          );
          if (endMs <= startMs) {
            endMs = startMs + 500;
          }

          items.add(
            SubtitleItem(
              id: items.length + 1,
              startMs: startMs,
              endMs: endMs,
              originalText: text,
              translatedText: '',
            ),
          );
        }
        return SubtitleDocument(items);
      }

      final fullText = _cleanSegmentText(parsed['text']?.toString() ?? '');
      if (fullText.isNotEmpty) {
        final rawDurSec = (parsed['duration'] as num?)?.toDouble() ?? 0.0;
        final durMs = rawDurSec > 0
            ? (rawDurSec * 1000).round()
            : (fallbackDurationMs > 0 ? fallbackDurationMs : 2000);
        final safeOffset = timeOffsetMs < 0 ? 0 : timeOffsetMs;
        return SubtitleDocument([
          SubtitleItem(
            id: 1,
            startMs: safeOffset,
            endMs: safeOffset + durMs,
            originalText: fullText,
            translatedText: '',
          ),
        ]);
      }
    }

    return SubtitleDocument();
  }

  static String _cleanSegmentText(String raw) =>
      raw.replaceAll(RegExp(r'\s+'), ' ').trim();

  static String _safeFileName(String path) {
    final parts = path.split(RegExp(r'[/\\]'));
    final last = parts.isNotEmpty ? parts.last.trim() : '';
    return last.isEmpty ? 'audio.m4a' : last;
  }
}

class GroqSttApiException implements Exception {
  final String message;
  final int? statusCode;
  final Duration? retryAfter;
  final bool isDailyLimit;
  final Object? cause;

  const GroqSttApiException({
    required this.message,
    this.statusCode,
    this.retryAfter,
    this.isDailyLimit = false,
    this.cause,
  });

  @override
  String toString() => message;
}
