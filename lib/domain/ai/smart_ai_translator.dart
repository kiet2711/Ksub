import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:ksub/data/api/gemini_translator.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/domain/ai/ai_model_registry.dart';
import 'package:ksub/domain/ai/hongguo_prompt_presets.dart';
import 'package:ksub/domain/ai/translation_checkpoint_manager.dart';

/// Mục tiêu điều phối gồm: Nhà cung cấp, API Key và Model ID
class TranslationTarget {
  final AiProvider provider;
  final String apiKey;
  final String modelId;

  const TranslationTarget({
    required this.provider,
    required this.apiKey,
    required this.modelId,
  });

  String get id => '${provider.name}:$apiKey:$modelId';

  @override
  String toString() =>
      '[$provider | $modelId | ${apiKey.length > 8 ? "${apiKey.substring(0, 4)}...${apiKey.substring(apiKey.length - 4)}" : apiKey}]';
}

/// Bộ điều phối xoay API & Model Gemini đa tầng thông minh (Smart AI Translator)
///
/// Các tầng bảo vệ & tối ưu:
/// - Tầng 1: Đổi model fallback trên CÙNG 1 API Key khi gặp lỗi 429 Quota
///   (Ví dụ: Gemini 3.1 Flash-Lite ➔ Gemini 3.5 Flash-Lite).
/// - Tầng 2: Xoay vòng giữa các API Key Gemini khi model trên Key đó cạn Quota.
/// - Tầng 3: Cân bằng tải song song đa model (Dual-model load balancing) khi chạy nhiều luồng.
class SmartAiTranslator {
  final List<String> geminiKeys;
  final String initialModelId;
  final bool enableSmartModelFallback;
  final bool enableDualModelBalancing;
  final Dio _dio;

  late final GeminiTranslator _geminiTranslator;

  // Quản lý trạng thái Quota, Key Dead và quá tải cụm Server/Model (503)
  final Set<String> _deadKeys = {};
  final Map<String, DateTime> _cooldowns = {};
  final Map<String, DateTime> _modelServerCooldowns = {};

  SmartAiTranslator({
    List<String>? geminiKeys,
    String? initialModelId,
    this.enableSmartModelFallback = true,
    this.enableDualModelBalancing = true,
    Dio? dio,
  }) : geminiKeys = (geminiKeys ?? const [])
           .map((k) => k.trim())
           .where((k) => k.isNotEmpty)
           .toList(),
       initialModelId = (initialModelId ?? 'gemini-3.5-flash-lite').trim(),
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 20),
               receiveTimeout: const Duration(seconds: 120),
               sendTimeout: const Duration(seconds: 25),
             ),
           ) {
    _geminiTranslator = GeminiTranslator(
      apiKeys: this.geminiKeys.isNotEmpty ? this.geminiKeys : ['dummy'],
      modelId: AiModelRegistry.isGeminiFamily(this.initialModelId)
          ? AiModelRegistry.normalizeModelId(this.initialModelId)
          : 'gemini-3.5-flash-lite',
      dio: _dio,
    );
  }

  /// Danh sách các model fallback theo thứ tự ưu tiên cho Gemini.
  List<String> getCandidateModels(AiProvider provider, String requestedModel) {
    final normalizedRequested = AiModelRegistry.normalizeModelId(
      requestedModel,
    );
    if (provider != AiProvider.gemini) {
      return [normalizedRequested];
    }

    final defaultList = [
      'gemini-3.5-flash-lite',
      'gemini-3.1-flash-lite',
      ...AiModelRegistry.allGeminiModels
          .map((m) => m.id)
          .where(
            (id) =>
                id != 'gemini-3.5-flash-lite' &&
                id != 'gemini-3.1-flash-lite',
          ),
    ];
    if (!AiModelRegistry.isGeminiFamily(normalizedRequested)) {
      return defaultList;
    }
    return [
      normalizedRequested,
      ...defaultList.where((m) => m != normalizedRequested),
    ];
  }

  /// Kiểm tra xem một Target có sẵn sàng sử dụng (không Dead, không Cooldown Key/Model/Server)
  bool isTargetAvailable(TranslationTarget target) {
    if (_deadKeys.contains(target.apiKey)) return false;
    final now = DateTime.now();

    final modelKey = '${target.provider.name}:${target.modelId}';
    final modelExp = _modelServerCooldowns[modelKey];
    if (modelExp != null) {
      if (now.isBefore(modelExp)) {
        return false;
      } else {
        _modelServerCooldowns.remove(modelKey);
      }
    }

    final exp = _cooldowns[target.id];
    if (exp != null) {
      if (now.isBefore(exp)) {
        return false;
      } else {
        _cooldowns.remove(target.id);
      }
    }
    return true;
  }

  void _markModelServerOverload(
    TranslationTarget target, {
    Duration duration = const Duration(seconds: 45),
  }) {
    final modelKey = '${target.provider.name}:${target.modelId}';
    _modelServerCooldowns[modelKey] = DateTime.now().add(duration);
  }

  void markCooldown(
    TranslationTarget target, {
    Duration duration = const Duration(seconds: 60),
  }) {
    _cooldowns[target.id] = DateTime.now().add(duration);
  }

  void markDeadKey(String key) {
    _deadKeys.add(key);
  }

  /// Phân biệt lỗi Rate Limit (429 / Quota)
  static bool isRateLimitError(Object error) {
    if (error is DioException) {
      if (error.response?.statusCode == 429) return true;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('429') ||
        msg.contains('resource_exhausted') ||
        msg.contains('rate_limit') ||
        msg.contains('quota');
  }

  /// Phân biệt lỗi Key Chết vĩnh viễn (400 Invalid Key, 401 Unauthorized, 403 Forbidden)
  static bool isDeadKeyError(Object error) {
    if (error is DioException) {
      final code = error.response?.statusCode;
      if (code == 401 || code == 403) return true;
      if (code == 400) {
        final data = error.response?.data?.toString().toLowerCase() ?? '';
        if (data.contains('api_key_invalid') ||
            data.contains('invalid_argument')) {
          return true;
        }
      }
      return false;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('api_key_invalid') ||
        msg.contains('invalid_api_key') ||
        msg.contains('permission_denied') ||
        msg.contains('http 401') ||
        msg.contains('http 403');
  }

  /// Phân biệt lỗi Model không tồn tại / chưa mở quyền truy cập (HTTP 404)
  static bool isModelNotFoundError(Object error) {
    if (error is DioException && error.response?.statusCode == 404) {
      return true;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('http 404') || msg.contains('not found for api version');
  }

  /// Phân biệt lỗi máy chủ tạm thời / timeout nghẽn ban đêm (500, 502, 503, 504, Timeout)
  static bool isServerUnavailableError(Object error) {
    if (error is DioException) {
      final code = error.response?.statusCode;
      if (code == 500 || code == 502 || code == 503 || code == 504) return true;
      if (error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        return true;
      }
    }
    // Lưu ý: GeminiTranslator bọc DioException thành Exception('... HTTP 5xx: ...')
    // nên cần bắt đủ cả mã HTTP 5xx lẫn thông điệp timeout thực tế của Dio.
    final msg = error.toString().toLowerCase();
    return msg.contains('503') ||
        msg.contains('http 500') ||
        msg.contains('http 502') ||
        msg.contains('http 504') ||
        msg.contains('service unavailable') ||
        msg.contains('overloaded') ||
        msg.contains('bad gateway') ||
        msg.contains('gateway timeout') ||
        msg.contains('internal error') ||
        msg.contains('receive timeout') ||
        msg.contains('connection timeout') ||
        msg.contains('took longer than') ||
        msg.contains('timed out') ||
        msg.contains('server error');
  }

  /// Dịch phụ đề toàn diện cho [SubtitleDocument] với cơ chế xoay đa tầng thông minh
  Future<SubtitleDocument> translateSubtitles({
    required SubtitleDocument document,
    String stylePreset = 'Auto',
    String customPrompt = '',
    String? genrePresetId,
    String targetLanguage = 'vi-VN',
    int chunkSize = 45,
    int threadCount = 3,
    String? checkpointSessionId,
    bool enableCheckpoint = true,
    bool Function()? isCancelled,
    void Function(double progress, String message)? progressCallback,
  }) async {
    if (document.isEmpty) return document;

    if (geminiKeys.isEmpty) {
      throw StateError(
        'Chưa có Gemini API Key nào được cấu hình! Vui lòng vào Cài đặt để thêm Gemini Key.',
      );
    }

    final items = document.items;
    final sessionKey =
        checkpointSessionId ??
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
          // Nếu tất cả các câu đã được dịch hoàn tất từ checkpoint
          final remaining = items.where(
            (it) =>
                it.translatedText.trim().isEmpty ||
                it.translatedText.trim() == it.originalText.trim(),
          );
          if (remaining.isEmpty) {
            progressCallback?.call(
              1.0,
              'Đã hoàn tất toàn bộ phụ đề từ Checkpoint!',
            );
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

    final workerCount = threadCount.clamp(1, 20).clamp(1, totalChunks);
    progressCallback?.call(
      0.05,
      'Khởi chạy $workerCount luồng AI thông minh dịch $totalChunks khối phụ đề...',
    );

    var completed = 0;
    var nextChunk = 0;

    Future<void> worker(int workerId) async {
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
                prevItem.translatedText.trim() !=
                    prevItem.originalText.trim()) {
              contextItems.add(prevItem);
            }
          }

          final translatedMap = await _translateChunkWithSmartRotation(
            items: pendingInChunk,
            contextItems: contextItems,
            stylePreset: stylePreset,
            customPrompt: customPrompt,
            genrePresetId: genrePresetId,
            targetLanguage: targetLanguage,
            workerId: workerId,
            isCancelled: isCancelled,
            progressCallback: progressCallback,
          );

          // GHÉP THEO ID ĐỘC LẬP - KHÔNG DÙNG POSITION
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
          'Đã dịch xong $completed/$totalChunks khối phụ đề...',
        );
      }
    }

    await Future.wait(List.generate(workerCount, (id) => worker(id)));

    // Dịch hoàn tất 100% -> Tự động dọn dẹp Checkpoint tạm
    if (enableCheckpoint) {
      await TranslationCheckpointManager.clearCheckpoint(sessionKey);
    }

    progressCallback?.call(1.0, 'Dịch thuật hoàn tất!');
    return document;
  }

  /// Dịch danh sách các câu đơn lẻ có ID (dành cho bảng sửa lỗi TTS hoặc các câu lỗi)
  Future<Map<int, String>> translateItems({
    required Map<int, String> items,
    String stylePreset = 'Auto',
    String customPrompt = '',
    String? genrePresetId,
    String targetLanguage = 'vi-VN',
    int chunkSize = 15,
    int threadCount = 2,
    bool Function()? isCancelled,
    void Function(double progress, String message)? progressCallback,
  }) async {
    if (items.isEmpty) return const {};

    final subItems = items.entries
        .map(
          (e) => SubtitleItem(
            id: e.key,
            startMs: 0,
            endMs: 1000,
            originalText: e.value,
          ),
        )
        .toList();
    final doc = SubtitleDocument(subItems);

    final translatedDoc = await translateSubtitles(
      document: doc,
      stylePreset: stylePreset,
      customPrompt: customPrompt,
      genrePresetId: genrePresetId,
      targetLanguage: targetLanguage,
      chunkSize: chunkSize,
      threadCount: threadCount,
      isCancelled: isCancelled,
      progressCallback: progressCallback,
    );

    final result = <int, String>{};
    for (final item in translatedDoc.items) {
      result[item.id] = item.translatedText;
    }
    return result;
  }

  /// Dịch một câu đơn lẻ với cơ chế xoay thông minh
  Future<String> translateSingleText({
    required String text,
    String stylePreset = 'Auto',
    String customPrompt = '',
    String? genrePresetId,
    String targetLanguage = 'vi-VN',
    bool Function()? isCancelled,
  }) async {
    if (text.trim().isEmpty) return text;
    final interjection = resolveInterjection(text);
    if (interjection != null) return interjection;

    final doc = SubtitleDocument([
      SubtitleItem(id: 1, startMs: 0, endMs: 1000, originalText: text),
    ]);

    final translatedDoc = await translateSubtitles(
      document: doc,
      stylePreset: stylePreset,
      customPrompt: customPrompt,
      genrePresetId: genrePresetId,
      targetLanguage: targetLanguage,
      chunkSize: 1,
      threadCount: 1,
      isCancelled: isCancelled,
    );

    final translated = translatedDoc.items.first.translatedText.trim();
    if (translated.isNotEmpty && containsLetterOrNumber(translated)) {
      return translated;
    }
    return text;
  }

  /// Thực hiện dịch 1 chunk có xoay model trên cùng key và xoay key Gemini
  Future<Map<int, String>> _translateChunkWithSmartRotation({
    required List<SubtitleItem> items,
    List<SubtitleItem>? contextItems,
    required String stylePreset,
    required String customPrompt,
    String? genrePresetId,
    required String targetLanguage,
    required int workerId,
    bool Function()? isCancelled,
    void Function(double progress, String message)? progressCallback,
  }) async {
    final resolvedMap = <int, String>{};
    var pendingItems = List<SubtitleItem>.from(items);
    Object? lastError;

    // Vòng lặp tối đa 3 chu kỳ tổng để đợi hồi phục cooldown nếu tất cả tạm thời bị 429 hoặc 503
    for (var cycle = 0; cycle < 3; cycle++) {
      if (isCancelled?.call() == true) throw StateError('Đã huỷ tác vụ');
      const provider = AiProvider.gemini;
      final candidateModels = getCandidateModels(provider, initialModelId);

      // Duyệt qua các Key (bắt đầu theo workerId để cân bằng tải)
      final keyCount = geminiKeys.length;
      for (var kIdx = 0; kIdx < keyCount; kIdx++) {
        final currentKey = geminiKeys[(workerId + kIdx) % keyCount];
        if (_deadKeys.contains(currentKey)) continue;

        // Duyệt qua các Model trên cùng Key đó.
        // Khi bật DualModelBalancing: cân bằng trong nhóm model cùng họ/tương đương
        // (Gemini Flash <-> Flash, Gemma 4 <-> Gemma 4) để giữ chất lượng đồng đều,
        // các model còn lại vẫn xếp sau làm dự phòng khi gặp 429/503/404.
        final orderedModels = <String>[];
        if (enableDualModelBalancing && candidateModels.length >= 2) {
          final primaryGroup = _balancingPoolFor(provider, candidateModels);
          final primaryIdx = workerId % primaryGroup.length;
          final picked = primaryGroup[primaryIdx];
          orderedModels.add(picked);
          if (enableSmartModelFallback) {
            orderedModels.addAll(
              candidateModels.where((m) => m != picked),
            );
          }
        } else {
          orderedModels.add(candidateModels.first);
          if (enableSmartModelFallback) {
            orderedModels.addAll(candidateModels.skip(1));
          }
        }

        for (final model in orderedModels) {
          if (isCancelled?.call() == true) throw StateError('Đã huỷ tác vụ');

          final target = TranslationTarget(
            provider: provider,
            apiKey: currentKey,
            modelId: model,
          );

          if (!isTargetAvailable(target)) continue;

          try {
            // CHỈ GỬI CÁC CÂU CHƯA ĐƯỢC DỊCH THÀNH CÔNG (MISSING IDS RETRY)
            final rawResponse = await _executeRawApiCall(
              target: target,
              items: pendingItems,
              contextItems: contextItems,
              stylePreset: stylePreset,
              customPrompt: customPrompt,
              genrePresetId: genrePresetId,
              targetLanguage: targetLanguage,
            );

            final parsedResults = _parseAndAlignResponse(
              rawResponse: rawResponse,
              items: pendingItems,
            );

            for (final entry in parsedResults.entries) {
              if (entry.value.trim().isNotEmpty) {
                resolvedMap[entry.key] = entry.value.trim();
              }
            }

            // Cập nhật danh sách các câu còn thiếu ID
            pendingItems = items.where((it) {
              final trans = resolvedMap[it.id]?.trim() ?? '';
              final orig = it.originalText.trim();
              final origHasText = containsLetterOrNumber(orig);
              final transHasText = containsLetterOrNumber(trans);
              return trans.isEmpty || (origHasText && !transHasText);
            }).toList();

            // Nếu tất cả các ID đã được phân giải xong -> Hoàn thành batch!
            if (pendingItems.isEmpty) {
              return resolvedMap;
            }
          } catch (err) {
            lastError = err;

            if (isDeadKeyError(err)) {
              markDeadKey(currentKey);
              progressCallback?.call(
                0.05,
                'Phát hiện Gemini API Key không hợp lệ ➔ Đã tự động loại bỏ.',
              );
              break;
            } else if (isServerUnavailableError(err)) {
              markCooldown(target, duration: const Duration(seconds: 45));
              _markModelServerOverload(
                target,
                duration: const Duration(seconds: 45),
              );
              progressCallback?.call(
                0.05,
                'Gemini (${target.modelId}) quá tải (503/5xx) ➔ Chuyển nhanh sang model/key khác...',
              );
              continue;
            } else if (isRateLimitError(err)) {
              markCooldown(target);
              if (enableSmartModelFallback &&
                  orderedModels.indexOf(model) < orderedModels.length - 1) {
                final nextModel =
                    orderedModels[orderedModels.indexOf(model) + 1];
                progressCallback?.call(
                  0.05,
                  'Model $model đầy Quota ➔ Đổi sang $nextModel trên cùng Key...',
                );
                continue;
              }
              break;
            } else if (isModelNotFoundError(err)) {
              markCooldown(target, duration: const Duration(minutes: 5));
              progressCallback?.call(
                0.05,
                'Model ${target.modelId} không khả dụng (404) ➔ Chuyển sang model dự phòng...',
              );
              continue;
            } else {
              continue;
            }
          }
        }
      }

      // Nếu tất cả các Key & Model đều trong Cooldown, tạm nghỉ một khoảng ngắn rồi thử lại
      if (cycle < 2 && pendingItems.isNotEmpty) {
        progressCallback?.call(
          0.05,
          'Các Gemini API Key đang đợi hồi hạn mức (cooldown 15s) ➔ Đang tự động thử lại...',
        );
        for (var s = 0; s < 15; s++) {
          if (isCancelled?.call() == true) throw StateError('Đã huỷ tác vụ');
          await Future.delayed(const Duration(seconds: 1));
        }
      }
    }

    // Nếu sau tất cả các chu kỳ vẫn còn item thiếu: giải cứu an toàn bằng interjection hoặc câu gốc
    for (final item in items) {
      if (!resolvedMap.containsKey(item.id) ||
          resolvedMap[item.id]!.trim().isEmpty) {
        final interjection = resolveInterjection(item.originalText);
        resolvedMap[item.id] = interjection ?? item.originalText;
      }
    }

    if (resolvedMap.isNotEmpty) {
      return resolvedMap;
    }

    throw Exception(
      'Dịch khối phụ đề thất bại sau khi đã thử tất cả Model & Gemini API Key: $lastError',
    );
  }

  List<String> _balancingPoolFor(
    AiProvider provider,
    List<String> candidateModels,
  ) {
    final lead = candidateModels.first;
    final isGemmaLead = AiModelRegistry.isGemmaModel(lead);
    if (isGemmaLead) {
      final gemmaPool = candidateModels
          .where(AiModelRegistry.isGemmaModel)
          .toList();
      return gemmaPool.isNotEmpty ? gemmaPool : [lead];
    }
    const flashIds = {'gemini-3.1-flash-lite', 'gemini-3.5-flash-lite'};
    if (flashIds.contains(lead)) {
      final flashPool = candidateModels
          .where((m) => flashIds.contains(m))
          .toList();
      return flashPool.isNotEmpty ? flashPool : [lead];
    }
    // Model tùy chỉnh người dùng vừa chọn riêng: giữ đúng model đó làm ưu tiên số 1.
    return [lead];
  }

  /// Thực thi gọi trực tiếp Gemini REST API tương ứng với Target
  Future<String> _executeRawApiCall({
    required TranslationTarget target,
    required List<SubtitleItem> items,
    List<SubtitleItem>? contextItems,
    required String stylePreset,
    required String customPrompt,
    String? genrePresetId,
    required String targetLanguage,
  }) async {
    final payloadJson = GeminiTranslator.buildBatchPayload(
      items: items,
      contextItems: contextItems,
    );
    final resolvedLang = HongguoPromptPresets.normalizeTargetLanguage(
      targetLanguage,
    );
    final unifiedUserPrompt = HongguoPromptPresets.isChineseLanguage(resolvedLang)
        ? 'Dịch toàn bộ các mục trong "items" sang $resolvedLang theo đúng JSON schema:\n\n$payloadJson'
        : 'Dịch toàn bộ các mục trong "items" sang 100% $resolvedLang theo đúng JSON schema '
              '(tuyệt đối không để sót chữ Hán trong "translation"):\n\n$payloadJson';

    final systemPrompt = _geminiTranslator.buildSystemPrompt(
      stylePreset,
      resolvedLang,
      customPrompt,
      genrePresetId: genrePresetId,
    );
    return await _geminiTranslator.callGeminiRestApi(
      unifiedUserPrompt,
      systemPrompt,
      target.apiKey,
      overrideModelId: target.modelId,
      requestJson: true,
    );
  }

  /// Phân tích kết quả dịch JSON hoặc fallback SRT và căn chỉnh hoàn thiện
  Map<int, String> _parseAndAlignResponse({
    required String rawResponse,
    required List<SubtitleItem> items,
  }) {
    final results = GeminiTranslator.parseBatchResponse(rawResponse, items);

    // Xử lý các câu bị rỗng hoặc chỉ toàn dấu câu trơ trọi (. ? , ...)
    for (final item in items) {
      final original = item.originalText.trim();
      final translated = (results[item.id] ?? '').trim();
      final originalHasContent = containsLetterOrNumber(original);
      final translationHasContent = containsLetterOrNumber(translated);

      if (translated.isEmpty ||
          (originalHasContent && !translationHasContent)) {
        final interjection = resolveInterjection(original);
        if (interjection != null) {
          results[item.id] = interjection;
        } else if (translated.isEmpty) {
          // Chưa có bản dịch, giữ rỗng để retry missing IDs
        } else {
          // Lấy câu gốc từ SRT thay vì để lại dấu câu trơ trọi!
          results[item.id] = original;
        }
      }
    }

    return results;
  }

  static final Map<String, String> _interjectionMap = {
    '啊': 'A!',
    '啊？': 'Hả?',
    '啊!': 'A!',
    '啊...': 'A...',
    '呃': 'Ừm...',
    '呃...': 'Ơ...',
    '哦': 'Ồ!',
    '哦！': 'Ồ!',
    '哦...': 'Ra vậy...',
    '嗯': 'Ừm',
    '嗯！': 'Ừm!',
    '嗯嗯': 'Vâng vâng',
    '哎': 'Ai chà',
    '哎呀': 'Trời ơi',
    '哎哟': 'Ối chao',
    '咦': 'Ủa?',
    '咦？': 'Ủa sao?',
    '哈': 'Haha',
    '哈哈': 'Haha',
    '哈哈哈': 'Hahaha',
    '嘿': 'Này',
    '嘿嘿': 'Hehe',
    '哇': 'Woa!',
    '哇塞': 'Woa trời!',
  };

  static String? resolveInterjection(String text) {
    final clean = text.trim();
    return _interjectionMap[clean];
  }

  static bool containsLetterOrNumber(String value) =>
      RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(value);
}
