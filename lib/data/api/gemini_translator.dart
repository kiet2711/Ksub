import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../model/subtitle_document.dart';
import '../model/subtitle_item.dart';
import '../../domain/ai/ai_model_registry.dart';
import '../../domain/ai/hongguo_prompt_presets.dart';
import '../../domain/ai/translation_checkpoint_manager.dart';

class GeminiTranslator {
  final List<String> apiKeys;
  final String modelId;
  final Dio dio;
  int _keyIndex = 0;

  GeminiTranslator({
    required List<String> apiKeys,
    String modelId = 'gemini-3.5-flash-lite',
    Dio? dio,
  }) : apiKeys = apiKeys
           .map((key) => key.trim())
           .where((key) => key.isNotEmpty)
           .toList(growable: false),
       modelId = modelId.trim().isEmpty
           ? 'gemini-3.5-flash-lite'
           : modelId.trim(),
       dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 30),
               receiveTimeout: const Duration(seconds: 120),
             ),
           );

  String getNextApiKey() {
    if (apiKeys.isEmpty) {
      throw StateError(
        'Chưa cấu hình Gemini API Key! Vui lòng nhập ít nhất 1 Key trong Cài đặt.',
      );
    }
    final key = apiKeys[_keyIndex % apiKeys.length];
    _keyIndex++;
    return key;
  }

  Future<SubtitleDocument> translateSubtitles({
    required SubtitleDocument document,
    String stylePreset = 'Auto',
    String customPrompt = '',
    String? genrePresetId,
    String targetLanguage = 'Tiếng Việt',
    int chunkSize = 45,
    int threadCount = 2,
    String? checkpointSessionId,
    bool enableCheckpoint = true,
    bool Function()? isCancelled,
    void Function(double progress, String message)? progressCallback,
  }) async {
    if (document.isEmpty) return document;
    if (apiKeys.isEmpty) {
      throw StateError(
        'Chưa có Gemini API Key! Vui lòng vào Cài đặt để thêm Key.',
      );
    }

    final items = document.items;
    final sessionKey = checkpointSessionId ??
        TranslationCheckpointManager.generateSessionKey(
          document: document,
          targetLanguage: targetLanguage,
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
            restored++;
          }
        }
        if (restored > 0) {
          progressCallback?.call(
            0.05,
            'Đã khôi phục $restored/${items.length} câu từ Checkpoint!',
          );
          final remaining = items.where((it) =>
              it.translatedText.trim().isEmpty ||
              it.translatedText.trim() == it.originalText.trim());
          if (remaining.isEmpty) {
            progressCallback?.call(1.0, 'Đã hoàn tất toàn bộ phụ đề từ Checkpoint!');
            await TranslationCheckpointManager.clearCheckpoint(sessionKey);
            return document;
          }
        }
      }
    }

    final safeChunkSize = chunkSize.clamp(1, 100);
    final chunks = <List<SubtitleItem>>[];
    for (var i = 0; i < items.length; i += safeChunkSize) {
      chunks.add(items.sublist(i, math.min(i + safeChunkSize, items.length)));
    }
    final totalChunks = chunks.length;
    final systemPrompt = buildSystemPrompt(
      stylePreset,
      targetLanguage,
      customPrompt,
      genrePresetId: genrePresetId,
    );

    final workerCount = threadCount.clamp(1, 20).clamp(1, totalChunks);
    progressCallback?.call(
      0.05,
      workerCount > 1
          ? 'Đang khởi chạy $workerCount luồng Gemini dịch $totalChunks khối phụ đề...'
          : 'Đang chuẩn bị dịch $totalChunks khối phụ đề...',
    );

    var completed = 0;
    var nextChunk = 0;

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() == true) {
          throw StateError('Đã huỷ tác vụ');
        }
        final chunkIdx = nextChunk++;
        if (chunkIdx >= chunks.length) return;
        final chunkItems = chunks[chunkIdx];

        // Lọc các câu chưa có bản dịch trong chunk này
        final pendingInChunk = chunkItems.where((it) {
          final trans = it.translatedText.trim();
          final orig = it.originalText.trim();
          return trans.isEmpty || trans == orig;
        }).toList();

        if (pendingInChunk.isNotEmpty) {
          // Lấy sliding context (tối đa 4 câu trước batch này đã có bản dịch)
          final chunkStartIdx = chunkIdx * safeChunkSize;
          final contextItems = <SubtitleItem>[];
          for (var c = math.max(0, chunkStartIdx - 4); c < chunkStartIdx; c++) {
            final prevItem = items[c];
            if (prevItem.translatedText.trim().isNotEmpty &&
                prevItem.translatedText.trim() != prevItem.originalText.trim()) {
              contextItems.add(prevItem);
            }
          }

          final translatedMap = await _translateChunkWithRetry(
            pendingInChunk,
            systemPrompt,
            targetLanguage,
            contextItems: contextItems,
            isCancelled: isCancelled,
          );

          // Map theo ID trực tiếp vào cue gốc, không bao giờ dùng index/position
          for (final originalItem in pendingInChunk) {
            final trans = translatedMap[originalItem.id]?.trim() ?? '';
            originalItem.translatedText = trans.isNotEmpty
                ? trans
                : originalItem.originalText;
            originalItem.normalizeTranslation();
          }

          // LƯU CHECKPOINT NGAY SAU KHI DỊCH XONG BATCH
          if (enableCheckpoint) {
            final currentMap = <int, String>{};
            for (final it in items) {
              final tr = it.translatedText.trim();
              if (tr.isNotEmpty && tr != it.originalText.trim()) {
                currentMap[it.id] = tr;
              }
            }
            await TranslationCheckpointManager.saveCheckpoint(
              sessionKey: sessionKey,
              targetLanguage: targetLanguage,
              totalItems: items.length,
              translations: currentMap,
            );
          }
        }

        completed++;
        final pct = 0.05 + (completed / totalChunks) * 0.90;
        progressCallback?.call(
          pct,
          'Gemini đã dịch xong $completed/$totalChunks khối phụ đề...',
        );
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));

    // Dịch hoàn tất 100% -> Tự động dọn dẹp Checkpoint tạm
    if (enableCheckpoint) {
      await TranslationCheckpointManager.clearCheckpoint(sessionKey);
    }

    progressCallback?.call(1.0, 'Dịch thuật hoàn tất!');
    return document;
  }

  Future<Map<int, String>> translateItems({
    required Map<int, String> items,
    String stylePreset = 'Auto',
    String customPrompt = '',
    String? genrePresetId,
    String targetLanguage = 'Tiếng Việt',
    int chunkSize = 15,
    int threadCount = 2,
    void Function(double progress, String message)? progressCallback,
  }) async {
    final validItems = items.entries
        .where((entry) => entry.value.trim().isNotEmpty)
        .toList(growable: false);
    if (validItems.isEmpty) return const {};
    if (apiKeys.isEmpty) {
      throw StateError(
        'Chưa có Gemini API Key! Vui lòng vào Cài đặt để thêm Key.',
      );
    }

    final safeChunkSize = chunkSize.clamp(5, 20);
    final chunks = <List<MapEntry<int, String>>>[];
    for (var index = 0; index < validItems.length; index += safeChunkSize) {
      chunks.add(
        validItems.sublist(
          index,
          math.min(index + safeChunkSize, validItems.length),
        ),
      );
    }

    final systemPrompt = buildSystemPrompt(
      stylePreset,
      targetLanguage,
      customPrompt,
      isSrt: false,
      genrePresetId: genrePresetId,
    );
    final result = <int, String>{};
    var nextChunk = 0;
    var completed = 0;
    final workerCount = threadCount.clamp(1, 20).clamp(1, chunks.length);

    progressCallback?.call(
      0.05,
      workerCount > 1
          ? 'Đang chạy $workerCount luồng Gemini dịch ${chunks.length} nhóm câu lỗi...'
          : 'Đang chuẩn bị dịch ${validItems.length} câu lỗi...',
    );

    Future<void> worker() async {
      while (true) {
        final chunkIndex = nextChunk++;
        if (chunkIndex >= chunks.length) return;
        final chunk = chunks[chunkIndex];
        try {
          final translated = await _translateNumberedChunk(chunk, systemPrompt);
          result.addAll(translated);
          for (final entry in chunk) {
            if (result.containsKey(entry.key)) continue;
            try {
              result[entry.key] = await _translateSingleTextInternal(
                entry.value,
                systemPrompt,
              );
            } catch (_) {}
          }
        } catch (_) {
          for (final entry in chunk) {
            try {
              result[entry.key] = await _translateSingleTextInternal(
                entry.value,
                systemPrompt,
              );
            } catch (_) {}
          }
        }

        completed++;
        progressCallback?.call(
          0.05 + (completed / chunks.length) * 0.90,
          'Gemini đã dịch xong $completed/${chunks.length} nhóm '
          '(${result.length} câu thành công)...',
        );
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
    progressCallback?.call(
      1,
      'Dịch xong ${result.length}/${validItems.length} câu!',
    );
    return result;
  }

  Future<String> translateSingleText({
    required String text,
    String stylePreset = 'Auto',
    String customPrompt = '',
    String? genrePresetId,
    String targetLanguage = 'Tiếng Việt',
  }) async {
    if (text.trim().isEmpty) return text;
    if (apiKeys.isEmpty) {
      throw StateError(
        'Chưa có Gemini API Key! Vui lòng vào Cài đặt để thêm Key.',
      );
    }
    final systemPrompt = buildSystemPrompt(
      stylePreset,
      targetLanguage,
      customPrompt,
      isSrt: false,
      genrePresetId: genrePresetId,
    );
    return _translateSingleTextInternal(text, systemPrompt);
  }

  Future<Map<int, String>> _translateNumberedChunk(
    List<MapEntry<int, String>> items,
    String systemPrompt, {
    int maxRetries = 3,
  }) async {
    final prompt = StringBuffer()
      ..writeln(
        'Hãy dịch chính xác các câu thoại sau sang ngôn ngữ đích theo ID.',
      )
      ..writeln('QUY TẮC BẮT BUỘC:')
      ..writeln('1. Giữ nguyên [ID] ở đầu mỗi câu.')
      ..writeln('2. Không bỏ sót câu và không để bản dịch chỉ có dấu câu.')
      ..writeln('3. Mỗi câu đúng một dòng: [ID]: <bản dịch>.')
      ..writeln()
      ..writeln('DANH SÁCH CÂU CẦN DỊCH:');
    for (final entry in items) {
      prompt.writeln('[${entry.key}]: ${entry.value.trim()}');
    }

    final linePattern = RegExp(
      r'^[ \t\-*•]*(?:\*\*)?(?:\[|#)?(\d+)(?:\]|\.|:|\))?(?:\*\*)?[:\s\-–—]+(.+)$',
    );
    Object? lastError;
    final attempts = math.max(maxRetries, apiKeys.length);
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        final response = await callGeminiRestApi(
          prompt.toString(),
          systemPrompt,
          getNextApiKey(),
        );
        final translated = <int, String>{};
        for (final line in response.split(RegExp(r'\r?\n'))) {
          final trimmed = line.trim();
          if (trimmed.startsWith('```')) continue;
          final match = linePattern.firstMatch(trimmed);
          if (match == null) continue;
          final id = int.tryParse(match.group(1) ?? '');
          var text = (match.group(2) ?? '').trim();
          if (text.startsWith('**') && text.endsWith('**')) {
            text = text.substring(2, text.length - 2).trim();
          }
          text = text.replaceFirst(RegExp("^[\"']"), '');
          text = text.replaceFirst(RegExp("[\"']\$"), '').trim();
          if (id != null && text.isNotEmpty) translated[id] = text;
        }
        if (translated.isNotEmpty) return translated;
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? StateError('Dịch numbered chunk thất bại');
  }

  /// Tạo payload JSON nhỏ gọn, tiết kiệm token tối đa (chỉ gửi id, duration_ms, text)
  static String buildBatchPayload({
    required List<SubtitleItem> items,
    List<SubtitleItem>? contextItems,
  }) {
    final contextList = <Map<String, String>>[];
    if (contextItems != null && contextItems.isNotEmpty) {
      for (final ctx in contextItems) {
        final trans = ctx.translatedText.trim();
        final orig = ctx.originalText.trim();
        if (trans.isNotEmpty && trans != orig) {
          contextList.add({
            'original': orig,
            'translation': trans,
          });
        }
      }
    }

    final itemList = items.map((it) => {
      'id': it.id,
      'duration_ms': it.durationMs,
      'text': it.originalText.trim(),
    }).toList();

    return jsonEncode({
      if (contextList.isNotEmpty) 'context': contextList,
      'items': itemList,
    });
  }

  /// Phân tích kết quả dịch từ JSON có cấu trúc (hoặc fallback SRT) và map theo ID
  static Map<int, String> parseBatchResponse(
    String rawResponse,
    List<SubtitleItem> expectedItems,
  ) {
    final expectedIds = expectedItems.map((e) => e.id).toSet();
    final results = <int, String>{};

    if (rawResponse.trim().isEmpty) return results;

    // 1. Thử phân tích theo JSON trước
    try {
      var text = rawResponse.trim();
      if (text.contains('```')) {
        final match = RegExp(r'```(?:json)?\s*([\s\S]*?)\s*```').firstMatch(text);
        if (match != null) {
          text = match.group(1)?.trim() ?? text;
        }
      }

      final firstBrace = text.indexOf('{');
      final lastBrace = text.lastIndexOf('}');
      if (firstBrace != -1 && lastBrace > firstBrace) {
        text = text.substring(firstBrace, lastBrace + 1);
      }

      final decoded = jsonDecode(text);
      List<dynamic>? itemsList;
      if (decoded is Map<String, dynamic>) {
        if (decoded['items'] is List) {
          itemsList = decoded['items'] as List<dynamic>;
        }
      } else if (decoded is List<dynamic>) {
        itemsList = decoded;
      }

      if (itemsList != null) {
        for (final entry in itemsList) {
          if (entry is! Map) continue;
          final rawId = entry['id'];
          final id = rawId is int ? rawId : int.tryParse(rawId?.toString() ?? '');
          if (id == null || !expectedIds.contains(id)) continue;

          final trans = entry['translation']?.toString().trim() ?? '';
          if (trans.isEmpty) continue;

          // Chống duplicate: lưu bản dịch đầu tiên không rỗng
          if (!results.containsKey(id)) {
            results[id] = trans;
          }
        }
      }
    } catch (_) {}

    if (results.isNotEmpty) return results;

    // 2. Fallback sang SRT parser nếu response là SRT (tương thích ngược với test cũ hoặc model cũ)
    try {
      final parsedItems = SubtitleDocument.parseSrt(rawResponse).items;
      if (parsedItems.isNotEmpty) {
        final usedParsedIndices = <int>{};

        // Khớp theo ID cục bộ (1..N) hoặc ID thực tế
        for (var idx = 0; idx < expectedItems.length; idx++) {
          final expectedItem = expectedItems[idx];
          final localId = idx + 1;
          for (var p = 0; p < parsedItems.length; p++) {
            if (!usedParsedIndices.contains(p) &&
                (parsedItems[p].id == expectedItem.id || parsedItems[p].id == localId)) {
              usedParsedIndices.add(p);
              final trans = parsedItems[p].originalText.trim();
              if (trans.isNotEmpty) results[expectedItem.id] = trans;
              break;
            }
          }
        }

        // Khớp theo Timecode
        for (var idx = 0; idx < expectedItems.length; idx++) {
          final expectedItem = expectedItems[idx];
          if (results.containsKey(expectedItem.id)) continue;
          final expectedTc = _normalizeTimecode(expectedItem.formatSrtTimecode());
          for (var p = 0; p < parsedItems.length; p++) {
            if (!usedParsedIndices.contains(p) &&
                _normalizeTimecode(parsedItems[p].formatSrtTimecode()) == expectedTc) {
              usedParsedIndices.add(p);
              final trans = parsedItems[p].originalText.trim();
              if (trans.isNotEmpty) results[expectedItem.id] = trans;
              break;
            }
          }
        }

        // Ghép tuần tự các câu còn lại
        var unused = 0;
        for (var idx = 0; idx < expectedItems.length; idx++) {
          final expectedItem = expectedItems[idx];
          if (results.containsKey(expectedItem.id)) continue;
          while (unused < parsedItems.length && usedParsedIndices.contains(unused)) {
            unused++;
          }
          if (unused < parsedItems.length) {
            usedParsedIndices.add(unused);
            final trans = parsedItems[unused].originalText.trim();
            if (trans.isNotEmpty) results[expectedItem.id] = trans;
            unused++;
          }
        }
      }
    } catch (_) {}

    return results;
  }

  Future<Map<int, String>> _translateChunkWithRetry(
    List<SubtitleItem> items,
    String systemPrompt,
    String targetLanguage, {
    List<SubtitleItem>? contextItems,
    int maxRetries = 3,
    bool Function()? isCancelled,
  }) async {
    if (items.isEmpty) return const {};

    final expectedIds = items.map((e) => e.id).toSet();
    final collectedResults = <int, String>{};

    var currentItemsToTranslate = List<SubtitleItem>.from(items);
    final attempts = math.max(maxRetries, apiKeys.length);

    for (var attempt = 0; attempt < attempts; attempt++) {
      if (isCancelled?.call() == true) throw StateError('Đã huỷ tác vụ');
      if (currentItemsToTranslate.isEmpty) break;

      final key = getNextApiKey();
      final payload = buildBatchPayload(
        items: currentItemsToTranslate,
        contextItems: contextItems,
      );

      try {
        final rawResponse = await callGeminiRestApi(
          payload,
          systemPrompt,
          key,
          requestJson: true,
        );

        final parsed = parseBatchResponse(rawResponse, currentItemsToTranslate);
        collectedResults.addAll(parsed);

        // Tìm danh sách ID còn thiếu sau lượt gọi này
        final missingIds = expectedIds
            .where((id) => !collectedResults.containsKey(id))
            .toSet();

        if (missingIds.isEmpty) {
          // Đã đủ 100% ID
          break;
        }

        // Nếu chỉ thiếu đúng 1 ID: dịch đơn lẻ để cứu ngay câu đó với độ ưu tiên cao nhất
        if (missingIds.length == 1) {
          final missingItem = items.firstWhere((it) => missingIds.contains(it.id));
          try {
            final single = await _translateSingleTextInternal(
              missingItem.originalText,
              systemPrompt,
              isCancelled: isCancelled,
            );
            if (_containsLetterOrNumber(single)) {
              collectedResults[missingItem.id] = single;
              break;
            }
          } catch (_) {}
        }

        // CHỈ RETRY CÁC ID BỊ THIẾU
        currentItemsToTranslate = items
            .where((it) => missingIds.contains(it.id))
            .toList();

        // Exponential backoff
        await Future.delayed(Duration(milliseconds: 150 * (attempt + 1)));
      } catch (_) {
        await Future.delayed(Duration(milliseconds: 250 * (attempt + 1)));
      }
    }

    // Tầng cứu câu: Nếu câu nào bị rỗng hoặc chỉ có dấu câu, dịch đơn lẻ để bảo đảm chất lượng
    for (final item in items) {
      final existing = collectedResults[item.id]?.trim() ?? '';
      final original = item.originalText.trim();
      final origHasText = _containsLetterOrNumber(original);
      final transHasText = _containsLetterOrNumber(existing);

      if (origHasText && !transHasText) {
        try {
          final single = await _translateSingleTextInternal(
            original,
            systemPrompt,
            isCancelled: isCancelled,
          );
          collectedResults[item.id] = _containsLetterOrNumber(single)
              ? single
              : original;
        } catch (_) {
          collectedResults[item.id] = original;
        }
      } else if (existing.isEmpty) {
        // Fallback an toàn về originalText, tuyệt đối không làm mất ID hay lệch timing
        collectedResults[item.id] = original;
      }
    }

    return collectedResults;
  }

  Future<String> _translateSingleTextInternal(
    String text,
    String systemPrompt, {
    bool Function()? isCancelled,
  }) async {
    final prompt =
        'Hãy dịch câu thoại sau đây sang ngôn ngữ đích. Chỉ trả về duy nhất '
        'nội dung bản dịch, không giải thích; nếu dịch sang tiếng Việt, phiên âm '
        'toàn bộ tên riêng tiếng Trung sang Hán Việt:\n$text';
    final attempts = math.max(3, apiKeys.length);
    Object? lastError;

    for (var attempt = 0; attempt < attempts; attempt++) {
      if (isCancelled?.call() == true) {
        throw StateError('Đã huỷ tác vụ');
      }
      final key = getNextApiKey();
      try {
        final response = (await callGeminiRestApi(
          prompt,
          systemPrompt,
          key,
          requestJson: false,
        )).trim();
        final cleaned = response
            .replaceFirst(RegExp(r'^\[\d+\][\s:\-]+'), '')
            .trim();
        if (cleaned.isNotEmpty) return cleaned;
      } catch (error) {
        lastError = error;
      }
    }

    throw Exception('Dịch câu thất bại: ${_readableError(lastError)}');
  }

  Future<String> callGeminiRestApi(
    String userPrompt,
    String systemPrompt,
    String apiKey, {
    String? overrideModelId,
    bool requestJson = false,
  }) async {
    final effectiveModel = AiModelRegistry.normalizeModelId(
      overrideModelId ?? modelId,
    );
    final isGemma = AiModelRegistry.isGemmaModel(effectiveModel);
    final url =
        'https://generativelanguage.googleapis.com/v1beta/models/'
        '$effectiveModel:generateContent?key=$apiKey';

    Map<String, dynamic> buildBody({
      required bool withSchema,
      required bool withMimeType,
      required bool withThinking,
      required bool foldSystemInstruction,
    }) {
      final genConfig = <String, dynamic>{
        'temperature': 0.2,
        'maxOutputTokens': 32768,
      };
      if (withThinking) {
        genConfig['thinkingConfig'] = const {
          'thinkingLevel': 'high',
          'includeThoughts': false,
        };
      }
      if (withMimeType) {
        genConfig['responseMimeType'] = 'application/json';
      }
      if (withSchema) {
        genConfig['responseSchema'] = {
          'type': 'OBJECT',
          'properties': {
            'items': {
              'type': 'ARRAY',
              'items': {
                'type': 'OBJECT',
                'properties': {
                  'id': {'type': 'INTEGER'},
                  'translation': {
                    'type': 'STRING',
                    'description':
                        'Bản dịch hoàn chỉnh 100% ngôn ngữ đích, tuyệt đối không lẫn chữ Hán',
                  },
                },
                'required': ['id', 'translation'],
              },
            },
          },
          'required': ['items'],
        };
      }

      final cleanSystem = systemPrompt.trim();
      final combinedUserPrompt = (foldSystemInstruction && cleanSystem.isNotEmpty)
          ? '$cleanSystem\n\n$userPrompt'
          : userPrompt;

      return <String, dynamic>{
        'contents': [
          {
            'role': 'user',
            'parts': [
              {'text': combinedUserPrompt},
            ],
          },
        ],
        if (!foldSystemInstruction && cleanSystem.isNotEmpty)
          'systemInstruction': {
            'parts': [
              {'text': cleanSystem},
            ],
          },
        'generationConfig': genConfig,
        'safetySettings': [
          {'category': 'HARM_CATEGORY_HARASSMENT', 'threshold': 'BLOCK_NONE'},
          {'category': 'HARM_CATEGORY_HATE_SPEECH', 'threshold': 'BLOCK_NONE'},
          {'category': 'HARM_CATEGORY_SEXUALLY_EXPLICIT', 'threshold': 'BLOCK_NONE'},
          {'category': 'HARM_CATEGORY_DANGEROUS_CONTENT', 'threshold': 'BLOCK_NONE'},
        ],
      };
    }

    Future<String> send(Map<String, dynamic> body) async {
      final response = await dio.post<Map<String, dynamic>>(
        url,
        data: body,
        options: Options(headers: {'Content-Type': 'application/json'}),
      );

      final data = response.data;
      if (data == null) {
        throw const FormatException('Phản hồi trống từ Gemini.');
      }

      final candidates = data['candidates'];
      if (candidates is! List || candidates.isEmpty) {
        final blockReason = data['promptFeedback'] is Map
            ? (data['promptFeedback'] as Map)['blockReason']
            : null;
        throw FormatException(
          blockReason == null
              ? 'Gemini không trả về candidates.'
              : 'Gemini đã chặn prompt: $blockReason.',
        );
      }

      final firstCandidate = candidates.first;
      final content = firstCandidate is Map ? firstCandidate['content'] : null;
      final parts = content is Map ? content['parts'] : null;
      final answerText = parts is List
          ? parts
                .whereType<Map>()
                .where((part) => part['thought'] != true)
                .map((part) => part['text'])
                .whereType<String>()
                .join()
                .trim()
          : '';
      final text = answerText.isNotEmpty
          ? answerText
          : (parts is List
                ? parts
                      .whereType<Map>()
                      .map((part) => part['text'])
                      .whereType<String>()
                      .join()
                      .trim()
                : '');

      if (text.isEmpty) {
        final finishReason = firstCandidate is Map
            ? firstCandidate['finishReason']
            : null;
        throw FormatException(
          finishReason == null
              ? 'Gemini không trả về nội dung hợp lệ.'
              : 'Gemini không trả về text (finishReason: $finishReason).',
        );
      }
      return text;
    }

    try {
      // Gemma 4 qua generateContent không dùng responseSchema/responseMimeType, thinkingConfig hay systemInstruction riêng.
      return await send(
        buildBody(
          withSchema: requestJson && !isGemma,
          withMimeType: requestJson && !isGemma,
          withThinking: !isGemma,
          foldSystemInstruction: isGemma,
        ),
      );
    } on DioException catch (error) {
      if (error.response?.statusCode == 400) {
        if (!isGemma) {
          // Thử bỏ thinkingConfig nếu model tùy chỉnh cũ chưa hỗ trợ thinkingLevel
          try {
            return await send(
              buildBody(
                withSchema: requestJson,
                withMimeType: requestJson,
                withThinking: false,
                foldSystemInstruction: false,
              ),
            );
          } catch (_) {}
        }
        if (requestJson && !isGemma) {
          // Thử bỏ responseSchema nếu model mới chỉ hỗ trợ responseMimeType
          try {
            return await send(
              buildBody(
                withSchema: false,
                withMimeType: true,
                withThinking: false,
                foldSystemInstruction: false,
              ),
            );
          } catch (_) {}
        }
        // Fallback tối giản nhất (tương thích model Gemma hoặc model mới chưa mở JSON mode / systemInstruction)
        try {
          return await send(
            buildBody(
              withSchema: false,
              withMimeType: false,
              withThinking: false,
              foldSystemInstruction: true,
            ),
          );
        } catch (_) {}
      }

      final status = error.response?.statusCode;
      final responseData = error.response?.data;
      final detail = responseData ?? error.message;
      throw Exception(
        'Gemini API lỗi${status == null ? '' : ' HTTP $status'}: $detail',
      );
    }
  }

  static String buildUnifiedSystemPrompt(
    String stylePreset,
    String targetLanguage,
    String customPrompt, {
    bool isSrt = true,
    String? genrePresetId,
  }) {
    final resolvedLang = HongguoPromptPresets.normalizeTargetLanguage(
      targetLanguage,
    );
    final normalizedGenre =
        (genrePresetId != null && genrePresetId.trim().isNotEmpty)
        ? HongguoPromptPresets.byId(genrePresetId)
        : null;
    final cleanedCustom = HongguoPromptPresets.extractCustomPromptNotes(
      customPrompt,
      stripCurrentDefault: normalizedGenre != null,
    );

    final styleLines = <String>[
      if (normalizedGenre != null)
        'THỂ LOẠI & XƯNG HÔ: ${normalizedGenre.promptRules}'
      else if (cleanedCustom.isEmpty)
        'PHONG CÁCH: Tự nhận diện thể loại để dịch tự nhiên, sát ngữ cảnh và khớp nhịp thoại.',
      if (cleanedCustom.isNotEmpty)
        'GHI CHÚ RIÊNG TỪ NGƯỜI DÙNG: $cleanedCustom',
    ];

    final languageRule = HongguoPromptPresets.isChineseLanguage(resolvedLang)
        ? '1. Ngôn ngữ bản dịch: $resolvedLang, diễn đạt chuẩn xác và tự nhiên.'
        : '1. NGÔN NGỮ 100% $resolvedLang: ${isSrt ? 'Trường "translation"' : 'Bản dịch'} TUYỆT ĐỐI KHÔNG được để lẫn bất kỳ chữ Hán (tiếng Trung) nào, kể cả 1 ký tự. Không dịch nửa vời; toàn bộ họ tên nhân vật, biệt danh, chức danh, địa danh, chiêu thức và thuật ngữ tiếng Trung phải chuyển sang âm Hán-Việt chuẩn hoặc dịch hoàn toàn sang $resolvedLang (ví dụ: 余昭昭 -> Dư Chiêu Chiêu, 顾总 -> Cố tổng, 陆爷 -> Lục gia).';

    final rulesBlock = isSrt
        ? '''
QUY TẮC BẮT BUỘC:
$languageRule
2. Văn phong tự nhiên, ngắn gọn, dứt khoát, giữ nhất quán ngôi xưng hô xuyên suốt; dựa vào duration_ms (mili-giây) để khớp nhịp đọc phụ đề lẫn lồng tiếng.
3. BẢO TOÀN 100% CẤU TRÚC SRT VÀ ID: Mỗi input ID trong "items" phải có đúng 1 bản dịch tương ứng trong output; KHÔNG bỏ qua bất kỳ khối nào, tuyệt đối không thêm, xóa, gộp (merge), tách (split) hoặc đổi số ID.
4. "context" (nếu có) CHỈ dùng để tham khảo ngữ cảnh và xưng hô; TUYỆT ĐỐI KHÔNG dịch lại và không đưa vào mảng output "items".
5. TUYỆT ĐỐI KHÔNG thay lời thoại bằng dấu chấm, dấu hỏi hay dấu ba chấm; câu ngắn và thán từ vẫn bắt buộc dịch đầy đủ sang $resolvedLang.
6. Chỉ xuất JSON hợp lệ đúng schema {"items": [{"id": ..., "translation": "..."}]}; không xuất timestamp, timecode, markdown hay giải thích ngoài JSON.
'''
        : '''
QUY TẮC BẮT BUỘC:
$languageRule
2. Văn phong tự nhiên, ngắn gọn, dứt khoát, giữ nhất quán ngôi xưng hô.
3. Chỉ trả về đúng nội dung bản dịch $resolvedLang theo định dạng yêu cầu ở prompt đầu vào, không thêm giải thích hay markdown.
4. Không bỏ sót câu, không thay lời thoại bằng dấu chấm, dấu hỏi hay dấu ba chấm; câu ngắn và thán từ vẫn phải dịch đầy đủ.
''';

    return '''
Bạn là chuyên gia biên dịch phụ đề phim chuyên nghiệp sang $resolvedLang.
Toàn bộ nội dung là kịch bản phim hư cấu (fictional creative drama): dịch trung thực, tự nhiên, trọn vẹn mọi lời thoại (kể cả phân đoạn kịch tính hay tình cảm); tuyệt đối không tự ý cắt bỏ, né tránh làm mất ý hoặc thay câu thoại bằng dấu chấm.

${styleLines.join('\n')}

${rulesBlock.trim()}
'''.trim();
  }

  String buildSystemPrompt(
    String stylePreset,
    String targetLanguage,
    String customPrompt, {
    bool isSrt = true,
    String? genrePresetId,
  }) => buildUnifiedSystemPrompt(
    stylePreset,
    targetLanguage,
    customPrompt,
    isSrt: isSrt,
    genrePresetId: genrePresetId,
  );

  static String _normalizeTimecode(String value) =>
      value.replaceAll(' ', '').replaceAll('.', ',');

  static bool _containsLetterOrNumber(String value) =>
      RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(value);

  static String _readableError(Object? error) {
    if (error == null) return 'Không nhận được phản hồi hợp lệ từ Gemini.';
    return error.toString().replaceFirst(
      RegExp(r'^(Exception|FormatException):\s*'),
      '',
    );
  }
}
