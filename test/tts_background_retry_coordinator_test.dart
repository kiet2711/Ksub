import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/data/model/voice_model.dart';
import 'package:ksub/domain/tts/audio_file_validator.dart';
import 'package:ksub/domain/tts/tts_background_retry_coordinator.dart';

void main() {
  const testVoice = VoiceItem(
    voiceType: 'BV074_streaming_dsp',
    displayName: 'Thư ký',
    resourceId: 'res_test',
  );

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('ksub_tts_retry_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  SubtitleItem makeItem(int id, {String text = 'Xin chào', String? audio}) {
    return SubtitleItem(
      id: id,
      startMs: (id - 1) * 1000,
      endMs: id * 1000,
      originalText: '你好 $id',
      translatedText: '$text $id',
      audioFilePath: audio,
      audioDurationMs: audio != null ? 900 : 0,
    );
  }

  Future<File> createDummyAudio(String name) async {
    final f = File('${tempDir.path}/$name');
    await f.writeAsBytes(List<int>.filled(256, 7), flush: true);
    return f;
  }

  test(
    'Defaults match 2 rounds separated by 2s between rounds',
    () {
      final coordinator = TtsBackgroundRetryCoordinator();
      addTearDown(coordinator.dispose);
      expect(coordinator.maxRounds, equals(2));
      expect(coordinator.betweenRoundsDelay, equals(const Duration(seconds: 2)));
    },
  );

  test(
    'Runs round 1 immediately, waits 2s after round 1 completes, then retries only remaining failed items in round 2',
    () async {
      final existingAudio = await createDummyAudio('existing_1.mp3');
      final doc = SubtitleDocument([
        makeItem(1, audio: existingAudio.path),
        makeItem(2),
        makeItem(3),
        makeItem(4),
      ]);

      final attempts = <int, int>{};
      final roundLog = <String>[];
      final delays = <Duration>[];
      final recoveredIds = <int>[];

      final coordinator = TtsBackgroundRetryCoordinator(
        retryThreads: 1,
        delay: (duration) async {
          roundLog.add('delay:${duration.inSeconds}s');
          delays.add(duration);
        },
        resolveAudioFile: (_, item, voiceType) async =>
            File('${tempDir.path}/${voiceType}_${item.id}.mp3'),
        validateAudio: (file) async {
          if (!await file.exists() || await file.length() < 128) {
            return const AudioValidationResult(isValid: false);
          }
          return const AudioValidationResult(isValid: true, durationMs: 2500);
        },
        synthesizeItem: ({
          required document,
          required item,
          required voice,
          required destFile,
        }) async {
          final attempt = (attempts[item.id] ?? 0) + 1;
          attempts[item.id] = attempt;
          roundLog.add('try:${item.id}:$attempt');

          // Câu 2 thành công ở lượt 1; câu 3 thành công ở lượt 2; câu 4 lỗi cả 2 lượt.
          if (item.id == 2 && attempt == 1) {
            await destFile.writeAsBytes(List<int>.filled(256, 2), flush: true);
            return destFile;
          }
          if (item.id == 3 && attempt == 2) {
            await destFile.writeAsBytes(List<int>.filled(256, 3), flush: true);
            return destFile;
          }
          throw const SocketException('Temporary CapCut timeout');
        },
      );
      addTearDown(coordinator.dispose);

      final result = await coordinator.scheduleRetryIfNeeded(
        episodeKey: 'series_ep1',
        document: doc,
        voice: testVoice,
        onItemRecovered: (item) => recoveredIds.add(item.id),
      );

      expect(result.initialMissing, equals(3));
      expect(result.totalRecovered, equals(2));
      expect(result.remainingFailed, equals(1));
      expect(result.roundsExecuted, equals(2));
      expect(result.wasCancelled, isFalse);
      expect(delays, equals([const Duration(seconds: 2)]));

      // Lượt 1 phải thử hết 2, 3, 4 trước khi nghỉ 2s; Lượt 2 chỉ thử lại 3, 4.
      expect(
        roundLog,
        equals([
          'try:2:1',
          'try:3:1',
          'try:4:1',
          'delay:2s',
          'try:3:2',
          'try:4:2',
        ]),
      );

      expect(recoveredIds, equals([2, 3]));
      expect(doc.items[0].audioFilePath, equals(existingAudio.path));
      expect(doc.items[1].audioFilePath, isNotNull);
      expect(doc.items[1].audioDurationMs, equals(2500));
      expect(doc.items[1].playbackSpeed, equals(2.2));
      expect(doc.items[2].audioFilePath, isNotNull);
      expect(doc.items[2].audioDurationMs, equals(2500));
      expect(doc.items[3].audioFilePath, isNull);
    },
  );

  test(
    'Stops after round 1 without waiting 2s when all missing items recover',
    () async {
      final doc = SubtitleDocument([makeItem(1), makeItem(2)]);
      final delays = <Duration>[];

      final coordinator = TtsBackgroundRetryCoordinator(
        delay: (duration) async => delays.add(duration),
        resolveAudioFile: (_, item, voiceType) async =>
            File('${tempDir.path}/${voiceType}_${item.id}.mp3'),
        validateAudio: (file) async => await file.exists()
            ? const AudioValidationResult(isValid: true, durationMs: 800)
            : const AudioValidationResult(isValid: false),
        synthesizeItem: ({
          required document,
          required item,
          required voice,
          required destFile,
        }) async {
          await destFile.writeAsBytes(List<int>.filled(256, 1), flush: true);
          return destFile;
        },
      );
      addTearDown(coordinator.dispose);

      final result = await coordinator.scheduleRetryIfNeeded(
        episodeKey: 'series_ep2',
        document: doc,
        voice: testVoice,
      );

      expect(result.roundsExecuted, equals(1));
      expect(result.totalRecovered, equals(2));
      expect(result.remainingFailed, equals(0));
      expect(delays, isEmpty);
    },
  );

  test(
    'Retries for episode 1 and episode 2 run concurrently without blocking each other',
    () async {
      final ep1Round1FailThenWait = Completer<void>();
      final ep1EnteredDelay = Completer<void>();
      final ep1Doc = SubtitleDocument([makeItem(1)]);
      final ep2Doc = SubtitleDocument([makeItem(1)]);
      final ep1Attempts = <int>[];

      final coordinator = TtsBackgroundRetryCoordinator(
        delay: (_) async {
          if (!ep1EnteredDelay.isCompleted) {
            ep1EnteredDelay.complete();
          }
          await ep1Round1FailThenWait.future;
        },
        resolveAudioFile: (document, item, voiceType) async {
          final tag = identical(document, ep1Doc) ? 'ep1' : 'ep2';
          return File('${tempDir.path}/${tag}_${voiceType}_${item.id}.mp3');
        },
        validateAudio: (file) async => await file.exists()
            ? const AudioValidationResult(isValid: true, durationMs: 900)
            : const AudioValidationResult(isValid: false),
        synthesizeItem: ({
          required document,
          required item,
          required voice,
          required destFile,
        }) async {
          if (identical(document, ep1Doc)) {
            ep1Attempts.add(1);
            if (ep1Attempts.length == 1) {
              throw const SocketException('fail round 1');
            }
          }
          await destFile.writeAsBytes(List<int>.filled(256, 4), flush: true);
          return destFile;
        },
      );
      addTearDown(coordinator.dispose);

      final ep1Future = coordinator.scheduleRetryIfNeeded(
        episodeKey: 'series_ep1',
        document: ep1Doc,
        voice: testVoice,
      );
      await ep1EnteredDelay.future;

      // Trong lúc tập 1 đang chờ nghỉ 2s sang lượt 2, tập 2 vẫn chạy và hoàn tất ngay.
      final ep2Result = await coordinator.scheduleRetryIfNeeded(
        episodeKey: 'series_ep2',
        document: ep2Doc,
        voice: testVoice,
      );
      expect(ep2Result.totalRecovered, equals(1));
      expect(ep2Doc.items.single.audioFilePath, isNotNull);

      ep1Round1FailThenWait.complete();
      final ep1Result = await ep1Future;
      expect(ep1Result.roundsExecuted, equals(2));
      expect(ep1Result.totalRecovered, equals(1));
      expect(ep1Doc.items.single.audioFilePath, isNotNull);
    },
  );

  test(
    'Deduplicates active or completed jobs unless forceRestart is true',
    () async {
      final doc = SubtitleDocument([makeItem(1)]);
      var synthCalls = 0;
      final gate = Completer<void>();

      final coordinator = TtsBackgroundRetryCoordinator(
        maxRounds: 1,
        resolveAudioFile: (_, item, voiceType) async =>
            File('${tempDir.path}/${voiceType}_${item.id}.mp3'),
        validateAudio: (file) async => await file.exists()
            ? const AudioValidationResult(isValid: true, durationMs: 700)
            : const AudioValidationResult(isValid: false),
        synthesizeItem: ({
          required document,
          required item,
          required voice,
          required destFile,
        }) async {
          synthCalls++;
          await gate.future;
          await destFile.writeAsBytes(List<int>.filled(256, 5), flush: true);
          return destFile;
        },
      );
      addTearDown(coordinator.dispose);

      final f1 = coordinator.scheduleRetryIfNeeded(
        episodeKey: 'series_ep3',
        document: doc,
        voice: testVoice,
      );
      final f2 = coordinator.scheduleRetryIfNeeded(
        episodeKey: 'series_ep3',
        document: doc,
        voice: testVoice,
      );

      gate.complete();
      await Future.wait([f1, f2]);
      expect(synthCalls, equals(1));

      // Gỡ audio giả lập để kiểm tra cơ chế skip khi đã hoàn tất trước đó.
      doc.items.single.audioFilePath = null;
      final skipped = await coordinator.scheduleRetryIfNeeded(
        episodeKey: 'series_ep3',
        document: doc,
        voice: testVoice,
      );
      expect(skipped.skipped, isTrue);
      expect(synthCalls, equals(1));

      // Nhưng khi forceRestart = true (sau khi chạy lại batch chính), vẫn chạy lại bình thường.
      final restarted = await coordinator.scheduleRetryIfNeeded(
        episodeKey: 'series_ep3',
        document: doc,
        voice: testVoice,
        forceRestart: true,
      );
      expect(restarted.skipped, isFalse);
      expect(restarted.totalRecovered, equals(1));
      expect(doc.items.single.audioFilePath, isNotNull);
    },
  );

  test(
    'cancelForEpisode aborts pending delay before round 2',
    () async {
      final doc = SubtitleDocument([makeItem(1)]);
      final enteredDelay = Completer<void>();
      final delayGate = Completer<void>();
      var round2Called = false;
      var callCount = 0;

      final coordinator = TtsBackgroundRetryCoordinator(
        delay: (_) async {
          enteredDelay.complete();
          await delayGate.future;
        },
        resolveAudioFile: (_, item, voiceType) async =>
            File('${tempDir.path}/${voiceType}_${item.id}.mp3'),
        validateAudio: (_) async => const AudioValidationResult(isValid: false),
        synthesizeItem: ({
          required document,
          required item,
          required voice,
          required destFile,
        }) async {
          callCount++;
          if (callCount > 1) round2Called = true;
          throw const SocketException('fail');
        },
      );
      addTearDown(coordinator.dispose);

      final future = coordinator.scheduleRetryIfNeeded(
        episodeKey: 'series_ep4',
        document: doc,
        voice: testVoice,
      );
      await enteredDelay.future;
      coordinator.cancelForEpisode('series_ep4');
      delayGate.complete();

      final result = await future;
      expect(result.wasCancelled, isTrue);
      expect(round2Called, isFalse);
    },
  );
}
