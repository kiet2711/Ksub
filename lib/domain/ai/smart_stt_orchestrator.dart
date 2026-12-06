import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import '../../data/api/capcut_stt_client.dart';
import '../../data/api/capcut_vod_uploader.dart';
import '../../data/api/groq_stt_client.dart';
import '../../data/model/device_config.dart';
import '../../data/model/subtitle_document.dart';
import '../../data/model/subtitle_item.dart';
import '../media/audio_chunker.dart';
import '../media/audio_extractor.dart';
import 'ai_model_registry.dart';
import 'smart_ai_translator.dart';

/// Một slot kết hợp API Key + Whisper Model cho Groq STT.
class GroqSttTarget {
  final String apiKey;
  final String modelId;

  const GroqSttTarget({required this.apiKey, required this.modelId});

  String get id => '$apiKey:$modelId';

  static String maskKey(String key) {
    final clean = key.trim();
    if (clean.length <= 10) return clean;
    return '${clean.substring(0, 6)}...${clean.substring(clean.length - 4)}';
  }

  @override
  String toString() => '[$modelId | ${maskKey(apiKey)}]';
}

typedef GroqChunkTranscriber =
    Future<SubtitleDocument> Function({
      required AudioChunkInfo chunk,
      required GroqSttTarget target,
    });

typedef AudioSubSliceRunner =
    Future<AudioExtractResult> Function({
      required String videoPath,
      required String outputPath,
      required int startMs,
      required int durationMs,
    });

typedef CapCutChunkRunner =
    Future<List<SubtitleItem>> Function({
      required AudioChunkInfo chunk,
      required String language,
      required bool useTranslation,
      required String translationLanguage,
      bool Function()? isCancelled,
    });

/// Bộ điều phối xoay API Key & đảo 2 model Groq Whisper (`whisper-large-v3-turbo` ⇄ `whisper-large-v3`)
/// hỗ trợ giữ trạng thái cooldown/key chết xuyên suốt nhiều đoạn audio & tập phim.
class GroqSttRotationPool {
  static final GroqSttRotationPool shared = GroqSttRotationPool();

  final Set<String> _deadKeys = <String>{};
  final Map<String, DateTime> _slotCooldowns = <String, DateTime>{};
  final Map<String, DateTime> _modelOverloads = <String, DateTime>{};
  int _sessionCursor = 0;

  void reset() {
    _deadKeys.clear();
    _slotCooldowns.clear();
    _modelOverloads.clear();
    _sessionCursor = 0;
  }

  void markDeadKey(String apiKey) {
    final clean = apiKey.trim();
    if (clean.isNotEmpty) {
      _deadKeys.add(clean);
    }
  }

  bool isKeyDead(String apiKey) => _deadKeys.contains(apiKey.trim());

  void markCooldown(
    GroqSttTarget target, {
    Duration duration = const Duration(seconds: 25),
  }) {
    _slotCooldowns[target.id] = DateTime.now().add(duration);
  }

  void markModelOverload(
    String modelId, {
    Duration duration = const Duration(seconds: 30),
  }) {
    _modelOverloads[modelId] = DateTime.now().add(duration);
  }

  bool isTargetAvailable(GroqSttTarget target) {
    if (isKeyDead(target.apiKey)) return false;
    final now = DateTime.now();

    final modelExp = _modelOverloads[target.modelId];
    if (modelExp != null) {
      if (now.isBefore(modelExp)) return false;
      _modelOverloads.remove(target.modelId);
    }

    final slotExp = _slotCooldowns[target.id];
    if (slotExp != null) {
      if (now.isBefore(slotExp)) return false;
      _slotCooldowns.remove(target.id);
    }
    return true;
  }

  /// Trả về danh sách model Whisper theo thứ tự ưu tiên cho slot [slotIndex].
  static List<String> getOrderedModels({
    required String preferredModel,
    required bool enableModelFallback,
    required bool enableDualModelBalancing,
    int slotIndex = 0,
  }) {
    final primary = AiModelRegistry.normalizeGroqSttModelId(preferredModel);
    final alternate = primary == AiModelRegistry.groqWhisperTurbo
        ? AiModelRegistry.groqWhisperV3
        : AiModelRegistry.groqWhisperTurbo;

    final lead = (enableDualModelBalancing && slotIndex.isOdd)
        ? alternate
        : primary;
    final backup = lead == primary ? alternate : primary;

    if (!enableModelFallback && !enableDualModelBalancing) {
      return <String>[lead];
    }
    return <String>[lead, backup];
  }

  /// Xây dựng danh sách cặp `(API Key, Model)` xoay vòng đều theo [slotIndex].
  List<GroqSttTarget> buildCandidateTargets({
    required List<String> apiKeys,
    required String preferredModel,
    required bool enableModelFallback,
    required bool enableDualModelBalancing,
    int slotIndex = 0,
  }) {
    final cleanKeys = apiKeys
        .map((k) => k.trim())
        .where((k) => k.isNotEmpty)
        .toSet()
        .toList(growable: false);
    if (cleanKeys.isEmpty) return const <GroqSttTarget>[];

    final models = getOrderedModels(
      preferredModel: preferredModel,
      enableModelFallback: enableModelFallback,
      enableDualModelBalancing: enableDualModelBalancing,
      slotIndex: slotIndex,
    );

    final targets = <GroqSttTarget>[];
    final keyOffset = slotIndex % cleanKeys.length;
    for (var k = 0; k < cleanKeys.length; k++) {
      final key = cleanKeys[(keyOffset + k) % cleanKeys.length];
      if (isKeyDead(key)) continue;
      for (final model in models) {
        targets.add(GroqSttTarget(apiKey: key, modelId: model));
      }
    }
    return targets;
  }

  /// Tính thời gian chờ cooldown ngắn nhất giữa các slot còn sống trong [targets].
  Duration? minRemainingCooldown(List<GroqSttTarget> targets) {
    final now = DateTime.now();
    Duration? minWait;
    for (final t in targets) {
      if (isKeyDead(t.apiKey)) continue;
      final exp = _slotCooldowns[t.id];
      final modelExp = _modelOverloads[t.modelId];
      DateTime? latest;
      if (exp != null && now.isBefore(exp)) latest = exp;
      if (modelExp != null &&
          now.isBefore(modelExp) &&
          (latest == null || modelExp.isAfter(latest))) {
        latest = modelExp;
      }
      if (latest == null) return Duration.zero;
      final diff = latest.difference(now);
      if (minWait == null || diff < minWait) {
        minWait = diff;
      }
    }
    return minWait;
  }

  /// Thực thi nhận diện 1 đoạn audio có xoay Key, đảo Model & hồi phục cooldown.
  Future<SubtitleDocument> transcribeChunkWithRotation({
    required AudioChunkInfo chunk,
    required List<String> apiKeys,
    required String preferredModel,
    required bool enableModelFallback,
    required bool enableDualModelBalancing,
    required GroqChunkTranscriber transcribeFn,
    int slotIndex = 0,
    int totalChunks = 1,
    bool Function()? isCancelled,
    void Function(String statusMessage)? onStatus,
    Duration maxRecoveryWait = const Duration(seconds: 30),
  }) async {
    final cleanKeys = apiKeys
        .map((k) => k.trim())
        .where((k) => k.isNotEmpty)
        .toList(growable: false);
    if (cleanKeys.isEmpty) {
      throw StateError(
        'Chưa cấu hình Groq API Key! Vui lòng thêm ít nhất 1 Key trong Cài đặt.',
      );
    }

    final effectiveSlot = slotIndex + _sessionCursor++;
    Object? lastError;

    for (var cycle = 0; cycle < 3; cycle++) {
      if (isCancelled?.call() == true) {
        throw StateError('Đã huỷ tác vụ');
      }

      final candidates = buildCandidateTargets(
        apiKeys: cleanKeys,
        preferredModel: preferredModel,
        enableModelFallback: enableModelFallback,
        enableDualModelBalancing: enableDualModelBalancing,
        slotIndex: effectiveSlot,
      );

      if (candidates.isEmpty) {
        throw StateError(
          'Toàn bộ Groq API Key đều không hợp lệ (401/403). Vui lòng kiểm tra Key trong Cài đặt.',
        );
      }

      final blockedKeysThisCycle = <String>{};
      var attemptedAny = false;

      for (final target in candidates) {
        if (isCancelled?.call() == true) {
          throw StateError('Đã huỷ tác vụ');
        }
        if (blockedKeysThisCycle.contains(target.apiKey) ||
            !isTargetAvailable(target)) {
          continue;
        }

        attemptedAny = true;
        onStatus?.call(
          totalChunks > 1
              ? 'Groq [${target.modelId}] (${GroqSttTarget.maskKey(target.apiKey)}): đoạn ${chunk.index + 1}/$totalChunks...'
              : 'Groq [${target.modelId}] (${GroqSttTarget.maskKey(target.apiKey)}): đang nhận diện giọng nói...',
        );

        try {
          return await transcribeFn(chunk: chunk, target: target);
        } catch (err) {
          lastError = err;

          if (GroqSttClient.isPayloadTooLargeError(err)) {
            rethrow;
          }

          if (SmartAiTranslator.isDeadKeyError(err)) {
            markDeadKey(target.apiKey);
            blockedKeysThisCycle.add(target.apiKey);
            onStatus?.call(
              'Groq Key ${GroqSttTarget.maskKey(target.apiKey)} không hợp lệ ➔ Đang đổi Key khác...',
            );
            continue;
          }

          if (SmartAiTranslator.isRateLimitError(err)) {
            final retryHint = err is GroqSttApiException
                ? err.retryAfter
                : GroqSttClient.parseRetryAfter(err);
            final isDaily =
                (err is GroqSttApiException && err.isDailyLimit) ||
                GroqSttClient.isDailyQuotaError(err);
            final cooldown = isDaily
                ? const Duration(minutes: 10)
                : (retryHint ?? const Duration(seconds: 25));
            markCooldown(target, duration: cooldown);
            onStatus?.call(
              'Groq ${target.modelId} (${GroqSttTarget.maskKey(target.apiKey)}) chạm giới hạn 429 ➔ Đảo model/key...',
            );
            continue;
          }

          if (SmartAiTranslator.isModelNotFoundError(err)) {
            markCooldown(target, duration: const Duration(minutes: 5));
            onStatus?.call(
              'Model ${target.modelId} không khả dụng (404) ➔ Chuyển sang model khác...',
            );
            continue;
          }

          if (SmartAiTranslator.isServerUnavailableError(err)) {
            markCooldown(target, duration: const Duration(seconds: 25));
            markModelOverload(
              target.modelId,
              duration: const Duration(seconds: 20),
            );
            onStatus?.call(
              'Groq ${target.modelId} tạm nghẽn/timeout ➔ Chuyển nhanh sang slot khác...',
            );
            continue;
          }

          // Lỗi tạm thời/mạng khác: cooldown ngắn slot hiện tại và thử slot kế tiếp.
          markCooldown(target, duration: const Duration(seconds: 10));
        }
      }

      if (cycle < 2) {
        final aliveTargets = buildCandidateTargets(
          apiKeys: cleanKeys,
          preferredModel: preferredModel,
          enableModelFallback: enableModelFallback,
          enableDualModelBalancing: enableDualModelBalancing,
          slotIndex: effectiveSlot,
        );
        if (aliveTargets.isEmpty) break;

        final minWait = minRemainingCooldown(aliveTargets);
        final rawWait = (minWait == null || minWait <= Duration.zero)
            ? (attemptedAny
                  ? const Duration(seconds: 3)
                  : const Duration(seconds: 5))
            : minWait;
        final waitDur = rawWait > maxRecoveryWait ? maxRecoveryWait : rawWait;
        final waitSecs = math.max(1, waitDur.inSeconds);
        onStatus?.call(
          'Tất cả slot Groq đang hồi hạn mức (${waitSecs}s) ➔ Tự động thử lại...',
        );
        for (var s = 0; s < waitSecs; s++) {
          if (isCancelled?.call() == true) {
            throw StateError('Đã huỷ tác vụ');
          }
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      }
    }

    throw Exception(
      'Groq Whisper STT thất bại sau khi đã xoay API Key & Model: $lastError',
    );
  }
}

/// Bộ điều phối STT dùng chung cho cả [SubtitlingPipeline] và [BilibiliSrtService]:
/// Chọn CapCut STT hoặc Groq Whisper STT, tự tách phân đoạn >22MB, và xoay Key/Model.
class SmartSttOrchestrator {
  SmartSttOrchestrator._();

  /// Tự động chia nhỏ thêm các phân đoạn audio vượt ngưỡng [maxBytes] (mặc định 22MB < giới hạn 25MB của Groq)
  /// để tránh HTTP 413 Payload Too Large khi nhận diện video/FLAC bitrate cao.
  static Future<List<AudioChunkInfo>> ensureGroqSafeAudioChunks({
    required List<AudioChunkInfo> chunks,
    required Directory tempDir,
    int maxBytes = GroqSttClient.safeMaxUploadBytes,
    Future<int> Function(File file)? fileSizeReader,
    AudioSubSliceRunner? subSliceRunner,
  }) async {
    if (chunks.isEmpty || maxBytes <= 0) return chunks;
    final readLen = fileSizeReader ?? ((f) => f.length());
    final slice =
        subSliceRunner ??
        ({
          required String videoPath,
          required String outputPath,
          required int startMs,
          required int durationMs,
        }) => AudioExtractor.extractAudio(
          videoPath: videoPath,
          outputPath: outputPath,
          startMs: startMs,
          durationMs: durationMs,
        );

    final safeChunks = <AudioChunkInfo>[];
    for (final chunk in chunks) {
      var size = 0;
      try {
        size = await readLen(chunk.file);
      } catch (_) {}

      if (size <= maxBytes || chunk.durationMs <= 1000) {
        safeChunks.add(
          AudioChunkInfo(
            index: safeChunks.length,
            startMs: chunk.startMs,
            durationMs: chunk.durationMs,
            file: chunk.file,
          ),
        );
        continue;
      }

      final partsCount = (size / maxBytes).ceil().clamp(2, 32);
      final partDurMs = (chunk.durationMs / partsCount).ceil();
      var cursorOffsetMs = 0;
      var subIndex = 0;

      while (cursorOffsetMs < chunk.durationMs) {
        final remainingMs = chunk.durationMs - cursorOffsetMs;
        final durMs = remainingMs < partDurMs ? remainingMs : partDurMs;
        if (durMs <= 0) break;

        final subFile = File(
          '${tempDir.path}${Platform.pathSeparator}groq_part_${chunk.index}_${subIndex++}.m4a',
        );
        final extracted = await slice(
          videoPath: chunk.file.path,
          outputPath: subFile.path,
          startMs: cursorOffsetMs,
          durationMs: durMs,
        );

        safeChunks.add(
          AudioChunkInfo(
            index: safeChunks.length,
            startMs: chunk.startMs + extracted.actualStartMs,
            durationMs: durMs,
            file: subFile,
          ),
        );
        cursorOffsetMs += durMs;
      }
    }
    return safeChunks;
  }

  /// Thực thi STT cho danh sách [chunks] bằng **CapCut Cloud** hoặc **Groq Whisper (xoay API & Model)**.
  static Future<List<SubtitleItem>> transcribeChunks({
    required List<AudioChunkInfo> chunks,
    required Directory tempDir,
    required String sttEngine,
    String sourceLanguage = 'zh-CN',
    bool useCapcutTranslation = false,
    String targetLanguage = 'vi-VN',
    int capcutConcurrency = 10,
    List<String> groqApiKeys = const <String>[],
    String groqModel = AiModelRegistry.groqWhisperTurbo,
    int groqConcurrency = 3,
    bool enableGroqModelFallback = true,
    bool enableGroqDualModelBalancing = true,
    bool enableGroqCapcutFallback = false,
    GroqSttClient? groqClient,
    GroqSttRotationPool? groqPool,
    CapCutChunkRunner? capcutChunkRunner,
    AudioSubSliceRunner? subSliceRunner,
    bool Function()? isCancelled,
    void Function(double progress, String message)? progressCallback,
    Duration maxRecoveryWait = const Duration(seconds: 30),
  }) async {
    if (chunks.isEmpty) return const <SubtitleItem>[];
    final normalizedEngine = sttEngine.trim().toLowerCase() == 'groq'
        ? 'groq'
        : 'capcut';

    if (normalizedEngine == 'groq') {
      final cleanKeys = groqApiKeys
          .map((k) => k.trim())
          .where((k) => k.isNotEmpty)
          .toList(growable: false);

      if (cleanKeys.isEmpty) {
        if (enableGroqCapcutFallback) {
          progressCallback?.call(
            0.20,
            'Chưa có Groq API Key ➔ Tự chuyển sang CapCut STT dự phòng...',
          );
          return _runCapcutChunks(
            chunks: chunks,
            sourceLanguage: sourceLanguage,
            useTranslation: useCapcutTranslation,
            targetLanguage: targetLanguage,
            concurrency: capcutConcurrency,
            chunkRunner: capcutChunkRunner,
            isCancelled: isCancelled,
            progressCallback: progressCallback,
          );
        }
        throw StateError(
          'Đã chọn Groq Whisper STT nhưng chưa có Groq API Key! Vui lòng vào Cài đặt để thêm Key.',
        );
      }

      try {
        return await _runGroqChunks(
          chunks: chunks,
          tempDir: tempDir,
          apiKeys: cleanKeys,
          preferredModel: groqModel,
          sourceLanguage: sourceLanguage,
          concurrency: groqConcurrency,
          enableModelFallback: enableGroqModelFallback,
          enableDualModelBalancing: enableGroqDualModelBalancing,
          groqClient: groqClient ?? GroqSttClient(),
          pool: groqPool ?? GroqSttRotationPool.shared,
          subSliceRunner: subSliceRunner,
          isCancelled: isCancelled,
          progressCallback: progressCallback,
          maxRecoveryWait: maxRecoveryWait,
        );
      } catch (e) {
        if (isCancelled?.call() == true || !enableGroqCapcutFallback) {
          rethrow;
        }
        progressCallback?.call(
          0.22,
          'Groq Whisper gặp sự cố ➔ Đang tự chuyển sang CapCut STT dự phòng...',
        );
        return _runCapcutChunks(
          chunks: chunks,
          sourceLanguage: sourceLanguage,
          useTranslation: useCapcutTranslation,
          targetLanguage: targetLanguage,
          concurrency: capcutConcurrency,
          chunkRunner: capcutChunkRunner,
          isCancelled: isCancelled,
          progressCallback: progressCallback,
        );
      }
    }

    return _runCapcutChunks(
      chunks: chunks,
      sourceLanguage: sourceLanguage,
      useTranslation: useCapcutTranslation,
      targetLanguage: targetLanguage,
      concurrency: capcutConcurrency,
      chunkRunner: capcutChunkRunner,
      isCancelled: isCancelled,
      progressCallback: progressCallback,
    );
  }

  static Future<List<SubtitleItem>> _runGroqChunks({
    required List<AudioChunkInfo> chunks,
    required Directory tempDir,
    required List<String> apiKeys,
    required String preferredModel,
    required String sourceLanguage,
    required int concurrency,
    required bool enableModelFallback,
    required bool enableDualModelBalancing,
    required GroqSttClient groqClient,
    required GroqSttRotationPool pool,
    AudioSubSliceRunner? subSliceRunner,
    bool Function()? isCancelled,
    void Function(double progress, String message)? progressCallback,
    Duration maxRecoveryWait = const Duration(seconds: 30),
  }) async {
    final safeChunks = await ensureGroqSafeAudioChunks(
      chunks: chunks,
      tempDir: tempDir,
      subSliceRunner: subSliceRunner,
    );

    final totalChunks = safeChunks.length;
    final chunkResults = List<List<SubtitleItem>?>.filled(totalChunks, null);
    final activeWorkers = concurrency.clamp(1, 10).clamp(1, totalChunks);
    var nextChunkIdx = 0;
    var completed = 0;

    progressCallback?.call(
      0.20,
      totalChunks > 1
          ? 'Groq Whisper ($activeWorkers luồng): Đang xử lý $totalChunks phân đoạn âm thanh...'
          : 'Đang nhận diện giọng nói bằng Groq Whisper ($preferredModel)...',
    );

    Future<void> worker(int workerId) async {
      while (true) {
        if (isCancelled?.call() == true) {
          throw StateError('Đã huỷ tác vụ');
        }
        final idx = nextChunkIdx++;
        if (idx >= totalChunks) break;
        final chunk = safeChunks[idx];

        final doc = await pool.transcribeChunkWithRotation(
          chunk: chunk,
          apiKeys: apiKeys,
          preferredModel: preferredModel,
          enableModelFallback: enableModelFallback,
          enableDualModelBalancing: enableDualModelBalancing,
          slotIndex: idx + workerId,
          totalChunks: totalChunks,
          isCancelled: isCancelled,
          maxRecoveryWait: maxRecoveryWait,
          onStatus: (statusMsg) {
            final pct = (0.20 + (completed / totalChunks) * 0.50).clamp(
              0.20,
              0.70,
            );
            progressCallback?.call(pct, statusMsg);
          },
          transcribeFn: ({required chunk, required target}) {
            return groqClient.transcribeAudioFile(
              audioFile: chunk.file,
              apiKey: target.apiKey,
              modelId: target.modelId,
              language: sourceLanguage,
              timeOffsetMs: chunk.startMs,
              fallbackDurationMs: chunk.durationMs,
              isCancelled: isCancelled,
            );
          },
        );

        chunkResults[idx] = doc.items;
        completed++;
        final overallProgress = (0.20 + (completed / totalChunks) * 0.50).clamp(
          0.20,
          0.70,
        );
        progressCallback?.call(
          overallProgress,
          totalChunks > 1
              ? 'Groq Whisper STT: Đã xong $completed/$totalChunks đoạn (${(completed / totalChunks * 100).round()}%)...'
              : 'Groq Whisper đã hoàn tất xuất phụ đề SRT!',
        );
      }
    }

    await Future.wait(List.generate(activeWorkers, (id) => worker(id)));

    final merged = <SubtitleItem>[];
    for (final list in chunkResults) {
      if (list != null) {
        merged.addAll(list);
      }
    }
    return merged;
  }

  static Future<List<SubtitleItem>> _runCapcutChunks({
    required List<AudioChunkInfo> chunks,
    required String sourceLanguage,
    required bool useTranslation,
    required String targetLanguage,
    required int concurrency,
    CapCutChunkRunner? chunkRunner,
    bool Function()? isCancelled,
    void Function(double progress, String message)? progressCallback,
  }) async {
    final totalChunks = chunks.length;
    final chunkResults = List<List<SubtitleItem>?>.filled(totalChunks, null);
    final activeWorkers = concurrency.clamp(1, 20).clamp(1, totalChunks);
    var nextChunkIdx = 0;
    var completed = 0;

    progressCallback?.call(
      0.20,
      totalChunks > 1
          ? 'Bắt đầu xử lý đa luồng ($activeWorkers luồng) cho $totalChunks phân đoạn...'
          : 'Bắt đầu tải lên CapCut Cloud...',
    );

    final runOne =
        chunkRunner ??
        ({
          required AudioChunkInfo chunk,
          required String language,
          required bool useTranslation,
          required String translationLanguage,
          bool Function()? isCancelled,
        }) async {
          final device = DeviceConfig().randomize();
          final uploader = CapCutVodUploader(device: device);
          final uploadResult = await uploader.uploadFile(
            chunk.file,
            isCancelled: isCancelled,
            progressCallback: (_, _) {},
          );
          if (isCancelled?.call() == true) {
            throw StateError('Đã huỷ tác vụ');
          }
          final sttClient = CapCutSttClient(device: device);
          final doc = await sttClient.transcribeAudio(
            audioVid: uploadResult.vid,
            audioMd5: uploadResult.md5,
            durationMs: chunk.durationMs,
            language: language,
            useTranslation: useTranslation,
            translationLanguage: translationLanguage,
            timeOffsetMs: chunk.startMs,
            isCancelled: isCancelled,
            progressCallback: (_, _) {},
          );
          return doc.items;
        };

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() == true) {
          throw StateError('Đã huỷ tác vụ');
        }
        final idx = nextChunkIdx++;
        if (idx >= totalChunks) break;
        final chunk = chunks[idx];

        final items = await runOne(
          chunk: chunk,
          language: sourceLanguage,
          useTranslation: useTranslation,
          translationLanguage: targetLanguage,
          isCancelled: isCancelled,
        );
        chunkResults[idx] = items;
        completed++;

        final overallProgress = (0.20 + (completed / totalChunks) * 0.50).clamp(
          0.20,
          0.70,
        );
        progressCallback?.call(
          overallProgress,
          totalChunks > 1
              ? 'CapCut STT: Đã hoàn tất $completed/$totalChunks đoạn (${(completed / totalChunks * 100).round()}%)...'
              : 'CapCut đã hoàn tất nhận diện âm thanh!',
        );
      }
    }

    await Future.wait(List.generate(activeWorkers, (_) => worker()));

    final merged = <SubtitleItem>[];
    for (final list in chunkResults) {
      if (list != null) {
        merged.addAll(list);
      }
    }
    return merged;
  }
}
