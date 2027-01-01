import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../data/model/subtitle_document.dart';
import '../data/model/subtitle_item.dart';

class _PreparedAudio {
  final int itemId;
  final String path;
  final int durationMs;
  final double speed;
  double appliedSpeed;
  double appliedVolume;
  bool atStart;

  _PreparedAudio({
    required this.itemId,
    required this.path,
    required this.durationMs,
    required this.speed,
    required this.appliedSpeed,
    required this.appliedVolume,
    this.atStart = true,
  });
}

class _VideoState {
  final int positionMs;
  final bool isPlaying;
  final bool isBuffering;
  final bool isScrubbing;
  final double playbackSpeed;

  const _VideoState({
    required this.positionMs,
    required this.isPlaying,
    required this.isBuffering,
    required this.isScrubbing,
    required this.playbackSpeed,
  });
}

@visibleForTesting
abstract class TtsPlayerBackend {
  bool get playing;
  bool get isCompleted;
  double get speed;
  Duration get position;

  Future<Duration?> setFilePath(String path);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);
  Future<void> setVolume(double volume);
  Future<void> setVoiceTone({
    required double pitch,
    required double warmth,
    required double brightness,
  });
  Future<int> getExactPositionMs();
  Future<void> dispose();
}

class _JustAudioTtsPlayer implements TtsPlayerBackend {
  final AndroidEqualizer? _equalizer;
  late final AudioPlayer _player;

  _JustAudioTtsPlayer({required bool enableAndroidEq})
    : _equalizer = enableAndroidEq ? AndroidEqualizer() : null {
    // Tắt handleInterruptions và handleAudioSessionActivation để just_audio không giành
    // AudioFocus của Android làm khựng luồng video libmpv mỗi khi bắt đầu đọc câu TTS.
    _player = _equalizer == null
        ? AudioPlayer(
            handleInterruptions: false,
            handleAudioSessionActivation: false,
          )
        : AudioPlayer(
            handleInterruptions: false,
            handleAudioSessionActivation: false,
            audioPipeline: AudioPipeline(androidAudioEffects: [_equalizer]),
          );
  }

  @override
  bool get playing => _player.playing;

  @override
  bool get isCompleted => _player.processingState == ProcessingState.completed;

  @override
  double get speed => _player.speed;

  @override
  Duration get position => _player.position;

  @override
  Future<Duration?> setFilePath(String path) => _player.setFilePath(path);

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> stop() => _player.stop();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);

  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  @override
  Future<void> setVoiceTone({
    required double pitch,
    required double warmth,
    required double brightness,
  }) async {
    try {
      await _player.setPitch(pitch);
    } catch (_) {}

    final eq = _equalizer;
    if (eq == null) return;
    try {
      final eqActive = warmth.abs() >= 0.01 || brightness.abs() >= 0.01;
      await eq.setEnabled(eqActive);
      if (!eqActive) return;
      final params = await eq.parameters.timeout(
        const Duration(milliseconds: 250),
      );
      for (final band in params.bands) {
        final gainDb = TtsAudioScheduler.computeEqualizerBandGainDb(
          centerFrequencyHz: band.centerFrequency,
          warmth: warmth,
          brightness: brightness,
          minDb: params.minDecibels,
          maxDb: params.maxDecibels,
        );
        await band.setGain(gainDb);
      }
    } catch (_) {}
  }

  @override
  Future<int> getExactPositionMs() async => _player.position.inMilliseconds;

  @override
  Future<void> dispose() => _player.dispose();
}

class _IosChannelTtsPlayer implements TtsPlayerBackend {
  static const MethodChannel _channel = MethodChannel(
    'com.ksub.app/ios_tts_player',
  );
  static const List<double> _eqBandsHz = [60.0, 230.0, 910.0, 3600.0, 14000.0];
  static int _nextPlayerId = 1;
  static final Map<int, _IosChannelTtsPlayer> _instances = {};
  static bool _handlerRegistered = false;

  static void _ensureHandlerRegistered() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onCompleted') {
        final args = call.arguments;
        if (args is Map) {
          final id = (args['playerId'] as num?)?.toInt();
          if (id != null) {
            _instances[id]?._handleNativeCompleted();
          }
        }
      }
    });
  }

  final int _playerId;
  final Stopwatch _playWatch = Stopwatch();
  int _basePositionMs = 0;
  int _durationMs = 0;
  double _speed = 1.0;
  bool _playing = false;
  bool _completed = false;
  bool _disposed = false;

  _IosChannelTtsPlayer() : _playerId = _nextPlayerId++ {
    _ensureHandlerRegistered();
    _instances[_playerId] = this;
  }

  void _handleNativeCompleted() {
    if (_disposed) return;
    _playing = false;
    _completed = true;
    _playWatch.stop();
    _playWatch.reset();
    _basePositionMs = _durationMs;
  }

  int _estimatedPositionMs() {
    final elapsedMs = (_playWatch.elapsedMilliseconds * _speed).round();
    final pos = _basePositionMs + elapsedMs;
    if (_durationMs > 0) return pos.clamp(0, _durationMs);
    return max(0, pos);
  }

  @override
  bool get playing => _playing;

  @override
  bool get isCompleted => _completed;

  @override
  double get speed => _speed;

  @override
  Duration get position => Duration(milliseconds: _estimatedPositionMs());

  @override
  Future<Duration?> setFilePath(String path) async {
    if (_disposed) return null;
    _playing = false;
    _completed = false;
    _playWatch.stop();
    _playWatch.reset();
    _basePositionMs = 0;
    final durMs = await _channel.invokeMethod<int>('setFilePath', {
      'playerId': _playerId,
      'path': path,
    });
    _durationMs = durMs ?? 0;
    return durMs != null ? Duration(milliseconds: durMs) : null;
  }

  @override
  Future<void> play() async {
    if (_disposed) return;
    if (_completed) {
      _basePositionMs = 0;
      _completed = false;
    }
    _playing = true;
    _playWatch.start();
    await _channel.invokeMethod('play', {'playerId': _playerId});
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    _basePositionMs = _estimatedPositionMs();
    _playWatch.stop();
    _playWatch.reset();
    _playing = false;
    await _channel.invokeMethod('pause', {'playerId': _playerId});
  }

  @override
  Future<void> stop() async {
    if (_disposed) return;
    _playing = false;
    _completed = false;
    _playWatch.stop();
    _playWatch.reset();
    _basePositionMs = 0;
    await _channel.invokeMethod('stop', {'playerId': _playerId});
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed) return;
    final targetMs = max(0, position.inMilliseconds);
    _basePositionMs = _durationMs > 0 ? targetMs.clamp(0, _durationMs) : targetMs;
    _completed = false;
    _playWatch.reset();
    if (_playing) _playWatch.start();
    await _channel.invokeMethod('seek', {
      'playerId': _playerId,
      'positionMs': _basePositionMs,
    });
  }

  @override
  Future<void> setSpeed(double speed) async {
    if (_disposed) return;
    if (_playing) {
      _basePositionMs = _estimatedPositionMs();
      _playWatch.reset();
      _playWatch.start();
    }
    _speed = speed;
    await _channel.invokeMethod('setSpeed', {
      'playerId': _playerId,
      'speed': speed,
    });
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    await _channel.invokeMethod('setVolume', {
      'playerId': _playerId,
      'volume': volume,
    });
  }

  @override
  Future<void> setVoiceTone({
    required double pitch,
    required double warmth,
    required double brightness,
  }) async {
    if (_disposed) return;
    final eqActive = warmth.abs() >= 0.01 || brightness.abs() >= 0.01;
    final gains = _eqBandsHz
        .map(
          (freq) => TtsAudioScheduler.computeEqualizerBandGainDb(
            centerFrequencyHz: freq,
            warmth: warmth,
            brightness: brightness,
            minDb: -15.0,
            maxDb: 15.0,
          ),
        )
        .toList(growable: false);
    await _channel.invokeMethod('setVoiceTone', {
      'playerId': _playerId,
      'pitch': pitch,
      'eqEnabled': eqActive,
      'bandGainsDb': gains,
    });
  }

  @override
  Future<int> getExactPositionMs() async {
    if (_disposed) return 0;
    final ms = await _channel.invokeMethod<int>('getPositionMs', {
      'playerId': _playerId,
    });
    if (ms != null) {
      _basePositionMs = ms;
      _playWatch.reset();
      if (_playing) _playWatch.start();
      return ms;
    }
    return _estimatedPositionMs();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _playing = false;
    _playWatch.stop();
    _instances.remove(_playerId);
    try {
      await _channel.invokeMethod('dispose', {'playerId': _playerId});
    } catch (_) {}
  }
}

/// Đồng bộ track TTS độc lập với video bằng hai AudioPlayer luân phiên.
///
/// Player dự phòng luôn nạp trước câu kế tiếp. Khi timeline chạm startMs, việc
/// phát chỉ còn là gọi play(), tránh độ trễ mở file của AVPlayer trên iOS.
class TtsAudioScheduler {
  static const int lateStartToleranceMs = 100;
  static const int resyncThresholdMs = 180;
  static const int preTriggerLookaheadMs = 60;
  static const int minSyncOffsetMs = -5000;
  static const int maxSyncOffsetMs = 5000;

  late final List<TtsPlayerBackend> _players;
  final List<_PreparedAudio?> _prepared = [null, null];
  final List<int?> _preparingItemIds = [null, null];
  final List<int> _loadEpochs = [0, 0];
  final List<String?> _appliedToneKeys = [null, null];

  SubtitleDocument? _document;
  int _currentPlayerIndex = -1;
  int _activeItemId = -1;
  SubtitleItem? _activeItem;
  int _lastPlayedItemId = -1;
  bool _explicitSeekPending = false;
  bool _needsResyncAfterInterruption = false;
  bool _isHandlingUpdate = false;
  _VideoState? _pendingVideoState;
  _VideoState? _lastRawVideoState;
  DateTime? _lastRawVideoStateAt;
  double _lastVideoSpeed = 1.0;
  int _timelineEpoch = 0;
  Future<void> _pendingStopFuture = Future<void>.value();
  bool _enabled = true;
  bool _disposed = false;
  double _volume = 1;
  double _pitch = 1.0;
  double _warmth = 0.0;
  double _brightness = 0.0;
  int _syncOffsetMs = 0;

  TtsAudioScheduler([this._document]) {
    _initPlayers();
  }

  TtsAudioScheduler.withTone(
    this._document, {
    double pitch = 1.0,
    double warmth = 0.0,
    double brightness = 0.0,
    int syncOffsetMs = 0,
  }) : _pitch = pitch.clamp(0.75, 1.25),
       _warmth = warmth.clamp(-1.0, 1.0),
       _brightness = brightness.clamp(-1.0, 1.0),
       _syncOffsetMs = syncOffsetMs.clamp(minSyncOffsetMs, maxSyncOffsetMs) {
    _initPlayers();
  }

  @visibleForTesting
  TtsAudioScheduler.forTesting(
    this._document, {
    required List<TtsPlayerBackend> players,
    int syncOffsetMs = 0,
  }) : assert(players.length == 2),
       _syncOffsetMs = syncOffsetMs.clamp(minSyncOffsetMs, maxSyncOffsetMs),
       _players = players;

  void _initPlayers() {
    final useIosNative = !kIsWeb && Platform.isIOS;
    final useAndroidEq = !kIsWeb && Platform.isAndroid;
    _players = List<TtsPlayerBackend>.generate(
      2,
      (_) => useIosNative
          ? _IosChannelTtsPlayer()
          : _JustAudioTtsPlayer(enableAndroidEq: useAndroidEq),
      growable: false,
    );
  }

  SubtitleDocument? get currentDocument => _document;
  int get syncOffsetMs => _syncOffsetMs;

  void setDocument(SubtitleDocument? document) {
    final alreadyCleared =
        document == null &&
        _document == null &&
        _currentPlayerIndex == -1 &&
        _activeItemId == -1 &&
        _prepared[0] == null &&
        _prepared[1] == null &&
        !_players[0].playing &&
        !_players[1].playing;
    if (alreadyCleared) return;

    _document = document;
    _timelineEpoch++;
    _pendingVideoState = null;
    _activeItemId = -1;
    _activeItem = null;
    _lastPlayedItemId = -1;
    _explicitSeekPending = false;
    _lastRawVideoState = null;
    _lastRawVideoStateAt = null;
    final hadActiveOrPrepared =
        _currentPlayerIndex != -1 ||
        _prepared[0] != null ||
        _prepared[1] != null ||
        _players[0].playing ||
        _players[1].playing;
    _invalidateLoads();
    if (hadActiveOrPrepared) {
      // Lưu Future stop() để _prepareItem/warmUp chờ xong trước khi nạp file mới,
      // tránh lệnh stop() đến trễ đè lên câu đầu vừa warmUp của tập kế tiếp.
      _pendingStopFuture = stop();
    }
  }

  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    if (!enabled) {
      _timelineEpoch++;
      _pendingVideoState = null;
      await stop();
    }
  }

  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0, 1);
    for (final p in _prepared) {
      p?.appliedVolume = _volume;
    }
    await Future.wait(_players.map((player) => player.setVolume(_volume)));
  }

  Future<void> setSyncOffsetMs(int offsetMs) async {
    final clamped = offsetMs.clamp(minSyncOffsetMs, maxSyncOffsetMs);
    if (_syncOffsetMs == clamped) return;
    _syncOffsetMs = clamped;
    if (_disposed || !_enabled) return;

    final rawState = _lastRawVideoState;
    if (rawState == null ||
        !rawState.isPlaying ||
        rawState.isBuffering ||
        rawState.isScrubbing) {
      _explicitSeekPending = true;
      return;
    }

    final estimatedRawPos = _estimateCurrentRawPositionMs(rawState);
    final effectivePos = calculateEffectivePositionMs(
      videoPositionMs: estimatedRawPos,
      syncOffsetMs: _syncOffsetMs,
    );
    final matched = _document?.getActiveItem(effectivePos);
    if (matched != null &&
        matched.id == _activeItemId &&
        _currentPlayerIndex >= 0) {
      final activePlayer = _players[_currentPlayerIndex];
      await _resyncOnce(
        activePlayer,
        matched,
        effectivePos,
        minDriftMs: 30,
      );
      if (!activePlayer.playing && !activePlayer.isCompleted) {
        unawaited(activePlayer.play());
      }
      return;
    }

    _activeItemId = -1;
    _activeItem = null;
    _lastPlayedItemId = -1;
    _explicitSeekPending = true;
    await onVideoStateUpdate(
      positionMs: estimatedRawPos,
      isPlaying: rawState.isPlaying,
      isBuffering: rawState.isBuffering,
      isScrubbing: rawState.isScrubbing,
      playbackSpeed: rawState.playbackSpeed,
    );
  }

  Future<void> setVoiceTone({
    double? pitch,
    double? warmth,
    double? brightness,
  }) async {
    if (pitch != null) _pitch = pitch.clamp(0.75, 1.25);
    if (warmth != null) _warmth = warmth.clamp(-1.0, 1.0);
    if (brightness != null) _brightness = brightness.clamp(-1.0, 1.0);
    if (_disposed) return;
    await Future.wait([_applyToneToPlayer(0), _applyToneToPlayer(1)]);
  }

  String get _toneKey =>
      '${_pitch.toStringAsFixed(3)}:${_warmth.toStringAsFixed(3)}:${_brightness.toStringAsFixed(3)}';

  Future<void> _applyToneToPlayer(int index) async {
    if (_disposed || index < 0 || index >= _players.length) return;
    final key = _toneKey;
    if (_appliedToneKeys[index] == key) return;
    _appliedToneKeys[index] = key;
    await _players[index].setVoiceTone(
      pitch: _pitch,
      warmth: _warmth,
      brightness: _brightness,
    );
  }

  /// Nạp trước câu đang chứa [positionMs], hoặc câu gần nhất sau vị trí này.
  /// Gọi trước khi video play để câu đầu không bị trễ do AVPlayer mở file.
  Future<void> warmUp(int positionMs) async {
    if (!_enabled || _disposed) return;
    final effectivePos = calculateEffectivePositionMs(
      videoPositionMs: positionMs,
      syncOffsetMs: _syncOffsetMs,
    );
    final item = _itemAtOrAfter(effectivePos);
    if (item != null) await _prepareItem(item, 0);
  }

  int _estimateCurrentRawPositionMs(_VideoState rawState) {
    final recordedAt = _lastRawVideoStateAt;
    if (recordedAt == null ||
        !rawState.isPlaying ||
        rawState.isBuffering ||
        rawState.isScrubbing) {
      return rawState.positionMs;
    }
    final elapsedMs = DateTime.now().difference(recordedAt).inMilliseconds;
    if (elapsedMs <= 0 || elapsedMs > 1500) {
      return rawState.positionMs;
    }
    return rawState.positionMs + (elapsedMs * rawState.playbackSpeed).round();
  }

  Future<void> onVideoStateUpdate({
    required int positionMs,
    required bool isPlaying,
    required bool isBuffering,
    required bool isScrubbing,
    required double playbackSpeed,
  }) async {
    final state = _VideoState(
      positionMs: positionMs,
      isPlaying: isPlaying,
      isBuffering: isBuffering,
      isScrubbing: isScrubbing,
      playbackSpeed: playbackSpeed,
    );
    _lastRawVideoState = state;
    _lastRawVideoStateAt = DateTime.now();
    _lastVideoSpeed = playbackSpeed.clamp(0.5, 2.0);
    _pendingVideoState = state;
    if (_isHandlingUpdate) return;
    _isHandlingUpdate = true;
    try {
      while (_pendingVideoState != null) {
        final nextState = _pendingVideoState!;
        _pendingVideoState = null;
        await _handleVideoState(nextState);
      }
    } finally {
      _isHandlingUpdate = false;
    }
  }

  SubtitleItem? _resolvePlaybackItem(
    SubtitleDocument document,
    int effectivePosMs,
  ) {
    final direct = document.getActiveItem(effectivePosMs);
    if (direct != null && _hasUsableAudio(direct)) {
      return direct;
    }

    // Giữ câu đang phát nếu nó vừa được kích hoạt sớm trong cửa sổ lookahead.
    final active = _activeItem;
    if (_activeItemId != -1 &&
        active != null &&
        _hasUsableAudio(active) &&
        effectivePosMs >= active.startMs - preTriggerLookaheadMs &&
        effectivePosMs < active.endMs) {
      return active;
    }

    // Kích hoạt sớm nếu khoảng trống trước câu tiếp theo <= lookahead và câu đã preload xong.
    final canPreTriggerNext =
        _activeItemId == -1 ||
        (_activeItem != null && effectivePosMs >= _activeItem!.endMs);
    if (canPreTriggerNext && !_explicitSeekPending) {
      final candidate = _itemAtOrAfter(effectivePosMs);
      if (candidate != null &&
          candidate.startMs > effectivePosMs &&
          candidate.startMs - effectivePosMs <= preTriggerLookaheadMs &&
          _lastPlayedItemId != candidate.id &&
          _prepared.any(
            (p) => p?.itemId == candidate.id && p?.path == candidate.audioFilePath,
          )) {
        return candidate;
      }
    }
    return null;
  }

  Future<void> _handleVideoState(_VideoState state) async {
    if (_disposed || !_enabled) return;
    final updateEpoch = _timelineEpoch;

    if (!state.isPlaying || state.isBuffering || state.isScrubbing) {
      if (state.isBuffering || state.isScrubbing) {
        _needsResyncAfterInterruption = true;
      }
      await pause();
      return;
    }

    final document = _document;
    if (document == null) return;
    final effectivePosMs = calculateEffectivePositionMs(
      videoPositionMs: state.positionMs,
      syncOffsetMs: _syncOffsetMs,
    );
    final item = _resolvePlaybackItem(document, effectivePosMs);
    if (item == null || !_hasUsableAudio(item)) {
      if (_activeItemId != -1) await _stopCurrentAudio();
      _preloadNext(effectivePosMs);
      return;
    }

    if (_activeItemId == item.id && _currentPlayerIndex >= 0) {
      final player = _players[_currentPlayerIndex];
      final prepared = _prepared[_currentPlayerIndex];
      if (prepared != null) {
        final effectiveSpeed = calculateAudioPlaybackSpeed(
          ttsSpeed: prepared.speed,
          videoSpeed: state.playbackSpeed,
        );
        if ((prepared.appliedSpeed - effectiveSpeed).abs() > 0.001) {
          prepared.appliedSpeed = effectiveSpeed;
          await player.setSpeed(effectiveSpeed);
        }
      }
      if (_needsResyncAfterInterruption) {
        _needsResyncAfterInterruption = false;
        await _resyncOnce(player, item, effectivePosMs);
      }
      if (updateEpoch != _timelineEpoch) return;
      if (!player.playing && !player.isCompleted) {
        unawaited(player.play());
      }
      _preloadAfter(item);
      return;
    }

    if (_lastPlayedItemId == item.id && !_explicitSeekPending) return;

    final preparedIndex = _prepared.indexWhere(
      (prepared) =>
          prepared?.itemId == item.id && prepared?.path == item.audioFilePath,
    );
    if (preparedIndex == -1) {
      final standbyIndex = _currentPlayerIndex == 0 ? 1 : 0;
      unawaited(
        _prepareItem(item, standbyIndex).then((ready) {
          if (!ready ||
              _disposed ||
              !_enabled ||
              updateEpoch != _timelineEpoch) {
            return;
          }
          final latest = _lastRawVideoState;
          if (latest == null ||
              !latest.isPlaying ||
              latest.isBuffering ||
              latest.isScrubbing) {
            return;
          }
          unawaited(
            onVideoStateUpdate(
              positionMs: _estimateCurrentRawPositionMs(latest),
              isPlaying: latest.isPlaying,
              isBuffering: latest.isBuffering,
              isScrubbing: latest.isScrubbing,
              playbackSpeed: latest.playbackSpeed,
            ),
          );
        }),
      );
      return;
    }

    final prepared = _prepared[preparedIndex]!;
    final timelineOffsetMs = max(0, effectivePosMs - item.startMs);
    final sourceOffsetMs = calculateSourceOffsetMs(
      timelineOffsetMs: timelineOffsetMs,
      speed: prepared.speed,
      explicitSeek: _explicitSeekPending,
    );
    _explicitSeekPending = false;

    if (sourceOffsetMs >= prepared.durationMs) {
      _lastPlayedItemId = item.id;
      return;
    }

    final oldPlayerIndex = _currentPlayerIndex;
    if (oldPlayerIndex >= 0 && oldPlayerIndex != preparedIndex) {
      unawaited(_players[oldPlayerIndex].stop());
    }
    if (updateEpoch != _timelineEpoch) return;
    _currentPlayerIndex = preparedIndex;
    _activeItemId = item.id;
    _activeItem = item;
    _lastPlayedItemId = item.id;

    final player = _players[preparedIndex];
    final needsSeek = sourceOffsetMs > 0 || !prepared.atStart;
    final targetSpeed = calculateAudioPlaybackSpeed(
      ttsSpeed: prepared.speed,
      videoSpeed: state.playbackSpeed,
    );
    final needsSpeed = (prepared.appliedSpeed - targetSpeed).abs() > 0.001;
    final needsVolume = (prepared.appliedVolume - _volume).abs() > 0.001;

    if (needsSeek) {
      await player.seek(Duration(milliseconds: sourceOffsetMs));
    }
    if (needsSpeed) {
      prepared.appliedSpeed = targetSpeed;
      await player.setSpeed(targetSpeed);
    }
    if (needsVolume) {
      prepared.appliedVolume = _volume;
      await player.setVolume(_volume);
    }
    if (updateEpoch != _timelineEpoch) return;
    prepared.atStart = false;
    unawaited(player.play());
    _preloadAfter(item);
  }

  Future<void> onSeek(int targetPositionMs) async {
    _timelineEpoch++;
    _pendingVideoState = null;
    _explicitSeekPending = true;
    _needsResyncAfterInterruption = false;
    _activeItemId = -1;
    _activeItem = null;
    _lastPlayedItemId = -1;
    await Future.wait(_players.map((player) => player.stop()));
    _currentPlayerIndex = -1;
    for (final p in _prepared) {
      p?.atStart = false;
    }

    final effectivePosMs = calculateEffectivePositionMs(
      videoPositionMs: targetPositionMs,
      syncOffsetMs: _syncOffsetMs,
    );
    final item = _document?.getActiveItem(effectivePosMs);
    if (item != null && _hasUsableAudio(item)) {
      final loadedIndex = _prepared.indexWhere(
        (prepared) => prepared?.itemId == item.id,
      );
      if (loadedIndex == -1) {
        await _prepareItem(item, 0);
      }
    } else {
      _preloadNext(effectivePosMs);
    }
  }

  Future<void> pause() async {
    if (_currentPlayerIndex >= 0 && _players[_currentPlayerIndex].playing) {
      await _players[_currentPlayerIndex].pause();
    }
  }

  Future<void> resume() async {
    if (!_enabled || _currentPlayerIndex < 0) return;
    final player = _players[_currentPlayerIndex];
    if (!player.isCompleted) {
      unawaited(player.play());
    }
  }

  Future<void> stop() async {
    final needsStop =
        _currentPlayerIndex != -1 ||
        _activeItemId != -1 ||
        _players[0].playing ||
        _players[1].playing ||
        _prepared[0] != null ||
        _prepared[1] != null;
    _currentPlayerIndex = -1;
    _activeItemId = -1;
    _activeItem = null;
    for (final p in _prepared) {
      p?.atStart = false;
    }
    if (!needsStop) return;
    await Future.wait(_players.map((player) => player.stop()));
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _invalidateLoads();
    await Future.wait(_players.map((player) => player.dispose()));
  }

  Future<bool> _prepareItem(SubtitleItem item, int playerIndex) async {
    if (_disposed || !_enabled || !_hasUsableAudio(item)) return false;
    final path = item.audioFilePath!;
    final existing = _prepared[playerIndex];
    if (existing?.itemId == item.id && existing?.path == path && existing!.atStart) {
      return true;
    }
    if (_preparingItemIds[playerIndex] != null) return false;
    if (playerIndex == _currentPlayerIndex && _activeItemId != -1) return false;

    final file = File(path);
    if (!await file.exists()) {
      item.audioFilePath = null;
      return false;
    }

    final epoch = ++_loadEpochs[playerIndex];
    _preparingItemIds[playerIndex] = item.id;
    try {
      // Chờ lệnh stop() của lần setDocument trước kết thúc để không đua với setFilePath mới.
      await _pendingStopFuture;
      if (_disposed || !_enabled || epoch != _loadEpochs[playerIndex]) {
        return false;
      }
      final player = _players[playerIndex];
      if (player.playing || existing != null) {
        await player.stop();
      }
      final duration = await player.setFilePath(path);
      if (_disposed || epoch != _loadEpochs[playerIndex]) return false;
      final durationMs = duration?.inMilliseconds ?? item.audioDurationMs;
      if (durationMs <= 0) return false;
      item.audioDurationMs = durationMs;
      final speed = calculatePlaybackSpeed(
        audioDurationMs: durationMs,
        subtitleDurationMs: item.endMs - item.startMs,
      );
      item.playbackSpeed = speed;
      final effectiveSpeed = calculateAudioPlaybackSpeed(
        ttsSpeed: speed,
        videoSpeed: _lastVideoSpeed,
      );
      if ((player.speed - effectiveSpeed).abs() > 0.001) {
        await player.setSpeed(effectiveSpeed);
      }
      await player.setVolume(_volume);
      await _applyToneToPlayer(playerIndex);
      _prepared[playerIndex] = _PreparedAudio(
        itemId: item.id,
        path: path,
        durationMs: durationMs,
        speed: speed,
        appliedSpeed: effectiveSpeed,
        appliedVolume: _volume,
        atStart: true,
      );
      return true;
    } catch (error) {
      debugPrint('TtsAudioScheduler prepare #${item.id} error: $error');
      _prepared[playerIndex] = null;
      return false;
    } finally {
      if (epoch == _loadEpochs[playerIndex]) {
        _preparingItemIds[playerIndex] = null;
      }
    }
  }

  Future<void> _resyncOnce(
    TtsPlayerBackend player,
    SubtitleItem item,
    int effectivePositionMs, {
    int minDriftMs = resyncThresholdMs,
  }) async {
    final prepared = _prepared[_currentPlayerIndex];
    if (prepared == null) return;
    final expectedMs = calculateSourceOffsetMs(
      timelineOffsetMs: max(0, effectivePositionMs - item.startMs),
      speed: prepared.speed,
      explicitSeek: true,
    ).clamp(0, prepared.durationMs);
    final actualMs = await player.getExactPositionMs();
    final driftMs = (actualMs - expectedMs).abs();
    if (driftMs > minDriftMs && expectedMs < prepared.durationMs) {
      prepared.atStart = false;
      await player.seek(Duration(milliseconds: expectedMs));
    }
  }

  Future<void> _stopCurrentAudio() async {
    if (_currentPlayerIndex >= 0) {
      await _players[_currentPlayerIndex].stop();
    }
    _currentPlayerIndex = -1;
    _activeItemId = -1;
    _activeItem = null;
  }

  void _preloadAfter(SubtitleItem current) {
    final items = _document?.items;
    if (items == null) return;
    final index = items.indexWhere((item) => item.id == current.id);
    if (index == -1) return;
    for (var nextIndex = index + 1; nextIndex < items.length; nextIndex++) {
      final candidate = items[nextIndex];
      if (_hasUsableAudio(candidate)) {
        if (_prepared.any((prepared) => prepared?.itemId == candidate.id)) {
          return;
        }
        final standbyIndex = _currentPlayerIndex == 0 ? 1 : 0;
        unawaited(_prepareItem(candidate, standbyIndex));
        return;
      }
    }
  }

  void _preloadNext(int positionMs) {
    final item = _itemAtOrAfter(positionMs);
    if (item == null) return;
    if (_prepared.any((prepared) => prepared?.itemId == item.id)) return;
    final standbyIndex = _currentPlayerIndex == 0 ? 1 : 0;
    unawaited(_prepareItem(item, standbyIndex));
  }

  SubtitleItem? _itemAtOrAfter(int positionMs) {
    final items = _document?.items;
    if (items == null) return null;
    for (final item in items) {
      if (item.endMs > positionMs && _hasUsableAudio(item)) return item;
    }
    return null;
  }

  bool _hasUsableAudio(SubtitleItem item) =>
      item.audioFilePath != null && item.audioFilePath!.trim().isNotEmpty;

  void _invalidateLoads() {
    for (var index = 0; index < _loadEpochs.length; index++) {
      _loadEpochs[index]++;
      _preparingItemIds[index] = null;
      _prepared[index] = null;
    }
  }

  static double calculatePlaybackSpeed({
    required int audioDurationMs,
    required int subtitleDurationMs,
  }) {
    final safeSubtitleDuration = max(200, subtitleDurationMs);
    if (audioDurationMs <= safeSubtitleDuration || audioDurationMs <= 0) {
      return 1;
    }
    final factor = (audioDurationMs / safeSubtitleDuration).clamp(1.0, 2.2);
    return (factor * 10).round() / 10;
  }

  @visibleForTesting
  static double calculateAudioPlaybackSpeed({
    required double ttsSpeed,
    required double videoSpeed,
  }) {
    return ttsSpeed.clamp(0.5, 2.2) * videoSpeed.clamp(0.5, 2.0);
  }

  @visibleForTesting
  static int calculateEffectivePositionMs({
    required int videoPositionMs,
    required int syncOffsetMs,
  }) => videoPositionMs - syncOffsetMs.clamp(minSyncOffsetMs, maxSyncOffsetMs);

  @visibleForTesting
  static int calculateSourceOffsetMs({
    required int timelineOffsetMs,
    required double speed,
    required bool explicitSeek,
  }) {
    final safeTimelineOffset = max(0, timelineOffsetMs);
    if (!explicitSeek && safeTimelineOffset <= lateStartToleranceMs) return 0;
    return (safeTimelineOffset * speed.clamp(0.5, 2.2)).round();
  }

  /// Quy đổi hai thông số Độ ấm (warmth) và Độ sáng (brightness) sang mức dB cho từng band EQ.
  @visibleForTesting
  static double computeEqualizerBandGainDb({
    required double centerFrequencyHz,
    required double warmth,
    required double brightness,
    required double minDb,
    required double maxDb,
  }) {
    final w = warmth.clamp(-1.0, 1.0);
    final b = brightness.clamp(-1.0, 1.0);
    double gain = 0.0;

    if (centerFrequencyHz <= 140) {
      // Dải trầm nền: tăng nhẹ khi tăng độ ấm
      gain = w * 4.0;
    } else if (centerFrequencyHz <= 450) {
      // Dải trung trầm (độ dày và độ ấm của giọng nói)
      gain = w * 6.0;
    } else if (centerFrequencyHz < 2200) {
      // Dải trung (900Hz - 2kHz): giảm nhẹ khi cần bớt chói/the thé hoặc làm ấm giọng
      final deHarsh = (b < 0 ? b * 2.5 : b * 1.5) - (w > 0 ? w * 1.8 : 0.0);
      gain = deHarsh;
    } else if (centerFrequencyHz < 6500) {
      // Dải 2.2kHz - 6.5kHz: vùng gây cảm giác "the thé", giảm mạnh khi kéo brightness < 0
      gain = b < 0 ? b * 8.5 : b * 5.0;
    } else {
      // Dải treble cao (>= 6.5kHz): độ sáng và độ xì âm
      gain = b < 0 ? b * 9.0 : b * 6.0;
    }

    return gain.clamp(minDb, maxDb).toDouble();
  }
}
