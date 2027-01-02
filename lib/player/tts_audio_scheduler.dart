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
  bool get isHealthy;
  bool get supportsExactProgressCheck;
  double get speed;
  Duration get position;

  Future<Duration?> setFilePath(String path);
  Future<bool> play();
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
  Future<bool> recover({bool forceRebuild = true});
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
  bool get isHealthy => true;

  @override
  bool get supportsExactProgressCheck => false;

  @override
  double get speed => _player.speed;

  @override
  Duration get position => _player.position;

  @override
  Future<Duration?> setFilePath(String path) => _player.setFilePath(path);

  @override
  Future<bool> play() async {
    // just_audio's play() resolves only when playback finishes/stops, so keep it fire-and-forget.
    unawaited(
      _player.play().catchError((Object error) {
        debugPrint('_JustAudioTtsPlayer play error: $error');
      }),
    );
    return true;
  }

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
  Future<bool> recover({bool forceRebuild = true}) async => true;

  @override
  Future<void> dispose() => _player.dispose();
}

class _IosChannelTtsPlayer implements TtsPlayerBackend {
  static const MethodChannel _channel = MethodChannel(
    'com.ksub.app/ios_tts_player',
  );
  static const List<double> _eqBandsHz = [60.0, 230.0, 910.0, 3600.0, 14000.0];
  static const Duration _loadTimeout = Duration(seconds: 4);
  static const Duration _playTimeout = Duration(seconds: 2);
  static const Duration _controlTimeout = Duration(milliseconds: 1500);
  static const Duration _recoverTimeout = Duration(seconds: 4);
  static int _nextPlayerId = 1;
  static final Map<int, _IosChannelTtsPlayer> _instances = {};
  static bool _handlerRegistered = false;

  static void _ensureHandlerRegistered() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments;
      if (args is! Map) return;
      final id = (args['playerId'] as num?)?.toInt();
      if (id == null) return;
      final instance = _instances[id];
      if (instance == null) return;

      if (call.method == 'onCompleted') {
        instance._handleNativeCompleted();
      } else if (call.method == 'onStateChanged') {
        final playing = args['playing'] == true;
        final error = args['error'] as String?;
        instance._handleNativeStateChanged(playing: playing, error: error);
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
  bool _needsRecovery = false;
  int _playAttemptEpoch = 0;

  _IosChannelTtsPlayer() : _playerId = _nextPlayerId++ {
    _ensureHandlerRegistered();
    _instances[_playerId] = this;
  }

  void _handleNativeCompleted() {
    if (_disposed) return;
    _playAttemptEpoch++;
    _playing = false;
    _completed = true;
    _playWatch.stop();
    _playWatch.reset();
    _basePositionMs = _durationMs;
  }

  void _handleNativeStateChanged({required bool playing, String? error}) {
    if (_disposed) return;
    _playAttemptEpoch++;
    _playing = playing;
    if (playing) {
      _completed = false;
      _needsRecovery = false;
      _playWatch.start();
    } else {
      _playWatch.stop();
      if (error != null && error.isNotEmpty) {
        _needsRecovery = true;
        debugPrint('_IosChannelTtsPlayer #$_playerId native error: $error');
      }
    }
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
  bool get isHealthy => !_disposed && !_needsRecovery;

  @override
  bool get supportsExactProgressCheck => true;

  @override
  double get speed => _speed;

  @override
  Duration get position => Duration(milliseconds: _estimatedPositionMs());

  @override
  Future<Duration?> setFilePath(String path) async {
    if (_disposed) return null;
    _playAttemptEpoch++;
    _playing = false;
    _completed = false;
    _playWatch.stop();
    _playWatch.reset();
    _basePositionMs = 0;
    try {
      final durMs = await _channel
          .invokeMethod<int>('setFilePath', {
            'playerId': _playerId,
            'path': path,
          })
          .timeout(_loadTimeout);
      if (durMs == null || durMs <= 0) {
        _durationMs = 0;
        return null;
      }
      _durationMs = durMs;
      return Duration(milliseconds: durMs);
    } catch (e) {
      _needsRecovery = true;
      _durationMs = 0;
      rethrow;
    }
  }

  @override
  Future<bool> play() async {
    if (_disposed) return false;
    if (_completed) {
      _basePositionMs = 0;
      _completed = false;
    }
    final attempt = ++_playAttemptEpoch;
    try {
      final ok = await _channel
          .invokeMethod<bool>('play', {'playerId': _playerId})
          .timeout(_playTimeout);
      if (_disposed || attempt != _playAttemptEpoch) {
        return _playing;
      }
      if (ok == true) {
        _playing = true;
        _needsRecovery = false;
        _playWatch.start();
        return true;
      }
      _playing = false;
      _needsRecovery = true;
      _playWatch.stop();
      return false;
    } catch (e) {
      if (!_disposed && attempt == _playAttemptEpoch) {
        _playing = false;
        _needsRecovery = true;
        _playWatch.stop();
      }
      debugPrint('_IosChannelTtsPlayer #$_playerId play error: $e');
      return false;
    }
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    _playAttemptEpoch++;
    _basePositionMs = _estimatedPositionMs();
    _playWatch.stop();
    _playWatch.reset();
    _playing = false;
    try {
      await _channel
          .invokeMethod('pause', {'playerId': _playerId})
          .timeout(_controlTimeout);
    } catch (e) {
      _needsRecovery = true;
      rethrow;
    }
  }

  @override
  Future<void> stop() async {
    if (_disposed) return;
    _playAttemptEpoch++;
    _playing = false;
    _completed = false;
    _playWatch.stop();
    _playWatch.reset();
    _basePositionMs = 0;
    try {
      await _channel
          .invokeMethod('stop', {'playerId': _playerId})
          .timeout(_controlTimeout);
    } catch (e) {
      _needsRecovery = true;
      rethrow;
    }
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed) return;
    _playAttemptEpoch++;
    final targetMs = max(0, position.inMilliseconds);
    _basePositionMs = _durationMs > 0 ? targetMs.clamp(0, _durationMs) : targetMs;
    _completed = false;
    _playWatch.reset();
    if (_playing) _playWatch.start();
    try {
      final ok = await _channel
          .invokeMethod<bool>('seek', {
            'playerId': _playerId,
            'positionMs': _basePositionMs,
          })
          .timeout(_playTimeout);
      if (ok == false) {
        _playing = false;
        _needsRecovery = true;
        _playWatch.stop();
      }
    } catch (e) {
      _needsRecovery = true;
      rethrow;
    }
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
    try {
      await _channel
          .invokeMethod('setSpeed', {'playerId': _playerId, 'speed': speed})
          .timeout(_controlTimeout);
    } catch (e) {
      _needsRecovery = true;
      rethrow;
    }
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_disposed) return;
    try {
      await _channel
          .invokeMethod('setVolume', {'playerId': _playerId, 'volume': volume})
          .timeout(_controlTimeout);
    } catch (e) {
      _needsRecovery = true;
      rethrow;
    }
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
    try {
      await _channel
          .invokeMethod('setVoiceTone', {
            'playerId': _playerId,
            'pitch': pitch,
            'eqEnabled': eqActive,
            'bandGainsDb': gains,
          })
          .timeout(_controlTimeout);
    } catch (e) {
      _needsRecovery = true;
      rethrow;
    }
  }

  @override
  Future<int> getExactPositionMs() async {
    if (_disposed) return 0;
    try {
      final ms = await _channel
          .invokeMethod<int>('getPositionMs', {'playerId': _playerId})
          .timeout(_controlTimeout);
      if (ms != null) {
        _basePositionMs = ms;
        _playWatch.reset();
        if (_playing) _playWatch.start();
        return ms;
      }
      return _estimatedPositionMs();
    } catch (e) {
      _needsRecovery = true;
      return _estimatedPositionMs();
    }
  }

  @override
  Future<bool> recover({bool forceRebuild = true}) async {
    if (_disposed) return false;
    _playAttemptEpoch++;
    if (forceRebuild) {
      _playing = false;
      _playWatch.stop();
      _playWatch.reset();
    }
    try {
      final ok = await _channel
          .invokeMethod<bool>('recover', {
            'playerId': _playerId,
            'forceRebuild': forceRebuild,
          })
          .timeout(_recoverTimeout);
      if (ok == true) {
        _needsRecovery = false;
        return true;
      }
      _needsRecovery = true;
      return false;
    } catch (e) {
      _needsRecovery = true;
      debugPrint('_IosChannelTtsPlayer #$_playerId recover error: $e');
      return false;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _playAttemptEpoch++;
    _playing = false;
    _playWatch.stop();
    _instances.remove(_playerId);
    try {
      await _channel
          .invokeMethod('dispose', {'playerId': _playerId})
          .timeout(_playTimeout);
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
  static const Duration backendOpTimeout = Duration(seconds: 3);
  static const Duration recoverOpTimeout = Duration(seconds: 4);
  static const int maxRecoveryAttemptsPerItem = 2;
  static const int progressCheckIntervalMs = 1800;

  late final List<TtsPlayerBackend> _players;
  final List<_PreparedAudio?> _prepared = [null, null];
  final List<int?> _preparingItemIds = [null, null];
  final List<bool> _recoveringSlots = [false, false];
  final List<int> _loadEpochs = [0, 0];
  final List<String?> _appliedToneKeys = [null, null];
  final List<int> _lastProgressCheckVideoPosMs = [-1, -1];
  final List<int> _lastProgressCheckPlayerPosMs = [-1, -1];

  SubtitleDocument? _document;
  int _currentPlayerIndex = -1;
  int _activeItemId = -1;
  SubtitleItem? _activeItem;
  int _lastPlayedItemId = -1;
  int _recoveryItemId = -1;
  int _recoveryAttemptsForItem = 0;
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

  void _resetProgressTracking([int? slotIndex]) {
    if (slotIndex != null) {
      _lastProgressCheckVideoPosMs[slotIndex] = -1;
      _lastProgressCheckPlayerPosMs[slotIndex] = -1;
      return;
    }
    _lastProgressCheckVideoPosMs[0] = -1;
    _lastProgressCheckVideoPosMs[1] = -1;
    _lastProgressCheckPlayerPosMs[0] = -1;
    _lastProgressCheckPlayerPosMs[1] = -1;
  }

  void _resetRecoveryCounter() {
    _recoveryItemId = -1;
    _recoveryAttemptsForItem = 0;
  }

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
    _needsResyncAfterInterruption = false;
    _resetRecoveryCounter();
    _resetProgressTracking();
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
      // Lưu Future stop() đã bọc timeout + catchError để _prepareItem/warmUp chờ xong
      // mà không bao giờ bị "đầu độc" vĩnh viễn nếu backend ném lỗi.
      _pendingStopFuture = stop()
          .timeout(backendOpTimeout)
          .catchError((Object e) {
            debugPrint('TtsAudioScheduler setDocument stop error: $e');
          });
    } else {
      _pendingStopFuture = Future<void>.value();
    }
  }

  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    _resetRecoveryCounter();
    _resetProgressTracking();
    if (!enabled) {
      _timelineEpoch++;
      _pendingVideoState = null;
      _lastPlayedItemId = -1;
      _needsResyncAfterInterruption = false;
      await stop()
          .timeout(backendOpTimeout)
          .catchError((Object e) {
            debugPrint('TtsAudioScheduler setEnabled(false) stop error: $e');
          });
    } else {
      _lastPlayedItemId = -1;
    }
  }

  /// Kiểm tra hoặc dựng lại backend TTS (ví dụ sau khi quay lại app hoặc bật lại lồng tiếng).
  Future<void> recoverBackends({bool forceRebuild = false}) async {
    if (_disposed) return;
    _timelineEpoch++;
    _resetRecoveryCounter();
    _resetProgressTracking();
    final invalidated = <bool>[false, false];

    await Future.wait(
      List<Future<void>>.generate(_players.length, (index) async {
        final player = _players[index];
        final wasUnhealthy = !player.isHealthy;
        final shouldRebuild = forceRebuild || wasUnhealthy;
        if (!shouldRebuild && !player.playing) {
          return;
        }
        final wasPlaying = player.playing;
        try {
          await player
              .recover(forceRebuild: shouldRebuild)
              .timeout(recoverOpTimeout);
        } catch (e) {
          debugPrint('TtsAudioScheduler recover slot $index error: $e');
        }
        final stoppedByRecover = wasPlaying && !player.playing;
        if (shouldRebuild || stoppedByRecover) {
          invalidated[index] = true;
          _loadEpochs[index]++;
          _preparingItemIds[index] = null;
          _prepared[index] = null;
          _appliedToneKeys[index] = null;
        }
      }),
    );

    if (_disposed) return;
    if (invalidated[0] || invalidated[1]) {
      _currentPlayerIndex = -1;
      _activeItemId = -1;
      _activeItem = null;
      _lastPlayedItemId = -1;
      _explicitSeekPending = true;
      _needsResyncAfterInterruption = true;
    }

    if (!_enabled) return;
    final latest = _lastRawVideoState;
    if (latest != null &&
        latest.isPlaying &&
        !latest.isBuffering &&
        !latest.isScrubbing) {
      unawaited(
        onVideoStateUpdate(
          positionMs: _estimateCurrentRawPositionMs(latest),
          isPlaying: latest.isPlaying,
          isBuffering: latest.isBuffering,
          isScrubbing: latest.isScrubbing,
          playbackSpeed: latest.playbackSpeed,
        ),
      );
    }
  }

  /// Tự kiểm tra và phục hồi phiên âm thanh sau khi app quay lại từ nền/gián đoạn.
  Future<void> recoverAfterResume() async {
    if (_disposed || !_enabled) return;
    await recoverBackends(forceRebuild: false);
  }

  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0, 1);
    await Future.wait(
      List<Future<void>>.generate(_players.length, (index) async {
        try {
          await _players[index].setVolume(_volume).timeout(backendOpTimeout);
          final prepared = _prepared[index];
          if (prepared != null) {
            prepared.appliedVolume = _volume;
          }
        } catch (e) {
          debugPrint('TtsAudioScheduler setVolume slot $index error: $e');
        }
      }),
    );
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
        _triggerPlayWithRecovery(
          _currentPlayerIndex,
          matched,
          effectivePos,
          _timelineEpoch,
        );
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
    try {
      await _players[index]
          .setVoiceTone(
            pitch: _pitch,
            warmth: _warmth,
            brightness: _brightness,
          )
          .timeout(backendOpTimeout);
      _appliedToneKeys[index] = key;
    } catch (e) {
      debugPrint('TtsAudioScheduler setVoiceTone slot $index error: $e');
    }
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

  void _triggerPlayWithRecovery(
    int playerIndex,
    SubtitleItem item,
    int effectivePosMs,
    int updateEpoch,
  ) {
    if (_disposed || !_enabled || playerIndex < 0 || playerIndex >= _players.length) {
      return;
    }
    final player = _players[playerIndex];
    final playFuture = player.play();
    unawaited(
      playFuture
          .timeout(backendOpTimeout)
          .then((ok) {
            if (_disposed ||
                !_enabled ||
                updateEpoch != _timelineEpoch ||
                _activeItemId != item.id ||
                _currentPlayerIndex != playerIndex) {
              return;
            }
            if ((!ok || !player.isHealthy) && !player.isCompleted) {
              unawaited(
                _recoverSlotAndReplay(
                  playerIndex,
                  item,
                  effectivePosMs,
                  updateEpoch,
                ),
              );
            }
          })
          .catchError((Object error) {
            debugPrint(
              'TtsAudioScheduler play #${item.id} slot $playerIndex error: $error',
            );
            if (_disposed ||
                !_enabled ||
                updateEpoch != _timelineEpoch ||
                _activeItemId != item.id ||
                _currentPlayerIndex != playerIndex) {
              return;
            }
            unawaited(
              _recoverSlotAndReplay(
                playerIndex,
                item,
                effectivePosMs,
                updateEpoch,
              ),
            );
          }),
    );
  }

  Future<void> _recoverSlotAndReplay(
    int playerIndex,
    SubtitleItem item,
    int effectivePosMs,
    int updateEpoch,
  ) async {
    if (_disposed ||
        !_enabled ||
        updateEpoch != _timelineEpoch ||
        playerIndex < 0 ||
        playerIndex >= _players.length ||
        _recoveringSlots[playerIndex]) {
      return;
    }
    if (_recoveryItemId != item.id) {
      _recoveryItemId = item.id;
      _recoveryAttemptsForItem = 0;
    }
    if (_recoveryAttemptsForItem >= maxRecoveryAttemptsPerItem) {
      return;
    }
    _recoveryAttemptsForItem++;
    _recoveringSlots[playerIndex] = true;
    try {
      debugPrint(
        'TtsAudioScheduler recovering slot $playerIndex for #${item.id} '
        '(attempt $_recoveryAttemptsForItem/$maxRecoveryAttemptsPerItem)',
      );
      _loadEpochs[playerIndex]++;
      _preparingItemIds[playerIndex] = null;
      _prepared[playerIndex] = null;
      _appliedToneKeys[playerIndex] = null;
      _resetProgressTracking(playerIndex);
      if (_currentPlayerIndex == playerIndex) {
        _currentPlayerIndex = -1;
        _activeItemId = -1;
        _activeItem = null;
      }

      try {
        await _players[playerIndex]
            .recover(forceRebuild: true)
            .timeout(recoverOpTimeout);
      } catch (e) {
        debugPrint('TtsAudioScheduler recover slot $playerIndex failed: $e');
      }

      if (_disposed || !_enabled || updateEpoch != _timelineEpoch) return;
      final ready = await _prepareItem(
        item,
        playerIndex,
        allowDuringRecovery: true,
      );
      if (!ready || _disposed || !_enabled || updateEpoch != _timelineEpoch) {
        return;
      }
      final latest = _lastRawVideoState;
      if (latest == null ||
          !latest.isPlaying ||
          latest.isBuffering ||
          latest.isScrubbing) {
        return;
      }
      _explicitSeekPending = true;
      _lastPlayedItemId = -1;
      unawaited(
        onVideoStateUpdate(
          positionMs: _estimateCurrentRawPositionMs(latest),
          isPlaying: latest.isPlaying,
          isBuffering: latest.isBuffering,
          isScrubbing: latest.isScrubbing,
          playbackSpeed: latest.playbackSpeed,
        ),
      );
    } finally {
      _recoveringSlots[playerIndex] = false;
    }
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
      final slot = _currentPlayerIndex;
      if (_recoveringSlots[slot]) return;
      final player = _players[slot];
      final prepared = _prepared[slot];
      if (!player.isHealthy) {
        unawaited(_recoverSlotAndReplay(slot, item, effectivePosMs, updateEpoch));
        return;
      }
      if (prepared != null) {
        final effectiveSpeed = calculateAudioPlaybackSpeed(
          ttsSpeed: prepared.speed,
          videoSpeed: state.playbackSpeed,
        );
        if ((prepared.appliedSpeed - effectiveSpeed).abs() > 0.001) {
          try {
            await player.setSpeed(effectiveSpeed).timeout(backendOpTimeout);
            prepared.appliedSpeed = effectiveSpeed;
          } catch (e) {
            debugPrint('TtsAudioScheduler setSpeed slot $slot error: $e');
            unawaited(_recoverSlotAndReplay(slot, item, effectivePosMs, updateEpoch));
            return;
          }
        }
      }
      if (_needsResyncAfterInterruption) {
        _needsResyncAfterInterruption = false;
        await _resyncOnce(player, item, effectivePosMs);
      }
      if (updateEpoch != _timelineEpoch) return;
      if (!player.playing && !player.isCompleted) {
        _triggerPlayWithRecovery(slot, item, effectivePosMs, updateEpoch);
      } else if (player.playing &&
          !player.isCompleted &&
          prepared != null &&
          player.supportsExactProgressCheck) {
        final lastVideoPos = _lastProgressCheckVideoPosMs[slot];
        if (lastVideoPos < 0 || effectivePosMs < lastVideoPos) {
          _lastProgressCheckVideoPosMs[slot] = effectivePosMs;
          _lastProgressCheckPlayerPosMs[slot] = player.position.inMilliseconds;
        } else if (effectivePosMs - lastVideoPos >= progressCheckIntervalMs) {
          final actualMs = await player
              .getExactPositionMs()
              .timeout(backendOpTimeout)
              .catchError((Object _) => _lastProgressCheckPlayerPosMs[slot]);
          if (updateEpoch != _timelineEpoch || _activeItemId != item.id) return;
          final expectedMs = calculateSourceOffsetMs(
            timelineOffsetMs: max(0, effectivePosMs - item.startMs),
            speed: prepared.speed,
            explicitSeek: true,
          );
          final prevPlayerPos = _lastProgressCheckPlayerPosMs[slot];
          final frozen = actualMs <= prevPlayerPos + 20;
          final severelyBehind = expectedMs - actualMs >= 1200;
          if ((frozen || severelyBehind) &&
              expectedMs < prepared.durationMs - 200) {
            unawaited(
              _recoverSlotAndReplay(slot, item, effectivePosMs, updateEpoch),
            );
            return;
          }
          _lastProgressCheckVideoPosMs[slot] = effectivePosMs;
          _lastProgressCheckPlayerPosMs[slot] = actualMs;
        }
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

    final player = _players[preparedIndex];
    if (!player.isHealthy) {
      unawaited(
        _recoverSlotAndReplay(preparedIndex, item, effectivePosMs, updateEpoch),
      );
      return;
    }

    final oldPlayerIndex = _currentPlayerIndex;
    if (oldPlayerIndex >= 0 && oldPlayerIndex != preparedIndex) {
      unawaited(
        _players[oldPlayerIndex]
            .stop()
            .timeout(backendOpTimeout)
            .catchError((Object e) {
              debugPrint(
                'TtsAudioScheduler stop old slot $oldPlayerIndex error: $e',
              );
            }),
      );
    }
    if (updateEpoch != _timelineEpoch) return;
    _currentPlayerIndex = preparedIndex;
    _activeItemId = item.id;
    _activeItem = item;
    _lastPlayedItemId = item.id;
    _lastProgressCheckVideoPosMs[preparedIndex] = effectivePosMs;
    _lastProgressCheckPlayerPosMs[preparedIndex] = sourceOffsetMs;

    final needsSeek = sourceOffsetMs > 0 || !prepared.atStart;
    final targetSpeed = calculateAudioPlaybackSpeed(
      ttsSpeed: prepared.speed,
      videoSpeed: state.playbackSpeed,
    );
    final needsSpeed = (prepared.appliedSpeed - targetSpeed).abs() > 0.001;
    final needsVolume = (prepared.appliedVolume - _volume).abs() > 0.001;

    try {
      if (needsSeek) {
        await player
            .seek(Duration(milliseconds: sourceOffsetMs))
            .timeout(backendOpTimeout);
      }
      if (needsSpeed) {
        await player.setSpeed(targetSpeed).timeout(backendOpTimeout);
        prepared.appliedSpeed = targetSpeed;
      }
      if (needsVolume) {
        await player.setVolume(_volume).timeout(backendOpTimeout);
        prepared.appliedVolume = _volume;
      }
    } catch (e) {
      debugPrint(
        'TtsAudioScheduler prepare-to-play #${item.id} slot $preparedIndex error: $e',
      );
      unawaited(
        _recoverSlotAndReplay(preparedIndex, item, effectivePosMs, updateEpoch),
      );
      return;
    }
    if (updateEpoch != _timelineEpoch) return;
    prepared.atStart = false;
    _triggerPlayWithRecovery(preparedIndex, item, effectivePosMs, updateEpoch);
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
    _resetRecoveryCounter();
    _resetProgressTracking();
    await Future.wait(
      List<Future<void>>.generate(_players.length, (index) async {
        try {
          await _players[index].stop().timeout(backendOpTimeout);
        } catch (e) {
          debugPrint('TtsAudioScheduler onSeek stop slot $index error: $e');
        }
      }),
    );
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
      _resetProgressTracking(_currentPlayerIndex);
      try {
        await _players[_currentPlayerIndex].pause().timeout(backendOpTimeout);
      } catch (e) {
        debugPrint('TtsAudioScheduler pause error: $e');
      }
    }
  }

  Future<void> resume() async {
    if (!_enabled || _currentPlayerIndex < 0) return;
    final slot = _currentPlayerIndex;
    final player = _players[slot];
    final item = _activeItem;
    if (!player.isHealthy) {
      unawaited(recoverBackends(forceRebuild: false));
      return;
    }
    if (!player.isCompleted) {
      if (item != null) {
        final rawPos = _lastRawVideoState != null
            ? _estimateCurrentRawPositionMs(_lastRawVideoState!)
            : item.startMs;
        final effectivePos = calculateEffectivePositionMs(
          videoPositionMs: rawPos,
          syncOffsetMs: _syncOffsetMs,
        );
        _triggerPlayWithRecovery(slot, item, effectivePos, _timelineEpoch);
      } else {
        unawaited(player.play().timeout(backendOpTimeout).catchError((_) => false));
      }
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
    _resetProgressTracking();
    for (final p in _prepared) {
      p?.atStart = false;
    }
    if (!needsStop) return;
    await Future.wait(
      List<Future<void>>.generate(_players.length, (index) async {
        try {
          await _players[index].stop().timeout(backendOpTimeout);
        } catch (e) {
          debugPrint('TtsAudioScheduler stop slot $index error: $e');
        }
      }),
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _invalidateLoads();
    await Future.wait(
      _players.map(
        (player) => player
            .dispose()
            .timeout(backendOpTimeout)
            .catchError((Object _) {}),
      ),
    );
  }

  Future<bool> _prepareItem(
    SubtitleItem item,
    int playerIndex, {
    bool allowDuringRecovery = false,
  }) async {
    if (_disposed || !_enabled || !_hasUsableAudio(item)) return false;
    if (!allowDuringRecovery && _recoveringSlots[playerIndex]) return false;
    final path = item.audioFilePath!;
    final existing = _prepared[playerIndex];
    if (existing?.itemId == item.id &&
        existing?.path == path &&
        existing!.atStart &&
        _players[playerIndex].isHealthy) {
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
      await _pendingStopFuture
          .timeout(backendOpTimeout)
          .catchError((Object _) {});
      if (_disposed || !_enabled || epoch != _loadEpochs[playerIndex]) {
        return false;
      }
      final player = _players[playerIndex];
      if (!player.isHealthy) {
        await player.recover(forceRebuild: true).timeout(recoverOpTimeout);
        _appliedToneKeys[playerIndex] = null;
        if (_disposed || !_enabled || epoch != _loadEpochs[playerIndex]) {
          return false;
        }
      }
      if (player.playing || existing != null) {
        await player
            .stop()
            .timeout(backendOpTimeout)
            .catchError((Object e) {
              debugPrint(
                'TtsAudioScheduler prepare stop slot $playerIndex error: $e',
              );
            });
      }
      final duration = await player.setFilePath(path).timeout(backendOpTimeout);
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
        await player.setSpeed(effectiveSpeed).timeout(backendOpTimeout);
      }
      await player.setVolume(_volume).timeout(backendOpTimeout);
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
      if (!_players[playerIndex].isHealthy && !allowDuringRecovery) {
        unawaited(
          _players[playerIndex]
              .recover(forceRebuild: true)
              .timeout(recoverOpTimeout)
              .catchError((Object _) => false),
        );
      }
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
    final slot = _currentPlayerIndex;
    if (slot < 0 || slot >= _prepared.length) return;
    final prepared = _prepared[slot];
    if (prepared == null) return;
    final expectedMs = calculateSourceOffsetMs(
      timelineOffsetMs: max(0, effectivePositionMs - item.startMs),
      speed: prepared.speed,
      explicitSeek: true,
    ).clamp(0, prepared.durationMs);
    try {
      final actualMs = await player.getExactPositionMs().timeout(backendOpTimeout);
      final driftMs = (actualMs - expectedMs).abs();
      if (driftMs > minDriftMs && expectedMs < prepared.durationMs) {
        prepared.atStart = false;
        await player
            .seek(Duration(milliseconds: expectedMs))
            .timeout(backendOpTimeout);
        _lastProgressCheckVideoPosMs[slot] = effectivePositionMs;
        _lastProgressCheckPlayerPosMs[slot] = expectedMs;
      }
    } catch (e) {
      debugPrint('TtsAudioScheduler _resyncOnce error: $e');
    }
  }

  Future<void> _stopCurrentAudio() async {
    if (_currentPlayerIndex >= 0) {
      final slot = _currentPlayerIndex;
      _resetProgressTracking(slot);
      try {
        await _players[slot].stop().timeout(backendOpTimeout);
      } catch (e) {
        debugPrint('TtsAudioScheduler _stopCurrentAudio slot $slot error: $e');
      }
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
