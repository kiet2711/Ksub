import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../../domain/ai/ai_model_registry.dart';
import '../../domain/ai/hongguo_prompt_presets.dart';
import '../model/subtitle_document.dart';
import '../model/subtitle_item.dart';

class GeminiAudioSrtException implements Exception {
  final String message;
  final int? statusCode;
  final String? modelId;

  const GeminiAudioSrtException(
    this.message, {
    this.statusCode,
    this.modelId,
  });

  @override
  String toString() => message;
}

/// Client chuyên dụng cho luồng Hồng Quả: gửi trực tiếp âm thanh vào Gemini
/// (`gemini-3.5-flash-lite`, `thinkingLevel: high`, `temperature: 0.2`) để nhận diện
/// timestamp SRT và dịch thẳng sang tiếng Việt trong 1 request duy nhất.
///
/// KHÔNG tự động fallback sang model khác hay CapCut để phản ánh trung thực kết quả của Gemini.
/// để lộ rõ toàn bộ lỗi nếu có.
class GeminiAudioSrtClient {
  static const String defaultModelId = 'gemini-3.5-flash-lite';
  static const int inlineMaxBytes = 15 * 1024 * 1024;
  static const int defaultMaxOutputTokens = 32768;

  static int _roundRobinCursor = 0;

  static void resetRoundRobinCursor() {
    _roundRobinCursor = 0;
  }

  final List<String> apiKeys;
  final String modelId;
  final double temperature;
  final String thinkingLevel;
  final int maxOutputTokens;
  final Duration serverErrorBackoff;
  final Dio dio;

  GeminiAudioSrtClient({
    required List<String> apiKeys,
    String modelId = defaultModelId,
    this.temperature = 0.2,
    this.thinkingLevel = 'high',
    this.maxOutputTokens = defaultMaxOutputTokens,
    this.serverErrorBackoff = const Duration(seconds: 2),
    Dio? dio,
  }) : apiKeys = apiKeys
           .map((k) => k.trim())
           .where((k) => k.isNotEmpty)
           .toSet()
           .toList(growable: false),
       modelId = _resolveEffectiveModel(modelId),
       dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 30),
               sendTimeout: const Duration(seconds: 60),
               receiveTimeout: const Duration(seconds: 150),
             ),
           );

  static String _resolveEffectiveModel(String raw) {
    final clean = AiModelRegistry.normalizeModelId(raw);
    if (clean.isEmpty ||
        !AiModelRegistry.isGeminiFamily(clean) ||
        AiModelRegistry.isGemmaModel(clean)) {
      return defaultModelId;
    }
    return clean;
  }

  static String guessMimeType(String filePath) {
    final lower = filePath.toLowerCase().split('?').first;
    if (lower.endsWith('.m4a')) return 'audio/m4a';
    if (lower.endsWith('.mp4')) return 'audio/mp4';
    if (lower.endsWith('.mp3')) return 'audio/mpeg';
    if (lower.endsWith('.wav')) return 'audio/wav';
    if (lower.endsWith('.aac')) return 'audio/aac';
    if (lower.endsWith('.ogg')) return 'audio/ogg';
    if (lower.endsWith('.flac')) return 'audio/flac';
    if (lower.endsWith('.webm')) return 'audio/webm';
    return 'audio/m4a';
  }

  /// Nghe trực tiếp [audioFile] và trả về [SubtitleDocument] gồm cả bản gốc + bản dịch + timestamp.
  Future<SubtitleDocument> transcribeAndTranslate({
    required File audioFile,
    required int totalDurationMs,
    String genrePresetId = HongguoPromptPresets.defaultId,
    String customPrompt = '',
    String targetLanguage = 'Tiếng Việt',
    bool Function()? isCancelled,
    void Function(String statusMessage)? onStatus,
  }) async {
    if (apiKeys.isEmpty) {
      throw const GeminiAudioSrtException(
        'Chưa cấu hình Gemini API Key để chạy Gemini nghe thẳng âm thanh.',
      );
    }
    if (!await audioFile.exists()) {
      throw GeminiAudioSrtException(
        'Không tìm thấy tệp âm thanh để gửi Gemini: ${audioFile.path}',
      );
    }
    if (isCancelled?.call() == true) {
      throw StateError('Đã huỷ tác vụ');
    }

    final fileBytes = await audioFile.readAsBytes();
    if (fileBytes.isEmpty) {
      throw const GeminiAudioSrtException('Tệp âm thanh rỗng (0 byte).');
    }

    final mimeType = guessMimeType(audioFile.path);
    final resolvedTargetLang = HongguoPromptPresets.normalizeTargetLanguage(
      targetLanguage,
    );
    final systemPrompt = HongguoPromptPresets.buildDirectAudioSystemPrompt(
      genrePresetId: genrePresetId,
      targetLanguage: resolvedTargetLang,
      customPrompt: customPrompt,
      totalDurationMs: totalDurationMs,
    );

    final userText =
        'Hãy nghe toàn bộ đoạn âm thanh phim ngắn này (thời lượng ${(totalDurationMs / 1000).toStringAsFixed(2)}s), '
        'tách lời thoại tiếng Trung vào "originalText" kèm timestamp chính xác và dịch 100% sang $resolvedTargetLang vào "translatedText" '
        '(tuyệt đối không để sót chữ Hán trong "translatedText").';

    Object? lastError;
    final startIdx = _roundRobinCursor % apiKeys.length;
    _roundRobinCursor = (startIdx + 1) % apiKeys.length;
    String? prevFailReason;

    // Chỉ xoay qua danh sách Gemini API Key với CÙNG 1 model đã chọn (không fallback sang model/provider khác).
    for (var attempt = 0; attempt < apiKeys.length; attempt++) {
      if (isCancelled?.call() == true) {
        throw StateError('Đã huỷ tác vụ');
      }
      final keyIdx = (startIdx + attempt) % apiKeys.length;
      final key = apiKeys[keyIdx];
      onStatus?.call(
        apiKeys.length > 1
            ? (attempt > 0 && prevFailReason != null
                  ? '[Key ${keyIdx + 1}/${apiKeys.length} • sau $prevFailReason] Gemini đang nghe...'
                  : '[Key ${keyIdx + 1}/${apiKeys.length}] Gemini đang nghe...')
            : 'Gemini đang nghe ($modelId)...',
      );

      try {
        Map<String, dynamic> mediaPart;
        if (fileBytes.length <= inlineMaxBytes) {
          mediaPart = {
            'inlineData': {
              'mimeType': mimeType,
              'data': base64Encode(fileBytes),
            },
          };
        } else {
          onStatus?.call('File âm thanh > 15MB, đang upload lên Gemini Files API...');
          final fileUri = await _uploadToFilesApi(
            bytes: fileBytes,
            mimeType: mimeType,
            displayName: audioFile.uri.pathSegments.last,
            apiKey: key,
            isCancelled: isCancelled,
          );
          mediaPart = {
            'fileData': {
              'mimeType': mimeType,
              'fileUri': fileUri,
            },
          };
        }

        final rawResponse = await _callGenerateContent(
          apiKey: key,
          mediaPart: mediaPart,
          userText: userText,
          systemPrompt: systemPrompt,
          isCancelled: isCancelled,
        );

        final doc = parseModelResponse(
          rawResponse,
          totalDurationMs: totalDurationMs,
        );
        if (doc.isEmpty) {
          throw GeminiAudioSrtException(
            'Gemini ($modelId) trả về 0 dòng phụ đề hợp lệ.',
            modelId: modelId,
          );
        }
        return doc;
      } on DioException catch (e) {
        lastError = _toReadableException(e);
        final status = e.response?.statusCode;
        // Xoay key tiếp theo khi lỗi key/quota/nghẽn (401/403/429/5xx) hoặc timeout/lỗi mạng
        final canRotateKey =
            status == 401 ||
            status == 403 ||
            status == 429 ||
            (status != null && status >= 500) ||
            (status == null && e.type != DioExceptionType.cancel);
        if (!canRotateKey || attempt == apiKeys.length - 1) {
          throw lastError;
        }
        prevFailReason = status != null ? 'HTTP $status' : 'Timeout';
        final nextKeyIdx = (startIdx + attempt + 1) % apiKeys.length;
        onStatus?.call(
          'Key ${keyIdx + 1} lỗi $prevFailReason ➔ Đổi Key ${nextKeyIdx + 1}/${apiKeys.length}...',
        );
        if ((status == null || status >= 500) &&
            serverErrorBackoff > Duration.zero) {
          if (isCancelled?.call() == true) {
            throw StateError('Đã huỷ tác vụ');
          }
          await Future<void>.delayed(serverErrorBackoff);
          if (isCancelled?.call() == true) {
            throw StateError('Đã huỷ tác vụ');
          }
        }
      } catch (e) {
        if (e is StateError || e is GeminiAudioSrtException) rethrow;
        lastError = e;
        if (attempt == apiKeys.length - 1) rethrow;
      }
    }

    throw lastError ??
        GeminiAudioSrtException(
          'Gemini ($modelId) không thể xử lý âm thanh.',
          modelId: modelId,
        );
  }

  Future<String> _callGenerateContent({
    required String apiKey,
    required Map<String, dynamic> mediaPart,
    required String userText,
    required String systemPrompt,
    bool Function()? isCancelled,
  }) async {
    final url =
        'https://generativelanguage.googleapis.com/v1beta/models/'
        '$modelId:generateContent?key=$apiKey';

    final body = <String, dynamic>{
      'systemInstruction': {
        'parts': [
          {'text': systemPrompt},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            mediaPart,
            {'text': userText},
          ],
        },
      ],
      'generationConfig': {
        'temperature': temperature,
        'maxOutputTokens': maxOutputTokens,
        'thinkingConfig': {
          'thinkingLevel': thinkingLevel,
          'includeThoughts': false,
        },
        'responseMimeType': 'application/json',
        'responseSchema': {
          'type': 'OBJECT',
          'properties': {
            'genre': {'type': 'STRING'},
            'speakersSummary': {'type': 'STRING'},
            'segments': {
              'type': 'ARRAY',
              'items': {
                'type': 'OBJECT',
                'properties': {
                  'index': {'type': 'INTEGER'},
                  'startTime': {
                    'type': 'STRING',
                    'description': 'Định dạng HH:MM:SS,mmm',
                  },
                  'endTime': {
                    'type': 'STRING',
                    'description': 'Định dạng HH:MM:SS,mmm',
                  },
                  'speaker': {'type': 'STRING'},
                  'originalText': {
                    'type': 'STRING',
                    'description':
                        'Lời thoại gốc tiếng Trung nghe được từ âm thanh',
                  },
                  'translatedText': {
                    'type': 'STRING',
                    'description':
                        'Bản dịch hoàn chỉnh 100% ngôn ngữ đích, tuyệt đối không chứa chữ Hán',
                  },
                },
                'required': [
                  'index',
                  'startTime',
                  'endTime',
                  'originalText',
                  'translatedText',
                ],
              },
            },
          },
          'required': ['segments'],
        },
      },
      'safetySettings': const [
        {'category': 'HARM_CATEGORY_HARASSMENT', 'threshold': 'BLOCK_NONE'},
        {'category': 'HARM_CATEGORY_HATE_SPEECH', 'threshold': 'BLOCK_NONE'},
        {
          'category': 'HARM_CATEGORY_SEXUALLY_EXPLICIT',
          'threshold': 'BLOCK_NONE',
        },
        {
          'category': 'HARM_CATEGORY_DANGEROUS_CONTENT',
          'threshold': 'BLOCK_NONE',
        },
      ],
    };

    if (isCancelled?.call() == true) {
      throw StateError('Đã huỷ tác vụ');
    }

    final response = await dio.post<Map<String, dynamic>>(
      url,
      data: body,
      options: Options(headers: const {'Content-Type': 'application/json'}),
    );

    final data = response.data;
    if (data == null) {
      throw GeminiAudioSrtException(
        'Gemini ($modelId) trả về phản hồi rỗng.',
        modelId: modelId,
      );
    }

    final candidates = data['candidates'];
    if (candidates is! List || candidates.isEmpty) {
      final blockReason = data['promptFeedback'] is Map
          ? (data['promptFeedback'] as Map)['blockReason']
          : null;
      throw GeminiAudioSrtException(
        blockReason == null
            ? 'Gemini ($modelId) không trả về candidates.'
            : 'Gemini ($modelId) đã chặn prompt: $blockReason.',
        modelId: modelId,
      );
    }

    final firstCandidate = candidates.first;
    final finishReason = firstCandidate is Map
        ? firstCandidate['finishReason']?.toString()
        : null;
    final content = firstCandidate is Map ? firstCandidate['content'] : null;
    final parts = content is Map ? content['parts'] : null;

    final answerText = parts is List
        ? parts
              .whereType<Map>()
              .where((p) => p['thought'] != true)
              .map((p) => p['text'])
              .whereType<String>()
              .join()
              .trim()
        : '';

    if (answerText.isEmpty) {
      throw GeminiAudioSrtException(
        'Gemini ($modelId) không trả về text (finishReason: ${finishReason ?? 'UNKNOWN'}).',
        modelId: modelId,
      );
    }

    if (finishReason == 'MAX_TOKENS') {
      // Vẫn cố parse nếu JSON đủ hợp lệ; nếu JSON gãy sẽ báo lỗi MAX_TOKENS rõ ràng ở bước parse.
      try {
        final decoded = _tryDecodeJsonObject(answerText);
        if (decoded == null) {
          throw GeminiAudioSrtException(
            'Gemini ($modelId) bị cắt giữa chừng do MAX_TOKENS ($maxOutputTokens).',
            modelId: modelId,
          );
        }
      } catch (e) {
        if (e is GeminiAudioSrtException) rethrow;
      }
    }

    return answerText;
  }

  Future<String> _uploadToFilesApi({
    required List<int> bytes,
    required String mimeType,
    required String displayName,
    required String apiKey,
    bool Function()? isCancelled,
  }) async {
    final startResp = await dio.post<dynamic>(
      'https://generativelanguage.googleapis.com/upload/v1beta/files?key=$apiKey',
      data: {
        'file': {'display_name': displayName},
      },
      options: Options(
        headers: {
          'X-Goog-Upload-Protocol': 'resumable',
          'X-Goog-Upload-Command': 'start',
          'X-Goog-Upload-Header-Content-Length': '${bytes.length}',
          'X-Goog-Upload-Header-Content-Type': mimeType,
          'Content-Type': 'application/json',
        },
      ),
    );

    final uploadUrl = startResp.headers.value('x-goog-upload-url');
    if (uploadUrl == null || uploadUrl.isEmpty) {
      throw const GeminiAudioSrtException(
        'Gemini Files API không trả về X-Goog-Upload-URL.',
      );
    }

    final uploadResp = await dio.post<Map<String, dynamic>>(
      uploadUrl,
      data: Stream.fromIterable([bytes]),
      options: Options(
        headers: {
          'X-Goog-Upload-Protocol': 'resumable',
          'X-Goog-Upload-Command': 'upload, finalize',
          'X-Goog-Upload-Offset': '0',
          'Content-Length': '${bytes.length}',
        },
      ),
    );

    var fileMap = uploadResp.data?['file'] is Map
        ? Map<String, dynamic>.from(uploadResp.data!['file'] as Map)
        : (uploadResp.data ?? <String, dynamic>{});

    var fileName = fileMap['name']?.toString() ?? '';
    var state = fileMap['state']?.toString() ?? 'ACTIVE';
    var fileUri = fileMap['uri']?.toString() ?? '';

    while (state == 'PROCESSING' && fileName.isNotEmpty) {
      if (isCancelled?.call() == true) {
        throw StateError('Đã huỷ tác vụ');
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      final poll = await dio.get<Map<String, dynamic>>(
        'https://generativelanguage.googleapis.com/v1beta/$fileName?key=$apiKey',
      );
      fileMap = poll.data ?? fileMap;
      state = fileMap['state']?.toString() ?? 'FAILED';
      fileUri = fileMap['uri']?.toString() ?? fileUri;
    }

    if (state == 'FAILED' || fileUri.isEmpty) {
      throw GeminiAudioSrtException(
        'Gemini Files API xử lý audio thất bại (state: $state).',
        modelId: modelId,
      );
    }
    return fileUri;
  }

  /// Parse JSON segments (ưu tiên) hoặc Raw SRT (dự phòng) thành [SubtitleDocument] chuẩn Ksub.
  static SubtitleDocument parseModelResponse(
    String rawText, {
    int totalDurationMs = 0,
  }) {
    final cleaned = _stripCodeFences(rawText);
    if (cleaned.isEmpty) return SubtitleDocument();

    final decoded = _tryDecodeJsonObject(cleaned);
    final rawItems = <SubtitleItem>[];

    if (decoded != null && decoded['segments'] is List) {
      final list = decoded['segments'] as List<dynamic>;
      for (var i = 0; i < list.length; i++) {
        final entry = list[i];
        if (entry is! Map) continue;

        final parsedStart = SubtitleDocument.tryParseSrtTimestamp(
          entry['startTime']?.toString() ?? '',
        );
        final parsedEnd = SubtitleDocument.tryParseSrtTimestamp(
          entry['endTime']?.toString() ?? '',
        );
        if (parsedStart == null && parsedEnd == null) continue;

        final int startMs;
        final int endMs;
        if (parsedStart != null && parsedEnd != null) {
          startMs = parsedStart;
          endMs = parsedEnd;
        } else if (parsedStart != null) {
          startMs = math.max(0, parsedStart);
          endMs = startMs + 1500;
        } else {
          endMs = math.max(500, parsedEnd!);
          startMs = math.max(0, endMs - 1500);
        }

        final orig = (entry['originalText'] ?? entry['text'] ?? '')
            .toString()
            .trim();
        final trans =
            (entry['translatedText'] ?? entry['translation'] ?? orig)
                .toString()
                .trim();

        if (orig.isEmpty && trans.isEmpty) continue;

        final rawId = entry['index'];
        final id = rawId is int
            ? rawId
            : (int.tryParse(rawId?.toString() ?? '') ?? (rawItems.length + 1));

        rawItems.add(
          SubtitleItem(
            id: id,
            startMs: startMs,
            endMs: endMs,
            originalText: orig.isNotEmpty ? orig : trans,
            translatedText: trans.isNotEmpty ? trans : orig,
          ),
        );
      }
    } else {
      // Fallback: nếu model trả về Raw SRT (hoặc SRT song ngữ)
      final srtDoc = SubtitleDocument.parseSrt(cleaned);
      srtDoc.recoverLegacyBilingualText('zh');
      rawItems.addAll(srtDoc.items);
    }

    return sanitizeTimeline(rawItems, totalDurationMs: totalDurationMs);
  }

  /// Chuẩn hóa timeline: sửa lỗi gõ nhầm HH:MM:00 trên clip ngắn, kẹp trong `[0, totalDurationMs]`,
  /// chống `endMs <= startMs`, sắp xếp tăng dần, tránh chồng lấn và đánh số lại `1..N`.
  static SubtitleDocument sanitizeTimeline(
    List<SubtitleItem> items, {
    int totalDurationMs = 0,
  }) {
    if (items.isEmpty) return SubtitleDocument();

    final validItems = <SubtitleItem>[];
    for (final item in items) {
      final orig = item.originalText.trim();
      final trans = item.translatedText.trim();
      if (orig.isEmpty && trans.isEmpty) continue;
      validItems.add(
        SubtitleItem(
          id: item.id,
          startMs: math.max(0, item.startMs),
          endMs: math.max(0, item.endMs),
          originalText: orig.isNotEmpty ? orig : trans,
          translatedText: trans.isNotEmpty ? trans : orig,
        ),
      );
    }
    if (validItems.isEmpty) return SubtitleDocument();

    final scaledItems = _maybeFixMinuteHourScaling(
      validItems,
      totalDurationMs,
    );

    final hasMax = totalDurationMs > 0;
    final maxAllowedMs = hasMax ? totalDurationMs + 2500 : 0;
    final sanitized = <SubtitleItem>[];

    final sorted = List<SubtitleItem>.from(scaledItems)
      ..sort((a, b) => a.startMs.compareTo(b.startMs));

    for (final item in sorted) {
      var start = math.max(0, item.startMs);
      var end = math.max(start, item.endMs);

      if (hasMax) {
        if (start >= maxAllowedMs) {
          // Bỏ qua cue vượt hẳn biên dung sai thời lượng tập phim
          continue;
        }
        if (start >= totalDurationMs) {
          start = math.max(0, totalDurationMs - 400);
        }
        if (end > totalDurationMs) {
          end = totalDurationMs;
        }
      }

      if (end <= start) {
        final minDur = hasMax
            ? math.min(500, math.max(100, totalDurationMs - start))
            : 500;
        end = start + math.max(100, minDur);
        if (hasMax && end > totalDurationMs) {
          end = totalDurationMs;
        }
      }

      sanitized.add(
        SubtitleItem(
          id: sanitized.length + 1,
          startMs: start,
          endMs: end,
          originalText: item.originalText,
          translatedText: item.translatedText,
        )..normalizeTranslation(),
      );
    }

    // Xử lý chồng lấn giữa 2 cue liên tiếp để cả sub lẫn TTS scheduler chạy mượt
    for (var i = 0; i < sanitized.length - 1; i++) {
      final curr = sanitized[i];
      final next = sanitized[i + 1];
      if (curr.endMs > next.startMs && next.startMs > curr.startMs) {
        sanitized[i] = SubtitleItem(
          id: curr.id,
          startMs: curr.startMs,
          endMs: next.startMs,
          originalText: curr.originalText,
          translatedText: curr.translatedText,
        );
      }
    }

    final doc = SubtitleDocument(sanitized);
    doc.reindex();
    return doc;
  }

  static List<SubtitleItem> _maybeFixMinuteHourScaling(
    List<SubtitleItem> items,
    int totalDurationMs,
  ) {
    if (totalDurationMs <= 0 ||
        totalDurationMs > 15 * 60 * 1000 ||
        items.length < 2) {
      return items;
    }
    final overCount = items.where((it) => it.startMs >= totalDurationMs).length;
    if (overCount <= items.length * 0.6) {
      return items;
    }
    final looksLikeScaled = items.every(
      (it) =>
          it.startMs % 60000 == 0 &&
          (it.startMs ~/ 60) <= totalDurationMs + 2500,
    );
    if (!looksLikeScaled) {
      return items;
    }
    return items
        .map(
          (it) => SubtitleItem(
            id: it.id,
            startMs: it.startMs ~/ 60,
            endMs: it.endMs ~/ 60,
            originalText: it.originalText,
            translatedText: it.translatedText,
          ),
        )
        .toList(growable: false);
  }

  static String _stripCodeFences(String text) {
    final trimmed = text.replaceFirst('\uFEFF', '').trim();
    final match = RegExp(
      r'^```(?:[a-zA-Z0-9_-]+)?\s*\r?\n([\s\S]*?)\r?\n```$',
    ).firstMatch(trimmed);
    return match != null ? (match.group(1) ?? '').trim() : trimmed;
  }

  static Map<String, dynamic>? _tryDecodeJsonObject(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}

    final firstBrace = text.indexOf('{');
    final lastBrace = text.lastIndexOf('}');
    if (firstBrace != -1 && lastBrace > firstBrace) {
      try {
        final decoded = jsonDecode(text.substring(firstBrace, lastBrace + 1));
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
    }
    return null;
  }

  GeminiAudioSrtException _toReadableException(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    String detail = e.message ?? 'Lỗi kết nối Gemini API';
    if (data is Map && data['error'] is Map) {
      detail = (data['error'] as Map)['message']?.toString() ?? detail;
    } else if (data != null) {
      detail = data.toString();
    }
    return GeminiAudioSrtException(
      'Gemini Audio lỗi${status != null ? ' HTTP $status' : ''}: $detail',
      statusCode: status,
      modelId: modelId,
    );
  }
}
