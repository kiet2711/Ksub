import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/player/tts_audio_scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeTtsPlayerBackend implements TtsPlayerBackend {
  final List<String> calls = <String>[];
  int setFilePathCount = 0;
  int seekCount = 0;
  int setSpeedCount = 0;
  int setVolumeCount = 0;
  int playCount = 0;
  int stopCount = 0;
  int recoverCount = 0;
  bool _playing = false;
  bool _completed = false;
  bool _healthy = true;
  bool supportsExactProgressCheckFlag = false;
  bool playResult = true;
  bool failPlayOnce = false;
  bool throwOnStopOnce = false;
  bool stopPlayingOnRecover = true;
  double _speed = 1.0;
  Duration _position = Duration.zero;
  int durationMs = 1500;
  int exactPositionMsOverride = -1;

  @override
  bool get playing => _playing;

  @override
  bool get isCompleted => _completed;

  @override
  bool get isHealthy => _healthy;

  set healthy(bool value) => _healthy = value;

  @override
  bool get supportsExactProgressCheck => supportsExactProgressCheckFlag;

  @override
  double get speed => _speed;

  @override
  Duration get position => _position;

  void resetCounts() {
    calls.clear();
    seekCount = 0;
    setSpeedCount = 0;
    setVolumeCount = 0;
    playCount = 0;
    stopCount = 0;
    recoverCount = 0;
  }

  @override
  Future<Duration?> setFilePath(String path) async {
    setFilePathCount++;
    calls.add('setFilePath:$path');
    _playing = false;
    _completed = false;
    _position = Duration.zero;
    return Duration(milliseconds: durationMs);
  }

  @override
  Future<bool> play() async {
    playCount++;
    calls.add('play');
    if (failPlayOnce) {
      failPlayOnce = false;
      _playing = false;
      _healthy = false;
      return false;
    }
    if (!playResult) {
      _playing = false;
      _healthy = false;
      return false;
    }
    _playing = true;
    _completed = false;
    _healthy = true;
    return true;
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    _playing = false;
  }

  @override
  Future<void> stop() async {
    stopCount++;
    calls.add('stop');
    if (throwOnStopOnce) {
      throwOnStopOnce = false;
      throw StateError('simulated stop error');
    }
    _playing = false;
    _completed = false;
    _position = Duration.zero;
  }

  @override
  Future<void> seek(Duration position) async {
    seekCount++;
    calls.add('seek:${position.inMilliseconds}');
    _position = position;
    _completed = false;
  }

  @override
  Future<void> setSpeed(double speed) async {
    setSpeedCount++;
    calls.add('setSpeed:$speed');
    _speed = speed;
  }

  @override
  Future<void> setVolume(double volume) async {
    setVolumeCount++;
    calls.add('setVolume:$volume');
  }

  @override
  Future<void> setVoiceTone({
    required double pitch,
    required double warmth,
    required double brightness,
  }) async {
    calls.add('setVoiceTone');
  }

  @override
  Future<int> getExactPositionMs() async =>
      exactPositionMsOverride >= 0 ? exactPositionMsOverride : _position.inMilliseconds;

  @override
  Future<bool> recover({bool forceRebuild = true}) async {
    recoverCount++;
    calls.add('recover:$forceRebuild');
    if (stopPlayingOnRecover) {
      _playing = false;
    }
    _healthy = true;
    return true;
  }

  @override
  Future<void> dispose() async {
    calls.add('dispose');
  }
}

void main() {
  group('TtsAudioScheduler.calculatePlaybackSpeed', () {
    test('keeps normal speed when audio fits the subtitle slot', () {
      expect(
        TtsAudioScheduler.calculatePlaybackSpeed(
          audioDurationMs: 1800,
          subtitleDurationMs: 2000,
        ),
        1.0,
      );
    });

    test('uses the real audio/SRT ratio and rounds to 0.1x', () {
      expect(
        TtsAudioScheduler.calculatePlaybackSpeed(
          audioDurationMs: 3000,
          subtitleDurationMs: 2000,
        ),
        1.5,
      );
      expect(
        TtsAudioScheduler.calculatePlaybackSpeed(
          audioDurationMs: 2650,
          subtitleDurationMs: 2000,
        ),
        1.3,
      );
    });

    test('caps playback speed at 2.2x', () {
      expect(
        TtsAudioScheduler.calculatePlaybackSpeed(
          audioDurationMs: 5000,
          subtitleDurationMs: 1000,
        ),
        2.2,
      );
    });
  });

  group('TtsAudioScheduler.calculateSourceOffsetMs', () {
    test('starts a normally reached sentence at its beginning', () {
      expect(
        TtsAudioScheduler.calculateSourceOffsetMs(
          timelineOffsetMs: 80,
          speed: 1.5,
          explicitSeek: false,
        ),
        0,
      );
    });

    test('catches up when AVPlayer starts noticeably late', () {
      expect(
        TtsAudioScheduler.calculateSourceOffsetMs(
          timelineOffsetMs: 250,
          speed: 1.5,
          explicitSeek: false,
        ),
        375,
      );
    });

    test('an explicit seek always uses the exact sentence offset', () {
      expect(
        TtsAudioScheduler.calculateSourceOffsetMs(
          timelineOffsetMs: 80,
          speed: 1.5,
          explicitSeek: true,
        ),
        120,
      );
    });
  });

  group('TtsAudioScheduler.calculateAudioPlaybackSpeed', () {
    test('keeps TTS synchronized with the selected video speed', () {
      expect(
        TtsAudioScheduler.calculateAudioPlaybackSpeed(
          ttsSpeed: 1.5,
          videoSpeed: 0.5,
        ),
        0.75,
      );
      expect(
        TtsAudioScheduler.calculateAudioPlaybackSpeed(
          ttsSpeed: 1.5,
          videoSpeed: 2.0,
        ),
        3.0,
      );
    });
  });

  group('TtsAudioScheduler.computeEqualizerBandGainDb', () {
    test('returns 0 dB when warmth and brightness are neutral', () {
      for (final freq in [60.0, 230.0, 910.0, 3600.0, 14000.0]) {
        expect(
          TtsAudioScheduler.computeEqualizerBandGainDb(
            centerFrequencyHz: freq,
            warmth: 0.0,
            brightness: 0.0,
            minDb: -15.0,
            maxDb: 15.0,
          ),
          0.0,
        );
      }
    });

    test('warmth boosts low-mid and negative brightness cuts shrill high bands', () {
      final lowMid = TtsAudioScheduler.computeEqualizerBandGainDb(
        centerFrequencyHz: 230.0,
        warmth: 0.5,
        brightness: -0.5,
        minDb: -15.0,
        maxDb: 15.0,
      );
      final shrillHigh = TtsAudioScheduler.computeEqualizerBandGainDb(
        centerFrequencyHz: 3600.0,
        warmth: 0.5,
        brightness: -0.5,
        minDb: -15.0,
        maxDb: 15.0,
      );
      expect(lowMid, greaterThan(0.0));
      expect(shrillHigh, lessThan(0.0));
    });

    test('clamps gain within device equalizer minDb..maxDb limits', () {
      expect(
        TtsAudioScheduler.computeEqualizerBandGainDb(
          centerFrequencyHz: 14000.0,
          warmth: 0.0,
          brightness: -1.0,
          minDb: -6.0,
          maxDb: 6.0,
        ),
        -6.0,
      );
      expect(
        TtsAudioScheduler.computeEqualizerBandGainDb(
          centerFrequencyHz: 230.0,
          warmth: 1.0,
          brightness: 0.0,
          minDb: -4.0,
          maxDb: 4.0,
        ),
        4.0,
      );
    });
  });

  group('TtsAudioScheduler latency optimization & sync offset', () {
    late Directory tempDir;
    late File audio1;
    late File audio2;

    setUp(() async {
      TestWidgetsFlutterBinding.ensureInitialized();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            (call) async => null,
          );
      SharedPreferences.setMockInitialValues(<String, Object>{});
      tempDir = await Directory.systemTemp.createTemp('ksub_tts_sched_');
      audio1 = File('${tempDir.path}/cue1.mp3')..writeAsBytesSync([1, 2, 3, 4]);
      audio2 = File('${tempDir.path}/cue2.mp3')..writeAsBytesSync([1, 2, 3, 4]);
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
            null,
          );
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('calculateEffectivePositionMs shifts timeline earlier for negative offset', () {
      expect(
        TtsAudioScheduler.calculateEffectivePositionMs(
          videoPositionMs: 1000,
          syncOffsetMs: -250,
        ),
        1250,
      );
      expect(
        TtsAudioScheduler.calculateEffectivePositionMs(
          videoPositionMs: 1000,
          syncOffsetMs: 250,
        ),
        750,
      );
    });

    test('preloaded cue starts play immediately without redundant seek/speed/volume', () async {
      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 1000,
          endMs: 3000,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 1500,
        ),
        SubtitleItem(
          id: 2,
          startMs: 3500,
          endMs: 5500,
          originalText: 'B',
          translatedText: 'B',
          audioFilePath: audio2.path,
          audioDurationMs: 1500,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend();
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(doc, players: [p0, p1]);

      await scheduler.warmUp(0);
      expect(p0.setFilePathCount, 1);
      p0.resetCounts();

      await scheduler.onVideoStateUpdate(
        positionMs: 1000,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      expect(p0.playCount, 1);
      expect(p0.seekCount, 0);
      expect(p0.setSpeedCount, 0);
      expect(p0.setVolumeCount, 0);
      await scheduler.dispose();
    });

    test('pre-trigger lookahead starts preloaded cue slightly early and keeps playing until startMs', () async {
      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 1000,
          endMs: 3000,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 1500,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend();
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(doc, players: [p0, p1]);

      await scheduler.warmUp(0);
      p0.resetCounts();

      await scheduler.onVideoStateUpdate(
        positionMs: 950,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      expect(p0.playCount, 1);
      expect(p0.playing, isTrue);

      await scheduler.onVideoStateUpdate(
        positionMs: 985,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      expect(p0.stopCount, 0);
      expect(p0.playing, isTrue);
      await scheduler.dispose();
    });

    test('un-preloaded cue auto-starts playback immediately after prepare finishes', () async {
      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 1000,
          endMs: 3000,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 1500,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend();
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(doc, players: [p0, p1]);

      await scheduler.onVideoStateUpdate(
        positionMs: 1020,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      // Trigger on-demand prepare -> prepares onto player 0 (when _currentPlayerIndex == -1)
      // and auto-starts playback without waiting for another video position tick.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(p0.playCount, 1);
      expect(p0.playing, isTrue);
      await scheduler.dispose();
    });

    test('negative syncOffsetMs plays earlier and live setSyncOffsetMs resyncs immediately', () async {
      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 2000,
          endMs: 4500,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 1800,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend()..durationMs = 1800;
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(
        doc,
        players: [p0, p1],
        syncOffsetMs: -300,
      );

      await scheduler.warmUp(0);
      await scheduler.onVideoStateUpdate(
        positionMs: 1700,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      expect(p0.playCount, 1);

      // Shift offset live from -300ms to -600ms at videoPos ~1700ms ->
      // effectivePos becomes ~2300ms, so active item (startMs: 2000) resyncs to ~300ms.
      p0.resetCounts();
      await scheduler.setSyncOffsetMs(-600);
      expect(p0.seekCount, 1);
      expect(p0.position.inMilliseconds, greaterThanOrEqualTo(300));
      expect(p0.position.inMilliseconds, lessThan(400));
      await scheduler.dispose();
    });

    test('SettingsRepository persists and clamps global ttsSyncOffsetMs', () async {
      final settings = await SettingsRepository.getInstance();
      expect(settings.ttsSyncOffsetMs, 0);

      settings.ttsSyncOffsetMs = -250;
      expect(settings.ttsSyncOffsetMs, -250);

      settings.ttsSyncOffsetMs = -99999;
      expect(settings.ttsSyncOffsetMs, SettingsRepository.minTtsSyncOffsetMs);

      settings.ttsSyncOffsetMs = 99999;
      expect(settings.ttsSyncOffsetMs, SettingsRepository.maxTtsSyncOffsetMs);
    });

    test('setDocument followed immediately by warmUp waits for stop and avoids redundant idle stops', () async {
      final doc1 = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 0,
          endMs: 2000,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 1500,
        ),
      ]);
      final doc2 = SubtitleDocument([
        SubtitleItem(
          id: 10,
          startMs: 500,
          endMs: 2500,
          originalText: 'B',
          translatedText: 'B',
          audioFilePath: audio2.path,
          audioDurationMs: 1500,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend();
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(doc1, players: [p0, p1]);

      await scheduler.warmUp(0);
      await scheduler.onVideoStateUpdate(
        positionMs: 100,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      expect(p0.playing, isTrue);

      p0.resetCounts();
      p1.resetCounts();

      // Switch directly to doc2 and warmUp immediately -> stop must happen BEFORE setFilePath!
      scheduler.setDocument(doc2);
      await scheduler.warmUp(0);

      final stopIdx = p0.calls.indexOf('stop');
      final setPathIdx = p0.calls.indexOf('setFilePath:${audio2.path}');
      expect(stopIdx, greaterThanOrEqualTo(0));
      expect(setPathIdx, greaterThan(stopIdx));

      // Clearing twice when already idle should not send redundant stop calls.
      scheduler.setDocument(null);
      await Future<void>.delayed(Duration.zero);
      p0.resetCounts();
      p1.resetCounts();
      scheduler.setDocument(null);
      await scheduler.stop();
      expect(p0.stopCount, 0);
      expect(p1.stopCount, 0);

      await scheduler.dispose();
    });

    test('stop error during setDocument never poisons subsequent warmUp or playback', () async {
      final doc1 = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 0,
          endMs: 2000,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 1500,
        ),
      ]);
      final doc2 = SubtitleDocument([
        SubtitleItem(
          id: 2,
          startMs: 0,
          endMs: 2000,
          originalText: 'B',
          translatedText: 'B',
          audioFilePath: audio2.path,
          audioDurationMs: 1500,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend();
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(doc1, players: [p0, p1]);

      await scheduler.warmUp(0);
      await scheduler.onVideoStateUpdate(
        positionMs: 100,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      expect(p0.playing, isTrue);

      p0.throwOnStopOnce = true;
      scheduler.setDocument(doc2);
      await scheduler.warmUp(0);
      await scheduler.onVideoStateUpdate(
        positionMs: 100,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      expect(p0.playing, isTrue);
      await scheduler.dispose();
    });

    test('play returning false automatically triggers recover and retries playback', () async {
      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 0,
          endMs: 3000,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 2000,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend()..failPlayOnce = true;
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(doc, players: [p0, p1]);

      await scheduler.warmUp(0);
      await scheduler.onVideoStateUpdate(
        positionMs: 100,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(p0.recoverCount, 1);
      expect(p0.playCount, greaterThanOrEqualTo(2));
      expect(p0.playing, isTrue);
      expect(p0.isHealthy, isTrue);
      await scheduler.dispose();
    });

    test('frozen exact position while video advances triggers render-stall recovery', () async {
      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 0,
          endMs: 5000,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 4500,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend()
        ..durationMs = 4500
        ..supportsExactProgressCheckFlag = true
        ..exactPositionMsOverride = 100;
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(doc, players: [p0, p1]);

      await scheduler.warmUp(0);
      await scheduler.onVideoStateUpdate(
        positionMs: 100,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      // Seed progress tracking baseline.
      await scheduler.onVideoStateUpdate(
        positionMs: 200,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      // Video advanced >= 1800ms while exact native audio position stayed frozen at 100ms.
      await scheduler.onVideoStateUpdate(
        positionMs: 2100,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(p0.recoverCount, 1);
      expect(p0.playing, isTrue);
      await scheduler.dispose();
    });

    test('setEnabled false then true resets _lastPlayedItemId so current cue resumes', () async {
      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 0,
          endMs: 3000,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 2500,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend()..durationMs = 2500;
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(doc, players: [p0, p1]);

      await scheduler.warmUp(0);
      await scheduler.onVideoStateUpdate(
        positionMs: 100,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      expect(p0.playing, isTrue);

      await scheduler.setEnabled(false);
      expect(p0.playing, isFalse);

      await scheduler.setEnabled(true);
      await scheduler.onVideoStateUpdate(
        positionMs: 400,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(p0.playing, isTrue);
      await scheduler.dispose();
    });

    test('recoverBackends(forceRebuild: false) replays when native recover stops a dead engine', () async {
      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 0,
          endMs: 4000,
          originalText: 'A',
          translatedText: 'A',
          audioFilePath: audio1.path,
          audioDurationMs: 3500,
        ),
      ]);
      final p0 = _FakeTtsPlayerBackend()
        ..durationMs = 3500
        ..stopPlayingOnRecover = true;
      final p1 = _FakeTtsPlayerBackend();
      final scheduler = TtsAudioScheduler.forTesting(doc, players: [p0, p1]);

      await scheduler.warmUp(0);
      await scheduler.onVideoStateUpdate(
        positionMs: 100,
        isPlaying: true,
        isBuffering: false,
        isScrubbing: false,
        playbackSpeed: 1.0,
      );
      expect(p0.playing, isTrue);

      p0.resetCounts();
      await scheduler.recoverBackends(forceRebuild: false);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(p0.recoverCount, 1);
      expect(p0.playCount, greaterThanOrEqualTo(1));
      expect(p0.playing, isTrue);
      await scheduler.dispose();
    });
  });
}
