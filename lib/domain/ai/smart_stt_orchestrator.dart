import 'dart:async';
import 'dart:io';

import '../../data/api/capcut_stt_client.dart';
import '../../data/api/capcut_vod_uploader.dart';
import '../../data/model/device_config.dart';
import '../../data/model/subtitle_item.dart';
import '../media/audio_chunker.dart';

typedef CapCutChunkRunner =
    Future<List<SubtitleItem>> Function({
      required AudioChunkInfo chunk,
      required String language,
      required bool useTranslation,
      required String translationLanguage,
      bool Function()? isCancelled,
    });

/// Bộ điều phối STT qua CapCut Cloud dùng cho [SubtitlingPipeline] và [BilibiliSrtService].
class SmartSttOrchestrator {
  SmartSttOrchestrator._();

  static Future<List<SubtitleItem>> transcribeChunks({
    required List<AudioChunkInfo> chunks,
    required Directory tempDir,
    String sourceLanguage = 'zh-CN',
    bool useCapcutTranslation = false,
    String targetLanguage = 'vi-VN',
    int capcutConcurrency = 10,
    CapCutChunkRunner? capcutChunkRunner,
    bool Function()? isCancelled,
    void Function(double progress, String message)? progressCallback,
  }) async {
    if (chunks.isEmpty) return const <SubtitleItem>[];

    final totalChunks = chunks.length;
    final chunkResults = List<List<SubtitleItem>?>.filled(totalChunks, null);
    final activeWorkers = capcutConcurrency.clamp(1, 20).clamp(1, totalChunks);
    var nextChunkIdx = 0;
    var completed = 0;

    progressCallback?.call(
      0.20,
      totalChunks > 1
          ? 'Bắt đầu xử lý đa luồng ($activeWorkers luồng) cho $totalChunks phân đoạn...'
          : 'Bắt đầu tải lên CapCut Cloud...',
    );

    final runOne =
        capcutChunkRunner ??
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
          useTranslation: useCapcutTranslation,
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
