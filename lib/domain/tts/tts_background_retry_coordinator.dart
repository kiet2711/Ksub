import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../data/api/capcut_tts_client.dart';
import '../../data/model/device_config.dart';
import '../../data/model/subtitle_document.dart';
import '../../data/model/subtitle_item.dart';
import '../../data/model/voice_model.dart';
import '../../player/tts_audio_scheduler.dart';
import 'audio_file_validator.dart';
import 'tts_cache_helper.dart';
import 'tts_generation_manager.dart';

typedef TtsSynthesizeItemCallback =
    Future<File> Function({
      required SubtitleDocument document,
      required SubtitleItem item,
      required VoiceItem voice,
      required File destFile,
    });

typedef TtsValidateAudioCallback = Future<AudioValidationResult> Function(
  File file,
);

typedef TtsDelayCallback = Future<void> Function(Duration duration);

typedef TtsResolveAudioFileCallback =
    Future<File> Function(
      SubtitleDocument document,
      SubtitleItem item,
      String voiceType,
    );

class TtsRetryRoundResult {
  final int round;
  final int attempted;
  final int recovered;
  final int remaining;

  const TtsRetryRoundResult({
    required this.round,
    required this.attempted,
    required this.recovered,
    required this.remaining,
  });
}

class TtsBackgroundRetryResult {
  final String episodeKey;
  final String voiceType;
  final int initialMissing;
  final int totalRecovered;
  final int remainingFailed;
  final int roundsExecuted;
  final bool wasCancelled;
  final bool skipped;
  final List<TtsRetryRoundResult> roundResults;

  const TtsBackgroundRetryResult({
    required this.episodeKey,
    required this.voiceType,
    required this.initialMissing,
    required this.totalRecovered,
    required this.remainingFailed,
    required this.roundsExecuted,
    this.wasCancelled = false,
    this.skipped = false,
    this.roundResults = const [],
  });
}

class _RetryJobState {
  bool isCancelled = false;
  late final Future<TtsBackgroundRetryResult> future;

  void cancel() {
    isCancelled = true;
  }
}

/// Điều phối chạy lại các câu lồng tiếng CapCut bị lỗi ở nền cho từng tập phim.
///
/// Tách biệt hoàn toàn khỏi singleton [TtsGenerationManager] để các tập trước và
/// sau chạy song song không đè tiến trình hay cờ hủy của nhau.
class TtsBackgroundRetryCoordinator {
  final int maxRounds;
  final Duration betweenRoundsDelay;
  final int retryThreads;
  final TtsSynthesizeItemCallback? synthesizeItem;
  final TtsValidateAudioCallback _validateAudio;
  final TtsDelayCallback _delay;
  final TtsResolveAudioFileCallback _resolveAudioFile;

  final Map<String, _RetryJobState> _activeJobs = {};
  final Set<String> _completedKeys = {};
  bool _disposed = false;

  TtsBackgroundRetryCoordinator({
    this.maxRounds = 2,
    this.betweenRoundsDelay = const Duration(seconds: 2),
    this.retryThreads = 6,
    this.synthesizeItem,
    TtsValidateAudioCallback? validateAudio,
    TtsDelayCallback? delay,
    TtsResolveAudioFileCallback? resolveAudioFile,
  }) : _validateAudio = validateAudio ?? AudioFileValidator.validate,
       _delay = delay ?? Future<void>.delayed,
       _resolveAudioFile = resolveAudioFile ?? TtsCacheHelper.getAudioFile;

  static String _buildJobKey(
    String episodeKey,
    SubtitleDocument document,
    String voiceType,
  ) {
    final docContentKey = TtsCacheHelper.getDocKey(document);
    return '$episodeKey::$docContentKey::$voiceType';
  }

  /// Kiểm tra trạng thái job đang chạy cho đúng tập + nội dung + giọng đọc.
  bool isJobActive({
    required String episodeKey,
    required SubtitleDocument document,
    required String voiceType,
  }) {
    final key = _buildJobKey(episodeKey, document, voiceType);
    return _activeJobs.containsKey(key);
  }

  /// Kích hoạt retry nền (tối đa [maxRounds] lượt, nghỉ [betweenRoundsDelay]
  /// giữa các lượt) nếu tài liệu vẫn còn câu thoại phát âm được bị thiếu audio.
  Future<TtsBackgroundRetryResult> scheduleRetryIfNeeded({
    required String episodeKey,
    required SubtitleDocument document,
    required VoiceItem voice,
    bool forceRestart = false,
    bool Function()? canAttach,
    void Function(SubtitleItem item)? onItemRecovered,
  }) {
    if (_disposed || maxRounds <= 0 || document.isEmpty) {
      return Future.value(
        TtsBackgroundRetryResult(
          episodeKey: episodeKey,
          voiceType: voice.voiceType,
          initialMissing: 0,
          totalRecovered: 0,
          remainingFailed: 0,
          roundsExecuted: 0,
          wasCancelled: _disposed,
          skipped: !_disposed,
        ),
      );
    }

    final jobKey = _buildJobKey(episodeKey, document, voice.voiceType);

    if (forceRestart) {
      _activeJobs[jobKey]?.cancel();
      _completedKeys.remove(jobKey);
    } else {
      final existingJob = _activeJobs[jobKey];
      if (existingJob != null) {
        return existingJob.future;
      }
      if (_completedKeys.contains(jobKey)) {
        return Future.value(
          TtsBackgroundRetryResult(
            episodeKey: episodeKey,
            voiceType: voice.voiceType,
            initialMissing: 0,
            totalRecovered: 0,
            remainingFailed: 0,
            roundsExecuted: 0,
            skipped: true,
          ),
        );
      }
    }

    final jobState = _RetryJobState();
    _activeJobs[jobKey] = jobState;
    jobState.future = _runRetryJob(
      jobKey: jobKey,
      jobState: jobState,
      episodeKey: episodeKey,
      document: document,
      voice: voice,
      canAttach: canAttach,
      onItemRecovered: onItemRecovered,
    );
    return jobState.future;
  }

  Future<TtsBackgroundRetryResult> _runRetryJob({
    required String jobKey,
    required _RetryJobState jobState,
    required String episodeKey,
    required SubtitleDocument document,
    required VoiceItem voice,
    bool Function()? canAttach,
    void Function(SubtitleItem item)? onItemRecovered,
  }) async {
    try {
      var pending = await _collectMissingItems(document, jobState);
      if (jobState.isCancelled || _disposed) {
        return TtsBackgroundRetryResult(
          episodeKey: episodeKey,
          voiceType: voice.voiceType,
          initialMissing: pending.length,
          totalRecovered: 0,
          remainingFailed: pending.length,
          roundsExecuted: 0,
          wasCancelled: true,
        );
      }

      final initialMissing = pending.length;
      if (initialMissing == 0) {
        _completedKeys.add(jobKey);
        return TtsBackgroundRetryResult(
          episodeKey: episodeKey,
          voiceType: voice.voiceType,
          initialMissing: 0,
          totalRecovered: 0,
          remainingFailed: 0,
          roundsExecuted: 0,
        );
      }

      var totalRecovered = 0;
      var roundsExecuted = 0;
      final roundResults = <TtsRetryRoundResult>[];

      for (var round = 1; round <= maxRounds; round++) {
        if (round > 1) {
          await _delay(betweenRoundsDelay);
          if (jobState.isCancelled || _disposed) {
            return TtsBackgroundRetryResult(
              episodeKey: episodeKey,
              voiceType: voice.voiceType,
              initialMissing: initialMissing,
              totalRecovered: totalRecovered,
              remainingFailed: pending.length,
              roundsExecuted: roundsExecuted,
              wasCancelled: true,
              roundResults: List.unmodifiable(roundResults),
            );
          }
        }

        if (jobState.isCancelled || _disposed) {
          return TtsBackgroundRetryResult(
            episodeKey: episodeKey,
            voiceType: voice.voiceType,
            initialMissing: initialMissing,
            totalRecovered: totalRecovered,
            remainingFailed: pending.length,
            roundsExecuted: roundsExecuted,
            wasCancelled: true,
            roundResults: List.unmodifiable(roundResults),
          );
        }

        final attemptedCount = pending.length;
        final roundRemaining = await _executeRetryRound(
          pending: pending,
          document: document,
          voice: voice,
          jobState: jobState,
          canAttach: canAttach,
          onItemRecovered: onItemRecovered,
        );

        if (jobState.isCancelled || _disposed) {
          return TtsBackgroundRetryResult(
            episodeKey: episodeKey,
            voiceType: voice.voiceType,
            initialMissing: initialMissing,
            totalRecovered: totalRecovered,
            remainingFailed: roundRemaining.length,
            roundsExecuted: roundsExecuted,
            wasCancelled: true,
            roundResults: List.unmodifiable(roundResults),
          );
        }

        roundsExecuted++;
        final recoveredThisRound = attemptedCount - roundRemaining.length;
        totalRecovered += recoveredThisRound;
        roundResults.add(
          TtsRetryRoundResult(
            round: round,
            attempted: attemptedCount,
            recovered: recoveredThisRound,
            remaining: roundRemaining.length,
          ),
        );

        pending = roundRemaining;
        if (pending.isEmpty) {
          break;
        }
      }

      if (!jobState.isCancelled && !_disposed) {
        _completedKeys.add(jobKey);
        debugPrint(
          '[TtsRetry] $episodeKey (${voice.voiceType}): '
          'thiếu $initialMissing -> cứu $totalRecovered, '
          'còn ${pending.length} sau $roundsExecuted lượt',
        );
      }

      return TtsBackgroundRetryResult(
        episodeKey: episodeKey,
        voiceType: voice.voiceType,
        initialMissing: initialMissing,
        totalRecovered: totalRecovered,
        remainingFailed: pending.length,
        roundsExecuted: roundsExecuted,
        wasCancelled: jobState.isCancelled || _disposed,
        roundResults: List.unmodifiable(roundResults),
      );
    } finally {
      if (identical(_activeJobs[jobKey], jobState)) {
        _activeJobs.remove(jobKey);
      }
    }
  }

  Future<List<SubtitleItem>> _collectMissingItems(
    SubtitleDocument document,
    _RetryJobState jobState,
  ) async {
    final missing = <SubtitleItem>[];
    for (final item in document.items) {
      if (jobState.isCancelled || _disposed) break;
      final text = _textFor(item);
      if (!TtsGenerationManager.isPronounceable(text)) continue;
      if (!await _hasValidAttachedAudio(item)) {
        missing.add(item);
      }
    }
    return missing;
  }

  Future<bool> _hasValidAttachedAudio(SubtitleItem item) async {
    final path = item.audioFilePath?.trim() ?? '';
    if (path.isEmpty) return false;
    final val = await _validateAudio(File(path));
    if (!val.isValid || val.durationMs <= 0) {
      item.audioFilePath = null;
      item.audioDurationMs = 0;
      return false;
    }
    return true;
  }

  Future<List<SubtitleItem>> _executeRetryRound({
    required List<SubtitleItem> pending,
    required SubtitleDocument document,
    required VoiceItem voice,
    required _RetryJobState jobState,
    bool Function()? canAttach,
    void Function(SubtitleItem item)? onItemRecovered,
  }) async {
    final succeeded = List<bool>.filled(pending.length, false);
    final workerCount = min(retryThreads.clamp(1, 20), pending.length);
    var nextIndex = 0;

    Future<void> worker(int workerIndex) async {
      final client = synthesizeItem == null
          ? CapCutTtsClient(device: DeviceConfig().randomize())
          : null;
      if (synthesizeItem == null && workerIndex > 0) {
        await Future<void>.delayed(Duration(milliseconds: workerIndex * 30));
      }

      while (!jobState.isCancelled && !_disposed) {
        final idx = nextIndex++;
        if (idx >= pending.length) return;
        final item = pending[idx];
        final text = _textFor(item);
        if (!TtsGenerationManager.isPronounceable(text)) {
          succeeded[idx] = true;
          continue;
        }

        File? destFile;
        try {
          destFile = await _resolveAudioFile(document, item, voice.voiceType);
          var validation = await destFile.exists()
              ? await _validateAudio(destFile)
              : const AudioValidationResult(isValid: false);

          if (!validation.isValid || validation.durationMs <= 0) {
            if (jobState.isCancelled || _disposed) return;

            final synth = synthesizeItem;
            final outFile = synth != null
                ? await synth(
                    document: document,
                    item: item,
                    voice: voice,
                    destFile: destFile,
                  )
                : await client!.generateSpeechToFile(
                    text: text,
                    voiceType: voice.voiceType,
                    resourceId: voice.resourceId,
                    rate: '1.0',
                    destFile: destFile,
                  );

            if (jobState.isCancelled || _disposed) return;
            destFile = outFile;
            validation = await _validateAudio(destFile);
          }

          if (!validation.isValid || validation.durationMs <= 0) {
            await _safeDeleteFile(destFile);
            continue;
          }

          if (jobState.isCancelled || _disposed) return;
          if (canAttach != null && !canAttach()) {
            jobState.cancel();
            return;
          }

          final speed = TtsAudioScheduler.calculatePlaybackSpeed(
            audioDurationMs: validation.durationMs,
            subtitleDurationMs: item.endMs - item.startMs,
          );
          item.audioDurationMs = validation.durationMs;
          item.playbackSpeed = speed;
          // Gán audioFilePath sau cùng để scheduler không đọc item dở dang.
          item.audioFilePath = destFile.path;
          succeeded[idx] = true;
          onItemRecovered?.call(item);
        } catch (_) {
          if (destFile != null) {
            await _safeDeleteFile(File('${destFile.path}.part'));
            if (await destFile.exists()) {
              try {
                final val = await _validateAudio(destFile);
                if (!val.isValid || val.durationMs <= 0) {
                  await _safeDeleteFile(destFile);
                }
              } catch (_) {}
            }
          }
        }
      }
    }

    await Future.wait(
      List<Future<void>>.generate(workerCount, (i) => worker(i)),
    );

    final stillFailed = <SubtitleItem>[];
    for (var i = 0; i < pending.length; i++) {
      if (!succeeded[i]) {
        stillFailed.add(pending[i]);
      }
    }
    return stillFailed;
  }

  static String _textFor(SubtitleItem item) {
    return item.translatedText.trim().isNotEmpty
        ? item.translatedText.trim()
        : item.originalText.trim();
  }

  static Future<void> _safeDeleteFile(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  /// Hủy mọi tác vụ retry đang chạy và xóa lịch sử đã hoàn tất của một tập phim.
  void cancelForEpisode(String episodeKey) {
    final prefix = '$episodeKey::';
    for (final entry in _activeJobs.entries) {
      if (entry.key.startsWith(prefix)) {
        entry.value.cancel();
      }
    }
    _completedKeys.removeWhere((key) => key.startsWith(prefix));
  }

  /// Hủy toàn bộ tác vụ khi rời màn hình.
  void dispose() {
    _disposed = true;
    for (final job in _activeJobs.values) {
      job.cancel();
    }
    _activeJobs.clear();
    _completedKeys.clear();
  }
}
