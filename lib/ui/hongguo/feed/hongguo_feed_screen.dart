import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'package:dio/dio.dart';
import 'package:media_kit/media_kit.dart';
import 'package:convert/convert.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import '../../../data/model/history_item.dart';
import '../../../data/model/subtitle_document.dart';
import '../../../data/model/voice_model.dart';
import '../../../data/model/watch_later_item.dart';
import '../../../data/repository/history_repository.dart';
import '../../../data/repository/settings_repository.dart';
import '../../../data/repository/watch_later_repository.dart';
import '../../../domain/ai/hongguo_prompt_presets.dart';
import '../../../domain/ai/offline_mlkit_translator.dart';
import '../../../domain/media/audio_extractor.dart';
import '../../../domain/media/hongguo/feed_byte_cache_server.dart';
import '../../../domain/media/hongguo/hongguo_cloud_account_service.dart';
import '../../../domain/media/hongguo/hongguo_codec_capabilities.dart';
import '../../../domain/media/hongguo/hongguo_discovery_service.dart';
import '../../../domain/media/hongguo/hongguo_feed_warmup_service.dart';
import '../../../domain/media/hongguo/hongguo_local_engine.dart';
import '../../../domain/media/hongguo/hongguo_playback_routes.dart';
import '../../../domain/media/hongguo/hongguo_remote_video.dart';
import '../../../domain/media/hongguo/hongguo_similar_engine.dart';
import '../hongguo_related_sheet.dart';
import '../hongguo_resolver_mode_selector.dart';
import '../../../domain/media/hongguo_resolver.dart';
import '../../../domain/media/multi_thread_downloader.dart';
import '../../../domain/media/network_header_helper.dart';
import '../../../domain/media/video_cache_manager.dart';
import '../../../domain/ocr/hongguo_ocr_service.dart';
import '../../../domain/pipeline/subtitling_pipeline.dart';
import '../../../domain/tts/audio_file_validator.dart';
import '../../../domain/tts/tts_background_retry_coordinator.dart';
import '../../../domain/tts/tts_cache_helper.dart';
import '../../../domain/tts/tts_generation_manager.dart';
import '../../../player/app_player_controller.dart';
import '../../../player/tts_audio_scheduler.dart';
import '../../player/dual_volume_sheet.dart';
import '../../player/subtitle_control_sheet.dart';
import '../../player/subtitle_overlay.dart';
import '../../theme/app_theme.dart';
import '../../widgets/custom_prompt_editor_sheet.dart';
import '../../widgets/interactive_ocr_roi_editor.dart';
import '../../widgets/mlkit_translated_text.dart';

export '../../../domain/media/hongguo/hongguo_feed_warmup_service.dart'
    show FeedDramaPageItem;

/// Tính trạng thái ban đầu của nút Tự đổi tập khi mở Feed.
/// Ở trang lướt đề xuất thông thường (`isDramaEpisodeMode == false`), luôn reset về tắt (`false`).
bool resolveHongguoFeedAutoNextOnBootstrap({
  required bool isDramaEpisodeMode,
  required bool persistedSetting,
}) => isDramaEpisodeMode && persistedSetting;

/// Quyết định kích hoạt phát trang mới ngay trong `onPageChanged` hay chờ nhấc tay/dừng cuộn.
/// Khi standby đã pre-render sẵn Frame 0 (`hasStandbyReady == true`), kích hoạt ngay lập tức
/// vì `muteAndPause`/`unmuteAndPlay` đã bất đồng bộ, giúp tắt tiếng video cũ ngay và phát video mới
/// liền mạch mà không bị đứng hình Frame 0 theo đuôi lò xo `ScrollEndNotification`.
bool shouldActivateHongguoPageImmediately({
  required bool hasStandbyReady,
  required bool isPageScrolling,
}) => hasStandbyReady || !isPageScrolling;

/// Ở chế độ toàn màn hình ngang, tự chuyển tập dùng `jumpToPage` để cắt cảnh tức thì (0ms)
/// thay vì trượt dọc 350ms (vốn mất 175ms trước khi chạm mốc 50%).
bool shouldUseInstantAutoNextJump({required bool isLandscapeFullscreen}) =>
    isLandscapeFullscreen;

/// Số tập preload trước theo chế độ: `HF` chỉ preload 1-2 tập (`N+1, N+2`),
/// các chế độ `Local` và `HF+Local` giữ nguyên cửa sổ 5 tập (`N+1..N+5`).
List<int> resolveHongguoFeedPreloadOffsets(String resolverEngine) =>
    SettingsRepository.normalizeHongguoResolverEngine(resolverEngine) == 'hf'
    ? const <int>[1, 2]
    : const <int>[1, 2, 3, 4, 5];

/// Hành động tự động bật phụ đề/lồng tiếng ngay khi mở Feed từ trang chi tiết phim.
enum HongguoFeedInitialAction { none, vietsub, dubbing }

/// Màn hình lướt video ngắn Hồng Quả dạng Shorts / TikTok Feed
/// Thiết kế chuẩn 90% giao diện gốc ByteDance / Douyin Short Drama:
/// - Hai chế độ liền mạch: Lướt khám phá (Discover Feed) và Xem trọn bộ (Drama Episode Mode)
/// - Bottom Sheet chọn tập chuẩn ByteDance với phân trang dải tập (1-30, 31-60...), lưới 6 cột và icon sóng nhạc 'ıll'
/// - Thanh tua Scrubber cảm ứng mượt mà với bong bóng thời gian thực
/// - Bộ điều tốc độ phát (1.0x, 1.25x, 1.5x, 2.0x) và nút xoay toàn màn hình
class HongguoFeedScreen extends StatefulWidget {
  final HongguoDramaDetail? initialDrama;
  final int initialEpisodeIndex;
  final int? initialPositionMs;
  final HongguoFeedInitialAction initialTranslationAction;
  final List<HongguoDramaItem>? discoverDramas;
  @visibleForTesting
  final bool enablePlayer;
  @visibleForTesting
  final bool initialLandscapeFullscreen;
  @visibleForTesting
  static bool? testOverrideEnablePlayer;

  const HongguoFeedScreen({
    super.key,
    this.initialDrama,
    this.initialEpisodeIndex = 1,
    this.initialPositionMs,
    this.initialTranslationAction = HongguoFeedInitialAction.none,
    this.discoverDramas,
    this.enablePlayer = true,
    this.initialLandscapeFullscreen = false,
  });

  @override
  State<HongguoFeedScreen> createState() => _HongguoFeedScreenState();
}

class _HongguoFeedScreenState extends State<HongguoFeedScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final HongguoResolver _resolver = HongguoResolver();
  late PageController _pageController;

  bool get _effectiveEnablePlayer =>
      HongguoFeedScreen.testOverrideEnablePlayer ?? widget.enablePlayer;

  // Danh sách các trang hiện đang hiển thị
  final List<FeedDramaPageItem> _feedItems = [];
  int _currentIndex = 0;
  bool _isLoadingMore = false;
  bool _isInitialFeedLoading = false;
  String? _feedLoadError;

  // Quản lý chế độ: Đang lướt khám phá nhiều phim (false) hay đang xem các tập của 1 phim (true)
  bool _isDramaEpisodeMode = false;
  HongguoDramaDetail? _currentDramaDetail;
  // Lưu lại danh sách khám phá để quay về khi bấm Back
  List<FeedDramaPageItem> _savedDiscoverItems = [];
  int _savedDiscoverIndex = 0;

  // Quản lý 4 Tab khám phá giống app Hồng Quả gốc:
  // 'follow' (Quan tâm) | 'comic' (Mạn kịch) | 'real' (Người thật) | 'discover' (Đề xuất)
  static const String _tabFollow = 'follow';
  static const String _tabComic = 'comic';
  static const String _tabReal = 'real';
  static const String _tabDiscover = 'discover';

  String _currentFeedTab = _tabDiscover;
  HongguoDiscoveryCursor? _comicCursor;
  HongguoDiscoveryCursor? _realCursor;
  HongguoDiscoverySelection? _comicSelectionOverride;
  HongguoDiscoverySelection? _realSelectionOverride;
  int _followSeedOffset = 0;

  void _saveFeedPreferences() {
    if (_settings == null || _isDramaEpisodeMode) return;
    _settings!.hongguoFeedTab = _currentFeedTab;
  }

  // Lưu vị trí video đang xem của từng tab để khôi phục mượt mà như TikTok
  final Map<String, int> _tabCurrentIndices = {
    _tabFollow: 0,
    _tabComic: 0,
    _tabReal: 0,
    _tabDiscover: 0,
  };

  // Cache danh sách cho từng tab để chuyển qua lại mượt mà không phải tải lại
  final List<FeedDramaPageItem> _followFeedItems = [];
  final List<FeedDramaPageItem> _comicFeedItems = [];
  final List<FeedDramaPageItem> _realFeedItems = [];
  final List<FeedDramaPageItem> _discoverFeedItems = [];

  // Pool player tinh gọn chuẩn TikTok: 1 active + tối đa 2 standby (N+1 & N-1 = tối đa 3 decoder,
  // an toàn phần cứng trên mọi máy Android/iOS), kết hợp FeedByteCacheServer nạp trước 1.5MB đầu
  // của N+1..N+4 và giữ chunk của N-1..N-4 trong RAM/Disk LRU.
  static const int _maxStandbyPlayers = 2;
  AppPlayerController? _activeController;
  String? _activeMediaKey;
  final List<_FeedStandbyEntry> _standbyEntries = [];
  int? _activePageIndex;
  int _dramaEpisodeSessionKey = 0;
  int _feedGeneration = 0;
  int _activationRequestId = 0;
  Future<void> _playerSwitchTail = Future<void>.value();

  // Nguồn phát trực tiếp (URL + Content Key CENC) đã nạp trước trong RAM + dedup Future đang bay
  final Map<String, HongguoFeedPreparedSource> _preloadedSources = {};
  final Map<String, Future<HongguoFeedPreparedSource>> _inFlightSourceResolves =
      {};
  final Set<String> _preloadingMediaKeys = {};

  // Bộ điều phối cửa sổ trượt WorkingRange chuẩn `FQVShortVideoListVCPreloadComponent`:
  // KHÔNG hủy preload của N+1..N+5 khi vuốt tiến; chỉ hủy video đã tụt ra ngoài cửa sổ trượt.
  final Map<String, CancelToken> _workingRangeTokens = <String, CancelToken>{};
  int _preloadSchedulerRunId = 0;
  Timer? _bufferingPreloadCancelTimer;
  Timer? _bufferingFullCancelTimer;

  CancelToken _tokenForWorkingRangeKey(String mediaKey) {
    final existing = _workingRangeTokens[mediaKey];
    if (existing != null && !existing.isCancelled) return existing;
    final token = CancelToken();
    _workingRangeTokens[mediaKey] = token;
    return token;
  }

  /// Chỉ hủy các tác vụ preload đã tụt ra ngoài cửa sổ `[centerIndex .. centerIndex + 5]`.
  void _pruneWorkingRangePreloads(int centerIndex) {
    final keepKeys = <String>{};
    for (
      var i = centerIndex;
      i <= math.min(_feedItems.length - 1, centerIndex + 5);
      i++
    ) {
      if (i >= 0) {
        keepKeys.add(_mediaKey(_feedItems[i]));
      }
    }
    final staleKeys = _workingRangeTokens.keys
        .where((k) => !keepKeys.contains(k))
        .toList();
    for (final k in staleKeys) {
      final token = _workingRangeTokens.remove(k);
      if (token != null && !token.isCancelled) {
        token.cancel('Exited working range');
      }
    }
  }

  /// Khi video chính buffering nhẹ (>650ms), chỉ dừng preload các tập xa (N+2..N+5)
  /// và GIỮ NGUYÊN N+1 để tập kế tiếp vẫn sẵn sàng khi vuốt.
  void _cancelFarAheadPreloads(int centerIndex) {
    final keepKeys = <String>{};
    for (
      var i = centerIndex;
      i <= math.min(_feedItems.length - 1, centerIndex + 1);
      i++
    ) {
      if (i >= 0) {
        keepKeys.add(_mediaKey(_feedItems[i]));
      }
    }
    final farKeys = _workingRangeTokens.keys
        .where((k) => !keepKeys.contains(k))
        .toList();
    for (final k in farKeys) {
      final token = _workingRangeTokens.remove(k);
      if (token != null && !token.isCancelled) {
        token.cancel('Bandwidth gatekeeper: deferring far-ahead preload');
      }
    }
  }

  void _cancelBufferingPreloadTimers() {
    _bufferingPreloadCancelTimer?.cancel();
    _bufferingPreloadCancelTimer = null;
    _bufferingFullCancelTimer?.cancel();
    _bufferingFullCancelTimer = null;
  }

  void _cancelCascadingPreload() {
    _cancelBufferingPreloadTimers();
    _preloadSchedulerRunId++;
    for (final token in _workingRangeTokens.values) {
      if (!token.isCancelled) {
        token.cancel('Bandwidth gatekeeper: prioritizing active stream');
      }
    }
    _workingRangeTokens.clear();
  }

  void _scheduleCascadingPreloadIfNeeded() {
    if (!mounted ||
        _isLoadingVideo ||
        _isPlayerBuffering ||
        _isPageScrolling ||
        _activeController == null) {
      return;
    }
    if (!_activeController!.value.isPlaying || _isManuallyPaused) return;
    Future.delayed(const Duration(milliseconds: 240), () {
      if (!mounted ||
          _isLoadingVideo ||
          _isPlayerBuffering ||
          _isPageScrolling ||
          _activeController == null) {
        return;
      }
      if (!_activeController!.value.isPlaying || _isManuallyPaused) return;
      unawaited(_preloadAheadEpisodes(_currentIndex, prepareStandby: true));
    });
  }

  // Watchdog giám sát chống đứng hình & tự phục hồi lỗi luồng (`retryForError` chuẩn TTVideoEngine)
  Timer? _stallWatchdog;
  Duration _lastObservedPos = Duration.zero;
  int _stallTickCount = 0;
  int _bufferingStallTicks = 0;
  int _streamRecoveryAttempt = 0;
  String? _streamRecoveryMediaKey;
  bool _isRecoveringStream = false;
  final Set<String> _excludedRenditionKeysForActive = <String>{};
  final ValueNotifier<int> _standbyRevision = ValueNotifier<int>(0);
  String _preferredQuality = '1080';
  HongguoVideoInfo? _activeVideoInfo;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<bool>? _playingSub;
  Timer? _unexpectedPauseTimer;
  String? _unexpectedPauseMediaKey;
  int _unexpectedPauseResumeCount = 0;

  bool _isLoadingVideo = false;
  bool _showLoadingIndicator = false;
  bool _isPlayerBuffering = false;
  String? _errorMessage;
  bool _isManuallyPaused = false;
  bool _showPlayPauseAnim = false;
  Timer? _loadingIndicatorTimer;

  // Animation thả tim khi double tap
  bool _showHeartAnim = false;
  Offset _heartAnimPos = Offset.zero;

  // Tốc độ phát video & cử chỉ giữ cạnh 2x kiểu TikTok
  double _playbackSpeed = 1.0;
  bool _isTemp2xActive = false;
  bool _isHoldingSide2x = false;
  bool _temp2xWillLock = false;
  bool _is2xLocked = false;
  double _speedBeforeTemp2x = 1.0;
  double _speedBeforeLock2x = 1.0;

  // Trạng thái kéo thanh tua (Scrubber)
  bool _isScrubbing = false;
  double _scrubValue = 0.0; // 0.0 -> 1.0

  // Chế độ xoay màn hình ngang
  bool _isLandscapeFullscreen = false;
  bool _showLandscapeControls = false;
  Timer? _landscapeControlsTimer;
  late final AnimationController _landscapeControlsAnimController;
  late final Animation<double> _landscapeControlsOpacity;
  final ValueNotifier<bool> _landscapeChromeMounted = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<bool> _landscapeControlsVisible = ValueNotifier<bool>(
    false,
  );
  static const Duration _landscapeControlsAutoHideDuration = Duration(
    seconds: 3,
  );

  // Chế độ ẩn toàn bộ giao diện để xem không bị che (Clean View Mode)
  bool _isCleanMode = false;
  double _edgeSwipeDistance = 0.0;

  // Quản lý mở rộng mô tả phim
  bool _isDescriptionExpanded = false;

  // Subscriptions của Player
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<bool>? _bufferingSub;
  Duration _currentPos = Duration.zero;
  Duration _currentDur = Duration.zero;
  final ValueNotifier<int> _playbackRevision = ValueNotifier<int>(0);

  // Cấu hình ứng dụng và phụ đề
  SettingsRepository? _settings;
  String _resolverEngine = 'local';
  bool _isEditingOcrRoi = false;
  bool _isEditingSubtitlePosition = false;
  OcrRoiRect _draftOcrRoi = OcrRoiRect.shortDramaBottom;

  void _startLiveOcrRoiEditor() {
    setState(() {
      _draftOcrRoi =
          _settings?.hongguoOcrRoi ?? OcrRoiRect.shortDramaBottom;
      _isEditingOcrRoi = true;
    });
  }

  // Quản lý Phụ đề & Lồng tiếng trực tiếp trên Feed (Key là duy nhất: {seriesId}_ep{episodeIndex})
  final Map<String, SubtitleDocument> _episodeDocuments = {};

  /// Định danh duy nhất cho tài liệu phụ đề của từng video
  String _getVideoDocKey(FeedDramaPageItem item) {
    return '${item.detail.seriesId}_ep${item.episodeIndex}';
  }

  bool _isTranslationEnabled = true;
  bool _showSaveBtnOutside = false;
  bool _showSimilarBtnOutside = false;
  bool _showHideBtnOutside = false;
  final Set<String> _translatingTitles = <String>{};
  final Set<String> _translatingIntros = <String>{};
  final Set<String> _failedTitlesWhileReady = <String>{};
  final Set<String> _failedIntrosWhileReady = <String>{};
  int _lastObservedModelReadyRev = 0;
  String? _lastNotifiedCurrentTitle;
  String? _lastNotifiedCurrentIntro;
  bool _showSubtitles = true;
  bool _isTtsActive = false;
  TtsAudioScheduler? _ttsScheduler;
  final TtsBackgroundRetryCoordinator _ttsRetryCoordinator =
      TtsBackgroundRetryCoordinator();

  // Trạng thái dịch trực tiếp của tập hiện tại
  bool _isTranslatingCurrent = false;
  bool _translatingWithTts = false;
  double _translationProgress = 0.0;
  String _translationStatus = '';

  // Quản lý Tự động chuyển tập và Dịch trước ngầm (Pre-translation Queue)
  bool _isAutoNextEpisode = false;
  int _preTranslateCount = 2;
  String _preTranslateMode = 'sub_and_tts'; // 'sub_and_tts' | 'sub_only'
  bool _isPreTranslating = false;
  bool _needsPreTranslateReschedule = false;
  int _preTranslateToken = 0;
  StreamSubscription<bool>? _completedSub;
  int? _pendingInitialSeekMs;
  Timer? _pageActivateDebounce;
  bool _isPageScrolling = false;
  bool _isUserDragging = false;
  int? _pendingScrollSettleIndex;
  VoidCallback? _pendingPostActivationTask;
  bool _wasPlayingBeforeBackground = false;
  DateTime _lastHistoryPositionSaveAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastHistorySavedPositionMs = -1;
  String? _lastMarkedWatchedDocKey;
  static const Duration _historyPositionSaveInterval = Duration(seconds: 4);

  /// Reset trạng thái nút Tự đổi tập về tắt hẳn khi rời chế độ xem trọn bộ về trang lướt bình thường.
  void _resetAutoNextState({bool syncPlaylistLoop = true}) {
    _isAutoNextEpisode = false;
    _isPreTranslating = false;
    _needsPreTranslateReschedule = false;
    _preTranslateToken++;
    _settings?.hongguoAutoNextEpisode = false;
    if (syncPlaylistLoop) {
      unawaited(_activeController?.player.setPlaylistMode(PlaylistMode.loop));
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _isLandscapeFullscreen = widget.initialLandscapeFullscreen;
    _landscapeControlsAnimController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 160),
      reverseDuration: const Duration(milliseconds: 120),
    )..addStatusListener(_onLandscapeControlsAnimStatus);
    _landscapeControlsOpacity = CurvedAnimation(
      parent: _landscapeControlsAnimController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    OfflineMlKitTranslator.translationRevision.addListener(
      _onMlKitTranslationRevision,
    );
    _pendingInitialSeekMs =
        (widget.initialPositionMs != null && widget.initialPositionMs! > 0)
        ? widget.initialPositionMs
        : null;
    _initFeedData();
    _pageController = PageController(initialPage: _currentIndex);
    if (_effectiveEnablePlayer) {
      _activeController = AppPlayerController(bufferSizeMb: 32);
      _listenToPlayerStreams();
      _startStallWatchdog();
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _bootstrapFeed();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _unexpectedPauseTimer?.cancel();
      _cancelCascadingPreload();
      _flushCurrentFeedPlaybackPosition();
      final isPlayingNow = _activeController?.value.isPlaying ?? false;
      if (!_wasPlayingBeforeBackground && !_isManuallyPaused && isPlayingNow) {
        _wasPlayingBeforeBackground = true;
        unawaited(_activeController?.player.pause());
        _ttsScheduler?.pause();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_wasPlayingBeforeBackground &&
          !_isManuallyPaused &&
          _activeController != null &&
          !_activeController!.isDisposed) {
        _wasPlayingBeforeBackground = false;
        unawaited(_activeController!.player.play());
        if (_isTtsActive &&
            _ttsScheduler != null &&
            _ttsScheduler!.currentDocument != null) {
          unawaited(_ttsScheduler!.recoverAfterResume());
        } else {
          _ttsScheduler?.resume();
        }
        _scheduleCascadingPreloadIfNeeded();
      } else if (_isTtsActive &&
          !_isManuallyPaused &&
          _ttsScheduler != null &&
          _ttsScheduler!.currentDocument != null) {
        unawaited(_ttsScheduler!.recoverAfterResume());
      }
    }
  }

  @override
  void didHaveMemoryPressure() {
    // Khi iOS/Android cảnh báo thiếu RAM, xả bộ đệm RAM 48MB của FeedByteCacheServer
    // (disk cache vẫn giữ nguyên nên không ảnh hưởng video đang phát).
    unawaited(FeedByteCacheServer.instance.clearRamCache());
  }

  String _mediaKey(FeedDramaPageItem item) =>
      '${item.detail.seriesId}:${item.episodeIndex}';

  bool _isCurrentMedia(int index, String mediaKey) {
    return mounted &&
        index == _currentIndex &&
        index >= 0 &&
        index < _feedItems.length &&
        _mediaKey(_feedItems[index]) == mediaKey;
  }

  bool _isActivationCurrent({
    required int requestId,
    required int feedGeneration,
    required String mediaKey,
  }) {
    return mounted &&
        requestId == _activationRequestId &&
        feedGeneration == _feedGeneration &&
        _currentIndex >= 0 &&
        _currentIndex < _feedItems.length &&
        _mediaKey(_feedItems[_currentIndex]) == mediaKey;
  }

  AppPlayerController? _standbyControllerForMediaKey(String? mediaKey) {
    if (mediaKey == null || mediaKey.isEmpty) return null;
    for (final entry in _standbyEntries) {
      if (entry.ready &&
          entry.mediaKey == mediaKey &&
          !entry.controller.isDisposed &&
          !identical(entry.controller, _activeController)) {
        return entry.controller;
      }
    }
    return null;
  }

  /// Trả về standby controller ngay cả khi đang mở nguồn để trang `N+1` (`allowImplicitScrolling: true`)
  /// gắn sớm bề mặt Texture cho libmpv pre-render Frame 0.
  AppPlayerController? _mountedStandbyControllerForMediaKey(String? mediaKey) {
    if (mediaKey == null || mediaKey.isEmpty) return null;
    for (final entry in _standbyEntries) {
      if (entry.mediaKey == mediaKey &&
          (entry.ready || entry.isPreparing) &&
          !entry.controller.isDisposed &&
          !identical(entry.controller, _activeController)) {
        return entry.controller;
      }
    }
    return null;
  }

  void _notifyStandbyChanged() {
    if (mounted) {
      _standbyRevision.value++;
    }
  }

  /// Đặt lại trạng thái các standby trong pool để tái sử dụng lại instance native,
  /// tránh gọi `dispose()` giữa phiên gây khựng UI bởi `mpv_terminate_destroy` sau 5 giây.
  void _resetStandbyPlayersForReuse() {
    var changed = false;
    for (final entry in _standbyEntries) {
      final resetReqId = ++entry.requestId;
      entry.mediaKey = null;
      entry.ready = false;
      entry.isPreparing = false;
      changed = true;
      if (!identical(entry.controller, _activeController) &&
          !entry.controller.isDisposed) {
        final ctrl = entry.controller;
        entry.switchTail = entry.switchTail.then((_) async {
          if (entry.requestId != resetReqId ||
              identical(ctrl, _activeController) ||
              ctrl.isDisposed) {
            return;
          }
          await ctrl.muteAndPause();
        });
      }
    }
    if (changed) {
      _notifyStandbyChanged();
    }
  }

  void _disposeStandbyPlayers() {
    for (final entry in _standbyEntries) {
      entry.requestId++;
      entry.mediaKey = null;
      entry.ready = false;
      entry.isPreparing = false;
      entry.switchTail = Future<void>.value();
      if (!identical(entry.controller, _activeController) &&
          !entry.controller.isDisposed) {
        entry.controller.dispose();
      }
    }
    _standbyEntries.clear();
    _notifyStandbyChanged();
  }

  void _cancelPendingStandbyForMediaKey(String mediaKey) {
    var changed = false;
    for (final entry in _standbyEntries) {
      if (entry.mediaKey == mediaKey && !entry.ready) {
        final cancelReqId = ++entry.requestId;
        entry.mediaKey = null;
        entry.ready = false;
        entry.isPreparing = false;
        changed = true;
        final ctrl = entry.controller;
        if (!identical(ctrl, _activeController) && !ctrl.isDisposed) {
          entry.switchTail = entry.switchTail.then((_) async {
            if (entry.requestId != cancelReqId ||
                identical(ctrl, _activeController) ||
                ctrl.isDisposed) {
              return;
            }
            await ctrl.muteAndPause();
          });
        }
      }
    }
    if (changed) {
      _notifyStandbyChanged();
    }
  }

  void _replacePageController(int initialPage) {
    final oldController = _pageController;
    _pageController = PageController(initialPage: initialPage);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldController.dispose();
    });
  }

  bool get _isExploreSessionCacheable =>
      widget.initialDrama == null &&
      (widget.discoverDramas == null || widget.discoverDramas!.isEmpty);

  bool _hydrateExploreSessionCache() {
    if (!_isExploreSessionCacheable) return false;
    final cache = HongguoFeedSessionCache.instance;
    if (!cache.isCacheValidForCurrentAccount()) {
      cache.invalidateCache();
      return false;
    }
    if (!cache.hasAnyDiscoverItems) return false;

    _currentFeedTab = _normalizeFeedTab(cache.currentTab);
    _followFeedItems
      ..clear()
      ..addAll(cache.tabItems[HongguoFeedSessionCache.tabFollow] ?? const []);
    _comicFeedItems
      ..clear()
      ..addAll(cache.tabItems[HongguoFeedSessionCache.tabComic] ?? const []);
    _realFeedItems
      ..clear()
      ..addAll(cache.tabItems[HongguoFeedSessionCache.tabReal] ?? const []);
    _discoverFeedItems
      ..clear()
      ..addAll(
        cache.tabItems[HongguoFeedSessionCache.tabDiscover] ?? const [],
      );

    for (final entry in cache.tabIndices.entries) {
      _tabCurrentIndices[entry.key] = entry.value;
    }

    _comicCursor = cache.comicCursor;
    _realCursor = cache.realCursor;
    _comicSelectionOverride = cache.comicSelectionOverride;
    _realSelectionOverride = cache.realSelectionOverride;
    _followSeedOffset = cache.followSeedOffset;

    var activeList = _cacheListForTab(_currentFeedTab);
    if (activeList.isEmpty) {
      for (final tabKey in const [
        _tabDiscover,
        _tabReal,
        _tabComic,
        _tabFollow,
      ]) {
        final candidate = _cacheListForTab(tabKey);
        if (candidate.isNotEmpty) {
          _currentFeedTab = tabKey;
          activeList = candidate;
          break;
        }
      }
    }

    if (activeList.isEmpty) return false;

    _feedItems
      ..clear()
      ..addAll(activeList);
    _currentIndex = (_tabCurrentIndices[_currentFeedTab] ?? 0).clamp(
      0,
      _feedItems.length - 1,
    );
    _tabCurrentIndices[_currentFeedTab] = _currentIndex;

    for (final entry in cache.preparedSources.entries) {
      if (entry.value.isFresh) {
        _preloadedSources[entry.key] = entry.value;
      }
    }

    if (_pendingInitialSeekMs == null && _feedItems.isNotEmpty) {
      final restoredPosMs =
          cache.lastPositionMsByMediaKey[_mediaKey(_feedItems[_currentIndex])];
      if (restoredPosMs != null && restoredPosMs > 1500) {
        _pendingInitialSeekMs = restoredPosMs;
      }
    }
    return true;
  }

  void _saveSessionToCache() {
    if (!_isExploreSessionCacheable) return;
    final activeList = !_isDramaEpisodeMode
        ? _feedItems
        : _savedDiscoverItems;
    final activeIndex = !_isDramaEpisodeMode
        ? _currentIndex
        : _savedDiscoverIndex;

    if (!_isDramaEpisodeMode) {
      _tabCurrentIndices[_currentFeedTab] = _currentIndex;
      _cacheListForTab(_currentFeedTab)
        ..clear()
        ..addAll(_feedItems);
    } else if (_savedDiscoverItems.isNotEmpty) {
      _tabCurrentIndices[_currentFeedTab] = _savedDiscoverIndex.clamp(
        0,
        _savedDiscoverItems.length - 1,
      );
      _cacheListForTab(_currentFeedTab)
        ..clear()
        ..addAll(_savedDiscoverItems);
    }

    String? activeMediaKey;
    int? activePosMs;
    if (!_isDramaEpisodeMode &&
        _currentIndex >= 0 &&
        _currentIndex < _feedItems.length) {
      activeMediaKey = _mediaKey(_feedItems[_currentIndex]);
      activePosMs =
          _activeController?.value.position.inMilliseconds ??
          _currentPos.inMilliseconds;
    }

    HongguoFeedSessionCache.instance.saveSessionState(
      activeTab: _currentFeedTab,
      activeIndex: activeIndex,
      activeFeedItems: activeList,
      followItems: _followFeedItems,
      comicItems: _comicFeedItems,
      realItems: _realFeedItems,
      discoverItems: _discoverFeedItems,
      indices: _tabCurrentIndices,
      comicCursor: _comicCursor,
      realCursor: _realCursor,
      comicSelectionOverride: _comicSelectionOverride,
      realSelectionOverride: _realSelectionOverride,
      followSeedOffset: _followSeedOffset,
      sources: _preloadedSources,
      activeMediaKey: activeMediaKey,
      activePositionMs: activePosMs,
    );
  }

  Future<void> _bootstrapFeed() async {
    if (_isExploreSessionCacheable && _feedItems.isEmpty && mounted) {
      setState(() {
        _isInitialFeedLoading = true;
        _feedLoadError = null;
      });
    }

    await HongguoCloudAccountService.instance.initialize();
    final settings = await SettingsRepository.getInstance();
    if (!mounted) return;

    if (_isExploreSessionCacheable &&
        !HongguoFeedSessionCache.instance.isCacheValidForCurrentAccount()) {
      HongguoFeedSessionCache.instance.invalidateCache();
      _followFeedItems.clear();
      _comicFeedItems.clear();
      _realFeedItems.clear();
      _discoverFeedItems.clear();
      _feedItems.clear();
      _preloadedSources.clear();
      _currentIndex = 0;
    }

    setState(() {
      _settings = settings;
      _isTranslationEnabled = settings.hongguoTranslateEnabled;
      _showSaveBtnOutside = settings.hongguoFeedShowSaveButton;
      _showSimilarBtnOutside = settings.hongguoFeedShowSimilarButton;
      _showHideBtnOutside = settings.hongguoFeedShowHideButton;
      _preferredQuality = settings.hongguoPreferredQuality;
      _resolverEngine = settings.hongguoVideoResolverEngine;
      _playbackSpeed = settings.hongguoPlaybackSpeed;
      _isAutoNextEpisode = resolveHongguoFeedAutoNextOnBootstrap(
        isDramaEpisodeMode: _isDramaEpisodeMode,
        persistedSetting: settings.hongguoAutoNextEpisode,
      );
      if (!_isDramaEpisodeMode && settings.hongguoAutoNextEpisode) {
        settings.hongguoAutoNextEpisode = false;
      }
      _preTranslateCount = settings.hongguoPreTranslateCount;
      _preTranslateMode = settings.hongguoPreTranslateMode;
    });

    if (_isExploreSessionCacheable && _feedItems.isEmpty) {
      if (HongguoFeedSessionCache.instance.isWarmupInFlight) {
        await HongguoFeedSessionCache.instance.waitForWarmupIfRunning();
        if (!mounted) return;
      }
      if (_hydrateExploreSessionCache()) {
        _dramaEpisodeSessionKey++;
        _replacePageController(_currentIndex);
        setState(() {
          _isInitialFeedLoading = false;
          _feedLoadError = null;
        });
      }
    }

    final targetFeedTab = (_isExploreSessionCacheable && _feedItems.isNotEmpty)
        ? _currentFeedTab
        : _normalizeFeedTab(settings.hongguoFeedTab);
    final shouldReload =
        _feedItems.isEmpty || targetFeedTab != _currentFeedTab;

    if (!_isDramaEpisodeMode && shouldReload) {
      await _switchFeedTab(targetFeedTab, forceReload: true);
      if (mounted && _feedItems.isEmpty) {
        setState(() {
          _isInitialFeedLoading = false;
          _feedLoadError =
              'Chưa tải được nguồn phim đề xuất. Chạm Thử lại để kết nối lại.';
        });
      }
      return;
    }

    if (mounted && (_isInitialFeedLoading || _feedLoadError != null)) {
      setState(() {
        _isInitialFeedLoading = false;
        _feedLoadError = null;
      });
    }
    _prefetchAdjacentTranslations(_currentIndex);
    await _activatePage(_currentIndex);
    if (_effectiveEnablePlayer &&
        mounted &&
        widget.initialTranslationAction != HongguoFeedInitialAction.none &&
        _feedItems.isNotEmpty &&
        _currentIndex >= 0 &&
        _currentIndex < _feedItems.length) {
      final wantDubbing =
          widget.initialTranslationAction == HongguoFeedInitialAction.dubbing;
      unawaited(
        _translateCurrentEpisode(
          enableTts: wantDubbing,
          forceEnableSubtitles: !wantDubbing,
        ),
      );
    }
  }

  String _displayTitleFor(HongguoDramaDetail detail) {
    if (!_isTranslationEnabled) return detail.title;
    return OfflineMlKitTranslator.getCachedTitle(detail.title) ?? detail.title;
  }

  String _displayIntroFor(HongguoDramaDetail detail) {
    if (detail.intro.isEmpty) return '';
    if (!_isTranslationEnabled) return detail.intro;
    return OfflineMlKitTranslator.getCachedIntro(detail.intro) ?? detail.intro;
  }

  void _onMlKitTranslationRevision() {
    if (!mounted || !_isTranslationEnabled) return;
    final modelRev = OfflineMlKitTranslator.modelReadyRevision.value;
    if (modelRev != _lastObservedModelReadyRev) {
      _lastObservedModelReadyRev = modelRev;
      _failedTitlesWhileReady.clear();
      _failedIntrosWhileReady.clear();
      _prefetchAdjacentTranslations(_currentIndex);
    }
    if (_feedItems.isNotEmpty &&
        _currentIndex >= 0 &&
        _currentIndex < _feedItems.length) {
      final current = _feedItems[_currentIndex];
      final cachedTitle = OfflineMlKitTranslator.getCachedTitle(
        current.detail.title,
      );
      final cachedIntro = current.detail.intro.isNotEmpty
          ? OfflineMlKitTranslator.getCachedIntro(current.detail.intro)
          : null;
      if (cachedTitle != _lastNotifiedCurrentTitle ||
          cachedIntro != _lastNotifiedCurrentIntro) {
        _lastNotifiedCurrentTitle = cachedTitle;
        _lastNotifiedCurrentIntro = cachedIntro;
        setState(() {});
      }
    }
  }

  void _ensureMetadataTranslated(FeedDramaPageItem item) {
    if (!_isTranslationEnabled || !mounted) return;
    final rawTitle = item.detail.title.trim();
    if (rawTitle.isNotEmpty &&
        OfflineMlKitTranslator.getCachedTitle(rawTitle) == null &&
        !_failedTitlesWhileReady.contains(rawTitle) &&
        _translatingTitles.add(rawTitle)) {
      OfflineMlKitTranslator.translateHongguoTitle(rawTitle)
          .then((res) {
            _translatingTitles.remove(rawTitle);
            final trimmed = res.trim();
            if (trimmed.isNotEmpty && trimmed != rawTitle) {
              _failedTitlesWhileReady.remove(rawTitle);
              if (mounted && _isTranslationEnabled) {
                setState(() {});
              }
            } else if (OfflineMlKitTranslator.isZhToViReady) {
              _failedTitlesWhileReady.add(rawTitle);
            }
          })
          .catchError((_) {
            _translatingTitles.remove(rawTitle);
            if (OfflineMlKitTranslator.isZhToViReady) {
              _failedTitlesWhileReady.add(rawTitle);
            }
          });
    }

    final rawIntro = item.detail.intro.trim();
    if (rawIntro.isNotEmpty &&
        OfflineMlKitTranslator.getCachedIntro(rawIntro) == null &&
        !_failedIntrosWhileReady.contains(rawIntro) &&
        _translatingIntros.add(rawIntro)) {
      OfflineMlKitTranslator.translateHongguoIntro(rawIntro)
          .then((res) {
            _translatingIntros.remove(rawIntro);
            final trimmed = res.trim();
            if (trimmed.isNotEmpty && trimmed != rawIntro) {
              _failedIntrosWhileReady.remove(rawIntro);
              if (mounted && _isTranslationEnabled) {
                setState(() {});
              }
            } else if (OfflineMlKitTranslator.isZhToViReady) {
              _failedIntrosWhileReady.add(rawIntro);
            }
          })
          .catchError((_) {
            _translatingIntros.remove(rawIntro);
            if (OfflineMlKitTranslator.isZhToViReady) {
              _failedIntrosWhileReady.add(rawIntro);
            }
          });
    }
  }

  void _prefetchAdjacentTranslations(int centerIndex) {
    if (!_isTranslationEnabled || !mounted) return;
    for (var offset = 0; offset <= 1; offset++) {
      final idx = centerIndex + offset;
      if (idx >= 0 && idx < _feedItems.length) {
        _ensureMetadataTranslated(_feedItems[idx]);
      }
    }
  }

  void _toggleFeedTranslation({bool showSnackBar = true}) {
    HapticFeedback.lightImpact();
    final nextVal = !_isTranslationEnabled;
    setState(() {
      _isTranslationEnabled = nextVal;
    });
    _settings?.hongguoTranslateEnabled = nextVal;
    if (nextVal) {
      _failedTitlesWhileReady.clear();
      _failedIntrosWhileReady.clear();
      _prefetchAdjacentTranslations(_currentIndex);
    }
    if (!showSnackBar) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              nextVal ? Icons.translate_rounded : Icons.translate_outlined,
              color: nextVal ? AppColors.primaryEmerald : Colors.white70,
              size: 16,
            ),
            const SizedBox(width: 8),
            Text(
              nextVal
                  ? 'Đã bật tự động dịch tiêu đề & mô tả'
                  : 'Đã tắt dịch — hiển thị nguyên văn tiếng Trung',
              style: const TextStyle(fontSize: 12.5),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF22242A),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 1600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  /// Tạo item lướt ngẫu nhiên từ tập 1-10 theo yêu cầu người dùng
  FeedDramaPageItem _createFeedDramaItem(HongguoDramaItem drama) {
    return HongguoFeedSessionCache.instance.createFeedDramaItem(drama);
  }

  /// Ưu tiên hiển thị các phim chưa xem lên đầu, loại bỏ các phim đã xem để tránh lặp lại
  List<HongguoDramaItem> _prioritizeUnwatchedDramas(
    List<HongguoDramaItem> dramas, {
    bool strictFilter = false,
  }) {
    final seen = _settings?.hongguoSeenSeriesIds.toSet() ?? <String>{};
    return HongguoFeedSessionCache.instance.prioritizeUnwatchedDramas(
      dramas,
      seenSeriesIds: seen,
      strictFilter: strictFilter,
    );
  }

  void _initFeedData() {
    if (widget.initialDrama != null) {
      _isDramaEpisodeMode = true;
      _currentDramaDetail = widget.initialDrama;
      _populateDramaEpisodes(
        _currentDramaDetail!,
        initialEpisode: widget.initialEpisodeIndex,
      );
    } else if (widget.discoverDramas != null &&
        widget.discoverDramas!.isNotEmpty) {
      _isDramaEpisodeMode = false;
      final sorted = _prioritizeUnwatchedDramas(
        List<HongguoDramaItem>.from(widget.discoverDramas!),
      );
      for (final drama in sorted) {
        final item = _createFeedDramaItem(drama);
        _feedItems.add(item);
        _discoverFeedItems.add(item);
      }
      _currentIndex = 0;
    } else {
      _isDramaEpisodeMode = false;
      if (!_hydrateExploreSessionCache()) {
        _currentFeedTab = _normalizeFeedTab(
          HongguoFeedSessionCache.instance.currentTab,
        );
        _currentIndex = 0;
        _isInitialFeedLoading = true;
      }
    }
  }

  HongguoDramaDetail _dramaItemToDetail(HongguoDramaItem drama) =>
      HongguoFeedSessionCache.dramaItemToDetail(drama);

  void _populateDramaEpisodes(
    HongguoDramaDetail detail, {
    int initialEpisode = 1,
  }) {
    _resetStandbyPlayersForReuse();
    _feedGeneration++;
    _activationRequestId++;
    _feedItems.clear();
    _preloadedSources.clear();
    _preloadingMediaKeys.clear();

    final episodes = detail.episodes;
    final total = episodes.isNotEmpty
        ? episodes.length
        : (detail.totalEpisodes > 0 ? detail.totalEpisodes : 1);

    for (var i = 1; i <= total; i++) {
      final vid = (episodes.isNotEmpty && i <= episodes.length)
          ? episodes[i - 1].vid
          : '';
      _feedItems.add(
        FeedDramaPageItem(detail: detail, episodeIndex: i, vid: vid),
      );
    }

    _currentIndex = (initialEpisode - 1).clamp(
      0,
      math.max(0, _feedItems.length - 1),
    );
  }

  static bool _isRecoverableStreamError(String errMsg) {
    final lower = errMsg.toLowerCase();
    return lower.contains('403') ||
        lower.contains('404') ||
        lower.contains('410') ||
        lower.contains('500') ||
        lower.contains('502') ||
        lower.contains('503') ||
        lower.contains('http') ||
        lower.contains('tcp') ||
        lower.contains('tls') ||
        lower.contains('ssl') ||
        lower.contains('ffurl_read') ||
        lower.contains('failed to open') ||
        lower.contains('end of file') ||
        lower.contains('invalid data') ||
        lower.contains('network') ||
        lower.contains('timeout') ||
        lower.contains('demux') ||
        lower.contains('codec') ||
        lower.contains('decoder') ||
        lower.contains('stall_timeout');
  }

  static bool _isCodecOrDecodeError(String errMsg) {
    final lower = errMsg.toLowerCase();
    return lower.contains('codec') ||
        lower.contains('decoder') ||
        lower.contains('mediacodec') ||
        lower.contains('videotoolbox') ||
        lower.contains('invalid data');
  }

  /// Tự phục hồi luồng phát khi gặp lỗi HTTP 403/hết hạn link/rớt node CDN hoặc lỗi giải mã
  /// (tương đương `videoEngine:retryForError:` + `fallback_api` của app Hồng Quả gốc).
  Future<void> _recoverActiveStreamError(String reason) async {
    if (!mounted ||
        _isRecoveringStream ||
        _isLoadingVideo ||
        _currentIndex < 0 ||
        _currentIndex >= _feedItems.length) {
      return;
    }
    final mediaKey = _mediaKey(_feedItems[_currentIndex]);
    if (_streamRecoveryMediaKey != mediaKey) {
      _streamRecoveryMediaKey = mediaKey;
      _streamRecoveryAttempt = 0;
      _excludedRenditionKeysForActive.clear();
    }
    if (_streamRecoveryAttempt >= 2) {
      return;
    }

    _isRecoveringStream = true;
    _streamRecoveryAttempt++;
    final attempt = _streamRecoveryAttempt;
    final targetIndex = _currentIndex;
    final targetGeneration = _feedGeneration;

    try {
      final cachedSrc = _preloadedSources[mediaKey];
      final failedUrl = cachedSrc?.url ?? _activeVideoInfo?.realMainUrl ?? '';
      if (failedUrl.isNotEmpty) {
        HongguoPlaybackRoutes.instance.markFailed(failedUrl);
      }

      final selectedRendition = _activeVideoInfo?.selectedRendition;
      if (selectedRendition != null &&
          (_isCodecOrDecodeError(reason) || attempt >= 2)) {
        _excludedRenditionKeysForActive.add(selectedRendition.uniqueKey);
        if (_isCodecOrDecodeError(reason)) {
          unawaited(
            HongguoCodecCapabilities.instance.lessons.learnFailure(
              selectedRendition.normalizedCodec,
              selectedRendition.qualityTier,
            ),
          );
        }
      }

      final curPosMs =
          _activeController?.value.position.inMilliseconds ??
          _currentPos.inMilliseconds;
      if (curPosMs > 1500) {
        _pendingInitialSeekMs = curPosMs;
      }

      _preloadedSources.remove(mediaKey);
      debugPrint(
        '[HongguoFeedScreen] 🔁 Tự phục hồi luồng (lần $attempt/2) cho $mediaKey do: $reason',
      );
      if (!mounted ||
          targetGeneration != _feedGeneration ||
          targetIndex != _currentIndex) {
        return;
      }
      await _activatePage(targetIndex, forceReload: true);
    } finally {
      _isRecoveringStream = false;
    }
  }

  bool _canAutoResumeUnexpectedPause(AppPlayerController ctrl) {
    if (!mounted ||
        ctrl.isDisposed ||
        !identical(_activeController, ctrl) ||
        _isManuallyPaused ||
        _isLoadingVideo ||
        _isRecoveringStream ||
        _isScrubbing ||
        _isPageScrolling ||
        _wasPlayingBeforeBackground ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        _activePageIndex != _currentIndex ||
        _currentIndex < 0 ||
        _currentIndex >= _feedItems.length) {
      return false;
    }
    final mediaKey = _mediaKey(_feedItems[_currentIndex]);
    if (_activeMediaKey != mediaKey) return false;
    if (ctrl.player.state.completed) return false;
    final dur = ctrl.player.state.duration;
    final pos = ctrl.player.state.position;
    if (dur > Duration.zero &&
        pos >= dur - const Duration(milliseconds: 400)) {
      return false;
    }
    if (_unexpectedPauseMediaKey != mediaKey) {
      _unexpectedPauseMediaKey = mediaKey;
      _unexpectedPauseResumeCount = 0;
    }
    return _unexpectedPauseResumeCount < 3;
  }

  void _scheduleUnexpectedPauseRecovery() {
    final ctrl = _activeController;
    if (ctrl == null || !_canAutoResumeUnexpectedPause(ctrl)) return;
    if (_unexpectedPauseTimer?.isActive ?? false) return;
    _unexpectedPauseTimer = Timer(const Duration(milliseconds: 140), () {
      if (!_canAutoResumeUnexpectedPause(ctrl)) return;
      if (!ctrl.player.state.playing) {
        _unexpectedPauseResumeCount++;
        debugPrint(
          '[HongguoFeedScreen] Tự phát lại sau khi bị pause ngoài ý muốn (lần $_unexpectedPauseResumeCount/3)',
        );
        unawaited(ctrl.player.play());
      }
    });
  }

  void _listenToPlayerStreams() {
    _posSub?.cancel();
    _bufferingSub?.cancel();
    _completedSub?.cancel();
    _errorSub?.cancel();
    _playingSub?.cancel();
    _unexpectedPauseTimer?.cancel();
    _cancelBufferingPreloadTimers();

    final listenedCtrl = _activeController;
    _playingSub = listenedCtrl?.player.stream.playing.listen((playing) {
      if (!mounted || !identical(_activeController, listenedCtrl)) return;
      if (playing) {
        _unexpectedPauseTimer?.cancel();
      } else {
        _scheduleUnexpectedPauseRecovery();
      }
    });

    _errorSub = _activeController?.player.stream.error.listen((errMsg) {
      if (!mounted || errMsg.trim().isEmpty) return;
      debugPrint('[HongguoFeedScreen] ⚠️ Player stream error: $errMsg');
      if (_isRecoverableStreamError(errMsg)) {
        unawaited(_recoverActiveStreamError(errMsg));
      }
    });

    _posSub = _activeController?.player.stream.position.listen((pos) {
      if (!mounted) return;
      final dur = _activeController?.player.state.duration ?? Duration.zero;
      if (!_isScrubbing) {
        _currentPos = pos;
        _currentDur = dur;
        _playbackRevision.value++;

        if (_pendingInitialSeekMs == null &&
            pos.inMilliseconds >= 1500 &&
            _currentIndex >= 0 &&
            _currentIndex < _feedItems.length) {
          final currentItem = _feedItems[_currentIndex];
          unawaited(
            _persistFeedPlaybackPosition(
              currentItem,
              positionMs: pos.inMilliseconds,
              durationMs: dur.inMilliseconds,
              allowCreateForTrackedSeries: true,
            ),
          );
        }

        if (_isTtsActive &&
            _ttsScheduler != null &&
            _ttsScheduler!.currentDocument != null &&
            _activeController != null) {
          _ttsScheduler!.onVideoStateUpdate(
            positionMs: pos.inMilliseconds,
            isPlaying: _activeController!.value.isPlaying && !_isManuallyPaused,
            isBuffering: _isPlayerBuffering,
            isScrubbing: _isScrubbing,
            playbackSpeed: _playbackSpeed,
          );
        }
      }
    });

    _bufferingSub = _activeController?.player.stream.buffering.listen((
      buffering,
    ) {
      if (!mounted) return;
      _isPlayerBuffering = buffering;
      if (buffering) {
        _stallTickCount = 0;
        // Bảo vệ băng thông theo 2 nấc (không hủy oan N+1 khi 1080P chỉ chớp buffering nhẹ <650ms):
        // - Sau 650ms: dừng preload xa (N+2..N+5), giữ N+1.
        // - Sau 2000ms: nhường 100% băng thông cho video chính.
        if (!(_bufferingPreloadCancelTimer?.isActive ?? false)) {
          _bufferingPreloadCancelTimer = Timer(
            const Duration(milliseconds: 650),
            () {
              if (!mounted || !_isPlayerBuffering) return;
              _cancelFarAheadPreloads(_currentIndex);
              _bufferingFullCancelTimer?.cancel();
              _bufferingFullCancelTimer = Timer(
                const Duration(milliseconds: 1350),
                () {
                  if (!mounted || !_isPlayerBuffering) return;
                  _cancelCascadingPreload();
                },
              );
            },
          );
        }
      } else {
        _cancelBufferingPreloadTimers();
        _scheduleCascadingPreloadIfNeeded();
      }
      if (_isTtsActive &&
          _ttsScheduler != null &&
          _ttsScheduler!.currentDocument != null &&
          _activeController != null) {
        _ttsScheduler!.onVideoStateUpdate(
          positionMs: _currentPos.inMilliseconds,
          isPlaying: _activeController!.value.isPlaying && !_isManuallyPaused,
          isBuffering: buffering,
          isScrubbing: _isScrubbing,
          playbackSpeed: _playbackSpeed,
        );
      }
    });

    _completedSub = _activeController?.player.stream.completed.listen((
      completed,
    ) {
      if (completed && _isAutoNextEpisode && !_isScrubbing && mounted) {
        _handleAutoNextEpisode();
      }
    });
  }

  @override
  void dispose() {
    OfflineMlKitTranslator.translationRevision.removeListener(
      _onMlKitTranslationRevision,
    );
    WidgetsBinding.instance.removeObserver(this);
    _pageActivateDebounce?.cancel();
    _pendingPostActivationTask = null;
    _flushCurrentFeedPlaybackPosition();
    _saveSessionToCache();
    _cancelCascadingPreload();
    _activationRequestId++;
    _feedGeneration++;
    _completedSub?.cancel();
    _errorSub?.cancel();
    _playingSub?.cancel();
    _unexpectedPauseTimer?.cancel();
    _stallWatchdog?.cancel();
    unawaited(HongguoCloudAccountService.instance.flushPendingProgress());
    _loadingIndicatorTimer?.cancel();
    _landscapeControlsTimer?.cancel();
    _landscapeControlsAnimController.dispose();
    _landscapeChromeMounted.dispose();
    _landscapeControlsVisible.dispose();
    _posSub?.cancel();
    _bufferingSub?.cancel();
    _pageController.dispose();
    _ttsScheduler?.dispose();
    _ttsScheduler = null;
    _ttsRetryCoordinator.dispose();
    _disposeStandbyPlayers();
    _activeController?.dispose();
    _activeController = null;
    _preloadedSources.clear();
    _inFlightSourceResolves.clear();
    _preloadingMediaKeys.clear();
    _playbackRevision.dispose();
    _standbyRevision.dispose();
    // Khôi phục hướng màn hình dọc nếu đang xoay ngang
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
    ]);
    super.dispose();
  }

  void _startStallWatchdog() {
    _stallWatchdog?.cancel();
    _stallWatchdog = Timer.periodic(const Duration(milliseconds: 350), (_) {
      if (!mounted ||
          _activeController == null ||
          _isManuallyPaused ||
          _isLoadingVideo ||
          _isRecoveringStream) {
        return;
      }
      final player = _activeController!.player;
      final isPlaying = _activeController!.value.isPlaying;
      final currentPos = player.state.position;

      if (!isPlaying && !_isPlayerBuffering) {
        _scheduleUnexpectedPauseRecovery();
        return;
      }

      if (_isPlayerBuffering || (isPlaying && currentPos == Duration.zero)) {
        _stallTickCount = 0;
        _bufferingStallTicks++;
        _lastObservedPos = currentPos;
        if (_bufferingStallTicks == 10) {
          debugPrint(
            '[HongguoFeedScreen] ⚡ Kích lại luồng đang buffering tại $currentPos',
          );
          unawaited(player.play());
        } else if (_bufferingStallTicks >= 20) {
          _bufferingStallTicks = 0;
          unawaited(_recoverActiveStreamError('stall_timeout'));
        }
        return;
      }

      _bufferingStallTicks = 0;

      if (isPlaying &&
          currentPos > Duration.zero &&
          currentPos == _lastObservedPos) {
        _stallTickCount++;
        if (_stallTickCount == 4) {
          debugPrint(
            '[HongguoFeedScreen] ⚡ Phục hồi phát video tại $currentPos',
          );
          player.play();
        } else if (_stallTickCount == 12) {
          debugPrint(
            '[HongguoFeedScreen] 🔁 Kích lại nhịp phát (pause->play) tại $currentPos',
          );
          unawaited(() async {
            await player.pause();
            if (!mounted ||
                _isManuallyPaused ||
                _activeController?.player != player) {
              return;
            }
            await player.play();
          }());
        } else if (_stallTickCount >= 22) {
          _stallTickCount = 0;
          unawaited(_recoverActiveStreamError('stall_timeout'));
        }
      } else {
        _stallTickCount = 0;
        _lastObservedPos = currentPos;
      }
    });
  }

  Future<void> _selectFeedQuality(String qualityKey) async {
    if (_preferredQuality == qualityKey) return;
    setState(() {
      _preferredQuality = qualityKey;
    });
    _settings?.hongguoPreferredQuality = qualityKey;
    _cancelCascadingPreload();
    _resetStandbyPlayersForReuse();
    _preloadedSources.clear();
    _inFlightSourceResolves.clear();
    _preloadingMediaKeys.clear();
    HongguoFeedSessionCache.instance.preparedSources.clear();
    if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
      _pendingInitialSeekMs =
          _activeController?.value.position.inMilliseconds ?? 0;
      await _activatePage(_currentIndex, forceReload: true);
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Đã chuyển chất lượng: ${qualityKey == "auto" ? "Tự động theo thiết bị" : "${qualityKey}P"}',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  /// Mở bộ chọn chất lượng stream ngay trên màn hình Feed.
  Future<void> _showFeedQualitySheet() async {
    final availableTiers =
        _activeVideoInfo?.ladder?.availableQualityTiers ??
        const <String>['1080', '720', '480', '360'];
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF181A22),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final options = <({String key, String title})>[
          for (final t in availableTiers)
            (key: t, title: '${t}P${t == "1080" ? " (Sắc nét)" : ""}'),
          const (key: 'auto', title: 'Tự động theo thiết bị'),
        ];
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Chọn chất lượng phát Hồng Quả',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                ...options.map((opt) {
                  final selected = _preferredQuality == opt.key;
                  return ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    leading: Icon(
                      selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: selected
                          ? AppColors.primaryEmerald
                          : Colors.white54,
                    ),
                    title: Text(
                      opt.title,
                      style: TextStyle(
                        color: selected
                            ? AppColors.primaryEmerald
                            : Colors.white,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.normal,
                      ),
                    ),
                    onTap: () async {
                      Navigator.of(ctx).pop();
                      await _selectFeedQuality(opt.key);
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Kích hoạt và phát video cho trang được chọn
  void _afterSuccessfulActivation(int index) {
    unawaited(_checkHistoryForEpisode(index));

    if (index >= 0 && index < _feedItems.length) {
      final item = _feedItems[index];
      final info = _preloadedSources[_mediaKey(item)]?.videoInfo;
      if (info != null) {
        _activeVideoInfo = info;
      }
      final posMs = _activeController?.value.position.inMilliseconds ?? 0;
      final durMs =
          _activeController?.value.duration.inMilliseconds ??
          info?.durationMs ??
          0;
      HongguoCloudAccountService.instance.scheduleProgressUpload(
        HongguoCloudProgress(
          seriesId: item.detail.seriesId,
          title: item.detail.title,
          cover: item.detail.cover,
          episodeId: item.vid,
          episodeIndex: item.episodeIndex,
          positionMs: posMs,
          durationMs: durMs,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
        episodeCount: math.max(
          item.detail.totalEpisodes,
          item.detail.episodes.length,
        ),
      );
      if (_isDramaEpisodeMode) {
        unawaited(
          _persistFeedPlaybackPosition(
            item,
            positionMs: posMs,
            durationMs: durMs,
            force: true,
            allowCreateForTrackedSeries: true,
          ),
        );
      }
      if (!_isDramaEpisodeMode &&
          item.detail.totalEpisodes <= 1 &&
          item.detail.episodes.length <= 1) {
        unawaited(_refreshMissingEpisodeCount(index));
      }
    }

    if (!_isDramaEpisodeMode && index >= 0 && index < _feedItems.length) {
      _settings?.addHongguoSeenSeriesId(_feedItems[index].detail.seriesId);
    }

    _maintainFeedWindow(index);
    if (_isAutoNextEpisode) {
      _triggerPreTranslationQueue();
    }
  }

  Future<void> _restoreActivePlaybackAfterStandbyOpen(
    AppPlayerController standbyController,
  ) async {
    // Kiểm tra ngay và kiểm tra lại sau hai nhịp (200ms, 550ms) vì libmpv/iOS
    // khởi tạo demuxer/audio bất đồng bộ sau khi player.open() trả về.
    for (var attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(
          Duration(milliseconds: attempt == 1 ? 200 : 350),
        );
      }

      final activeController = _activeController;
      if (!mounted ||
          activeController == null ||
          identical(activeController, standbyController) ||
          _isManuallyPaused ||
          _isLoadingVideo ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
          _activePageIndex != _currentIndex ||
          _currentIndex < 0 ||
          _currentIndex >= _feedItems.length ||
          _activeMediaKey != _mediaKey(_feedItems[_currentIndex])) {
        return;
      }

      if (!activeController.player.state.playing) {
        debugPrint(
          '[HongguoFeedScreen] Khôi phục active player sau khi mở standby (nhịp $attempt)',
        );
        await activeController.player.play();
      }
    }
  }

  Future<bool> _activatePreparedStandby({
    required int index,
    required int requestId,
    required int feedGeneration,
    required String mediaKey,
  }) async {
    final standbyIdx = _standbyEntries.indexWhere(
      (e) =>
          e.ready &&
          e.mediaKey == mediaKey &&
          !e.controller.isDisposed &&
          !identical(e.controller, _activeController),
    );
    if (standbyIdx < 0) {
      return false;
    }

    final preparedEntry = _standbyEntries.removeAt(standbyIdx);
    preparedEntry.requestId++;
    preparedEntry.mediaKey = null;
    preparedEntry.ready = false;
    preparedEntry.isPreparing = false;
    final preparedController = preparedEntry.controller;

    final previousController = _activeController;
    final previousMediaKey = _activeMediaKey;
    _activeController = preparedController;
    _activeMediaKey = mediaKey;
    _activeVideoInfo = _preloadedSources[mediaKey]?.videoInfo;
    _streamRecoveryMediaKey = mediaKey;
    _streamRecoveryAttempt = 0;
    _bufferingStallTicks = 0;
    _unexpectedPauseTimer?.cancel();
    _unexpectedPauseMediaKey = mediaKey;
    _unexpectedPauseResumeCount = 0;
    _excludedRenditionKeysForActive.clear();
    _playerSwitchTail = Future<void>.value();
    _listenToPlayerStreams();

    // Giữ lại player vừa phát (N-1) trong pool để nếu lướt ngược lại không phải tải lại.
    if (previousController != null &&
        !previousController.isDisposed &&
        !identical(previousController, preparedController)) {
      final preservedEntry = _FeedStandbyEntry(previousController)
        ..mediaKey = previousMediaKey
        ..ready = previousMediaKey != null && previousMediaKey.isNotEmpty
        ..isPreparing = false;
      _standbyEntries.insert(0, preservedEntry);
      while (_standbyEntries.length > _maxStandbyPlayers) {
        final evicted = _evictLeastUsefulStandbyEntry();
        if (evicted == null) break;
        if (!identical(evicted.controller, _activeController) &&
            !evicted.controller.isDisposed) {
          evicted.controller.dispose();
        }
      }
    }
    _notifyStandbyChanged();

    _loadingIndicatorTimer?.cancel();
    final needsUiReset =
        _showLoadingIndicator ||
        _errorMessage != null ||
        _isManuallyPaused ||
        _isDescriptionExpanded;
    _isLoadingVideo = false;
    _showLoadingIndicator = false;
    _errorMessage = null;
    _isManuallyPaused = false;
    _isDescriptionExpanded = false;
    if (needsUiReset) {
      setState(() {});
    }

    try {
      // Dừng và nhả audio track của player cũ TRƯỚC khi unmute player mới (~2–5ms)
      // để hai instance libmpv không tranh chấp AVAudioSession trên iOS rồi tự pause video mới.
      if (previousController != null &&
          !identical(previousController, preparedController)) {
        await previousController.muteAndPause();
      }
      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return true;
      }

      // Nếu tập kế tiếp đã có sẵn phụ đề & lồng tiếng trong RAM, truyền luôn âm lượng gốc mục tiêu
      // vào unmuteAndPlay và warmUp câu đầu sớm, tránh mở 100% rồi 120ms sau mới hạ volume trên NativePlayer.lock.
      final targetItem = (index >= 0 && index < _feedItems.length)
          ? _feedItems[index]
          : null;
      final preloadedDoc = targetItem != null
          ? _episodeDocuments[_getVideoDocKey(targetItem)]
          : null;
      final readyTtsDoc =
          (_isTtsActive &&
              preloadedDoc != null &&
              preloadedDoc.items.any(
                (i) => i.audioFilePath != null && i.audioFilePath!.isNotEmpty,
              ))
          ? preloadedDoc
          : null;
      final initialVolume = readyTtsDoc != null
          ? (_settings?.originalVideoVolume ?? 0.25)
          : 1.0;

      final targetTtsSeekMs = _pendingInitialSeekMs;

      await preparedController.unmuteAndPlay(
        rate: _playbackSpeed,
        playlistMode: _isAutoNextEpisode
            ? PlaylistMode.none
            : PlaylistMode.loop,
        volume: initialVolume,
      );

      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return true;
      }

      if (!_isManuallyPaused && !preparedController.player.state.playing) {
        await preparedController.player.play();
      }

      if (_pendingInitialSeekMs != null) {
        final seekMs = _pendingInitialSeekMs!;
        _pendingInitialSeekMs = null;
        final curMs = preparedController.value.position.inMilliseconds;
        if (seekMs > 0 && (curMs - seekMs).abs() > 1500) {
          unawaited(
            preparedController.player.seek(Duration(milliseconds: seekMs)),
          );
        }
      }

      // Nhường 1 nhịp (~90ms) để libmpv/ao_audiounit khởi động mượt rồi mới nạp/bật lồng tiếng
      // (trong ngưỡng lateStartToleranceMs = 100ms nên câu đầu giây 0 vẫn phát trọn vẹn).
      if (readyTtsDoc != null && _ttsScheduler != null) {
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 90), () {
            if (!_isTtsActive ||
                _isManuallyPaused ||
                _ttsScheduler == null ||
                !_isActivationCurrent(
                  requestId: requestId,
                  feedGeneration: feedGeneration,
                  mediaKey: mediaKey,
                )) {
              return;
            }
            if (!identical(_ttsScheduler!.currentDocument, readyTtsDoc)) {
              _ttsScheduler!.setDocument(readyTtsDoc);
              unawaited(
                _ttsScheduler!.warmUp(
                  targetTtsSeekMs ??
                      preparedController.value.position.inMilliseconds,
                ),
              );
            }
          }),
        );
      }

      // Nhường 240ms để video chính ổn định hoàn toàn và chỉ chạy tác vụ nền nặng
      // (lịch sử/TTS + WorkingRange preload + standby N+1) sau khi cuộn kết thúc hoàn toàn.
      // Nếu lúc 240ms hoạt ảnh cuộn vẫn chưa dừng hẳn, xếp vào `_pendingPostActivationTask`
      // để `ScrollEndNotification` chạy ngay thay vì bỏ sót nạp trước hoặc phụ đề.
      void runPostActivationIfCurrent() {
        if (!_isActivationCurrent(
          requestId: requestId,
          feedGeneration: feedGeneration,
          mediaKey: mediaKey,
        )) {
          return;
        }
        _afterSuccessfulActivation(index);
        unawaited(_preloadAheadEpisodes(index, prepareStandby: true));
      }

      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 240), () {
          if (!_isActivationCurrent(
            requestId: requestId,
            feedGeneration: feedGeneration,
            mediaKey: mediaKey,
          )) {
            return;
          }
          if (_isPageScrolling || _isUserDragging) {
            _pendingPostActivationTask = runPostActivationIfCurrent;
            return;
          }
          runPostActivationIfCurrent();
        }),
      );
      return true;
    } catch (e) {
      debugPrint('[HongguoFeedScreen] Lỗi đổi sang player đã nạp sẵn: $e');
      return false;
    }
  }

  Future<void> _activatePage(int index, {bool forceReload = false}) async {
    if (!mounted || index < 0 || index >= _feedItems.length) return;

    final requestedMediaKey = _mediaKey(_feedItems[index]);
    if (!_effectiveEnablePlayer) {
      _activePageIndex = index;
      _activeMediaKey = requestedMediaKey;
      _isLoadingVideo = false;
      _showLoadingIndicator = false;
      return;
    }

    if (!forceReload &&
        _activePageIndex == index &&
        _activeMediaKey == requestedMediaKey &&
        _activeController != null &&
        _activeController!.value.isPlaying) {
      return;
    }

    final requestId = ++_activationRequestId;
    _pendingPostActivationTask = null;
    final feedGeneration = _feedGeneration;
    final mediaKey = requestedMediaKey;
    _activePageIndex = index;
    _prefetchAdjacentTranslations(index);
    // Chỉ tỉa preload đã tụt ra khỏi cửa sổ WorkingRange [index .. index+5],
    // TUYỆT ĐỐI KHÔNG hủy N+1..N+4 đang tải sẵn khi lướt liên tục!
    _pruneWorkingRangePreloads(index);
    _loadingIndicatorTimer?.cancel();
    _unexpectedPauseTimer?.cancel();
    _unexpectedPauseMediaKey = mediaKey;
    _unexpectedPauseResumeCount = 0;
    _currentPos = Duration.zero;
    _currentDur = Duration.zero;
    _isPlayerBuffering = false;
    _cancelBufferingPreloadTimers();
    _bufferingStallTicks = 0;
    if (_streamRecoveryMediaKey != mediaKey) {
      _streamRecoveryMediaKey = mediaKey;
      _streamRecoveryAttempt = 0;
      _excludedRenditionKeysForActive.clear();
    }
    _playbackRevision.value++;

    if (!forceReload &&
        await _activatePreparedStandby(
          index: index,
          requestId: requestId,
          feedGeneration: feedGeneration,
          mediaKey: mediaKey,
        )) {
      return;
    }

    // Nếu người dùng đến trang khi player dự phòng vẫn đang mở, hủy bản mở
    // dở để active player không phải cạnh tranh decoder/network cho cùng video.
    _cancelPendingStandbyForMediaKey(mediaKey);

    final needsLoadingReset =
        _showLoadingIndicator ||
        _errorMessage != null ||
        _isManuallyPaused ||
        _isDescriptionExpanded;
    _isLoadingVideo = true;
    _showLoadingIndicator = false;
    _errorMessage = null;
    _isManuallyPaused = false;
    _isDescriptionExpanded = false;
    if (needsLoadingReset) {
      setState(() {});
    }
    _loadingIndicatorTimer = Timer(const Duration(milliseconds: 400), () {
      if (_isActivationCurrent(
            requestId: requestId,
            feedGeneration: feedGeneration,
            mediaKey: mediaKey,
          ) &&
          _isLoadingVideo) {
        setState(() => _showLoadingIndicator = true);
      }
    });

    var item = _feedItems[index];

    try {
      // 1. Đảm bảo item có đầy đủ danh sách tập và vid thật của ByteDance trước khi nạp
      if (item.vid.isEmpty ||
          item.vid == item.detail.seriesId ||
          item.detail.episodes.isEmpty ||
          item.detail.episodes.length < item.episodeIndex) {
        try {
          final fullDetail = await _resolver.getDramaDetail(
            item.detail.seriesId,
          );
          if (fullDetail.episodes.isNotEmpty) {
            final epIdx = item.episodeIndex.clamp(
              1,
              fullDetail.episodes.length,
            );
            final realVid = fullDetail.episodes[epIdx - 1].vid;
            item = FeedDramaPageItem(
              detail: fullDetail,
              episodeIndex: epIdx,
              vid: realVid,
            );
            if (index < _feedItems.length &&
                _feedItems[index].detail.seriesId == fullDetail.seriesId) {
              _feedItems[index] = item;
            }
            _ensureMetadataTranslated(item);
            if (_isActivationCurrent(
              requestId: requestId,
              feedGeneration: feedGeneration,
              mediaKey: mediaKey,
            )) {
              setState(() {});
            }
          }
        } catch (e) {
          debugPrint(
            '[HongguoFeedScreen] Phân giải chi tiết phim thất bại: $e',
          );
        }
      }

      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return;
      }

      // 2. Lấy nguồn phát trực tiếp (ưu tiên RAM cache -> dedup Future đang bay -> Batch 5 tập ở t=0ms!)
      HongguoFeedPreparedSource? source = forceReload
          ? null
          : _preloadedSources[mediaKey];
      if (source != null && !source.isFresh) {
        source = null;
      }
      if (source == null || source.url.isEmpty) {
        // Khi mở lạnh ở chế độ Local (ví dụ bấm chọn ngẫu nhiên tập 47):
        // Gom luôn 5 tập `[index .. index+4]` vào ĐÚNG 1 request batch ngay tại t=0ms giống `Eggplant`!
        if (!forceReload &&
            _resolverEngine == 'local' &&
            _excludedRenditionKeysForActive.isEmpty &&
            RegExp(r'^\d+$').hasMatch(item.vid)) {
          await _batchPrefetchVideoModels(
            index,
            count: 5,
            includeStart: true,
          );
          final batched = _preloadedSources[mediaKey];
          if (batched != null && batched.url.isNotEmpty && batched.isFresh) {
            source = batched;
          }
        }
        source ??= await _getOrResolveEpisodeStreamSource(
          item,
          bypassCache: forceReload,
          excludedRenditionKeys: _excludedRenditionKeysForActive,
        );
        if (_isActivationCurrent(
          requestId: requestId,
          feedGeneration: feedGeneration,
          mediaKey: mediaKey,
        )) {
          _preloadedSources[mediaKey] = source;
        }
      }

      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return;
      }

      // Ngay khi có URL tập hiện tại, bơm sẵn metadata + byte đầu N+1..N+4 trên Isolate nền
      // (prepareStandby: false — chưa mở libmpv thứ 2 để không tranh chấp audio/decoder với video chính).
      unawaited(_preloadAheadEpisodes(index, prepareStandby: false));

      if (_activeController == null || _activeController!.isDisposed) {
        _activeController = AppPlayerController(bufferSizeMb: 32);
        _listenToPlayerStreams();
      }

      // Gắn texture vào trang mới ngay trước khi mở media. Trạng thái loading
      // không che surface nên frame đầu hiện ngay khi player giải mã xong.
      _activeMediaKey = mediaKey;
      _activeVideoInfo = source.videoInfo;
      _notifyStandbyChanged();
      setState(() {});

      // 3. Mở thẳng với `play: true` + `rate` + `playlistMode` trong 1 nhịp duy nhất (giảm độ trễ mở lạnh)
      final targetPlaylistMode = _isAutoNextEpisode
          ? PlaylistMode.none
          : PlaylistMode.loop;
      final switchFuture = _playerSwitchTail.then<bool>((_) async {
        if (!_isActivationCurrent(
          requestId: requestId,
          feedGeneration: feedGeneration,
          mediaKey: mediaKey,
        )) {
          return false;
        }
        final resolvedSource = source!;
        if (resolvedSource.url.startsWith('http://') ||
            resolvedSource.url.startsWith('https://')) {
          final playUrl = await _toCachedFeedStreamUrl(resolvedSource);
          final isLocalCache = playUrl.startsWith('http://127.0.0.1:');
          await _activeController!.switchMedia(
            networkUrl: playUrl,
            decryptionKey: resolvedSource.decryptionKey,
            headers: isLocalCache
                ? const {}
                : (resolvedSource.headers.isNotEmpty
                      ? resolvedSource.headers
                      : HongguoFeedSessionCache.defaultStreamHeaders),
            play: true,
            rate: _playbackSpeed,
            playlistMode: targetPlaylistMode,
          );
        } else {
          await _activeController!.switchMedia(
            file: File(resolvedSource.url),
            play: true,
            rate: _playbackSpeed,
            playlistMode: targetPlaylistMode,
          );
        }
        return _isActivationCurrent(
          requestId: requestId,
          feedGeneration: feedGeneration,
          mediaKey: mediaKey,
        );
      });
      _playerSwitchTail = switchFuture.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      final switched = await switchFuture;
      if (!switched) return;

      _scheduleAutoDeleteWatchedEpisodes(item);

      if (!_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        return;
      }

      if (_pendingInitialSeekMs != null && _pendingInitialSeekMs! > 0) {
        final seekMs = _pendingInitialSeekMs!;
        _pendingInitialSeekMs = null;
        Future.delayed(const Duration(milliseconds: 120), () async {
          if (_activeController == null ||
              !_isActivationCurrent(
                requestId: requestId,
                feedGeneration: feedGeneration,
                mediaKey: mediaKey,
              )) {
            return;
          }
          try {
            await _activeController!.player.seek(
              Duration(milliseconds: seekMs),
            );
            _ttsScheduler?.onSeek(seekMs);
          } catch (e) {
            debugPrint('[HongguoFeedScreen] initial seek error: $e');
          }
        });
      } else {
        _pendingInitialSeekMs = null;
      }

      // Kiểm tra tập hiện tại đã có phụ đề trong RAM hoặc Lịch sử chưa
      if (_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        _loadingIndicatorTimer?.cancel();
        final wasShowingIndicator = _showLoadingIndicator;
        _isLoadingVideo = false;
        _showLoadingIndicator = false;
        if (wasShowingIndicator) {
          setState(() {});
        }
        if (!_isManuallyPaused &&
            _activeController != null &&
            !_activeController!.player.state.playing) {
          await _activeController!.player.play();
        }
      }

      // Mở sẵn N+1 trên player dự phòng (byte đã ấm sẵn trong RAM) và chuẩn bị metadata N+2..N+4.
      _afterSuccessfulActivation(index);
      unawaited(_preloadAheadEpisodes(index, prepareStandby: true));
    } catch (e) {
      debugPrint('[HongguoFeedScreen] Lỗi kích hoạt tập $index: $e');
      if (_isActivationCurrent(
        requestId: requestId,
        feedGeneration: feedGeneration,
        mediaKey: mediaKey,
      )) {
        _loadingIndicatorTimer?.cancel();
        setState(() {
          _isLoadingVideo = false;
          _showLoadingIndicator = false;
          _errorMessage = 'Lỗi phát video: $e';
        });
      }
    }
  }

  Future<void> _onResolverEngineChanged(String newMode) async {
    final normalized = SettingsRepository.normalizeHongguoResolverEngine(
      newMode,
    );
    final prevMode = _resolverEngine;
    if (mounted) {
      setState(() {
        _resolverEngine = normalized;
      });
    } else {
      _resolverEngine = normalized;
    }
    final settings = _settings ?? await SettingsRepository.getInstance();
    _settings = settings;
    settings.hongguoVideoResolverEngine = normalized;
    if (normalized == prevMode) return;

    _preloadedSources.clear();
    if (mounted && _currentIndex >= 0 && _currentIndex < _feedItems.length) {
      await _activatePage(_currentIndex, forceReload: true);
    }
  }

  Future<HongguoVideoInfo> _resolveVideoInfoByEngine(
    String vid, {
    String? preferredQuality,
    bool preferLowest = false,
    Set<String> excludedRenditionKeys = const <String>{},
  }) {
    if (_resolverEngine == 'hf_local') {
      return _resolver.resolveVideoInfoFromHfApi(
        vid,
        preferredQuality: preferredQuality,
        preferLowest: preferLowest,
        excludedRenditionKeys: excludedRenditionKeys,
      );
    }
    return HongguoLocalEngine.resolveVideoInfo(
      vid,
      preferredQuality: preferredQuality,
      preferLowest: preferLowest,
      excludedRenditionKeys: excludedRenditionKeys,
    );
  }

  void _scheduleAutoDeleteWatchedEpisodes(FeedDramaPageItem item) {
    if (!_isDramaEpisodeMode) return;
    if (_settings?.hongguoAutoDeleteWatched != true) return;
    final seriesId = item.detail.seriesId.trim();
    if (seriesId.isEmpty || item.episodeIndex <= 3) return;
    final maxEpToDelete = item.episodeIndex - 3;
    unawaited(
      HistoryRepository.getInstance()
          .then(
            (historyRepo) => historyRepo.autoDeleteWatchedHongguoEpisodes(
              seriesId: seriesId,
              maxEpisodeIndex: maxEpToDelete,
              seriesTitle: item.detail.title,
              onEpisodeDeleted: (ep) {
                _preloadedSources.removeWhere(
                  (_, src) =>
                      src.seriesId == seriesId && src.episodeIndex == ep,
                );
                _episodeDocuments.remove('${seriesId}_ep$ep');
              },
            ),
          )
          .catchError((Object e) {
            debugPrint('[HongguoFeed] Lỗi autoDeleteWatched: $e');
            return 0;
          }),
    );
  }

  /// Phân giải nguồn phát trực tiếp:
  /// - `Local`: lấy link CDN + key trên máy -> stream/giải mã trực tiếp
  /// - `HF+Local`: lấy link CDN + key từ HF /gradio_api/run/get_play_info -> stream/giải mã trên máy
  /// - `HF`: HF giải mã sẵn MP4 sạch rồi trả link để máy stream trực tiếp (không tải full)
  /// Dedup & tái sử dụng Future resolve đang bay (`FQVShortVideoDataLoadReuseConfig`).
  Future<HongguoFeedPreparedSource> _getOrResolveEpisodeStreamSource(
    FeedDramaPageItem item, {
    bool bypassCache = false,
    Set<String> excludedRenditionKeys = const <String>{},
  }) {
    final key = _mediaKey(item);
    if (!bypassCache && excludedRenditionKeys.isEmpty) {
      final cached = _preloadedSources[key];
      if (cached != null && cached.url.isNotEmpty && cached.isFresh) {
        return Future<HongguoFeedPreparedSource>.value(cached);
      }
      final inflight = _inFlightSourceResolves[key];
      if (inflight != null) {
        return inflight;
      }
    }

    final future = _resolveEpisodeStreamSource(
      item,
      bypassCache: bypassCache,
      excludedRenditionKeys: excludedRenditionKeys,
    );
    if (!bypassCache && excludedRenditionKeys.isEmpty) {
      _inFlightSourceResolves[key] = future;
      future.whenComplete(() {
        if (identical(_inFlightSourceResolves[key], future)) {
          _inFlightSourceResolves.remove(key);
        }
      });
    }
    return future;
  }

  HongguoFeedPreparedSource _buildPreparedSourceFromVideoInfo(
    FeedDramaPageItem item,
    HongguoVideoInfo info,
  ) {
    final ordered = info.orderedUrls;
    final primary = ordered.isNotEmpty ? ordered.first : info.realMainUrl;
    final backups = ordered.length > 1
        ? ordered.sublist(1)
        : (info.realBackupUrl.isNotEmpty && info.realBackupUrl != primary
              ? <String>[info.realBackupUrl]
              : const <String>[]);
    return HongguoFeedPreparedSource(
      url: primary,
      backupUrls: backups,
      decryptionKey: info.isDrmProtected ? info.contentKeyHex : null,
      videoInfo: info,
      vid: item.vid,
      seriesId: item.detail.seriesId,
      episodeIndex: item.episodeIndex,
      headers: HongguoFeedSessionCache.defaultStreamHeaders,
    );
  }

  /// Gom tối đa [count] tập (mặc định 5) có `vid` số hợp lệ vào ĐÚNG 1 request `multi_video_model`
  /// (tương đương `FQVShortVideoListBatchPreloadStrategy` của Hồng Quả gốc).
  Future<void> _batchPrefetchVideoModels(
    int startIndex, {
    int count = 5,
    bool includeStart = false,
  }) async {
    if (_resolverEngine != 'local' || !mounted) return;
    final feedGeneration = _feedGeneration;
    final targets = <({int index, FeedDramaPageItem item, String key})>[];
    final vids = <String>[];
    final seenVids = <String>{};

    final begin = includeStart ? startIndex : startIndex + 1;
    final end = math.min(_feedItems.length - 1, begin + count - 1);
    for (var i = begin; i <= end; i++) {
      if (i < 0 || i >= _feedItems.length) continue;
      final item = _feedItems[i];
      final key = _mediaKey(item);
      final cached = _preloadedSources[key];
      if (cached != null && cached.url.isNotEmpty && cached.isFresh) continue;
      if (!RegExp(r'^\d+$').hasMatch(item.vid)) continue;
      if (seenVids.add(item.vid)) {
        vids.add(item.vid);
        targets.add((index: i, item: item, key: key));
      }
    }
    if (vids.isEmpty) return;

    try {
      final resolvedMap = await HongguoLocalEngine.resolveVideoInfosBatch(
        vids,
        preferredQuality: _preferredQuality,
      );
      if (!mounted || feedGeneration != _feedGeneration) return;
      for (final target in targets) {
        final info = resolvedMap[target.item.vid];
        if (info == null || info.realMainUrl.isEmpty) continue;
        final src = _buildPreparedSourceFromVideoInfo(target.item, info);
        _preloadedSources[target.key] = src;
        if (FeedByteCacheServer.isCacheableUrl(src.url)) {
          unawaited(
            FeedByteCacheServer.instance.preconnect(
              src.url,
              headers: src.headers,
            ),
          );
        }
      }
    } catch (_) {}
  }

  Future<HongguoFeedPreparedSource> _resolveEpisodeStreamSource(
    FeedDramaPageItem item, {
    bool bypassCache = false,
    Set<String> excludedRenditionKeys = const <String>{},
  }) async {
    // 0. Đảm bảo item có vid thật trước khi gọi API
    if (item.vid.isEmpty ||
        item.vid == item.detail.seriesId ||
        item.detail.episodes.isEmpty ||
        item.detail.episodes.length < item.episodeIndex) {
      try {
        final fullDetail = await _resolver.getDramaDetail(item.detail.seriesId);
        if (fullDetail.episodes.isNotEmpty) {
          final epIdx = item.episodeIndex.clamp(1, fullDetail.episodes.length);
          final realVid = fullDetail.episodes[epIdx - 1].vid;
          item = FeedDramaPageItem(
            detail: fullDetail,
            episodeIndex: epIdx,
            vid: realVid,
          );
          final idx = _feedItems.indexWhere(
            (it) =>
                it.detail.seriesId == fullDetail.seriesId &&
                it.episodeIndex == epIdx,
          );
          if (idx != -1) {
            _feedItems[idx] = item;
          }
        }
      } catch (e) {
        debugPrint(
          '[HongguoFeedScreen] _resolveEpisodeStreamSource getDramaDetail failed: $e',
        );
      }
    }

    // 1. Kiểm tra cache hoàn chỉnh trên máy nếu có
    if (!bypassCache) {
      try {
        final cached = await VideoCacheManager.findCachedFile(
          url: '',
          seriesId: item.detail.seriesId,
          episodeIndex: item.episodeIndex,
        );
        if (cached != null &&
            cached.existsSync() &&
            cached.lengthSync() > 1024 * 50) {
          return HongguoFeedPreparedSource(
            url: cached.path,
            vid: item.vid,
            seriesId: item.detail.seriesId,
            episodeIndex: item.episodeIndex,
            isLocalFile: true,
          );
        }
      } catch (_) {}
    }

    // 2a. Chế độ HF: HF giải mã sẵn MP4 sạch trên server -> app stream trực tiếp (không tải full).
    if (_resolverEngine == 'hf') {
      final hfStream = await _resolver.resolveDecryptedStreamUrlFromHfApi(
        item.vid,
      );
      return HongguoFeedPreparedSource(
        url: hfStream.url,
        vid: item.vid,
        seriesId: item.detail.seriesId,
        episodeIndex: item.episodeIndex,
        headers: const <String, String>{},
      );
    }

    // 2b. Chế độ Local hoặc HF+Local: phân giải link CDN + contentKey -> stream CENC trên máy.
    Object? resolveError;
    try {
      final info = await _resolveVideoInfoByEngine(
        item.vid,
        preferredQuality: _preferredQuality,
        excludedRenditionKeys: excludedRenditionKeys,
      );
      if (info.realMainUrl.isNotEmpty) {
        return _buildPreparedSourceFromVideoInfo(item, info);
      }
    } catch (e) {
      resolveError = e;
      debugPrint(
        '[HongguoFeedScreen] resolveVideoInfo ($_resolverEngine) lỗi: $e',
      );
    }

    // 3. Dự phòng web công khai cho tập 1 nếu đang ở chế độ Local
    if (_resolverEngine == 'local' && item.episodeIndex == 1) {
      try {
        final publicUrl = await _resolver.getPublicWebPlayUrl(
          item.detail.seriesId,
          item.vid,
          episodeIndex: item.episodeIndex,
        );
        if (publicUrl != null && publicUrl.isNotEmpty) {
          return HongguoFeedPreparedSource(
            url: publicUrl,
            vid: item.vid,
            seriesId: item.detail.seriesId,
            episodeIndex: item.episodeIndex,
          );
        }
      } catch (_) {}
    }

    throw StateError(
      'Không thể lấy link phát cho video ${item.vid}'
      '${resolveError != null ? ' ($resolveError)' : ''}',
    );
  }

  Future<String> _toCachedFeedStreamUrl(
    HongguoFeedPreparedSource source,
  ) async {
    if (source.isLocalFile || !FeedByteCacheServer.isCacheableUrl(source.url)) {
      return source.url;
    }
    try {
      final headers = source.headers.isNotEmpty
          ? source.headers
          : HongguoFeedSessionCache.defaultStreamHeaders;
      final candidates = source.orderedCandidateUrls;
      final primary = candidates.isNotEmpty ? candidates.first : source.url;
      final backups = candidates.length > 1
          ? candidates.sublist(1)
          : source.backupUrls;
      return await FeedByteCacheServer.instance.registerStreamReady(
        url: primary,
        backupUrls: backups,
        headers: headers,
        cacheKeyHint: '${source.seriesId}_${source.episodeIndex}_${source.vid}',
      );
    } catch (_) {
      return source.url;
    }
  }

  Future<void> _warmStreamBytes(
    HongguoFeedPreparedSource source, {
    int maxBytes = FeedByteCacheServer.fastPreloadBytes,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) return;
    if (source.isLocalFile || !FeedByteCacheServer.isCacheableUrl(source.url)) {
      return;
    }
    final headers = source.headers.isNotEmpty
        ? source.headers
        : HongguoFeedSessionCache.defaultStreamHeaders;
    final candidates = source.orderedCandidateUrls;
    final primary = candidates.isNotEmpty ? candidates.first : source.url;
    final backups = candidates.length > 1
        ? candidates.sublist(1)
        : source.backupUrls;
    await FeedByteCacheServer.instance.preloadFirstBytes(
      url: primary,
      backupUrls: backups,
      headers: headers,
      cacheKeyHint: '${source.seriesId}_${source.episodeIndex}_${source.vid}',
      maxBytes: maxBytes,
      cancelToken: cancelToken,
    );
  }

  /// Đảm bảo item tại [index] đã có `vid` số thật (dùng directory-first siêu nhanh, có dedup theo seriesId).
  Future<FeedDramaPageItem?> _ensureItemHasVid(int index) async {
    if (!mounted || index < 0 || index >= _feedItems.length) return null;
    var item = _feedItems[index];
    if (item.vid.isNotEmpty &&
        item.vid != item.detail.seriesId &&
        item.detail.episodes.length >= item.episodeIndex) {
      return item;
    }
    try {
      final fullDetail = await _resolver.getDramaDetail(item.detail.seriesId);
      if (fullDetail.episodes.isNotEmpty) {
        final epIdx = item.episodeIndex.clamp(1, fullDetail.episodes.length);
        item = FeedDramaPageItem(
          detail: fullDetail,
          episodeIndex: epIdx,
          vid: fullDetail.episodes[epIdx - 1].vid,
        );
        if (mounted &&
            index < _feedItems.length &&
            _feedItems[index].detail.seriesId == fullDetail.seriesId) {
          _feedItems[index] = item;
        }
      }
    } catch (_) {}
    return item;
  }

  /// Nạp trước metadata & tải sẵn byte đầu vào FeedByteCacheServer; hỗ trợ CancelToken & dedup Future.
  Future<void> _preloadNextPage(
    int nextIndex, {
    required bool warmStream,
    int maxBytes = FeedByteCacheServer.fastPreloadBytes,
    CancelToken? cancelToken,
  }) async {
    if (!_effectiveEnablePlayer ||
        !mounted ||
        nextIndex < 0 ||
        nextIndex >= _feedItems.length) {
      return;
    }
    if (cancelToken?.isCancelled == true) return;
    final feedGeneration = _feedGeneration;
    final initialMediaKey = _mediaKey(_feedItems[nextIndex]);

    final cachedSource = _preloadedSources[initialMediaKey];
    if (cachedSource != null &&
        cachedSource.url.isNotEmpty &&
        cachedSource.isFresh) {
      if (warmStream) {
        await _warmStreamBytes(
          cachedSource,
          maxBytes: maxBytes,
          cancelToken: cancelToken,
        );
      }
      return;
    }

    if (_preloadingMediaKeys.contains(initialMediaKey)) {
      final existing = _inFlightSourceResolves[initialMediaKey];
      if (existing != null) {
        try {
          final src = await existing;
          if (warmStream && cancelToken?.isCancelled != true) {
            await _warmStreamBytes(
              src,
              maxBytes: maxBytes,
              cancelToken: cancelToken,
            );
          }
        } catch (_) {}
      }
      return;
    }

    _preloadingMediaKeys.add(initialMediaKey);

    try {
      final nextItem =
          await _ensureItemHasVid(nextIndex) ?? _feedItems[nextIndex];
      if (cancelToken?.isCancelled == true) return;

      final source = await _getOrResolveEpisodeStreamSource(nextItem);
      if (!mounted ||
          feedGeneration != _feedGeneration ||
          nextIndex >= _feedItems.length ||
          _mediaKey(_feedItems[nextIndex]) != initialMediaKey ||
          cancelToken?.isCancelled == true) {
        return;
      }
      _preloadedSources[initialMediaKey] = source;

      if (warmStream) {
        await _warmStreamBytes(
          source,
          maxBytes: maxBytes,
          cancelToken: cancelToken,
        );
      }
    } catch (_) {
    } finally {
      _preloadingMediaKeys.remove(initialMediaKey);
    }
  }

  bool _isStandbyRequestCurrent({
    required _FeedStandbyEntry entry,
    required int requestId,
    required int feedGeneration,
    required int index,
    required String mediaKey,
  }) {
    return mounted &&
        requestId == entry.requestId &&
        feedGeneration == _feedGeneration &&
        index >= 0 &&
        index < _feedItems.length &&
        _mediaKey(_feedItems[index]) == mediaKey &&
        entry.mediaKey == mediaKey &&
        _standbyEntries.contains(entry) &&
        !identical(_activeController, entry.controller);
  }

  _FeedStandbyEntry? _evictLeastUsefulStandbyEntry() {
    if (_standbyEntries.isEmpty) return null;
    final currentIdx = _currentIndex;
    final keyToIndex = <String, int>{};
    for (
      var i = math.max(0, currentIdx - 6);
      i < math.min(_feedItems.length, currentIdx + 7);
      i++
    ) {
      keyToIndex[_mediaKey(_feedItems[i])] = i;
    }

    var worstListIdx = 0;
    var worstScore = -1;
    for (var i = 0; i < _standbyEntries.length; i++) {
      final entry = _standbyEntries[i];
      final key = entry.mediaKey;
      if (key == null || key.isEmpty) {
        worstListIdx = i;
        break;
      }
      final itemIdx = keyToIndex[key];
      if (itemIdx == null) {
        worstListIdx = i;
        break;
      }
      final delta = itemIdx - currentIdx;
      // Ưu tiên giữ: N+1 (0ms lướt tiến) và N-1 (0ms lướt ngược); N+2..N+4 & N-2..N-4
      // đã có FeedByteCacheServer nạp sẵn 1.5MB đầu trong RAM/Disk nên không cần tốn thêm decoder.
      final int score;
      if (delta == 1) {
        score = 0;
      } else if (delta == -1) {
        score = 10;
      } else if (delta == 2) {
        score = 25;
      } else {
        score = 100 + delta.abs() * 10 + (delta < 0 ? 5 : 0);
      }
      if (score > worstScore) {
        worstScore = score;
        worstListIdx = i;
      }
    }
    return _standbyEntries.removeAt(worstListIdx);
  }

  _FeedStandbyEntry _acquireStandbyEntryFor(String mediaKey) {
    _standbyEntries.removeWhere(
      (e) => e.controller.isDisposed || identical(e.controller, _activeController),
    );
    // Tái sử dụng ngay slot trùng mediaKey bị bỏ dở trước đó (không tạo zombie)
    final staleIdx = _standbyEntries.indexWhere(
      (e) => e.mediaKey == mediaKey && !e.ready && !e.isPreparing,
    );
    if (staleIdx >= 0) {
      final stale = _standbyEntries.removeAt(staleIdx);
      stale.requestId++;
      stale.ready = false;
      stale.isPreparing = false;
      stale.mediaKey = mediaKey;
      _standbyEntries.add(stale);
      return stale;
    }
    if (_standbyEntries.length < _maxStandbyPlayers) {
      final entry = _FeedStandbyEntry(
        AppPlayerController(bufferSizeMb: 24, silent: true),
      );
      _standbyEntries.add(entry);
      return entry;
    }
    final reused = _evictLeastUsefulStandbyEntry()!;
    reused.requestId++;
    reused.ready = false;
    reused.isPreparing = false;
    reused.mediaKey = mediaKey;
    _standbyEntries.add(reused);
    return reused;
  }

  Future<void> _prepareStandbyPlayer(
    int index, {
    CancelToken? cancelToken,
  }) async {
    if (!_effectiveEnablePlayer ||
        !mounted ||
        index < 0 ||
        index >= _feedItems.length) {
      return;
    }
    if (cancelToken?.isCancelled == true) return;

    final feedGeneration = _feedGeneration;
    final mediaKey = _mediaKey(_feedItems[index]);
    if (_activeMediaKey == mediaKey) return;
    // Chỉ bỏ qua nếu slot trùng mediaKey thực sự đã sẵn sàng HOẶC đang chuẩn bị.
    // Tránh lỗi zombie standby (ready=false, isPreparing=false) kẹt vĩnh viễn sau khi bị hủy token.
    final existingIndex = _standbyEntries.indexWhere(
      (e) =>
          e.mediaKey == mediaKey &&
          (e.ready || e.isPreparing) &&
          !e.controller.isDisposed &&
          !identical(e.controller, _activeController),
    );
    if (existingIndex >= 0) return;

    final entry = _acquireStandbyEntryFor(mediaKey);
    final controller = entry.controller;
    final requestId = ++entry.requestId;
    entry.mediaKey = mediaKey;
    entry.ready = false;
    entry.isPreparing = true;
    // Báo sớm cho PageView (`allowImplicitScrolling: true`) gắn Texture vào trang N+1 trước khi decode Frame 0.
    _notifyStandbyChanged();

    void releaseZombieSlotIfUnfinished() {
      if (!entry.ready && entry.requestId == requestId) {
        entry.isPreparing = false;
        if (entry.mediaKey == mediaKey) {
          entry.mediaKey = null;
          _notifyStandbyChanged();
        }
      }
    }

    try {
      await _preloadNextPage(index, warmStream: false, cancelToken: cancelToken);
      if (!_isStandbyRequestCurrent(
            entry: entry,
            requestId: requestId,
            feedGeneration: feedGeneration,
            index: index,
            mediaKey: mediaKey,
          ) ||
          (cancelToken?.isCancelled == true)) {
        return;
      }

      final item = _feedItems[index];
      var source = _preloadedSources[mediaKey];
      if (source == null || source.url.isEmpty || !source.isFresh) {
        source = await _getOrResolveEpisodeStreamSource(item);
        if (!_isStandbyRequestCurrent(
              entry: entry,
              requestId: requestId,
              feedGeneration: feedGeneration,
              index: index,
              mediaKey: mediaKey,
            ) ||
            (cancelToken?.isCancelled == true)) {
          return;
        }
        _preloadedSources[mediaKey] = source;
      }

      // Nạp trước theo ngân sách độ phân giải:
      // - 1080P/auto: đợi đủ 1.5MB (3 chunk) trước khi mở standby, bù thêm lên 2.0MB ở nền -> không khựng đầu.
      // - <= 720P: đợi gọn 512KB, bù lên 1.0MB ở nền.
      final budget = FeedByteCacheServer.resolvePreloadBudget(_preferredQuality);
      if (!source.isLocalFile && FeedByteCacheServer.isCacheableUrl(source.url)) {
        await _warmStreamBytes(
          source,
          maxBytes: budget.standbyInitialBytes,
          cancelToken: cancelToken,
        );
        if (!_isStandbyRequestCurrent(
              entry: entry,
              requestId: requestId,
              feedGeneration: feedGeneration,
              index: index,
              mediaKey: mediaKey,
            ) ||
            (cancelToken?.isCancelled == true)) {
          return;
        }
        if (budget.standbyTargetBytes > budget.standbyInitialBytes) {
          unawaited(
            _warmStreamBytes(
              source,
              maxBytes: budget.standbyTargetBytes,
              cancelToken: cancelToken,
            ),
          );
        }
      }

      final switchFuture = entry.switchTail.then<bool>((_) async {
        if (!_isStandbyRequestCurrent(
          entry: entry,
          requestId: requestId,
          feedGeneration: feedGeneration,
          index: index,
          mediaKey: mediaKey,
        )) {
          return false;
        }
        final resolvedSource = source!;
        final standbyPlaylistMode = _isAutoNextEpisode
            ? PlaylistMode.none
            : PlaylistMode.loop;
        if (resolvedSource.url.startsWith('http://') ||
            resolvedSource.url.startsWith('https://')) {
          final playUrl = await _toCachedFeedStreamUrl(resolvedSource);
          final isLocalCache = playUrl.startsWith('http://127.0.0.1:');
          await controller.switchMedia(
            networkUrl: playUrl,
            decryptionKey: resolvedSource.decryptionKey,
            headers: isLocalCache
                ? const {}
                : (resolvedSource.headers.isNotEmpty
                      ? resolvedSource.headers
                      : HongguoFeedSessionCache.defaultStreamHeaders),
            play: false,
            silentStandby: true,
            playlistMode: standbyPlaylistMode,
            rate: _playbackSpeed,
          );
        } else {
          await controller.switchMedia(
            file: File(resolvedSource.url),
            play: false,
            silentStandby: true,
            playlistMode: standbyPlaylistMode,
            rate: _playbackSpeed,
          );
        }
        return _isStandbyRequestCurrent(
          entry: entry,
          requestId: requestId,
          feedGeneration: feedGeneration,
          index: index,
          mediaKey: mediaKey,
        );
      });
      entry.switchTail = switchFuture.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      final switched = await switchFuture;
      if (!switched) return;

      entry.ready = true;
      entry.isPreparing = false;
      _notifyStandbyChanged();
      await _restoreActivePlaybackAfterStandbyOpen(controller);
    } catch (e) {
      if (_isStandbyRequestCurrent(
        entry: entry,
        requestId: requestId,
        feedGeneration: feedGeneration,
        index: index,
        mediaKey: mediaKey,
      )) {
        debugPrint('[HongguoFeedScreen] Không thể nạp player kế tiếp: $e');
        entry.ready = false;
      }
    } finally {
      releaseZombieSlotIfUnfinished();
    }
  }

  /// Bộ lập lịch nạp trước `WorkingRange` + `Batch-5` chuẩn `FQVShortVideoListVCPreloadComponent`:
  /// - Tỉa bớt video đã tụt ra sau, KHÔNG hủy N+1..N+5 đang tải khi vuốt liên tục.
  /// - Nếu kho phía trước còn < 3 tập (`minRemainHasPrefetchCount = 3`), gom 1 lượt batch 5 `video_model`!
  /// - Chạy song song: mở standby N+1 (pre-render Frame 0) + tải gọn 512KB cho N+2..N+4 (tối đa 2 luồng).
  Future<void> _preloadAheadEpisodes(
    int currentIndex, {
    bool prepareStandby = true,
  }) async {
    if (!_effectiveEnablePlayer ||
        !mounted ||
        currentIndex < 0 ||
        currentIndex >= _feedItems.length) {
      return;
    }
    final runId = ++_preloadSchedulerRunId;
    final feedGeneration = _feedGeneration;
    bool isStillActive() =>
        mounted &&
        feedGeneration == _feedGeneration &&
        runId == _preloadSchedulerRunId;

    _pruneWorkingRangePreloads(currentIndex);
    final preloadOffsets = resolveHongguoFeedPreloadOffsets(_resolverEngine);

    // 1. Kiểm tra số lượng video đã có URL sẵn trong cửa sổ [N+1 .. N+5] (ngưỡng minRemain = 3)
    var readyAheadCount = 0;
    final missingVidIndices = <int>[];
    for (final offset in preloadOffsets) {
      final idx = currentIndex + offset;
      if (idx >= _feedItems.length) break;
      final item = _feedItems[idx];
      final cached = _preloadedSources[_mediaKey(item)];
      if (cached != null && cached.url.isNotEmpty && cached.isFresh) {
        readyAheadCount++;
      } else if (!RegExp(r'^\d+$').hasMatch(item.vid) ||
          item.detail.episodes.length < item.episodeIndex) {
        missingVidIndices.add(idx);
      }
    }

    // 2. Trong tab Khám phá, lấy song song tối đa 3 `directory` (nhanh, không HTML) rồi gom batch 5 `video_model`!
    if (readyAheadCount < 3 && _resolverEngine == 'local') {
      if (missingVidIndices.isNotEmpty) {
        await Future.wait(
          missingVidIndices.take(3).map((idx) => _ensureItemHasVid(idx)),
        );
        if (!isStillActive()) return;
      }
      await _batchPrefetchVideoModels(
        currentIndex,
        count: 5,
        includeStart: false,
      );
      if (!isStillActive()) return;
    }

    // 3. Chạy SONG SONG: mở standby N+1 (chỉ khi prepareStandby == true) + bơm sẵn 512KB (tối đa 2 luồng)
    final nextIndex = currentIndex + 1;
    final standbyTask = (prepareStandby && nextIndex < _feedItems.length)
        ? _prepareStandbyPlayer(
            nextIndex,
            cancelToken: _tokenForWorkingRangeKey(
              _mediaKey(_feedItems[nextIndex]),
            ),
          )
        : Future<void>.value();

    final minAheadOffset = prepareStandby ? 2 : 1;
    final aheadIndices = <int>[
      for (final offset in preloadOffsets)
        if (offset >= minAheadOffset &&
            offset <= 4 &&
            currentIndex + offset < _feedItems.length)
          currentIndex + offset,
    ];

    final aheadTask = () async {
      final budget = FeedByteCacheServer.resolvePreloadBudget(_preferredQuality);
      const int parallelStreams = 2;
      for (var i = 0; i < aheadIndices.length; i += parallelStreams) {
        if (!isStillActive() || _isPlayerBuffering) return;
        final batch = aheadIndices.sublist(
          i,
          math.min(i + parallelStreams, aheadIndices.length),
        );
        await Future.wait(
          batch.map((targetIdx) {
            final key = _mediaKey(_feedItems[targetIdx]);
            final targetBytes = (targetIdx == currentIndex + 1)
                ? budget.standbyInitialBytes
                : budget.aheadBytes;
            return _preloadNextPage(
              targetIdx,
              warmStream: true,
              maxBytes: targetBytes,
              cancelToken: _tokenForWorkingRangeKey(key),
            );
          }),
        );
      }
    }();

    await Future.wait(<Future<void>>[standbyTask, aheadTask]);
  }

  /// Duy trì [-3 .. +5] xung quanh vị trí xem trong RAM (khớp cửa sổ pre-cache byte).
  void _maintainFeedWindow(int currentIndex) {
    if (currentIndex < 0 || currentIndex >= _feedItems.length) return;
    final retainedMediaKeys = <String>{};
    for (var offset = -3; offset <= 5; offset++) {
      final idx = currentIndex + offset;
      if (idx >= 0 && idx < _feedItems.length) {
        retainedMediaKeys.add(_mediaKey(_feedItems[idx]));
      }
    }
    _preloadedSources.removeWhere((key, _) => !retainedMediaKeys.contains(key));
  }

  void _flushPendingPostActivationIfReady() {
    if (_isPageScrolling || _isUserDragging) return;
    final task = _pendingPostActivationTask;
    if (task == null) return;
    _pendingPostActivationTask = null;
    task();
  }

  void _scheduleScrollSettleFallback(int index) {
    _pageActivateDebounce?.cancel();
    _pageActivateDebounce = Timer(const Duration(milliseconds: 120), () {
      if (!mounted || _currentIndex != index || _isUserDragging) return;
      if (_pendingScrollSettleIndex == index) {
        _pendingScrollSettleIndex = null;
        _isPageScrolling = false;
        unawaited(_activatePage(index));
      }
    });
  }

  void _onPageChanged(int index) {
    HapticFeedback.selectionClick();
    _flushCurrentFeedPlaybackPosition();
    _pageActivateDebounce?.cancel();
    if (!_isDramaEpisodeMode &&
        _currentIndex >= 0 &&
        _currentIndex < _feedItems.length) {
      final prevPosMs =
          _activeController?.value.position.inMilliseconds ??
          _currentPos.inMilliseconds;
      HongguoFeedSessionCache.instance.savePositionMs(
        _mediaKey(_feedItems[_currentIndex]),
        prevPosMs,
      );
    }
    _currentIndex = index;
    _tabCurrentIndices[_currentFeedTab] = index;
    if (!_isDramaEpisodeMode) {
      HongguoFeedSessionCache.instance.tabIndices[_currentFeedTab] = index;
    }

    // Dừng ngay âm thanh lồng tiếng và huỷ hẹn giờ phục hồi pause của tập cũ (chỉ gọi setDocument(null) 1 lần).
    _unexpectedPauseTimer?.cancel();
    _ttsScheduler?.setDocument(null);

    _maintainFeedWindow(index);
    if (!_isDramaEpisodeMode &&
        index >= 0 &&
        index < _feedItems.length &&
        _pendingInitialSeekMs == null) {
      final savedMs = HongguoFeedSessionCache
          .instance
          .lastPositionMsByMediaKey[_mediaKey(_feedItems[index])];
      if (savedMs != null && savedMs > 1500) {
        _pendingInitialSeekMs = savedMs;
      }
    }

    final nextMediaKey = (index >= 0 && index < _feedItems.length)
        ? _mediaKey(_feedItems[index])
        : null;
    final hasStandbyReady = _standbyControllerForMediaKey(nextMediaKey) != null;
    final budget = FeedByteCacheServer.resolvePreloadBudget(_preferredQuality);

    if (!hasStandbyReady) {
      // Xếp tuần tự lệnh pause player cũ trên `_playerSwitchTail` để chắc chắn pause xong
      // TRƯỚC khi `_activatePage(index)` mở nguồn mới (`play: true`), tránh pause trễ làm dừng video mới.
      final ctrlToPause = _activeController;
      if (ctrlToPause != null && !ctrlToPause.isDisposed) {
        _playerSwitchTail = _playerSwitchTail.then((_) async {
          if (!mounted ||
              !identical(_activeController, ctrlToPause) ||
              ctrlToPause.isDisposed ||
              _activePageIndex == index) {
            return;
          }
          try {
            await ctrlToPause.player.pause();
          } catch (_) {}
        });
      }
      // Bắt đầu nạp trước URL & byte đầu trên Isolate nền ngay khi PageView đang trôi (không chạm UI/mpv)
      unawaited(
        _preloadNextPage(
          index,
          warmStream: true,
          maxBytes: budget.standbyInitialBytes,
        ),
      );
    }

    if (shouldActivateHongguoPageImmediately(
      hasStandbyReady: hasStandbyReady,
      isPageScrolling: _isPageScrolling,
    )) {
      // Standby đã pre-render sẵn Frame 0 (hoặc không còn đang cuộn): kích hoạt NGAY lập tức
      // để `muteAndPause()` cắt tiếng video cũ và `unmuteAndPlay()` phát video mới liền mạch.
      // Tác vụ nền nặng (_afterSuccessfulActivation + nạp standby N+1) vẫn được hoãn sau khi cuộn dừng.
      _pendingScrollSettleIndex = null;
      unawaited(_activatePage(index));
    } else {
      // Chưa có standby trong lúc đang cuộn: đợi vừa nhấc ngón tay (`UserScrollNotification` idle)
      // hoặc tối đa 120ms để tránh mở nguồn thừa khi người dùng đang kéo qua lại.
      _pendingScrollSettleIndex = index;
      if (!_isUserDragging) {
        _scheduleScrollSettleFallback(index);
      }
    }

    // Tự động nạp thêm khi ở chế độ khám phá
    if (!_isDramaEpisodeMode &&
        index >= _feedItems.length - 3 &&
        !_isLoadingMore) {
      _loadMoreDiscoverDramas();
    }
  }

  String _normalizeFeedTab(String key) {
    return switch (key) {
      _tabFollow || _tabComic || _tabReal || _tabDiscover => key,
      _ => _tabDiscover,
    };
  }

  String _feedTabLabel(String key) {
    return switch (key) {
      _tabFollow => 'Quan tâm',
      _tabComic => 'Mạn kịch',
      _tabReal => 'Người thật',
      _ => 'Đề xuất',
    };
  }

  List<FeedDramaPageItem> _cacheListForTab(String tabKey) {
    return switch (tabKey) {
      _tabFollow => _followFeedItems,
      _tabComic => _comicFeedItems,
      _tabReal => _realFeedItems,
      _ => _discoverFeedItems,
    };
  }

  Future<({List<HongguoDramaItem> items, HongguoDiscoveryCursor? nextCursor})>
  _fetchChannelBatch(
    HongguoGenreKind kind, {
    HongguoDiscoveryCursor? cursor,
    HongguoDiscoverySelection? overrideSelection,
    Set<String> excludedIds = const <String>{},
  }) async {
    final selection =
        overrideSelection ?? HongguoDiscoverySelection(genreKind: kind);
    final useDefaultSort = overrideSelection == null;
    final seenAll = <String>{
      ...excludedIds,
      ...?_settings?.hongguoSeenSeriesIds,
    };
    var page = await HongguoDiscoveryService.instance.fetchDiscovery(
      selection,
      cursor: cursor,
      seenIds: seenAll,
      useDefaultFeedSort: useDefaultSort,
    );
    if (page.items.isEmpty && cursor != null) {
      page = await HongguoDiscoveryService.instance.fetchDiscovery(
        selection,
        seenIds: excludedIds,
        useDefaultFeedSort: useDefaultSort,
      );
    }
    return (items: page.items, nextCursor: page.nextCursor);
  }

  Future<void> _loadMoreDiscoverDramas() async {
    if (_isLoadingMore) return;
    _isLoadingMore = true;
    final feedGeneration = _feedGeneration;
    final feedTab = _currentFeedTab;
    try {
      final existingSids = _feedItems.map((e) => e.detail.seriesId).toSet();
      List<HongguoDramaItem> dramas = [];

      if (feedTab == _tabFollow) {
        final res = await HongguoSimilarEngine.instance.getFollowFeedList(
          excludedSeriesIds: existingSids,
          seedOffset: ++_followSeedOffset,
        );
        dramas = res.items;
      } else if (feedTab == _tabComic) {
        final batch = await _fetchChannelBatch(
          HongguoGenreKind.comicSeries,
          cursor: _comicCursor,
          overrideSelection: _comicSelectionOverride,
          excludedIds: existingSids,
        );
        _comicCursor = batch.nextCursor;
        dramas = batch.items;
      } else if (feedTab == _tabReal) {
        final batch = await _fetchChannelBatch(
          HongguoGenreKind.realPlay,
          cursor: _realCursor,
          overrideSelection: _realSelectionOverride,
          excludedIds: existingSids,
        );
        _realCursor = batch.nextCursor;
        dramas = batch.items;
      } else {
        dramas = await HongguoSimilarEngine.instance
            .getPersonalizedDiscoverList(excludedSeriesIds: existingSids);
      }

      if (!mounted ||
          feedGeneration != _feedGeneration ||
          feedTab != _currentFeedTab) {
        _isLoadingMore = false;
        return;
      }

      final seenIds = _settings?.hongguoSeenSeriesIds.toSet() ?? <String>{};
      final newItems = <FeedDramaPageItem>[];
      final dedupSids = _feedItems.map((e) => e.detail.seriesId).toSet();

      // Ưu tiên nạp các phim chưa xem
      for (final drama in dramas) {
        if (!dedupSids.contains(drama.seriesId) &&
            !seenIds.contains(drama.seriesId)) {
          newItems.add(_createFeedDramaItem(drama));
          dedupSids.add(drama.seriesId);
        }
      }

      // Fallback nếu toàn bộ phim vừa lấy về đều đã xem:
      if (newItems.isEmpty) {
        for (final drama in dramas) {
          if (!dedupSids.contains(drama.seriesId)) {
            newItems.add(_createFeedDramaItem(drama));
            dedupSids.add(drama.seriesId);
          }
        }
      }

      if (mounted) {
        setState(() {
          _feedItems.addAll(newItems);
          _cacheListForTab(_currentFeedTab).addAll(newItems);
          _isLoadingMore = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingMore = false);
    }
  }

  /// Chuyển đổi giữa 4 tab trên Top Bar: 'follow' | 'comic' | 'real' | 'discover'
  Future<void> _switchFeedTab(
    String rawTabKey, {
    bool forceReload = false,
  }) async {
    final tabKey = _normalizeFeedTab(rawTabKey);
    if (_currentFeedTab == tabKey && !forceReload && _feedItems.isNotEmpty) {
      return;
    }
    _flushCurrentFeedPlaybackPosition();
    _resetStandbyPlayersForReuse();
    final switchGeneration = ++_feedGeneration;
    _activationRequestId++;
    _isLoadingMore = false;

    // 1. Lưu lại vị trí và danh sách của tab hiện tại trước khi chuyển
    final prevTargetIds = _cacheListForTab(tabKey)
        .map((e) => e.detail.seriesId)
        .toSet();
    if (_currentFeedTab == tabKey) {
      prevTargetIds.addAll(_feedItems.map((e) => e.detail.seriesId));
    }
    _tabCurrentIndices[_currentFeedTab] = _currentIndex;
    final activeCache = _cacheListForTab(_currentFeedTab);
    activeCache
      ..clear()
      ..addAll(_feedItems);

    // Tạm dừng video và TTS ở tab cũ tuần tự trên `_playerSwitchTail`
    // để đảm bảo muteAndPause hoàn tất TRƯỚC khi `_activatePage` mở nguồn của tab mới.
    _unexpectedPauseTimer?.cancel();
    _isLoadingVideo = true;
    final ctrlToMute = _activeController;
    if (ctrlToMute != null && !ctrlToMute.isDisposed) {
      _playerSwitchTail = _playerSwitchTail.then((_) async {
        if (ctrlToMute.isDisposed) return;
        await ctrlToMute.muteAndPause();
      });
    }
    _ttsScheduler?.setDocument(null);

    if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
      final posMs =
          _activeController?.value.position.inMilliseconds ??
          _currentPos.inMilliseconds;
      HongguoFeedSessionCache.instance.savePositionMs(
        _mediaKey(_feedItems[_currentIndex]),
        posMs,
      );
    }

    setState(() {
      _currentFeedTab = tabKey;
      _isLoadingVideo = true;
      _feedLoadError = null;
      if (_feedItems.isEmpty) {
        _isInitialFeedLoading = true;
      }
      if (forceReload) {
        _showLoadingIndicator = true;
      }
    });
    _saveFeedPreferences();

    List<FeedDramaPageItem> targetItems = [];
    final cachedForTarget = _cacheListForTab(tabKey);
    bool emptyDirectFollowNotice = false;

    if (cachedForTarget.isNotEmpty && !forceReload) {
      targetItems = cachedForTarget;
    } else {
      _tabCurrentIndices[tabKey] = 0;
      try {
        if (tabKey == _tabFollow) {
          _followSeedOffset = forceReload ? _followSeedOffset + 1 : 0;
          var res = await HongguoSimilarEngine.instance.getFollowFeedList(
            excludedSeriesIds: forceReload ? prevTargetIds : null,
            seedOffset: _followSeedOffset,
          );
          if (res.items.isEmpty && forceReload) {
            res = await HongguoSimilarEngine.instance.getFollowFeedList(
              seedOffset: _followSeedOffset,
            );
          }
          emptyDirectFollowNotice =
              res.directFollowCount == 0 && res.items.isNotEmpty;
          targetItems = res.items.map(_createFeedDramaItem).toList();
        } else if (tabKey == _tabComic || tabKey == _tabReal) {
          final isComic = tabKey == _tabComic;
          final kind = isComic
              ? HongguoGenreKind.comicSeries
              : HongguoGenreKind.realPlay;
          final overrideSel = isComic
              ? _comicSelectionOverride
              : _realSelectionOverride;
          final currentCursor = isComic ? _comicCursor : _realCursor;

          final batch = await _fetchChannelBatch(
            kind,
            cursor: forceReload ? currentCursor : null,
            overrideSelection: overrideSel,
            excludedIds: forceReload ? prevTargetIds : const <String>{},
          );
          if (isComic) {
            _comicCursor = batch.nextCursor;
          } else {
            _realCursor = batch.nextCursor;
          }
          final sorted = _prioritizeUnwatchedDramas(batch.items);
          targetItems = sorted.map(_createFeedDramaItem).toList();
        } else {
          var list = await HongguoSimilarEngine.instance
              .getPersonalizedDiscoverList(
                excludedSeriesIds: forceReload ? prevTargetIds : null,
                resetCursor: false,
              );
          if (list.isEmpty && forceReload) {
            list = await HongguoSimilarEngine.instance
                .getPersonalizedDiscoverList(resetCursor: true);
          }
          final sorted = _prioritizeUnwatchedDramas(list);
          targetItems = sorted.map(_createFeedDramaItem).toList();
        }
        cachedForTarget
          ..clear()
          ..addAll(targetItems);
      } catch (e) {
        debugPrint('[HongguoFeedScreen] Lỗi nạp tab $tabKey: $e');
      }
    }

    if (!mounted ||
        switchGeneration != _feedGeneration ||
        _currentFeedTab != tabKey) {
      return;
    }

    if (emptyDirectFollowNotice) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text(
            'Chưa có phim Yêu thích/Xem sau — đang đề xuất phim nổi bật cùng gu',
            style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
          ),
          backgroundColor: const Color(0xFF22242A),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );
    }

    if (targetItems.isNotEmpty) {
      _feedItems.clear();
      _feedItems.addAll(targetItems);
      final restoredIndex = forceReload
          ? 0
          : (_tabCurrentIndices[tabKey] ?? 0).clamp(0, targetItems.length - 1);
      _currentIndex = restoredIndex;
      _tabCurrentIndices[tabKey] = restoredIndex;
      _isInitialFeedLoading = false;
      _feedLoadError = null;
      _preloadingMediaKeys.clear();
      if (!forceReload) {
        for (final entry in HongguoFeedSessionCache.instance.preparedSources.entries) {
          if (entry.value.isFresh) {
            _preloadedSources[entry.key] = entry.value;
          }
        }
        final savedMs = HongguoFeedSessionCache.instance.lastPositionMsByMediaKey[
          _mediaKey(targetItems[restoredIndex])
        ];
        if (savedMs != null && savedMs > 1500) {
          _pendingInitialSeekMs = savedMs;
        }
      } else {
        _preloadedSources.clear();
      }
      _maintainFeedWindow(restoredIndex);
      _dramaEpisodeSessionKey++;
      _replacePageController(restoredIndex);
      _activePageIndex = -1;
      _saveSessionToCache();
      await _activatePage(restoredIndex);
    } else {
      setState(() {
        _isLoadingVideo = false;
        _showLoadingIndicator = false;
        _isInitialFeedLoading = false;
        if (_feedItems.isEmpty) {
          _feedLoadError =
              'Chưa tải được nguồn phim. Vui lòng kiểm tra mạng rồi thử lại.';
        }
      });
    }
  }

  /// Lọc nhanh theo thể loại khi người dùng chạm vào thẻ tag trên video hoặc bảng chi tiết.
  /// Khóa chặt hệ sinh thái đang xem (Hoạt hình -> Mạn kịch, Người thật -> Người thật).
  void _filterByTag(String tag, {HongguoDramaDetail? detail}) {
    HapticFeedback.mediumImpact();
    final activeDetail =
        detail ??
        (_currentIndex >= 0 && _currentIndex < _feedItems.length
            ? _feedItems[_currentIndex].detail
            : null);

    var fallbackSource = activeDetail?.sourceCategory ?? '';
    if (fallbackSource.isEmpty) {
      if (_currentFeedTab == _tabComic) {
        fallbackSource = HongguoGenreKind.comicSeries.categorySlug;
      } else if (_currentFeedTab == _tabReal) {
        fallbackSource = HongguoGenreKind.realPlay.categorySlug;
      }
    }

    final cleanZh = tag.replaceAll(RegExp(r'[\[\]#\s]'), '').trim();
    final selection = HongguoDiscoveryService.instance.resolveSelectionForTag(
      cleanZh,
      preferredSourceCategory: fallbackSource,
      categoryIds: activeDetail?.categoryIds ?? const <String>[],
      allDramaTags: activeDetail?.tags ?? const <String>[],
    );
    final groups = HongguoDiscoveryService.instance.getSelectorGroups(
      selection.genreKind,
    );
    final summaryLabel = selection.buildSummaryLabel(groups);
    final targetTab = selection.genreKind == HongguoGenreKind.comicSeries
        ? _tabComic
        : _tabReal;

    setState(() {
      if (targetTab == _tabComic) {
        _comicSelectionOverride = selection;
        _comicCursor = null;
        _comicFeedItems.clear();
      } else {
        _realSelectionOverride = selection;
        _realCursor = null;
        _realFeedItems.clear();
      }
      _tabCurrentIndices[targetTab] = 0;
    });

    HongguoSimilarEngine.instance.recordInterest([cleanZh], 2.0);

    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.label_rounded, color: Color(0xFFFF6A00), size: 16),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Đang lọc: $summaryLabel',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF22242A),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );

    _switchFeedTab(targetTab, forceReload: true);
  }

  /// Mở Bottom Sheet "Đề xuất tương tự (相关推荐)" chuẩn API ByteDance
  void _openSimilarDramasSheet(FeedDramaPageItem item) {
    HongguoSimilarEngine.instance.recordInterest(item.detail.tags, 3.0);
    HongguoRelatedDramaSheet.show(
      context,
      currentDetail: item.detail,
      isTranslationEnabled: _isTranslationEnabled,
      onSelectDrama: (selectedDrama) {
        Navigator.pop(context);
        final detail = _dramaItemToDetail(selectedDrama);
        _switchToDramaEpisodeMode(detail);
      },
      onPlaySimilarFeed: (similarDramas) {
        Navigator.pop(context);
        _loadSimilarDramasIntoFeed(similarDramas);
      },
    );
  }

  /// Nạp chuỗi các phim tương tự vào Feed và bắt đầu lướt
  Future<void> _loadSimilarDramasIntoFeed(
    List<HongguoDramaItem> similarDramas,
  ) async {
    HapticFeedback.mediumImpact();
    final items = <FeedDramaPageItem>[];
    for (final drama in similarDramas) {
      items.add(_createFeedDramaItem(drama));
    }
    if (items.isEmpty) return;

    _flushCurrentFeedPlaybackPosition();
    _resetStandbyPlayersForReuse();
    setState(() {
      _feedGeneration++;
      _activationRequestId++;
      _isDramaEpisodeMode = false;
      _resetAutoNextState();
      _feedItems.clear();
      _feedItems.addAll(items);
      _currentIndex = 0;
      _preloadedSources.clear();
      _preloadingMediaKeys.clear();
      _dramaEpisodeSessionKey++;
    });
    _replacePageController(0);
    _activePageIndex = -1;
    await _activatePage(0);

    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(
              Icons.auto_awesome_motion_rounded,
              color: Color(0xFF2DE1FC),
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Đang lướt chuỗi ${items.length} phim tương tự theo Zone',
              ),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF1E2024),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  void _togglePlayPause() {
    HapticFeedback.lightImpact();
    if (_activeController == null) return;
    _unexpectedPauseTimer?.cancel();
    _unexpectedPauseResumeCount = 0;
    if (_activeController!.value.isPlaying) {
      _flushCurrentFeedPlaybackPosition();
      // Đặt `_isManuallyPaused = true` TRƯỚC khi gọi `pause()` để listener `stream.playing`
      // thấy ngay là người dùng chủ động dừng, không tự phát lại.
      setState(() {
        _isManuallyPaused = true;
        _showPlayPauseAnim = true;
      });
      _activeController!.player.pause();
      _ttsScheduler?.pause();
      if (_isLandscapeFullscreen && _showLandscapeControls) {
        _cancelLandscapeControlsTimer();
      }
    } else {
      setState(() {
        _isManuallyPaused = false;
        _showPlayPauseAnim = true;
      });
      _activeController!.player.play();
      _ttsScheduler?.resume();
      if (_isLandscapeFullscreen && _showLandscapeControls) {
        _startLandscapeControlsAutoHideTimer();
      }
    }
    Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _showPlayPauseAnim = false);
    });
  }

  void _onDoubleTapAt(Offset globalPos) {
    HapticFeedback.mediumImpact();
    setState(() {
      _heartAnimPos = globalPos;
      _showHeartAnim = true;
    });
    if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
      final curItem = _feedItems[_currentIndex];
      HongguoSimilarEngine.instance.recordInterest(curItem.detail.tags, 5.0);
    }
    Timer(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _showHeartAnim = false);
    });
  }

  static const List<double> _feedPlaybackSpeeds = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    2.0,
  ];

  String _formatPlaybackSpeed(double speed) {
    return speed == speed.truncateToDouble()
        ? '${speed.toStringAsFixed(1)}x'
        : '${speed}x';
  }

  Future<void> _setTransientPlaybackSpeed(double speed) async {
    setState(() {
      _playbackSpeed = speed;
    });
    await _activeController?.player.setRate(speed);
    if (_isTtsActive && _ttsScheduler != null && _activeController != null) {
      _ttsScheduler!.onVideoStateUpdate(
        positionMs: _currentPos.inMilliseconds,
        isPlaying: _activeController!.value.isPlaying && !_isManuallyPaused,
        isBuffering: _isPlayerBuffering,
        isScrubbing: _isScrubbing,
        playbackSpeed: speed,
      );
    }
  }

  Future<void> _applyPlaybackSpeed(double speed) async {
    HapticFeedback.lightImpact();
    _isTemp2xActive = false;
    _isHoldingSide2x = false;
    _temp2xWillLock = false;
    if ((speed - 2.0).abs() >= 0.01) {
      _is2xLocked = false;
    }
    _settings?.hongguoPlaybackSpeed = speed;
    await _setTransientPlaybackSpeed(speed);
  }

  void _onFeedLongPressStart(LongPressStartDetails details) {
    final screenWidth = MediaQuery.of(context).size.width;
    final dx = details.globalPosition.dx;
    final isSideZone = dx <= screenWidth * 0.28 || dx >= screenWidth * 0.72;
    if (!isSideZone) {
      _isHoldingSide2x = false;
      _showFeedQuickSettingsSheet();
      return;
    }

    HapticFeedback.selectionClick();
    _isHoldingSide2x = true;
    _temp2xWillLock = false;
    if (!_is2xLocked) {
      _speedBeforeTemp2x = _playbackSpeed;
      setState(() {
        _isTemp2xActive = true;
      });
      unawaited(_setTransientPlaybackSpeed(2.0));
    } else {
      setState(() {
        _isTemp2xActive = true;
      });
    }
  }

  void _onFeedLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    if (!_isHoldingSide2x) return;
    final dy = details.offsetFromOrigin.dy;
    final shouldLock = dy >= 48.0;
    if (shouldLock != _temp2xWillLock) {
      if (shouldLock) {
        HapticFeedback.mediumImpact();
      }
      setState(() {
        _temp2xWillLock = shouldLock;
      });
    }
  }

  void _onFeedLongPressEnd(LongPressEndDetails details) {
    if (!_isHoldingSide2x) return;
    _finishSide2xHold(allowLock: true);
  }

  void _onFeedLongPressCancel() {
    if (!_isHoldingSide2x) return;
    _finishSide2xHold(allowLock: false);
  }

  void _finishSide2xHold({required bool allowLock}) {
    final shouldLock = allowLock && _temp2xWillLock;
    final wasAlreadyLocked = _is2xLocked;
    _isHoldingSide2x = false;

    if (shouldLock) {
      if (wasAlreadyLocked) {
        // Đã khóa 2x trước đó và người dùng giữ + vuốt xuống lần nữa -> mở khóa về tốc độ cũ
        final restore = (_speedBeforeLock2x - 2.0).abs() < 0.01
            ? 1.0
            : _speedBeforeLock2x;
        setState(() {
          _isTemp2xActive = false;
          _temp2xWillLock = false;
          _is2xLocked = false;
        });
        unawaited(_setTransientPlaybackSpeed(restore));
      } else {
        _speedBeforeLock2x = _speedBeforeTemp2x;
        setState(() {
          _isTemp2xActive = false;
          _temp2xWillLock = false;
          _is2xLocked = true;
        });
        unawaited(_setTransientPlaybackSpeed(2.0));
      }
      return;
    }

    setState(() {
      _isTemp2xActive = false;
      _temp2xWillLock = false;
    });
    if (!wasAlreadyLocked) {
      unawaited(_setTransientPlaybackSpeed(_speedBeforeTemp2x));
    }
  }

  void _unlock2xSpeed() {
    HapticFeedback.lightImpact();
    final restore = (_speedBeforeLock2x - 2.0).abs() < 0.01
        ? 1.0
        : _speedBeforeLock2x;
    setState(() {
      _is2xLocked = false;
      _isTemp2xActive = false;
      _temp2xWillLock = false;
    });
    unawaited(_setTransientPlaybackSpeed(restore));
  }

  /// Mở bộ chọn tốc độ phát video dạng Bottom Sheet
  Future<void> _showFeedSpeedSheet() async {
    HapticFeedback.lightImpact();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF181A22),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Chọn tốc độ phát',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                ..._feedPlaybackSpeeds.map((speed) {
                  final selected = (_playbackSpeed - speed).abs() < 0.01;
                  final label = _formatPlaybackSpeed(speed);
                  return ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    leading: Icon(
                      selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: selected
                          ? AppColors.primaryEmerald
                          : Colors.white54,
                    ),
                    title: Text(
                      speed == 1.0 ? '$label (Mặc định)' : label,
                      style: TextStyle(
                        color: selected
                            ? AppColors.primaryEmerald
                            : Colors.white,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.normal,
                      ),
                    ),
                    onTap: () async {
                      Navigator.of(ctx).pop();
                      if (selected) return;
                      await _applyPlaybackSpeed(speed);
                    },
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _refreshMissingEpisodeCount(int index) async {
    if (index < 0 || index >= _feedItems.length) return;
    final item = _feedItems[index];
    final seriesId = item.detail.seriesId;
    if (seriesId.isEmpty) return;
    try {
      final fullDetail = await _resolver.getDramaDetail(seriesId);
      if (!mounted) return;
      final resolvedTotal = math.max(
        fullDetail.episodes.length,
        fullDetail.totalEpisodes,
      );
      if (resolvedTotal <= 1) return;
      final idx = _feedItems.indexWhere(
        (it) =>
            it.detail.seriesId == seriesId &&
            it.episodeIndex == item.episodeIndex,
      );
      if (idx == -1) return;
      final epIdx = item.episodeIndex.clamp(1, fullDetail.episodes.length);
      final realVid = fullDetail.episodes.isNotEmpty
          ? fullDetail.episodes[epIdx - 1].vid
          : item.vid;
      setState(() {
        _feedItems[idx] = FeedDramaPageItem(
          detail: fullDetail,
          episodeIndex: item.episodeIndex,
          vid: realVid.isNotEmpty ? realVid : item.vid,
        );
      });
    } catch (_) {}
  }

  Future<void> _toggleWatchLater(FeedDramaPageItem item, bool isSaved) async {
    HapticFeedback.lightImpact();
    final repo = await WatchLaterRepository.getInstance();
    if (isSaved) {
      await repo.removeItem(item.detail.seriesId);
    } else {
      await repo.addItem(
        WatchLaterItem(
          id: item.detail.seriesId,
          title: item.detail.title,
          coverUrl: item.detail.cover,
          source: 'hongguo',
          targetUrl: 'https://hongguoduanju.com/player/${item.detail.seriesId}',
          seriesId: item.detail.seriesId,
          totalEpisodes: item.detail.totalEpisodes,
          addedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      HongguoSimilarEngine.instance.recordInterest(item.detail.tags, 4.0);
    }
  }

  void _enableCleanMode() {
    HapticFeedback.mediumImpact();
    setState(() {
      _isCleanMode = true;
    });
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Row(
          children: [
            Icon(Icons.touch_app_rounded, color: Colors.white, size: 16),
            SizedBox(width: 8),
            Expanded(
              child: Text('Đã ẩn giao diện. Chạm vào màn hình để hiện lại.'),
            ),
          ],
        ),
        backgroundColor: Colors.black87,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }

  Widget _buildQuickActionTile({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
    Color iconColor = Colors.white,
    Color? highlightColor,
    bool isActive = false,
  }) {
    final activeColor = highlightColor ?? iconColor;
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
          decoration: BoxDecoration(
            color: isActive
                ? activeColor.withValues(alpha: 0.16)
                : const Color(0xFF15171E),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isActive
                  ? activeColor.withValues(alpha: 0.65)
                  : Colors.white10,
              width: 0.8,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: isActive ? activeColor : iconColor, size: 20),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: isActive ? activeColor : Colors.white70,
                  fontSize: 10.5,
                  fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Mở bảng cài đặt nhanh khi nhấn giữ vào video (gồm 3 tác vụ nhanh + Tốc độ, Chất lượng & Dịch ML Kit).
  Future<void> _showFeedQuickSettingsSheet() async {
    HapticFeedback.mediumImpact();
    final quickSettings = _settings ?? await SettingsRepository.getInstance();
    _settings = quickSettings;
    if (!mounted) return;
    final currentItem =
        (_currentIndex >= 0 && _currentIndex < _feedItems.length)
        ? _feedItems[_currentIndex]
        : null;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF181A22),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(sheetCtx).size.height * 0.82,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 10),
                        decoration: BoxDecoration(
                          color: Colors.white24,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFF21242D),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white10),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // 0. Hàng 3 tác vụ nhanh gọn: Lưu lại · Tương tự · Ẩn nút
                            if (currentItem != null) ...[
                              Row(
                                children: [
                                  Expanded(
                                    child:
                                        ValueListenableBuilder<
                                          List<WatchLaterItem>
                                        >(
                                          valueListenable: WatchLaterRepository
                                              .watchLaterNotifier,
                                          builder: (_, wlList, _) {
                                            final isSaved = wlList.any(
                                              (w) =>
                                                  w.seriesId ==
                                                  currentItem.detail.seriesId,
                                            );
                                            return Row(
                                              children: [
                                                _buildQuickActionTile(
                                                  icon: isSaved
                                                      ? Icons.star_rounded
                                                      : Icons
                                                            .star_outline_rounded,
                                                  iconColor: isSaved
                                                      ? const Color(0xFFFFB800)
                                                      : Colors.white,
                                                  highlightColor: const Color(
                                                    0xFFFFB800,
                                                  ),
                                                  isActive: isSaved,
                                                  label: isSaved
                                                      ? 'Đã lưu'
                                                      : 'Lưu lại',
                                                  onTap: () =>
                                                      _toggleWatchLater(
                                                        currentItem,
                                                        isSaved,
                                                      ),
                                                ),
                                              ],
                                            );
                                          },
                                        ),
                                  ),
                                  const SizedBox(width: 8),
                                  _buildQuickActionTile(
                                    icon: Icons.auto_awesome_motion_rounded,
                                    iconColor: const Color(0xFF2DE1FC),
                                    label: 'Tương tự',
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      _openSimilarDramasSheet(currentItem);
                                    },
                                  ),
                                  const SizedBox(width: 8),
                                  _buildQuickActionTile(
                                    icon: Icons.visibility_off_outlined,
                                    label: 'Ẩn nút',
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      _enableCleanMode();
                                    },
                                  ),
                                ],
                              ),
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 10),
                                child: Divider(
                                  height: 1,
                                  color: Colors.white10,
                                ),
                              ),
                            ],

                            // 2b. Chế độ giải mã & phát (Local | HF+Local | HF + nút ? giải thích)
                            HongguoResolverModeSelector(
                              value: _resolverEngine,
                              compactDark: true,
                              title: 'Nguồn giải mã',
                              onChanged: (mode) {
                                unawaited(_onResolverEngineChanged(mode));
                                if (sheetCtx.mounted) {
                                  setSheetState(() {});
                                }
                              },
                            ),

                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 10),
                              child: Divider(height: 1, color: Colors.white10),
                            ),

                            // 2c. Nguồn dịch AI & Tạo phụ đề gốc (CapCut | Gemini + OCR / Audio / STT)
                            _buildFeedQuickAiEngineSelector(
                              sheetCtx: sheetCtx,
                              quickSettings: quickSettings,
                              onChanged: () {
                                if (sheetCtx.mounted) {
                                  setSheetState(() {});
                                }
                              },
                            ),

                            const SizedBox(height: 10),

                            // 2d. Chỉnh nhanh Prompt dịch phim ngay khi giữ video
                            _buildFeedQuickPromptTile(
                              sheetCtx: sheetCtx,
                              quickSettings: quickSettings,
                              currentItem: currentItem,
                              onChanged: () {
                                if (sheetCtx.mounted) {
                                  setSheetState(() {});
                                }
                              },
                            ),

                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 10),
                              child: Divider(height: 1, color: Colors.white10),
                            ),

                            // 3. Hàng đáy gọn: nút Dịch ML Kit thu gọn + nút Cài đặt nút ngoài màn hình
                            Row(
                              children: [
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      _toggleFeedTranslation(
                                        showSnackBar: false,
                                      );
                                      if (sheetCtx.mounted) {
                                        setSheetState(() {});
                                      }
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: _isTranslationEnabled
                                            ? AppColors.primaryEmerald
                                                  .withValues(alpha: 0.16)
                                            : const Color(0xFF15171E),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: _isTranslationEnabled
                                              ? AppColors.primaryEmerald
                                                    .withValues(alpha: 0.65)
                                              : Colors.white10,
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            Icons.translate_rounded,
                                            color: _isTranslationEnabled
                                                ? AppColors.primaryEmerald
                                                : Colors.white60,
                                            size: 16,
                                          ),
                                          const SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              _isTranslationEnabled
                                                  ? 'Dịch tiêu đề: Bật'
                                                  : 'Dịch tiêu đề: Tắt',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: _isTranslationEnabled
                                                    ? AppColors.primaryEmerald
                                                    : Colors.white70,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      _showFeedOutsideButtonsSettingsSheet();
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF15171E),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: _outsideButtonCount > 0
                                              ? const Color(0xFFFF6A00)
                                                    .withValues(alpha: 0.65)
                                              : Colors.white10,
                                          width: 0.8,
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            Icons.tune_rounded,
                                            color: _outsideButtonCount > 0
                                                ? const Color(0xFFFF6A00)
                                                : Colors.white70,
                                            size: 16,
                                          ),
                                          const SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              _outsideButtonCount > 0
                                                  ? 'Hiện nút ($_outsideButtonCount/3)'
                                                  : 'Hiện nút',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: _outsideButtonCount > 0
                                                    ? const Color(0xFFFF6A00)
                                                    : Colors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      _openSubtitleControlSheet();
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF15171E),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: const Color(
                                            0xFF8B5CF6,
                                          ).withValues(alpha: 0.55),
                                          width: 0.8,
                                        ),
                                      ),
                                      child: const Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            Icons.subtitles_rounded,
                                            color: Color(0xFF8B5CF6),
                                            size: 16,
                                          ),
                                          SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              'Phụ đề',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      Navigator.of(ctx).pop();
                                      _openDualVolumeSheet();
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 8,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF15171E),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: AppColors.primaryEmerald
                                              .withValues(alpha: 0.55),
                                          width: 0.8,
                                        ),
                                      ),
                                      child: const Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            Icons.graphic_eq_rounded,
                                            color: AppColors.primaryEmerald,
                                            size: 16,
                                          ),
                                          SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              'Âm thanh',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildFeedQuickAiEngineSelector({
    required BuildContext sheetCtx,
    required SettingsRepository quickSettings,
    required VoidCallback onChanged,
  }) {
    final activeMode = quickSettings.hongguoTranslationMode;
    final selectedKey = activeMode == 'capcut' ? 'capcut' : 'gemini';
    final sourceMode = quickSettings.hongguoSubtitleSourceMode;
    final ocrShort = quickSettings.hongguoOcrModel == 'paddle_v4_mobile'
        ? 'v4 Mobile'
        : 'v6 Tiny';
    final activeEngineLabel = switch (selectedKey) {
      'capcut' => 'CapCut Free',
      _ => switch (sourceMode) {
        'ocr' => 'Gemini + OCR ($ocrShort)',
        'tinyasr_local' => 'Gemini + TinyASR Local',
        'gemini_audio' => 'Gemini STT • ${quickSettings.selectedGeminiModel}',
        _ => 'Gemini + CapCut STT',
      },
    };
    const options = <({String key, String label, Color color})>[
      (key: 'capcut', label: 'CapCut', color: Color(0xFFFF6A00)),
      (key: 'gemini', label: 'Gemini', color: Color(0xFF60A5FA)),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.translate_rounded,
              color: Colors.white,
              size: 16.5,
            ),
            const SizedBox(width: 8),
            const Text(
              'AI dịch phụ đề',
              style: TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                activeEngineLabel,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selectedKey == 'gemini'
                      ? const Color(0xFF60A5FA)
                      : const Color(0xFFFF6A00),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: const Color(0xFF15171E),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: options
                .map((opt) {
                  final selected = selectedKey == opt.key;
                  return Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        quickSettings.hongguoTranslationMode =
                            opt.key == 'capcut' ? 'capcut' : 'api_online';
                        if (mounted) setState(() {});
                        onChanged();
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: selected
                              ? opt.color.withValues(alpha: 0.22)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(8),
                          border: selected
                              ? Border.all(
                                  color: opt.color.withValues(alpha: 0.72),
                                  width: 0.8,
                                )
                              : null,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            opt.label,
                            maxLines: 1,
                            style: TextStyle(
                              color: selected ? opt.color : Colors.white70,
                              fontSize: 11.5,
                              fontWeight: selected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                })
                .toList(growable: false),
          ),
        ),
        if (selectedKey == 'gemini') ...[
          const SizedBox(height: 10),
          const Row(
            children: [
              Icon(
                Icons.subtitles_outlined,
                color: Colors.white60,
                size: 14,
              ),
              SizedBox(width: 6),
              Text(
                'Nguồn tạo phụ đề (SRT)',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: const Color(0xFF15171E),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: const [
                (key: 'ocr', label: 'OCR Sub', color: Color(0xFFFF6A00)),
                (key: 'tinyasr_local', label: 'TinyASR', color: Color(0xFF0EA5E9)),
                (key: 'gemini_audio', label: 'Gemini', color: Color(0xFF60A5FA)),
                (key: 'capcut_stt', label: 'CapCut', color: Color(0xFF34D399)),
              ].map((src) {
                final selected = sourceMode == src.key;
                return Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      quickSettings.hongguoSubtitleSourceMode = src.key;
                      if (mounted) setState(() {});
                      onChanged();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: selected
                            ? src.color.withValues(alpha: 0.20)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(7),
                        border: selected
                            ? Border.all(
                                color: src.color.withValues(alpha: 0.65),
                                width: 0.8,
                              )
                            : null,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          src.label,
                          maxLines: 1,
                          style: TextStyle(
                            color: selected ? src.color : Colors.white70,
                            fontSize: 11,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(growable: false),
            ),
          ),
          if (sourceMode == 'ocr') ...[
            const SizedBox(height: 8),
            GestureDetector(
              key: const Key('feed_quick_edit_ocr_roi_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                HapticFeedback.selectionClick();
                Navigator.of(sheetCtx).pop();
                _startLiveOcrRoiEditor();
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: const Color(0xFF15171E),
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: const Color(0xFFFF6A00).withValues(alpha: 0.55),
                    width: 0.8,
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.crop_free_rounded,
                      color: Color(0xFFFF6A00),
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Chỉnh vùng OCR trên video',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.touch_app_rounded,
                      color: Color(0xFFFF6A00),
                      size: 15,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildFeedQuickPromptTile({
    required BuildContext sheetCtx,
    required SettingsRepository quickSettings,
    required FeedDramaPageItem? currentItem,
    required VoidCallback onChanged,
  }) {
    final seriesId = currentItem?.detail.seriesId.trim() ?? '';
    final dramaTitle = currentItem?.detail.title.trim() ?? '';
    final hasSeriesPrompt =
        seriesId.isNotEmpty && quickSettings.hasHongguoSeriesPrompt(seriesId);
    final outerPrompt = quickSettings.hongguoCustomPrompt.trim().isNotEmpty
        ? quickSettings.hongguoCustomPrompt
        : SettingsRepository.defaultHongguoPrompt;
    final effectivePrompt = seriesId.isNotEmpty
        ? quickSettings.resolveHongguoPromptForSeries(seriesId)
        : outerPrompt;
    final statusLabel = hasSeriesPrompt
        ? 'Riêng phim này: $effectivePrompt'
        : 'Đang dùng prompt mặc định • Chạm để sửa cho phim này';

    final activeGenre = seriesId.isNotEmpty
        ? quickSettings.resolveHongguoGenrePresetForSeries(seriesId)
        : HongguoPromptPresets.defaultId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: HongguoPromptPresets.all.map((preset) {
              final selected = activeGenre == preset.id;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: GestureDetector(
                  key: Key('feed_genre_chip_${preset.id}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    if (seriesId.isNotEmpty) {
                      quickSettings.setHongguoSeriesGenrePreset(
                        seriesId,
                        preset.id,
                      );
                    }
                    if (mounted) setState(() {});
                    onChanged();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: selected
                          ? const Color(0xFFFF6A00).withValues(alpha: 0.22)
                          : const Color(0xFF15171E),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: selected
                            ? const Color(0xFFFF6A00).withValues(alpha: 0.75)
                            : Colors.white12,
                        width: 0.8,
                      ),
                    ),
                    child: Text(
                      '${preset.emoji} ${preset.shortLabel}',
                      style: TextStyle(
                        color: selected
                            ? const Color(0xFFFF8A33)
                            : Colors.white70,
                        fontSize: 11,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              );
            }).toList(growable: false),
          ),
        ),
        const SizedBox(height: 8),
        GestureDetector(
          key: const Key('feed_quick_prompt_btn'),
          behavior: HitTestBehavior.opaque,
          onTap: () {
            HapticFeedback.selectionClick();
            CustomPromptEditorSheet.show(
              sheetCtx,
              title: seriesId.isNotEmpty
                  ? 'Prompt cho phim này'
                  : 'Prompt dịch phim Hồng Quả',
              subtitle: seriesId.isNotEmpty
                  ? (dramaTitle.isNotEmpty
                        ? '$dramaTitle • Chỉ áp dụng cho phim này, không ảnh hưởng prompt ngoài'
                        : 'Chỉ áp dụng cho riêng phim này, không ảnh hưởng prompt ngoài')
                  : 'Áp dụng cho phim Hồng Quả',
              initialPrompt: effectivePrompt,
              defaultPromptValue: outerPrompt,
              defaultButtonLabel: 'Reset mặc định',
              accentColor: const Color(0xFFFF6A00),
              onSave: (val) {
                if (seriesId.isNotEmpty) {
                  quickSettings.setHongguoSeriesPrompt(seriesId, val);
                } else {
                  quickSettings.hongguoCustomPrompt = val;
                }
                onChanged();
                if (mounted) {
                  setState(() {});
                  final usingDefault =
                      seriesId.isEmpty ||
                      !quickSettings.hasHongguoSeriesPrompt(seriesId);
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        seriesId.isNotEmpty
                            ? (usingDefault
                                  ? '↩️ Phim này đã quay về dùng Prompt mặc định.'
                                  : '✅ Đã lưu Prompt riêng cho phim này (không ảnh hưởng phim khác).')
                            : '✅ Đã lưu Prompt dịch phim Hồng Quả.',
                      ),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                }
              },
            );
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF15171E),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: (hasSeriesPrompt
                        ? AppColors.primaryEmerald
                        : const Color(0xFFFF6A00))
                    .withValues(alpha: 0.45),
                width: 0.8,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.edit_note_rounded,
                  color: hasSeriesPrompt
                      ? AppColors.primaryEmerald
                      : const Color(0xFFFF6A00),
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              seriesId.isNotEmpty
                                  ? 'Prompt cho phim này'
                                  : 'Prompt dịch phim',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (hasSeriesPrompt) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.primaryEmerald.withValues(
                                  alpha: 0.18,
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'Đã chỉnh riêng',
                                style: TextStyle(
                                  color: AppColors.primaryEmerald,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 1),
                      Text(
                        statusLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: Colors.white54,
                  size: 18,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  int get _outsideButtonCount =>
      (_showSaveBtnOutside ? 1 : 0) +
      (_showSimilarBtnOutside ? 1 : 0) +
      (_showHideBtnOutside ? 1 : 0);

  void _setAllOutsideButtons(bool visible) {
    HapticFeedback.lightImpact();
    setState(() {
      _showSaveBtnOutside = visible;
      _showSimilarBtnOutside = visible;
      _showHideBtnOutside = visible;
    });
    _settings?.hongguoFeedShowSaveButton = visible;
    _settings?.hongguoFeedShowSimilarButton = visible;
    _settings?.hongguoFeedShowHideButton = visible;
  }

  /// Bảng cài đặt chọn nút phụ nào được đưa ra ngoài cột phải màn hình video.
  Future<void> _showFeedOutsideButtonsSettingsSheet() async {
    HapticFeedback.lightImpact();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF181A22),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            Widget buildButtonSwitch({
              required IconData icon,
              required Color iconColor,
              required String title,
              required String subtitle,
              required bool value,
              required ValueChanged<bool> onChanged,
            }) {
              return ListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: iconColor, size: 18),
                ),
                title: Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  subtitle,
                  style: const TextStyle(color: Colors.white54, fontSize: 11.5),
                ),
                trailing: Switch.adaptive(
                  value: value,
                  activeTrackColor: AppColors.primaryEmerald.withValues(
                    alpha: 0.45,
                  ),
                  activeThumbColor: AppColors.primaryEmerald,
                  onChanged: (v) {
                    onChanged(v);
                    if (sheetCtx.mounted) setSheetState(() {});
                  },
                ),
                onTap: () {
                  onChanged(!value);
                  if (sheetCtx.mounted) setSheetState(() {});
                },
              );
            }

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(sheetCtx).size.height * 0.82,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Hiển thị nút ngoài màn hình',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                SizedBox(height: 2),
                                Text(
                                  'Chọn nút muốn đưa ra cột phải (mặc định chỉ giữ 3 nút chính)',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: () {
                              _setAllOutsideButtons(_outsideButtonCount < 3);
                              if (sheetCtx.mounted) setSheetState(() {});
                            },
                            child: Text(
                              _outsideButtonCount < 3 ? 'Hiện cả 3' : 'Thu gọn',
                              style: const TextStyle(
                                color: AppColors.primaryEmerald,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF21242D),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: Colors.white10),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            buildButtonSwitch(
                              icon: Icons.star_rounded,
                              iconColor: const Color(0xFFFFB800),
                              title: 'Lưu lại',
                              subtitle: 'Nút lưu nhanh vào danh sách Xem sau',
                              value: _showSaveBtnOutside,
                              onChanged: (v) {
                                setState(() => _showSaveBtnOutside = v);
                                _settings?.hongguoFeedShowSaveButton = v;
                              },
                            ),
                            const Divider(height: 1, color: Colors.white10),
                            buildButtonSwitch(
                              icon: Icons.auto_awesome_motion_rounded,
                              iconColor: const Color(0xFF2DE1FC),
                              title: 'Tương tự',
                              subtitle: 'Nút tìm các phim cùng gu nhanh',
                              value: _showSimilarBtnOutside,
                              onChanged: (v) {
                                setState(() => _showSimilarBtnOutside = v);
                                _settings?.hongguoFeedShowSimilarButton = v;
                              },
                            ),
                            const Divider(height: 1, color: Colors.white10),
                            buildButtonSwitch(
                              icon: Icons.visibility_off_outlined,
                              iconColor: Colors.white70,
                              title: 'Ẩn nút',
                              subtitle: 'Nút chuyển chế độ xem sạch màn hình',
                              value: _showHideBtnOutside,
                              onChanged: (v) {
                                setState(() => _showHideBtnOutside = v);
                                _settings?.hongguoFeedShowHideButton = v;
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _onLandscapeControlsAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) {
      if (_landscapeChromeMounted.value) {
        _landscapeChromeMounted.value = false;
      }
    } else if (!_landscapeChromeMounted.value) {
      _landscapeChromeMounted.value = true;
    }
  }

  Widget _buildLandscapeChrome({required Widget child}) {
    return ValueListenableBuilder<bool>(
      valueListenable: _landscapeChromeMounted,
      builder: (_, isMounted, cachedChild) {
        if (!isMounted) return const SizedBox.shrink();
        return ValueListenableBuilder<bool>(
          valueListenable: _landscapeControlsVisible,
          builder: (_, isVisible, innerChild) =>
              IgnorePointer(ignoring: !isVisible, child: innerChild),
          child: FadeTransition(
            opacity: _landscapeControlsOpacity,
            child: RepaintBoundary(child: cachedChild),
          ),
        );
      },
      child: child,
    );
  }

  void _cancelLandscapeControlsTimer() {
    _landscapeControlsTimer?.cancel();
    _landscapeControlsTimer = null;
  }

  void _startLandscapeControlsAutoHideTimer() {
    _cancelLandscapeControlsTimer();
    if (!_isLandscapeFullscreen ||
        !_showLandscapeControls ||
        _isScrubbing ||
        _isManuallyPaused) {
      return;
    }
    _landscapeControlsTimer = Timer(_landscapeControlsAutoHideDuration, () {
      if (!mounted) return;
      if (_isLandscapeFullscreen &&
          _showLandscapeControls &&
          !_isScrubbing &&
          !_isManuallyPaused) {
        _showLandscapeControls = false;
        _landscapeControlsVisible.value = false;
        _landscapeControlsAnimController.reverse();
      }
    });
  }

  void _showAndScheduleLandscapeControls() {
    if (!_showLandscapeControls) {
      _showLandscapeControls = true;
      _landscapeControlsVisible.value = true;
      _landscapeChromeMounted.value = true;
      _landscapeControlsAnimController.forward();
    }
    _startLandscapeControlsAutoHideTimer();
  }

  void _hideLandscapeControls() {
    _cancelLandscapeControlsTimer();
    if (_showLandscapeControls) {
      _showLandscapeControls = false;
      _landscapeControlsVisible.value = false;
      _landscapeControlsAnimController.reverse();
    }
  }

  String _formatFeedDuration(Duration d) {
    final totalSeconds = d.inSeconds < 0 ? 0 : d.inSeconds;
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }

  /// Xoay toàn màn hình ngang (Landscape Fullscreen)
  void _toggleLandscapeFullscreen() {
    HapticFeedback.mediumImpact();
    _cancelLandscapeControlsTimer();
    _landscapeControlsAnimController.value = 0.0;
    _landscapeChromeMounted.value = false;
    _landscapeControlsVisible.value = false;
    setState(() {
      _isLandscapeFullscreen = !_isLandscapeFullscreen;
      _showLandscapeControls = false;
    });
    if (_isLandscapeFullscreen) {
      _prefetchAdjacentTranslations(_currentIndex);
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  /// Chuyển từ chế độ Khám phá sang Chế độ Xem trọn bộ của phim được chọn
  Future<void> _switchToDramaEpisodeMode(
    HongguoDramaDetail detail, {
    int targetEpisode = 1,
  }) async {
    HapticFeedback.mediumImpact();
    _flushCurrentFeedPlaybackPosition();

    // Lưu lại danh sách khám phá nếu chưa lưu
    if (!_isDramaEpisodeMode) {
      _savedDiscoverItems = List.from(_feedItems);
      _savedDiscoverIndex = _currentIndex;
    }

    // Nếu detail chưa có danh sách tập đầy đủ, nạp chi tiết từ resolver
    HongguoDramaDetail fullDetail = detail;
    if (detail.episodes.isEmpty ||
        (detail.episodes.length <= 1 && detail.totalEpisodes > 1)) {
      try {
        final fetched = await _resolver.getDramaDetail(detail.seriesId);
        if (fetched.episodes.isNotEmpty) {
          fullDetail = fetched;
        }
      } catch (_) {}
      if (!mounted) return;
    }

    final totalCount = fullDetail.episodes.isNotEmpty
        ? fullDetail.episodes.length
        : fullDetail.totalEpisodes;
    final maxIdx = totalCount > 0 ? totalCount - 1 : 0;
    final int targetIdx = (targetEpisode - 1).clamp(0, maxIdx).toInt();

    _replacePageController(targetIdx);
    _activePageIndex = -1;

    setState(() {
      _isDramaEpisodeMode = true;
      _currentDramaDetail = fullDetail;
      _dramaEpisodeSessionKey++;
      _populateDramaEpisodes(fullDetail, initialEpisode: targetEpisode);
    });

    await _activatePage(targetIdx);
  }

  /// Quay lại chế độ Khám phá (Discover Feed)
  void _handleBackNavigation() {
    HapticFeedback.lightImpact();
    if (_isEditingSubtitlePosition) {
      setState(() => _isEditingSubtitlePosition = false);
      return;
    }
    if (_isCleanMode) {
      setState(() => _isCleanMode = false);
      return;
    }
    if (_isLandscapeFullscreen) {
      _toggleLandscapeFullscreen();
      return;
    }

    if (_isDramaEpisodeMode && _savedDiscoverItems.isNotEmpty) {
      // Quay lại Discover Feed
      _flushCurrentFeedPlaybackPosition();
      _resetStandbyPlayersForReuse();
      setState(() {
        _feedGeneration++;
        _activationRequestId++;
        _isDramaEpisodeMode = false;
        _currentDramaDetail = null;
        _resetAutoNextState();
        _feedItems.clear();
        _feedItems.addAll(_savedDiscoverItems);
        _currentIndex = _savedDiscoverIndex.clamp(0, _feedItems.length - 1);
        _preloadedSources.clear();
        _preloadingMediaKeys.clear();
        _dramaEpisodeSessionKey++;
      });
      _replacePageController(_currentIndex);
      _activePageIndex = -1;
      _activatePage(_currentIndex);
    } else {
      _flushCurrentFeedPlaybackPosition();
      if (_isDramaEpisodeMode) {
        _resetAutoNextState(syncPlaylistLoop: false);
      }
      Navigator.pop(context);
    }
  }

  /// Mở Bottom Sheet chọn tập chuẩn ByteDance (Frame 15 Style)
  void _showEpisodePickerSheet(HongguoDramaDetail detail) {
    HapticFeedback.lightImpact();
    final currentEpisodeNum =
        (_currentIndex >= 0 && _currentIndex < _feedItems.length)
        ? _feedItems[_currentIndex].episodeIndex
        : 1;

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => _ByteDanceEpisodePickerSheet(
        detail: detail,
        currentEpisode: currentEpisodeNum,
        isTranslationEnabled: _isTranslationEnabled,
        onSelectEpisode: (epIndex, fullDetail) async {
          Navigator.pop(ctx);
          if (_isDramaEpisodeMode) {
            final targetPage = (epIndex - 1).clamp(0, _feedItems.length - 1);
            if (targetPage != _currentIndex) {
              _currentIndex = targetPage;
              _pageController.jumpToPage(targetPage);
            }
          } else {
            // Đang ở Discover Feed -> chuyển sang Drama Episode Mode của phim này với toàn bộ tập
            await _switchToDramaEpisodeMode(fullDetail, targetEpisode: epIndex);
          }
        },
        onSelectTag: (tag) => _filterByTag(tag, detail: detail),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DarkCinemaScope(
      child: PopScope(
        canPop: !_isDramaEpisodeMode &&
            !_isLandscapeFullscreen &&
            !_isCleanMode &&
            !_isEditingSubtitlePosition,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _handleBackNavigation();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
        body: Stack(
          children: [
            // 1. Vertical PageView lướt video dạng TikTok/Shorts (bật `allowImplicitScrolling` để pre-render N+1)
            NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification.depth != 0 ||
                    notification.metrics.axis != Axis.vertical) {
                  return false;
                }
                if (notification is ScrollStartNotification) {
                  _isPageScrolling = true;
                  _pageActivateDebounce?.cancel();
                } else if (notification is UserScrollNotification) {
                  _isUserDragging =
                      notification.direction != ScrollDirection.idle;
                  if (!_isUserDragging &&
                      _pendingScrollSettleIndex != null &&
                      _pendingScrollSettleIndex == _currentIndex) {
                    // Giống `scrollViewWillEndDragging` của Hồng Quả: vừa nhấc tay là kích hoạt phát ngay,
                    // không chờ đuôi lò xo ScrollEndNotification.
                    final targetIndex = _pendingScrollSettleIndex!;
                    _pendingScrollSettleIndex = null;
                    _pageActivateDebounce?.cancel();
                    unawaited(_activatePage(targetIndex));
                  }
                } else if (notification is ScrollEndNotification) {
                  _isPageScrolling = false;
                  _isUserDragging = false;
                  final targetIndex = _pendingScrollSettleIndex;
                  if (targetIndex != null && targetIndex == _currentIndex) {
                    _pendingScrollSettleIndex = null;
                    _pageActivateDebounce?.cancel();
                    unawaited(_activatePage(targetIndex));
                  } else {
                    _flushPendingPostActivationIfReady();
                  }
                }
                return false;
              },
              child: PageView.builder(
                key: ValueKey(
                  'hongguo_page_view_${_isDramaEpisodeMode ? _currentDramaDetail?.seriesId : _currentFeedTab}_$_dramaEpisodeSessionKey',
                ),
                controller: _pageController,
                scrollDirection: Axis.vertical,
                allowImplicitScrolling: true,
                physics: (_isLandscapeFullscreen ||
                        _isEditingSubtitlePosition ||
                        _isEditingOcrRoi)
                    ? const NeverScrollableScrollPhysics()
                    : null,
                itemCount: _feedItems.length,
                onPageChanged: _onPageChanged,
                itemBuilder: (context, index) {
                  final item = _feedItems[index];
                  final isCurrent = index == _currentIndex;

                  return _buildFeedPageItem(item, isCurrent);
                },
              ),
            ),

            // 1b. Hiệu ứng xoay tròn khi danh sách đang nạp trên nền đen
            if (_feedItems.isEmpty)
              Positioned.fill(
                child: Center(
                  child: (_feedLoadError == null || _isInitialFeedLoading)
                      ? const SizedBox(
                          width: 30,
                          height: 30,
                          child: CircularProgressIndicator(
                            color: Color(0xFFFF6A00),
                            strokeWidth: 2.6,
                          ),
                        )
                      : FilledButton.icon(
                          onPressed: () {
                            _switchFeedTab(_currentFeedTab, forceReload: true);
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFFF6A00),
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Thử lại'),
                        ),
                ),
              ),

            // 2. Double Tap Heart Animation
            if (_showHeartAnim)
              Positioned(
                left: _heartAnimPos.dx - 45,
                top: _heartAnimPos.dy - 45,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.6, end: 1.3),
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.elasticOut,
                  builder: (_, scale, child) =>
                      Transform.scale(scale: scale, child: child),
                  child: const Icon(
                    Icons.favorite_rounded,
                    color: Color(0xFFFF2B54),
                    size: 90,
                    shadows: [Shadow(color: Colors.black54, blurRadius: 16)],
                  ),
                ),
              ),

            // 3. Play / Pause Center Icon Animation (chỉ dùng ở chế độ dọc)
            if (_showPlayPauseAnim && !_isLandscapeFullscreen)
              Center(
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    _isManuallyPaused
                        ? Icons.play_arrow_rounded
                        : Icons.pause_rounded,
                    color: Colors.white,
                    size: 48,
                  ),
                ),
              ),

            // 3b. Nút Play / Pause giữa màn hình khi đang hiện thanh điều khiển ngang
            if (_isLandscapeFullscreen && !_isCleanMode)
              Center(
                child: _buildLandscapeChrome(
                  child: GestureDetector(
                    key: const Key('hongguo_feed_landscape_play_pause'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      _togglePlayPause();
                      if (_isManuallyPaused) {
                        _cancelLandscapeControlsTimer();
                      } else {
                        _startLandscapeControlsAutoHideTimer();
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.58),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white24, width: 1),
                        boxShadow: const [
                          BoxShadow(color: Colors.black45, blurRadius: 10),
                        ],
                      ),
                      child: Icon(
                        _isManuallyPaused
                            ? Icons.play_arrow_rounded
                            : Icons.pause_rounded,
                        color: Colors.white,
                        size: 44,
                      ),
                    ),
                  ),
                ),
              ),

            // 3c. 3 nút tác vụ bên phải khi xoay ngang (Vietsub, Lồng tiếng, Tự đổi tập)
            if (_isLandscapeFullscreen &&
                !_isCleanMode &&
                _currentIndex >= 0 &&
                _currentIndex < _feedItems.length)
              Positioned(
                top: math.max(52.0, MediaQuery.of(context).padding.top + 48.0),
                bottom: MediaQuery.of(context).padding.bottom + 72.0,
                right: math.max(
                  16.0,
                  MediaQuery.of(context).padding.right + 8.0,
                ),
                child: _buildLandscapeChrome(
                  child: Center(
                    child: Listener(
                      key: const Key('hongguo_feed_landscape_right_actions'),
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: (_) =>
                          _startLandscapeControlsAutoHideTimer(),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: _buildCoreRightActionButtons(
                            _feedItems[_currentIndex],
                            spacing: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),

            // 4. Thanh điều hướng trên cùng (Top Bar chuẩn Frame 3 / Frame 8)
            _buildTopBar(),

            // 4b. Pill hiển thị trạng thái 2.0x (giữ cạnh để tua nhanh / vuốt xuống để khóa)
            if ((_isTemp2xActive ||
                    (_is2xLocked && (_playbackSpeed - 2.0).abs() < 0.01)) &&
                !_isTranslatingCurrent)
              Positioned(
                top: MediaQuery.of(context).padding.top + 54,
                left: 20,
                right: 20,
                child: Center(child: _build2xSpeedPill()),
              ),

            // 5. Banner tiến trình Dịch AI / Lồng tiếng trực tiếp
            if (_isTranslatingCurrent)
              Positioned(
                top: MediaQuery.of(context).padding.top + 52,
                left: 20,
                right: 20,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: const Color(0xFFFF6A00),
                        width: 0.8,
                      ),
                      boxShadow: const [
                        BoxShadow(color: Colors.black54, blurRadius: 10),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation(
                              Color(0xFFFF6A00),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _translationStatus,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${(_translationProgress * 100).toInt()}%',
                          style: const TextStyle(
                            color: Color(0xFFFF6A00),
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // 6. Thanh tua tiến trình dạng Scrubber (Hongguo Style)
            if (!_isCleanMode && !_isEditingSubtitlePosition)
              Positioned(
                left: _isLandscapeFullscreen
                    ? math.max(20.0, MediaQuery.of(context).padding.left + 8.0)
                    : 0,
                right: _isLandscapeFullscreen
                    ? math.max(20.0, MediaQuery.of(context).padding.right + 8.0)
                    : 0,
                bottom:
                    MediaQuery.of(context).padding.bottom +
                    (_isLandscapeFullscreen ? 14 : 4),
                child: _isLandscapeFullscreen
                    ? _buildLandscapeChrome(
                        child: ValueListenableBuilder<int>(
                          valueListenable: _playbackRevision,
                          builder: (_, _, _) => Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: Colors.black.withValues(
                                          alpha: 0.55,
                                        ),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Text(
                                        '${_formatFeedDuration(_isScrubbing && _currentDur.inMilliseconds > 0 ? Duration(milliseconds: (_scrubValue * _currentDur.inMilliseconds).toInt()) : _currentPos)} / ${_formatFeedDuration(_currentDur)}',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          shadows: [
                                            Shadow(
                                              color: Colors.black87,
                                              blurRadius: 4,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 2),
                              _buildProgressScrubber(),
                            ],
                          ),
                        ),
                      )
                    : ValueListenableBuilder<int>(
                        valueListenable: _playbackRevision,
                        builder: (_, _, _) => _buildProgressScrubber(),
                      ),
              ),

            // 7. Cử chỉ vuốt mép trái sang phải để Back (khi xem trọn bộ hoặc clean mode)
            if ((_isDramaEpisodeMode || _isCleanMode) &&
                !_isLandscapeFullscreen &&
                !_isEditingOcrRoi &&
                !_isEditingSubtitlePosition)
              Positioned(
                left: 0,
                top: 0,
                bottom: 60,
                width: 36,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onHorizontalDragStart: (_) {
                    _edgeSwipeDistance = 0.0;
                  },
                  onHorizontalDragUpdate: (details) {
                    _edgeSwipeDistance += details.primaryDelta ?? 0.0;
                  },
                  onHorizontalDragEnd: (details) {
                    final velocity = details.primaryVelocity ?? 0.0;
                    if (velocity > 200 || _edgeSwipeDistance > 60) {
                      _handleBackNavigation();
                    }
                    _edgeSwipeDistance = 0.0;
                  },
                ),
              ),

            // 8. Chỉnh vùng OCR trực tiếp bằng tay trên video đang phát
            if (_isEditingOcrRoi)
              Positioned.fill(
                child: _buildLiveOcrRoiEditorOverlay(),
              ),

            // 9. Chỉnh vị trí phụ đề trực tiếp trên video với phụ đề demo
            if (_isEditingSubtitlePosition && _settings != null)
              Positioned.fill(
                child: SubtitlePositionDemoOverlay(
                  settings: _settings!,
                  onPositionChanged: (newPos, isLandscape) {
                    setState(() {
                      _settings!.setSubtitlePosition(
                        newPos,
                        isLandscape: isLandscape,
                      );
                    });
                  },
                  onDone: () {
                    setState(() => _isEditingSubtitlePosition = false);
                  },
                ),
              ),
          ],
        ),
        ),
      ),
    );
  }

  Widget _buildLiveOcrRoiEditorOverlay() {
    final activeCtrl = _activeController;
    final topPad = MediaQuery.of(context).padding.top;
    final bottomPad = MediaQuery.of(context).padding.bottom;
    const accent = Color(0xFFFF6A00);

    final presets = <({String label, OcrRoiRect rect})>[
      (label: 'Short Drama dưới', rect: OcrRoiRect.shortDramaBottom),
      (label: 'Sát đáy', rect: OcrRoiRect.nearBottom),
      (label: 'Giữa', rect: OcrRoiRect.middle),
      (label: 'Toàn hình', rect: OcrRoiRect.fullFrame),
    ];

    Widget buildInteractiveFrame(double videoAspect) {
      return Center(
        child: AspectRatio(
          aspectRatio: videoAspect,
          child: InteractiveOcrRoiOverlay(
            roi: _draftOcrRoi,
            accentColor: accent,
            onChanged: (next) => setState(() => _draftOcrRoi = next),
          ),
        ),
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        if (activeCtrl != null)
          ValueListenableBuilder<double?>(
            valueListenable: activeCtrl.videoAspectNotifier,
            builder: (_, ratio, _) =>
                buildInteractiveFrame((ratio != null && ratio > 0) ? ratio : (9 / 16)),
          )
        else
          buildInteractiveFrame(9 / 16),

        Positioned(
          left: 12,
          right: 12,
          top: topPad + 10,
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white24),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.touch_app_rounded, color: accent, size: 17),
                    const SizedBox(width: 6),
                    const Expanded(
                      child: Text(
                        'Kéo khung hoặc kéo 4 góc/cạnh để đặt đúng dòng chữ Trung',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text(
                      '${(_draftOcrRoi.y * 100).round()}%–${(_draftOcrRoi.bottom * 100).round()}%',
                      style: const TextStyle(
                        color: accent,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: presets.map((p) {
                      final selected = _draftOcrRoi == p.rect;
                      return Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: GestureDetector(
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(() => _draftOcrRoi = p.rect);
                          },
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: selected
                                  ? accent.withValues(alpha: 0.25)
                                  : Colors.white10,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: selected ? accent : Colors.white24,
                              ),
                            ),
                            child: Text(
                              p.label,
                              style: TextStyle(
                                color: selected ? accent : Colors.white,
                                fontSize: 11,
                                fontWeight: selected
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(growable: false),
                  ),
                ),
              ],
            ),
          ),
        ),

        Positioned(
          left: 12,
          right: 12,
          bottom: bottomPad + 16,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.84),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white24),
            ),
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Phát / Tạm dừng để canh chữ',
                  onPressed: _togglePlayPause,
                  icon: Icon(
                    (_activeController?.value.isPlaying ?? false)
                        ? Icons.pause_circle_filled_rounded
                        : Icons.play_circle_filled_rounded,
                    color: Colors.white,
                    size: 28,
                  ),
                ),
                TextButton(
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    setState(() => _draftOcrRoi = OcrRoiRect.shortDramaBottom);
                  },
                  child: const Text(
                    'Mặc định',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => setState(() => _isEditingOcrRoi = false),
                  child: const Text(
                    'Huỷ',
                    style: TextStyle(color: Colors.white60, fontSize: 12.5),
                  ),
                ),
                const SizedBox(width: 6),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: () async {
                    final s = _settings ?? await SettingsRepository.getInstance();
                    s.hongguoOcrRoi = _draftOcrRoi;
                    if (!mounted) return;
                    setState(() => _isEditingOcrRoi = false);
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          'Đã lưu vùng quét OCR: ${_draftOcrRoi.describePercent()}',
                        ),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                  icon: const Icon(Icons.check_rounded, size: 17),
                  label: const Text(
                    'Lưu vùng OCR',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _build2xSpeedPill() {
    if (_isTemp2xActive) {
      final lockReady = _temp2xWillLock;
      final hintText = _is2xLocked
          ? (lockReady ? 'Thả tay để tắt 2.0x' : 'Vuốt xuống để tắt khóa 2.0x')
          : (lockReady ? 'Thả tay để khóa 2.0x' : 'Vuốt xuống để khóa 2.0x');
      return IgnorePointer(
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: lockReady
                ? const Color(0xCCFF6A00)
                : Colors.black.withValues(alpha: 0.78),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: lockReady
                  ? Colors.white.withValues(alpha: 0.7)
                  : const Color(0xFFFF6A00),
              width: 1.0,
            ),
            boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 10)],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                lockReady ? Icons.lock_rounded : Icons.fast_forward_rounded,
                color: Colors.white,
                size: 16,
              ),
              const SizedBox(width: 6),
              Text(
                '2.0x  •  $hintText',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _unlock2xSpeed,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.78),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: const Color(0xFFFF6A00), width: 1.0),
          boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 10)],
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_rounded, color: Color(0xFFFF6A00), size: 14),
            SizedBox(width: 5),
            Text(
              'Đang khóa 2.0x',
              style: TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            SizedBox(width: 6),
            Icon(Icons.close_rounded, color: Colors.white70, size: 14),
          ],
        ),
      ),
    );
  }

  /// Giao diện cho từng trang video trong PageView
  Widget _buildFeedPageItem(FeedDramaPageItem item, bool isCurrent) {
    final itemMediaKey = _mediaKey(item);

    return RepaintBoundary(
      child: Stack(
      fit: StackFit.expand,
      children: [
        // Bề mặt Video nền đen thuần (không hiện ảnh bìa khi nạp), lắng nghe riêng `_standbyRevision`
        // để gắn Texture N+1 sớm ngay khi standby mở nguồn (Pre-Render Frame 0) mà không rebuild toàn trang.
        ValueListenableBuilder<int>(
          valueListenable: _standbyRevision,
          builder: (_, _, _) {
            final isActiveSurface = _activeMediaKey == itemMediaKey;
            final pageController = isActiveSurface
                ? _activeController
                : _mountedStandbyControllerForMediaKey(itemMediaKey);
            return _FeedVideoSurface(
              controller: pageController,
              mediaKey: itemMediaKey,
              isActiveSurface: isActiveSurface,
              showVideo:
                  pageController != null && (!isCurrent || _errorMessage == null),
            );
          },
        ),

        // Vòng xoay nạp video chỉ hiện khi độ trễ vượt quá 400 ms.
        if (isCurrent && _showLoadingIndicator)
          Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.65),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      color: Color(0xFFFF6A00),
                      strokeWidth: 2.2,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Đang kết nối tập ${item.episodeIndex}...',
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),

        // Báo lỗi nếu phát sinh lỗi luồng
        if (isCurrent && _errorMessage != null)
          Center(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 32),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: const Color(0xFF1E2024),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.wifi_off_rounded,
                    color: Colors.orangeAccent,
                    size: 40,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _errorMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Thử lại'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFF6A00),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    onPressed: () => _activatePage(_currentIndex),
                  ),
                ],
              ),
            ),
          ),

        // Vùng nhận cử chỉ Chạm dừng / Nhấp đúp thả tim / Giữ 2 cạnh để bật 2x (vuốt xuống khóa)
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () {
              if (_isCleanMode) {
                HapticFeedback.lightImpact();
                setState(() => _isCleanMode = false);
              } else if (_isLandscapeFullscreen) {
                HapticFeedback.selectionClick();
                if (_showLandscapeControls) {
                  _hideLandscapeControls();
                } else {
                  _showAndScheduleLandscapeControls();
                }
              } else {
                _togglePlayPause();
              }
            },
            // Tắt DoubleTapGestureRecognizer ở chế độ ngang để tránh trễ 300ms khi chạm hiện/ẩn nút
            onDoubleTapDown: _isLandscapeFullscreen
                ? null
                : (details) => _onDoubleTapAt(details.globalPosition),
            onLongPressStart: _onFeedLongPressStart,
            onLongPressMoveUpdate: _onFeedLongPressMoveUpdate,
            onLongPressEnd: _onFeedLongPressEnd,
            onLongPressCancel: _onFeedLongPressCancel,
          ),
        ),

        // Nút xoay xem toàn màn hình cho video ngang (Nằm trên Positioned.fill để nhận tap nhạy bén)
        if (isCurrent && !_isLandscapeFullscreen && !_isCleanMode)
          Positioned(
            left: 0,
            right: 0,
            top: MediaQuery.of(context).size.height * 0.5 + 130,
            child: ValueListenableBuilder<int>(
              valueListenable: _standbyRevision,
              builder: (_, _, _) {
                final activeCtrl = _activeMediaKey == itemMediaKey
                    ? _activeController
                    : _mountedStandbyControllerForMediaKey(itemMediaKey);
                if (activeCtrl == null) return const SizedBox.shrink();
                return ValueListenableBuilder<double?>(
                  valueListenable: activeCtrl.videoAspectNotifier,
                  builder: (context, notifiedRatio, _) {
                    final ratio =
                        notifiedRatio ??
                        (activeCtrl.value.isInitialized
                            ? activeCtrl.value.aspectRatio
                            : (9 / 16));
                    if (ratio <= 1.05) {
                      return const SizedBox.shrink();
                    }
                    return Center(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: _toggleLandscapeFullscreen,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: Colors.white30,
                              width: 0.8,
                            ),
                            boxShadow: const [
                              BoxShadow(color: Colors.black45, blurRadius: 8),
                            ],
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.fullscreen_rounded,
                                color: Colors.white,
                                size: 16,
                              ),
                              SizedBox(width: 6),
                              Text(
                                'Xem toàn màn hình',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),

        // Nút phục hồi giao diện nổi nhỏ khi đang ở Chế độ ẩn nút (Clean Mode)
        if (isCurrent && _isCleanMode)
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            right: 14,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                HapticFeedback.lightImpact();
                setState(() => _isCleanMode = false);
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white24, width: 0.8),
                  boxShadow: const [
                    BoxShadow(color: Colors.black45, blurRadius: 6),
                  ],
                ),
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.visibility_rounded,
                      color: Colors.white,
                      size: 14,
                    ),
                    SizedBox(width: 5),
                    Text(
                      'Hiện giao diện',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

        // Phụ đề Vietsub trực tiếp (tắt kéo dọc trực tiếp trên Feed để không cướp cử chỉ lướt PageView;
        // chỉnh vị trí dùng trình demo chuyên dụng trong bảng Phụ đề).
        if (isCurrent &&
            _showSubtitles &&
            !_isEditingSubtitlePosition &&
            _settings != null &&
            _episodeDocuments.containsKey(_getVideoDocKey(item)))
          ValueListenableBuilder<int>(
            valueListenable: _playbackRevision,
            builder: (_, _, _) => SubtitleOverlay(
              document: _episodeDocuments[_getVideoDocKey(item)]!,
              currentPositionMs: _currentPos.inMilliseconds,
              settings: _settings!,
            ),
          ),

        // Lớp Overlay thông tin phim và tác vụ (TikTok / Shorts Layout)
        if (!_isEditingSubtitlePosition) _buildOverlayUI(item),
      ],
    ),
    );
  }

  /// Top Bar chuẩn 4 mục giống app Hồng Quả gốc: Quan tâm | Mạn kịch | Người thật | Đề xuất
  void _onTopFeedTabTap(String tabKey) {
    final alreadyActive = _currentFeedTab == tabKey;
    if (alreadyActive) {
      HapticFeedback.mediumImpact();
      if (tabKey == _tabComic && _comicSelectionOverride != null) {
        _comicSelectionOverride = null;
        _comicCursor = null;
      } else if (tabKey == _tabReal && _realSelectionOverride != null) {
        _realSelectionOverride = null;
        _realCursor = null;
      }
      final label = _feedTabLabel(tabKey);
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(
                Icons.autorenew_rounded,
                color: Color(0xFFFF6A00),
                size: 16,
              ),
              const SizedBox(width: 8),
              Text(
                'Đang làm mới $label...',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ],
          ),
          backgroundColor: const Color(0xFF22242A),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(milliseconds: 900),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );
    }
    _switchFeedTab(tabKey, forceReload: alreadyActive);
  }

  Widget _buildTopBar() {
    if (_isCleanMode || _isEditingSubtitlePosition) {
      return const SizedBox.shrink();
    }

    final topPadding = MediaQuery.of(context).padding.top;

    // Top Bar khi xoay ngang toàn màn hình (Landscape Fullscreen Mode)
    if (_isLandscapeFullscreen) {
      final currentEpNum =
          (_currentIndex >= 0 && _currentIndex < _feedItems.length)
          ? _feedItems[_currentIndex].episodeIndex
          : 1;
      final currentItem =
          (_currentIndex >= 0 && _currentIndex < _feedItems.length)
          ? _feedItems[_currentIndex]
          : null;
      final dramaTitle = currentItem != null
          ? _displayTitleFor(currentItem.detail)
          : '';
      final pad = MediaQuery.of(context).padding;

      return Positioned(
        top: 10,
        left: math.max(16.0, pad.left + 8.0),
        right: math.max(16.0, pad.right + 8.0),
        child: _buildLandscapeChrome(
          child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _startLandscapeControlsAutoHideTimer(),
            child: Row(
              children: [
                // Nút Back / Thoát toàn màn hình
                Flexible(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _toggleLandscapeFullscreen,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.white24, width: 0.8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.fullscreen_exit_rounded,
                            color: Colors.white,
                            size: 18,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              '$dramaTitle - Tập $currentEpNum',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                // Nút điều chỉnh tốc độ phát
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _startLandscapeControlsAutoHideTimer();
                    _showFeedSpeedSheet();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.white24, width: 0.8),
                    ),
                    child: Text(
                      _formatPlaybackSpeed(_playbackSpeed),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_isDramaEpisodeMode) {
      // Top Bar khi đang xem một phim cụ thể (Frame 8 Style)
      final currentEpNum =
          (_currentIndex >= 0 && _currentIndex < _feedItems.length)
          ? _feedItems[_currentIndex].episodeIndex
          : 1;

      return Positioned(
        top: topPadding + 6,
        left: 12,
        right: 12,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Nút Back + Tiêu đề tập: `< Tập N`
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _handleBackNavigation,
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      color: Colors.white,
                      size: 15,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Tập $currentEpNum',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        shadows: [Shadow(color: Colors.black, blurRadius: 4)],
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const Spacer(),

            // Nút Tốc độ phát: `⏱ 1.0x` (Mở bảng chọn tốc độ)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _showFeedSpeedSheet,
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white24, width: 0.6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.speed_rounded,
                      color: Colors.white,
                      size: 15,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _formatPlaybackSpeed(_playbackSpeed),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(width: 8),

            // Nút chọn Chất lượng (1080P / 720P / 480P / 360P / Tự động)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _showFeedQualitySheet,
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.white24, width: 0.6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.high_quality_rounded,
                      color: AppColors.primaryEmerald,
                      size: 15,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _activeVideoInfo?.selectedRendition?.qualityLabel ??
                          (_preferredQuality == 'auto'
                              ? 'AUTO'
                              : '${_preferredQuality}P'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    // Top Bar khi ở chế độ Lướt Khám Phá (Frame 3 Style)
    return Positioned(
      top: topPadding + 6,
      left: 12,
      right: 12,
      child: Row(
        children: [
          // Nút Back thoát chế độ lướt
          GestureDetector(
            onTap: () => Navigator.pop(context),
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.35),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.arrow_back_ios_new_rounded,
                color: Colors.white,
                size: 18,
              ),
            ),
          ),

          // Thanh Tab trung tâm dạng thanh trượt cuộn ngang (Scrollable Tabs)
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildTopTabItem(
                      label: 'Quan tâm',
                      isSelected: _currentFeedTab == _tabFollow,
                      onTap: () => _onTopFeedTabTap(_tabFollow),
                    ),
                    const SizedBox(width: 14),
                    _buildTopTabItem(
                      label: 'Mạn kịch',
                      isSelected: _currentFeedTab == _tabComic,
                      onTap: () => _onTopFeedTabTap(_tabComic),
                    ),
                    const SizedBox(width: 14),
                    _buildTopTabItem(
                      label: 'Người thật',
                      isSelected: _currentFeedTab == _tabReal,
                      onTap: () => _onTopFeedTabTap(_tabReal),
                    ),
                    const SizedBox(width: 14),
                    _buildTopTabItem(
                      label: 'Đề xuất',
                      isSelected: _currentFeedTab == _tabDiscover,
                      onTap: () => _onTopFeedTabTap(_tabDiscover),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Khoảng cân đối bên phải (bỏ nút tìm kiếm & làm mới kiểu TikTok)
          const SizedBox(width: 34),
        ],
      ),
    );
  }

  Widget _buildTopTabItem({
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
    bool showDropdownIcon = false,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: isSelected
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.65),
                  fontSize: isSelected ? 16 : 14.5,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                  shadows: const [Shadow(color: Colors.black54, blurRadius: 4)],
                ),
              ),
              if (showDropdownIcon) ...[
                const SizedBox(width: 2),
                Icon(
                  Icons.arrow_drop_down_rounded,
                  color: isSelected ? const Color(0xFFFF6A00) : Colors.white60,
                  size: 18,
                ),
              ],
            ],
          ),
          const SizedBox(height: 3),
          AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: isSelected ? 22 : 0,
            height: 2.5,
            decoration: BoxDecoration(
              color: isSelected ? const Color(0xFFFF6A00) : Colors.transparent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }

  /// Lớp Overlay chứa thông tin phim (Bottom Left) và cột tác vụ (Right Action Column)
  Widget _buildOverlayUI(FeedDramaPageItem item) {
    if (_isLandscapeFullscreen || _isCleanMode) {
      return const SizedBox.shrink();
    }

    final title = _displayTitleFor(item.detail);
    final intro = _displayIntroFor(item.detail);
    final total = math.max(
      1,
      math.max(item.detail.episodes.length, item.detail.totalEpisodes),
    );

    final bottomPadding = MediaQuery.of(context).padding.bottom + 26;

    return Positioned(
      left: 12,
      right: 12,
      bottom: bottomPadding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              // Cột thông tin phim bên trái
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Tiêu đề phim có dấu mũi tên `>` (nhấn vào mở xem trọn bộ, nhấn giữ để sao chép tiêu đề)
                    GestureDetector(
                      onTap: () => _showEpisodePickerSheet(item.detail),
                      onLongPress: () {
                        HapticFeedback.lightImpact();
                        Clipboard.setData(
                          ClipboardData(text: item.detail.title),
                        );
                        ScaffoldMessenger.of(context).hideCurrentSnackBar();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Row(
                              children: [
                                const Icon(
                                  Icons.copy_rounded,
                                  color: Color(0xFFFF6A00),
                                  size: 16,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Đã sao chép tiêu đề: ${item.detail.title}',
                                  ),
                                ),
                              ],
                            ),
                            backgroundColor: const Color(0xFF22242A),
                            behavior: SnackBarBehavior.floating,
                            duration: const Duration(seconds: 2),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        );
                      },
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                shadows: [
                                  Shadow(color: Colors.black87, blurRadius: 4),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.arrow_forward_ios_rounded,
                            color: Colors.white70,
                            size: 13,
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 6),

                    // Hàng thẻ Tags được Việt hoá (chạm vào để lọc phim theo tag đó ngay)
                    if (item.detail.tags.isNotEmpty)
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: item.detail.tags.take(4).map((tag) {
                          final viLabel = HongguoSimilarEngine.getTagLabel(tag);
                          final needsFallback = _isTranslationEnabled &&
                              OfflineMlKitTranslator.containsChinese(viLabel);
                          const tagStyle = TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                          );
                          return GestureDetector(
                            onTap: () => _filterByTag(tag, detail: item.detail),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.38),
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.16),
                                  width: 0.6,
                                ),
                              ),
                              child: needsFallback
                                  ? MlKitTranslatedText(
                                      text: viLabel,
                                      enabled: true,
                                      prefix: '#',
                                      style: tagStyle,
                                    )
                                  : Text(
                                      '#$viLabel',
                                      style: tagStyle,
                                    ),
                            ),
                          );
                        }).toList(),
                      ),

                    const SizedBox(height: 6),

                    // Tóm tắt tập và mô tả có nút `Xem thêm` / `Thu gọn` (Frame 3 Style)
                    GestureDetector(
                      onTap: () => setState(
                        () => _isDescriptionExpanded = !_isDescriptionExpanded,
                      ),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: 'Tập ${item.episodeIndex} | ',
                              style: const TextStyle(
                                color: Color(0xFFFF9E40),
                                fontWeight: FontWeight.bold,
                                fontSize: 12,
                              ),
                            ),
                            TextSpan(
                              text: intro.isNotEmpty
                                  ? intro
                                  : 'Diễn biến gay cấn trọn bộ...',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                            TextSpan(
                              text: _isDescriptionExpanded
                                  ? '  Thu gọn'
                                  : '...  Xem thêm',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        maxLines: _isDescriptionExpanded ? 8 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          shadows: [
                            Shadow(color: Colors.black87, blurRadius: 4),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 6),

                    // Dòng bản quyền tác giả: `ⓘ Tác giả: Nội dung tạo bởi AI`
                    const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.info_outline_rounded,
                          color: Colors.white38,
                          size: 11,
                        ),
                        SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            'Tuyên bố: Nội dung hỗ trợ dịch bởi AI',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white38,
                              fontSize: 10,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(width: 14),

              // Cột nút tác vụ bên phải (3 nút cốt lõi + các nút phụ nếu người dùng bật hiện ra ngoài)
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ..._buildCoreRightActionButtons(item),

                  if (_showSaveBtnOutside) ...[
                    const SizedBox(height: 14),
                    ValueListenableBuilder<List<WatchLaterItem>>(
                      valueListenable: WatchLaterRepository.watchLaterNotifier,
                      builder: (_, wlList, _) {
                        final isSaved = wlList.any(
                          (w) => w.seriesId == item.detail.seriesId,
                        );
                        return _buildOutsideActionButton(
                          icon: isSaved
                              ? Icons.star_rounded
                              : Icons.star_outline_rounded,
                          iconColor: isSaved
                              ? const Color(0xFFFFB800)
                              : Colors.white,
                          label: isSaved ? 'Đã lưu' : 'Lưu lại',
                          onTap: () => _toggleWatchLater(item, isSaved),
                        );
                      },
                    ),
                  ],

                  if (_showSimilarBtnOutside) ...[
                    const SizedBox(height: 14),
                    _buildOutsideActionButton(
                      icon: Icons.auto_awesome_motion_rounded,
                      iconColor: const Color(0xFF2DE1FC),
                      label: 'Tương tự',
                      onTap: () => _openSimilarDramasSheet(item),
                    ),
                  ],

                  if (_showHideBtnOutside) ...[
                    const SizedBox(height: 14),
                    _buildOutsideActionButton(
                      icon: Icons.visibility_off_outlined,
                      iconColor: Colors.white,
                      label: 'Ẩn nút',
                      onTap: _enableCleanMode,
                    ),
                  ],
                ],
              ),
            ],
          ),

          const SizedBox(height: 12),

          // Thanh Pill Bar chuẩn ByteDance (Frame 3 vs Frame 8)
          GestureDetector(
            onTap: () => _showEpisodePickerSheet(item.detail),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white12, width: 0.6),
              ),
              child: Row(
                children: [
                  Icon(
                    _isDramaEpisodeMode
                        ? Icons.format_list_bulleted_rounded
                        : Icons.play_circle_fill_rounded,
                    color: const Color(0xFFFF6A00),
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _isDramaEpisodeMode
                          ? 'Chọn tập · Trọn bộ $total tập · Miễn phí'
                          : 'Xem trọn bộ · Toàn bộ $total tập',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    _isDramaEpisodeMode
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.arrow_forward_ios_rounded,
                    color: Colors.white70,
                    size: 14,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildCoreRightActionButtons(
    FeedDramaPageItem item, {
    double spacing = 14,
  }) {
    return [
      // 1. Nút Vietsub Trực Tiếp
      _buildVietsubButton(item),
      SizedBox(height: spacing),
      // 2. Nút Lồng Tiếng AI Trực Tiếp
      _buildDubbingButton(item),
      SizedBox(height: spacing),
      // 3. Nút Tự động chuyển tập (kèm Dịch & Lồng tiếng trước trong nền)
      _buildAutoNextEpisodeButton(item),
    ];
  }

  Widget _buildOutsideActionButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
    Color iconColor = Colors.white,
    bool isActive = false,
  }) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: isActive
                  ? iconColor.withValues(alpha: 0.2)
                  : Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(
                color: isActive ? iconColor : Colors.white24,
                width: isActive ? 1.5 : 0.6,
              ),
              boxShadow: isActive
                  ? [
                      BoxShadow(
                        color: iconColor.withValues(alpha: 0.4),
                        blurRadius: 8,
                      ),
                    ]
                  : null,
            ),
            child: Icon(icon, color: iconColor, size: 24),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              color: isActive ? iconColor : Colors.white,
              fontSize: 10,
              fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
              shadows: const [Shadow(color: Colors.black, blurRadius: 2)],
            ),
          ),
        ],
      ),
    );
  }

  /// Thanh tua tiến trình dạng Scrubber với thanh trượt mượt mà (Hongguo Style)
  Widget _buildProgressScrubber() {
    final durMs = _currentDur.inMilliseconds;
    final posMs = _currentPos.inMilliseconds;
    final progress = (durMs > 0) ? (posMs / durMs).clamp(0.0, 1.0) : 0.0;
    final displayProgress = _isScrubbing ? _scrubValue : progress;

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalWidth = constraints.maxWidth;

        return GestureDetector(
          key: const Key('hongguo_feed_scrubber'),
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (details) {
            _cancelLandscapeControlsTimer();
            _ttsScheduler?.pause();
            setState(() {
              _isScrubbing = true;
              _scrubValue = (details.localPosition.dx / totalWidth).clamp(
                0.0,
                1.0,
              );
            });
          },
          onHorizontalDragUpdate: (details) {
            setState(() {
              _scrubValue = (details.localPosition.dx / totalWidth).clamp(
                0.0,
                1.0,
              );
            });
          },
          onHorizontalDragEnd: (details) {
            if (_activeController != null && durMs > 0) {
              final targetPos = Duration(
                milliseconds: (_scrubValue * durMs).toInt(),
              );
              _activeController!.player.seek(targetPos);
              _ttsScheduler?.onSeek(targetPos.inMilliseconds);
            }
            setState(() {
              _isScrubbing = false;
            });
            _startLandscapeControlsAutoHideTimer();
          },
          child: Container(
            height: 18,
            alignment: Alignment.center,
            child: Stack(
              alignment: Alignment.centerLeft,
              children: [
                // Track nền màu xám
                Container(
                  height: 2.2,
                  width: totalWidth,
                  color: Colors.white.withValues(alpha: 0.22),
                ),

                // Track đã phát màu Cam ByteDance `#FF6A00`
                Container(
                  height: 2.5,
                  width: totalWidth * displayProgress,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFF6A00),
                    boxShadow: [
                      BoxShadow(color: Color(0x66FF6A00), blurRadius: 4),
                    ],
                  ),
                ),

                // Nút tròn Thumb
                Positioned(
                  left: (totalWidth * displayProgress - 4.5).clamp(
                    0.0,
                    totalWidth - 9,
                  ),
                  child: Container(
                    width: 9,
                    height: 9,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(color: Colors.black45, blurRadius: 3),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // =========================================================================
  // PHẦN TÍCH HỢP VIETSUB & LỒNG TIẾNG TRỰC TIẾP TRÊN SHORTS FEED
  // =========================================================================

  /// Nút Vietsub trực tiếp: Bật/tắt sub hoặc dịch siêu tốc nếu chưa có
  Widget _buildVietsubButton(FeedDramaPageItem item) {
    final docKey = _getVideoDocKey(item);
    final hasDoc = _episodeDocuments.containsKey(docKey);
    final isSubActive = hasDoc && _showSubtitles;
    final isCurrentTranslating = _isTranslatingCurrent && !_translatingWithTts;

    return GestureDetector(
      onTap: () {
        HapticFeedback.lightImpact();
        if (hasDoc) {
          final nextShowSubtitles = !_showSubtitles;
          setState(() {
            _showSubtitles = nextShowSubtitles;
          });
          if (nextShowSubtitles) {
            final doc = _episodeDocuments[docKey];
            if (doc != null) {
              unawaited(
                _saveFeedEpisodeToHistory(
                  item,
                  doc,
                  positionMs: _currentPos.inMilliseconds,
                  isPrefetch: false,
                ),
              );
            }
          }
        } else {
          _translateCurrentEpisode(enableTts: false);
        }
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        _openSubtitleControlSheet();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: isSubActive
                  ? const Color(0x338B5CF6)
                  : Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(
                color: isSubActive
                    ? const Color(0xFF8B5CF6)
                    : (isCurrentTranslating
                          ? const Color(0xFFFF6A00)
                          : Colors.white24),
                width: isSubActive ? 1.5 : 0.6,
              ),
              boxShadow: isSubActive
                  ? const [BoxShadow(color: Color(0x668B5CF6), blurRadius: 8)]
                  : null,
            ),
            child: isCurrentTranslating
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      valueColor: AlwaysStoppedAnimation(Color(0xFFFF6A00)),
                    ),
                  )
                : Icon(
                    Icons.subtitles_rounded,
                    color: isSubActive ? const Color(0xFF8B5CF6) : Colors.white,
                    size: 24,
                  ),
          ),
          const SizedBox(height: 4),
          Text(
            isSubActive ? 'Vietsub' : (hasDoc ? 'Tắt Sub' : 'Vietsub'),
            style: TextStyle(
              color: isSubActive ? const Color(0xFF8B5CF6) : Colors.white,
              fontSize: 10,
              fontWeight: isSubActive ? FontWeight.bold : FontWeight.w500,
              shadows: const [Shadow(color: Colors.black, blurRadius: 2)],
            ),
          ),
        ],
      ),
    );
  }

  /// Nút Lồng tiếng AI trực tiếp: Bật/tắt thuyết minh hoặc dịch + tạo giọng AI
  Widget _buildDubbingButton(FeedDramaPageItem item) {
    final docKey = _getVideoDocKey(item);
    final doc = _episodeDocuments[docKey];
    final hasTts =
        doc != null &&
        doc.items.any(
          (i) => i.audioFilePath != null && i.audioFilePath!.isNotEmpty,
        );
    final isDubbingActive = _isTtsActive && hasTts;
    final isCurrentTranslating = _isTranslatingCurrent && _translatingWithTts;

    return GestureDetector(
      onTap: () {
        HapticFeedback.lightImpact();
        _toggleTts();
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        _openDualVolumeSheet();
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: isDubbingActive
                  ? const Color(0x3310B981)
                  : Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(
                color: isDubbingActive
                    ? AppColors.primaryEmerald
                    : (isCurrentTranslating
                          ? const Color(0xFFFF6A00)
                          : Colors.white24),
                width: isDubbingActive ? 1.5 : 0.6,
              ),
              boxShadow: isDubbingActive
                  ? const [BoxShadow(color: Color(0x6610B981), blurRadius: 8)]
                  : null,
            ),
            child: isCurrentTranslating
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      valueColor: AlwaysStoppedAnimation(Color(0xFFFF6A00)),
                    ),
                  )
                : Icon(
                    Icons.record_voice_over_rounded,
                    color: isDubbingActive
                        ? AppColors.primaryEmerald
                        : Colors.white,
                    size: 24,
                  ),
          ),
          const SizedBox(height: 4),
          Text(
            isDubbingActive
                ? 'Lồng tiếng'
                : (hasTts ? 'Tắt tiếng' : 'Lồng tiếng'),
            style: TextStyle(
              color: isDubbingActive ? AppColors.primaryEmerald : Colors.white,
              fontSize: 10,
              fontWeight: isDubbingActive ? FontWeight.bold : FontWeight.w500,
              shadows: const [Shadow(color: Colors.black, blurRadius: 2)],
            ),
          ),
        ],
      ),
    );
  }

  /// Nút Tự động chuyển tập (Auto Next) & Dịch trước ngầm
  Widget _buildAutoNextEpisodeButton(FeedDramaPageItem item) {
    return HongguoFeedAutoNextButton(
      isActive: _isAutoNextEpisode,
      isPreTranslating: _isPreTranslating,
      onTap: () async {
        HapticFeedback.lightImpact();
        if (!_isDramaEpisodeMode) {
          // Khi đang ở Discover Feed: Chuyển sang xem trọn bộ phim này & bật tự chuyển tập
          setState(() {
            _isAutoNextEpisode = true;
          });
          _settings?.hongguoAutoNextEpisode = true;
          await _switchToDramaEpisodeMode(
            item.detail,
            targetEpisode: item.episodeIndex,
          );
          if (!mounted || !_isDramaEpisodeMode || !_isAutoNextEpisode) return;
          await _activeController?.player.setPlaylistMode(PlaylistMode.none);
          _triggerPreTranslationQueue();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Row(
                  children: [
                    const Icon(
                      Icons.playlist_play_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Đã bật Tự chuyển tập · Đang chuẩn bị trước $_preTranslateCount tập kế tiếp...',
                      ),
                    ),
                  ],
                ),
                backgroundColor: const Color(0xFFFF6A00),
                behavior: SnackBarBehavior.floating,
                duration: const Duration(seconds: 2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            );
          }
        } else {
          // Khi đang ở chế độ Xem trọn bộ: Đảo trạng thái Bật / Tắt
          setState(() {
            _isAutoNextEpisode = !_isAutoNextEpisode;
            if (!_isAutoNextEpisode) {
              _isPreTranslating = false;
              _needsPreTranslateReschedule = false;
              _preTranslateToken++;
            }
          });
          _settings?.hongguoAutoNextEpisode = _isAutoNextEpisode;
          if (_isAutoNextEpisode) {
            await _activeController?.player.setPlaylistMode(PlaylistMode.none);
            _triggerPreTranslationQueue();
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    'Đã bật Tự chuyển tập (${_preTranslateMode == 'sub_and_tts' ? 'Vietsub + Lồng tiếng' : 'Chỉ Vietsub'}, dịch trước $_preTranslateCount tập)',
                  ),
                  backgroundColor: const Color(0xFFFF6A00),
                  behavior: SnackBarBehavior.floating,
                  duration: const Duration(seconds: 2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              );
            }
          } else {
            await _activeController?.player.setPlaylistMode(PlaylistMode.loop);
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: const Text('Đã tắt Tự chuyển tập'),
                  backgroundColor: Colors.black87,
                  behavior: SnackBarBehavior.floating,
                  duration: const Duration(seconds: 2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              );
            }
          }
        }
      },
      onLongPress: () {
        HapticFeedback.mediumImpact();
        _showAutoNextSettingsSheet();
      },
    );
  }

  /// Bottom Sheet cài đặt Tự động chuyển tập & Dịch trước trong nền
  void _showAutoNextSettingsSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return Container(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(context).padding.bottom + 16,
                top: 16,
                left: 20,
                right: 20,
              ),
              decoration: const BoxDecoration(
                color: Color(0xFF1E2024),
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Icon(
                        Icons.tune_rounded,
                        color: Color(0xFFFF6A00),
                        size: 22,
                      ),
                      const SizedBox(width: 10),
                      const Text(
                        'Cài đặt Tự chuyển tập & Dịch trước',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(
                          Icons.close_rounded,
                          color: Colors.white54,
                          size: 20,
                        ),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                  const Divider(color: Colors.white12, height: 20),

                  // 1. Switch Tự động chuyển tập
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    activeThumbColor: const Color(0xFFFF6A00),
                    title: const Text(
                      'Tự động chuyển tập khi xem hết',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    subtitle: const Text(
                      'Khi video kết thúc, tự động phát tập kế tiếp thay vì lặp lại.',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                    value: _isAutoNextEpisode,
                    onChanged: (val) {
                      setSheetState(() => _isAutoNextEpisode = val);
                      setState(() {
                        _isAutoNextEpisode = val;
                        if (!val) {
                          _isPreTranslating = false;
                          _needsPreTranslateReschedule = false;
                          _preTranslateToken++;
                        }
                      });
                      _settings?.hongguoAutoNextEpisode = val;
                      if (val) {
                        _activeController?.player.setPlaylistMode(
                          PlaylistMode.none,
                        );
                        _triggerPreTranslationQueue();
                      } else {
                        _activeController?.player.setPlaylistMode(
                          PlaylistMode.loop,
                        );
                      }
                    },
                  ),

                  const SizedBox(height: 14),

                  // 2. Chế độ xử lý trước
                  const Text(
                    'Chế độ chuẩn bị trước cho các tập kế tiếp',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.black26,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: RadioGroup<String>(
                      groupValue: _preTranslateMode,
                      onChanged: (val) {
                        if (val == null) return;
                        setSheetState(() => _preTranslateMode = val);
                        setState(() => _preTranslateMode = val);
                        _settings?.hongguoPreTranslateMode = val;
                        if (_isAutoNextEpisode) _triggerPreTranslationQueue();
                      },
                      child: const Column(
                        children: [
                          RadioListTile<String>(
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                            activeColor: Color(0xFFFF6A00),
                            title: Text(
                              'Vietsub & Lồng tiếng AI (Khuyên dùng)',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Text(
                              'Tạo cả phụ đề tiếng Việt và giọng đọc AI trước để xem liền mạch.',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 11,
                              ),
                            ),
                            value: 'sub_and_tts',
                          ),
                          Divider(color: Colors.white10, height: 1),
                          RadioListTile<String>(
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 10,
                            ),
                            activeColor: Color(0xFFFF6A00),
                            title: Text(
                              'Chỉ tạo Phụ đề Vietsub',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Text(
                              'Chỉ dịch phụ đề trước, không tạo trước file giọng đọc.',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 11,
                              ),
                            ),
                            value: 'sub_only',
                          ),
                        ],
                      ),
                    ),
                  ),

                  const SizedBox(height: 16),

                  // 3. Số tập dịch trước
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Số tập dịch trước trong nền',
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        '$_preTranslateCount tập',
                        style: const TextStyle(
                          color: Color(0xFFFF6A00),
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [1, 2, 3, 5].map((count) {
                      final isSelected = _preTranslateCount == count;
                      return Expanded(
                        child: GestureDetector(
                          onTap: () {
                            setSheetState(() => _preTranslateCount = count);
                            setState(() => _preTranslateCount = count);
                            _settings?.hongguoPreTranslateCount = count;
                            if (_isAutoNextEpisode) {
                              _triggerPreTranslationQueue();
                            }
                          },
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 4),
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFFFF6A00)
                                  : Colors.white10,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: isSelected
                                    ? const Color(0xFFFF6A00)
                                    : Colors.white12,
                              ),
                            ),
                            child: Center(
                              child: Text(
                                '$count tập',
                                style: TextStyle(
                                  color: isSelected
                                      ? Colors.white
                                      : Colors.white70,
                                  fontSize: 12,
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '💡 Hệ thống tải luồng 360p siêu nhẹ (1.28MB) và xử lý ngầm, khi hết tập hiện tại thì tập sau đã có sẵn để xem ngay 0ms không phải chờ.',
                    style: TextStyle(color: Colors.white38, fontSize: 11),
                  ),

                  const SizedBox(height: 20),

                  // Nút Xong
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF6A00),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () {
                        Navigator.pop(ctx);
                        if (_isAutoNextEpisode) _triggerPreTranslationQueue();
                      },
                      child: const Text(
                        'Xong & Áp dụng',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// Tự động chuyển sang tập tiếp theo khi video hiện tại kết thúc
  Future<void> _handleAutoNextEpisode() async {
    if (!_isAutoNextEpisode || _isScrubbing || !mounted) return;

    // Nếu đang ở Discover Feed, chuyển sang chế độ Xem trọn bộ của phim này
    if (!_isDramaEpisodeMode) {
      if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
        final currentItem = _feedItems[_currentIndex];
        HongguoSimilarEngine.instance.recordInterest(
          currentItem.detail.tags,
          2.5,
        );
        await _switchToDramaEpisodeMode(
          currentItem.detail,
          targetEpisode: currentItem.episodeIndex + 1,
        );
        _triggerPreTranslationQueue();
        return;
      }
    }

    if (_currentIndex < _feedItems.length - 1) {
      if (_currentIndex >= 0 && _currentIndex < _feedItems.length) {
        final currentItem = _feedItems[_currentIndex];
        HongguoSimilarEngine.instance.recordInterest(
          currentItem.detail.tags,
          2.5,
        );
      }
      final nextIndex = _currentIndex + 1;
      HapticFeedback.mediumImpact();
      if (shouldUseInstantAutoNextJump(
        isLandscapeFullscreen: _isLandscapeFullscreen,
      )) {
        _pageController.jumpToPage(nextIndex);
      } else {
        _pageController.animateToPage(
          nextIndex,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeInOut,
        );
      }
    } else {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Đã xem đến tập cuối cùng của bộ phim này!'),
            duration: Duration(seconds: 2),
          ),
        );
      }
    }
  }

  /// Kích hoạt hàng đợi dịch trước các tập tiếp theo trong nền
  Future<void> _triggerPreTranslationQueue() async {
    if (!_effectiveEnablePlayer || !_isAutoNextEpisode || !mounted) {
      return;
    }
    if (_isPreTranslating) {
      _needsPreTranslateReschedule = true;
      return;
    }
    if (_feedItems.isEmpty || _currentIndex < 0) return;

    final runToken = _preTranslateToken;
    final startIdx = _currentIndex + 1;
    final endIdx = math.min(
      _feedItems.length - 1,
      _currentIndex + _preTranslateCount,
    );
    if (startIdx > endIdx) return;

    try {
      for (var i = startIdx; i <= endIdx; i++) {
        if (!_isAutoNextEpisode ||
            runToken != _preTranslateToken ||
            _needsPreTranslateReschedule ||
            !mounted) {
          break;
        }
        if (i >= _feedItems.length) break;

        final targetItem = _feedItems[i];
        final targetKey = _getVideoDocKey(targetItem);

        // 1. Đã có trong RAM
        if (_episodeDocuments.containsKey(targetKey)) {
          final existingDoc = _episodeDocuments[targetKey]!;
          if (_preTranslateMode == 'sub_and_tts') {
            final hasTts = existingDoc.items.any(
              (it) => it.audioFilePath != null && it.audioFilePath!.isNotEmpty,
            );
            if (!hasTts) {
              await _preGenerateTtsForDoc(existingDoc, targetItem);
            } else {
              _scheduleBackgroundTtsRetry(
                docKey: targetKey,
                doc: existingDoc,
                voice: _resolveSelectedHongguoVoice(_settings),
              );
            }
          }
          continue;
        }

        // 2. Đã có trong Lịch sử
        final loadedFromHistory = await _checkHistoryForDoc(targetItem);
        if (!_isAutoNextEpisode ||
            runToken != _preTranslateToken ||
            _needsPreTranslateReschedule ||
            !mounted) {
          break;
        }
        if (loadedFromHistory != null) {
          _episodeDocuments[targetKey] = loadedFromHistory;
          if (_preTranslateMode == 'sub_and_tts') {
            final hasTts = loadedFromHistory.items.any(
              (it) => it.audioFilePath != null && it.audioFilePath!.isNotEmpty,
            );
            if (!hasTts) {
              await _preGenerateTtsForDoc(loadedFromHistory, targetItem);
            } else {
              _scheduleBackgroundTtsRetry(
                docKey: targetKey,
                doc: loadedFromHistory,
                voice: _resolveSelectedHongguoVoice(_settings),
              );
            }
          }
          continue;
        }

        // 3. Chưa có -> Dịch trước tập này
        await _preTranslateSingleEpisode(targetItem, runToken: runToken);
      }
    } finally {
      if (_needsPreTranslateReschedule &&
          _isAutoNextEpisode &&
          !_isPreTranslating &&
          runToken == _preTranslateToken &&
          mounted) {
        _needsPreTranslateReschedule = false;
        Future.microtask(_triggerPreTranslationQueue);
      } else if (!_isAutoNextEpisode || runToken != _preTranslateToken) {
        _needsPreTranslateReschedule = false;
      }
    }
  }

  Future<SubtitleDocument?> _checkHistoryForDoc(FeedDramaPageItem item) async {
    try {
      final historyRepo = await HistoryRepository.getInstance();
      final items = historyRepo.getHistory();
      for (final h in items) {
        if (h.seriesId == item.detail.seriesId &&
            h.episodeIndex == item.episodeIndex) {
          final doc = await historyRepo.loadSubtitleDocument(h);
          if (doc != null && doc.isNotEmpty) {
            final voiceType =
                _settings?.hongguoSelectedTtsVoice ??
                VoicePresets.defaultVoice.voiceType;
            await TtsCacheHelper.linkAudioFiles(doc, voiceType);
            await _calibratePlaybackSpeeds(doc);
            return doc;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  VoiceItem _resolveSelectedHongguoVoice(SettingsRepository? settings) {
    final voiceType =
        settings?.hongguoSelectedTtsVoice ?? VoicePresets.defaultVoice.voiceType;
    return VoicePresets.vietnameseVoices.firstWhere(
      (v) => v.voiceType == voiceType,
      orElse: () => VoicePresets.defaultVoice,
    );
  }

  void _scheduleBackgroundTtsRetry({
    required String docKey,
    required SubtitleDocument doc,
    required VoiceItem voice,
    bool forceRestart = false,
  }) {
    if (!mounted) return;
    unawaited(
      _ttsRetryCoordinator.scheduleRetryIfNeeded(
        episodeKey: docKey,
        document: doc,
        voice: voice,
        forceRestart: forceRestart,
        canAttach: () {
          if (!mounted || !identical(_episodeDocuments[docKey], doc)) {
            return false;
          }
          final activeVoice =
              _settings?.hongguoSelectedTtsVoice ??
              VoicePresets.defaultVoice.voiceType;
          return activeVoice == voice.voiceType;
        },
        onItemRecovered: (_) {
          if (!mounted ||
              !_isTtsActive ||
              _currentIndex < 0 ||
              _currentIndex >= _feedItems.length) {
            return;
          }
          final currentDocKey = _getVideoDocKey(_feedItems[_currentIndex]);
          if (currentDocKey != docKey ||
              !identical(_episodeDocuments[docKey], doc)) {
            return;
          }
          // Chỉ gắn document nếu scheduler chưa phát tập này; ngược lại giữ nguyên
          // luồng phát hiện tại để câu cũ không bị khựng hay reset.
          if (!identical(_ttsScheduler?.currentDocument, doc)) {
            unawaited(_startTtsPlayback(doc));
            return;
          }
          setState(() {});
        },
      ),
    );
  }

  Future<void> _preGenerateTtsForDoc(
    SubtitleDocument doc,
    FeedDramaPageItem item,
  ) async {
    try {
      final settings = _settings ?? await SettingsRepository.getInstance();
      final voice = _resolveSelectedHongguoVoice(settings);
      await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
      final unlinked = doc.items
          .where(
            (i) =>
                (i.audioFilePath == null || i.audioFilePath!.isEmpty) &&
                TtsGenerationManager.isPronounceable(i.translatedText),
          )
          .toList();

      if (unlinked.isNotEmpty) {
        await TtsGenerationManager().generateAll(
          document: doc,
          voice: voice,
          // Giới hạn luồng nền để không chiếm băng thông mạng và I/O của video đang lướt
          threadCount: math.min(settings.ttsThreadCount, 8),
        );
        await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
      }
      await _calibratePlaybackSpeeds(doc);
      _scheduleBackgroundTtsRetry(
        docKey: _getVideoDocKey(item),
        doc: doc,
        voice: voice,
        forceRestart: unlinked.isNotEmpty,
      );
    } catch (_) {}
  }

  Future<void> _preTranslateSingleEpisode(
    FeedDramaPageItem targetItem, {
    required int runToken,
  }) async {
    bool shouldContinue() =>
        mounted &&
        _effectiveEnablePlayer &&
        _isAutoNextEpisode &&
        runToken == _preTranslateToken;

    if (!shouldContinue() || _isPreTranslating) return;
    final targetKey = _getVideoDocKey(targetItem);
    if (_episodeDocuments.containsKey(targetKey)) return;

    _isPreTranslating = true;
    if (mounted) setState(() {});

    File? tempMp4;
    File? tempAudio;

    try {
      debugPrint(
        '[HongguoFeed] 🚀 Dịch trước ngầm: ${targetItem.detail.title} - Tập ${targetItem.episodeIndex}',
      );

      var itemToProcess = targetItem;
      if (itemToProcess.vid.isEmpty ||
          itemToProcess.vid == itemToProcess.detail.seriesId) {
        try {
          final fullDetail = await _resolver.getDramaDetail(
            itemToProcess.detail.seriesId,
          );
          if (fullDetail.episodes.isNotEmpty) {
            final epIdx = itemToProcess.episodeIndex.clamp(
              1,
              fullDetail.episodes.length,
            );
            itemToProcess = FeedDramaPageItem(
              detail: fullDetail,
              episodeIndex: epIdx,
              vid: fullDetail.episodes[epIdx - 1].vid,
            );
          }
        } catch (_) {}
      }

      if (!shouldContinue() || itemToProcess.vid.isEmpty) return;

      final settings = _settings ?? await SettingsRepository.getInstance();
      final engine = settings.resolveHongguoTranslationEngine();
      final useOcr = Platform.isIOS && settings.shouldUseHongguoOcr(engine);
      final useTinyAsr =
          !useOcr && Platform.isIOS && settings.shouldUseHongguoTinyAsr(engine);
      final useDirectAudio =
          !useOcr &&
          !useTinyAsr &&
          settings.shouldUseHongguoGeminiDirectAudio(engine);

      final tempDir = await getTemporaryDirectory();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      tempAudio = File(
        '${tempDir.path}/pre_audio_${itemToProcess.detail.seriesId}_${itemToProcess.episodeIndex}_$timestamp.m4a',
      );

      HongguoVideoInfo? videoInfo;
      int preRealDurationMs;
      String? preLocalOcrMp4;

      if (useOcr) {
        final mediaKey = _mediaKey(itemToProcess);
        final cachedSrc = _preloadedSources[mediaKey];
        if (cachedSrc != null &&
            cachedSrc.isLocalFile &&
            File(cachedSrc.url).existsSync()) {
          preLocalOcrMp4 = cachedSrc.url;
          videoInfo = cachedSrc.videoInfo;
          preRealDurationMs = await HongguoLocalEngine.resolveEffectiveDurationMs(
            localFilePath: preLocalOcrMp4,
            vid: itemToProcess.vid,
            videoInfo: videoInfo,
          );
        } else if (_resolverEngine == 'hf') {
          String hfUrl =
              (cachedSrc != null &&
                  cachedSrc.isFresh &&
                  !cachedSrc.isLocalFile &&
                  cachedSrc.decryptionKey == null &&
                  cachedSrc.url.startsWith('http'))
              ? cachedSrc.url
              : '';
          var hfDurMs = cachedSrc?.videoInfo?.durationMs ?? 0;
          if (hfUrl.isEmpty) {
            final stream = await _resolver.resolveDecryptedStreamUrlFromHfApi(
              itemToProcess.vid,
            );
            hfUrl = stream.url;
            hfDurMs = stream.durationMs;
          }
          if (!shouldContinue() || hfUrl.isEmpty) return;
          tempMp4 = File(
            '${tempDir.path}/pre_ocr_hf_${itemToProcess.detail.seriesId}_${itemToProcess.episodeIndex}_$timestamp.mp4',
          );
          await MultiThreadDownloader.downloadFile(
            url: hfUrl,
            outputFile: tempMp4,
            headers: NetworkHeaderHelper.getHeadersForUrl(hfUrl),
            concurrency: 4,
          );
          if (!tempMp4.existsSync() || tempMp4.lengthSync() < 1024) return;
          preLocalOcrMp4 = tempMp4.path;
          preRealDurationMs = await HongguoLocalEngine.resolveEffectiveDurationMs(
            localFilePath: preLocalOcrMp4,
            vid: itemToProcess.vid,
            apiDurationRaw: hfDurMs > 0 ? hfDurMs : null,
          );
        } else {
          videoInfo = await _resolveVideoInfoByEngine(
            itemToProcess.vid,
            preferLowest: false,
          );
          if (!shouldContinue()) return;
          final streamUrl = videoInfo.realMainUrl;
          if (streamUrl.isEmpty) return;

          tempMp4 = File(
            '${tempDir.path}/pre_ocr_${itemToProcess.detail.seriesId}_${itemToProcess.episodeIndex}_$timestamp.mp4',
          );

          if (videoInfo.isDrmProtected) {
            final keyBytes = Uint8List.fromList(
              hex.decode(videoInfo.contentKeyHex),
            );
            final remote = HongguoRemoteVideo(url: streamUrl, contentKey: keyBytes);
            try {
              await remote.streamDecryptedToFile(tempMp4);
            } finally {
              remote.close();
            }
          } else {
            final headers = NetworkHeaderHelper.getHeadersForUrl(streamUrl);
            await MultiThreadDownloader.downloadFile(
              url: streamUrl,
              outputFile: tempMp4,
              headers: headers,
              concurrency: 4,
            );
          }

          if (!tempMp4.existsSync() || tempMp4.lengthSync() < 1024) return;
          preLocalOcrMp4 = tempMp4.path;
          preRealDurationMs = await HongguoLocalEngine.resolveEffectiveDurationMs(
            localFilePath: preLocalOcrMp4,
            vid: itemToProcess.vid,
            videoInfo: videoInfo,
          );
        }
      } else {
        if (_resolverEngine == 'hf') {
          final mediaKey = _mediaKey(itemToProcess);
          final cachedSrc = _preloadedSources[mediaKey];
          String hfUrl =
              (cachedSrc != null &&
                  cachedSrc.isFresh &&
                  !cachedSrc.isLocalFile &&
                  cachedSrc.decryptionKey == null &&
                  cachedSrc.url.startsWith('http'))
              ? cachedSrc.url
              : '';
          var hfDurMs = cachedSrc?.videoInfo?.durationMs ?? 0;
          if (hfUrl.isEmpty) {
            final stream = await _resolver.resolveDecryptedStreamUrlFromHfApi(
              itemToProcess.vid,
            );
            hfUrl = stream.url;
            hfDurMs = stream.durationMs;
          }
          if (!shouldContinue()) return;
          tempMp4 = File(
            '${tempDir.path}/pre_hf_${itemToProcess.detail.seriesId}_${itemToProcess.episodeIndex}_$timestamp.mp4',
          );
          await _extractAudioFromCleanHfUrl(
            hfUrl,
            outputAudioPath: tempAudio.path,
            fallbackTempMp4: tempMp4,
          );
          if (!shouldContinue()) return;
          preRealDurationMs = await HongguoLocalEngine.resolveEffectiveDurationMs(
            localFilePath: tempAudio.path,
            vid: itemToProcess.vid,
            apiDurationRaw: hfDurMs > 0 ? hfDurMs : null,
          );
        } else {
          videoInfo = await _resolveVideoInfoByEngine(
            itemToProcess.vid,
            preferLowest: true,
          );
          if (!shouldContinue()) return;
          final streamUrl = videoInfo.realMainUrl;
          if (streamUrl.isEmpty) return;

          tempMp4 = File(
            '${tempDir.path}/pre_${itemToProcess.detail.seriesId}_${itemToProcess.episodeIndex}_$timestamp.mp4',
          );

          if (videoInfo.isDrmProtected) {
            final keyBytes = Uint8List.fromList(
              hex.decode(videoInfo.contentKeyHex),
            );
            final remote = HongguoRemoteVideo(url: streamUrl, contentKey: keyBytes);
            try {
              await remote.streamDecryptedToFile(tempMp4);
            } finally {
              remote.close();
            }
          } else {
            final headers = NetworkHeaderHelper.getHeadersForUrl(streamUrl);
            await MultiThreadDownloader.downloadFile(
              url: streamUrl,
              outputFile: tempMp4,
              headers: headers,
              concurrency: 4,
            );
          }

          if (!tempMp4.existsSync() || tempMp4.lengthSync() < 1024) return;

          await AudioExtractor.extractAudio(
            videoPath: tempMp4.path,
            outputPath: tempAudio.path,
          );

          preRealDurationMs = await HongguoLocalEngine.resolveEffectiveDurationMs(
            localFilePath: tempAudio.path,
            vid: itemToProcess.vid,
            videoInfo: videoInfo,
          );

          try {
            if (tempMp4.existsSync()) await tempMp4.delete();
          } catch (_) {}
        }

        if (!tempAudio.existsSync() || tempAudio.lengthSync() < 1024) return;
      }

      if (!shouldContinue()) return;

      final pipelineInputPath = useOcr ? (preLocalOcrMp4 ?? '') : tempAudio.path;
      if (pipelineInputPath.isEmpty) return;

      final pipeline = SubtitlingPipeline(
        apiKeys: settings.geminiApiKeys,
        translationEngine: engine,
        stylePreset: 'Auto',
        customPrompt: settings.resolveHongguoPromptForSeries(
          itemToProcess.detail.seriesId,
        ),
        targetLanguage: 'vi-VN',
        geminiThreadCount: settings.geminiThreadCount,
        geminiBatchSize: settings.geminiBatchSize,
        useGeminiDirectAudio: useDirectAudio,
        useHongguoOcr: useOcr,
        useTinyAsrLocal: useTinyAsr,
        hongguoGenrePreset: settings.resolveHongguoGenrePresetForSeries(
          itemToProcess.detail.seriesId,
        ),
      );

      final doc = await pipeline.execute(
        videoPath: pipelineInputPath,
        totalDurationMs: preRealDurationMs,
        title: itemToProcess.detail.title,
        sourceLanguage: useOcr ? settings.hongguoOcrSourceLanguageCode : 'zh-CN',
        seriesId: itemToProcess.detail.seriesId,
        episodeIndex: itemToProcess.episodeIndex,
      );

      try {
        if (tempAudio.existsSync()) await tempAudio.delete();
        if (tempMp4 != null && tempMp4.existsSync()) await tempMp4.delete();
      } catch (_) {}

      if (doc.isEmpty || !shouldContinue()) return;

      String? appliedVoice;
      VoiceItem? preTtsVoice;
      bool preRanTtsBatch = false;
      if (_preTranslateMode == 'sub_and_tts') {
        final voice = _resolveSelectedHongguoVoice(settings);
        preTtsVoice = voice;
        appliedVoice = voice.displayName;
        await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);

        final unlinked = doc.items
            .where(
              (i) =>
                  (i.audioFilePath == null || i.audioFilePath!.isEmpty) &&
                  TtsGenerationManager.isPronounceable(i.translatedText),
            )
            .toList();

        if (unlinked.isNotEmpty) {
          preRanTtsBatch = true;
          await TtsGenerationManager().generateAll(
            document: doc,
            voice: voice,
            // Giới hạn luồng nền để không làm nghẽn mạng / event loop lúc người dùng đang xem & lướt
            threadCount: math.min(settings.ttsThreadCount, 8),
          );
          await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
        }
        await _calibratePlaybackSpeeds(doc);
      }

      _episodeDocuments[targetKey] = doc;
      if (preTtsVoice != null) {
        _scheduleBackgroundTtsRetry(
          docKey: targetKey,
          doc: doc,
          voice: preTtsVoice,
          forceRestart: preRanTtsBatch,
        );
      }

      final currentItem =
          (_currentIndex >= 0 && _currentIndex < _feedItems.length)
          ? _feedItems[_currentIndex]
          : null;
      final isCurrentlyWatching =
          currentItem != null && _getVideoDocKey(currentItem) == targetKey;
      final isSameActiveDrama =
          _isDramaEpisodeMode &&
          currentItem != null &&
          currentItem.detail.seriesId == itemToProcess.detail.seriesId;

      // Chỉ lưu vào Lịch sử nếu đang xem trọn bộ của chính bộ phim đó (với isPrefetch: true)
      // hoặc người dùng đã chuyển sang đúng tập này trong lúc đang dịch ngầm.
      // Ở tab Khám phá (!isDramaEpisodeMode), không lưu các phim kế tiếp chưa từng xem vào Lịch sử.
      if (isCurrentlyWatching || isSameActiveDrama) {
        try {
          await _saveFeedEpisodeToHistory(
            itemToProcess,
            doc,
            durationMs: preRealDurationMs,
            ttsVoice: appliedVoice,
            positionMs: isCurrentlyWatching ? _currentPos.inMilliseconds : null,
            isPrefetch: !isCurrentlyWatching,
          );
        } catch (_) {}
      }

      debugPrint(
        '[HongguoFeed] ✅ Đã dịch trước ngầm thành công tập ${itemToProcess.episodeIndex}!',
      );
    } catch (e) {
      debugPrint(
        '[HongguoFeed] Lỗi dịch trước tập ${targetItem.episodeIndex}: $e',
      );
    } finally {
      try {
        if (tempMp4 != null && tempMp4.existsSync()) await tempMp4.delete();
        if (tempAudio != null && tempAudio.existsSync()) {
          await tempAudio.delete();
        }
      } catch (_) {}
      if (runToken == _preTranslateToken) {
        _isPreTranslating = false;
        if (mounted) setState(() {});
      }
    }
  }

  Future<void> _saveFeedEpisodeToHistory(
    FeedDramaPageItem item,
    SubtitleDocument doc, {
    int durationMs = 0,
    String? ttsVoice,
    int? positionMs,
    bool isPrefetch = false,
  }) async {
    final seriesId = item.detail.seriesId.trim();
    if (seriesId.isEmpty || item.episodeIndex <= 0 || doc.isEmpty) return;
    final mediaKey = _mediaKey(item);
    final effectiveDurationMs = durationMs > 0
        ? durationMs
        : (_preloadedSources[mediaKey]?.videoInfo?.durationMs ??
              (_currentIndex >= 0 &&
                      _currentIndex < _feedItems.length &&
                      _mediaKey(_feedItems[_currentIndex]) == mediaKey
                  ? _currentDur.inMilliseconds
                  : 0));
    final historyRepo = await HistoryRepository.getInstance();
    await historyRepo.saveHistory(
      videoPath: _preloadedSources[mediaKey]?.url ?? item.vid,
      title: '${item.detail.title} - Tập ${item.episodeIndex}',
      document: doc,
      durationMs: effectiveDurationMs,
      lastPositionMs: (positionMs != null && positionMs > 0)
          ? positionMs
          : null,
      ttsVoice: ttsVoice,
      seriesId: seriesId,
      seriesCover: item.detail.cover,
      episodeIndex: item.episodeIndex,
      totalEpisodes: item.detail.totalEpisodes > 0
          ? item.detail.totalEpisodes
          : item.detail.episodes.length,
      isPrefetch: isPrefetch,
      isOnlineStream: true,
    );
    if (!isPrefetch) {
      _lastMarkedWatchedDocKey = _getVideoDocKey(item);
    }
  }

  Future<void> _persistFeedPlaybackPosition(
    FeedDramaPageItem item, {
    required int positionMs,
    int durationMs = 0,
    bool force = false,
    bool allowCreateForTrackedSeries = false,
  }) async {
    final seriesId = item.detail.seriesId.trim();
    if (seriesId.isEmpty || item.episodeIndex <= 0) return;
    final docKey = _getVideoDocKey(item);
    final now = DateTime.now();
    if (!force &&
        _lastMarkedWatchedDocKey == docKey &&
        (now.difference(_lastHistoryPositionSaveAt) <
                _historyPositionSaveInterval ||
            positionMs == _lastHistorySavedPositionMs)) {
      return;
    }

    _lastHistoryPositionSaveAt = now;
    _lastHistorySavedPositionMs = positionMs;
    _lastMarkedWatchedDocKey = docKey;

    try {
      final historyRepo = await HistoryRepository.getInstance();
      final updated = positionMs > 0
          ? await historyRepo.updateSeriesPlaybackPosition(
              seriesId: seriesId,
              episodeIndex: item.episodeIndex,
              positionMs: positionMs,
              durationMs: durationMs > 0 ? durationMs : null,
              seriesTitle: item.detail.title,
            )
          : await historyRepo.markSeriesEpisodeWatched(
              seriesId: seriesId,
              episodeIndex: item.episodeIndex,
              seriesTitle: item.detail.title,
            );
      _scheduleAutoDeleteWatchedEpisodes(item);

      if (!updated) {
        final memDoc = _episodeDocuments[docKey];
        // Chỉ lưu lịch sử khi tập đã có Vietsub; không lưu tập xem thử chưa sub.
        if (memDoc != null && memDoc.isNotEmpty) {
          await _saveFeedEpisodeToHistory(
            item,
            memDoc,
            durationMs: durationMs,
            positionMs: positionMs,
            isPrefetch: false,
          );
        }
      }
    } catch (e) {
      debugPrint('[HongguoFeed] Lỗi cập nhật tiến độ lịch sử: $e');
    }
  }

  void _flushCurrentFeedPlaybackPosition({bool force = true}) {
    if (_pendingInitialSeekMs != null && _pendingInitialSeekMs! > 0) return;
    if (_currentIndex < 0 || _currentIndex >= _feedItems.length) return;
    final item = _feedItems[_currentIndex];
    final posMs =
        _activeController?.value.position.inMilliseconds ??
        _currentPos.inMilliseconds;
    final durMs =
        _activeController?.value.duration.inMilliseconds ??
        _currentDur.inMilliseconds;
    final docKey = _getVideoDocKey(item);
    HongguoCloudAccountService.instance.scheduleProgressUpload(
      HongguoCloudProgress(
        seriesId: item.detail.seriesId,
        title: item.detail.title,
        cover: item.detail.cover,
        episodeId: item.vid,
        episodeIndex: item.episodeIndex,
        positionMs: posMs,
        durationMs: durMs,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
      episodeCount: math.max(
        item.detail.totalEpisodes,
        item.detail.episodes.length,
      ),
    );
    if (posMs >= 1000 ||
        _lastMarkedWatchedDocKey == docKey ||
        _episodeDocuments.containsKey(docKey) ||
        _isDramaEpisodeMode) {
      unawaited(
        _persistFeedPlaybackPosition(
          item,
          positionMs: posMs,
          durationMs: durMs,
          force: force,
          allowCreateForTrackedSeries: true,
        ),
      );
    }
  }

  void _setActiveVolumeIfNeeded(double targetNormalized) {
    final ctrl = _activeController;
    if (ctrl == null || ctrl.isDisposed) return;
    final clamped = targetNormalized.clamp(0.0, 1.0);
    final applied = ctrl.lastAppliedVolume;
    if (applied != null && (applied - clamped).abs() < 0.005) return;
    unawaited(ctrl.setVolume(clamped));
  }

  /// Tự động nạp phụ đề từ Lịch sử nếu tập này đã từng được dịch trước đó
  Future<void> _checkHistoryForEpisode(int index) async {
    if (index < 0 || index >= _feedItems.length) return;
    final item = _feedItems[index];
    final epIdx = item.episodeIndex;
    final seriesId = item.detail.seriesId;
    final docKey = _getVideoDocKey(item);
    final mediaKey = _mediaKey(item);

    if (_episodeDocuments.containsKey(docKey)) {
      final doc = _episodeDocuments[docKey]!;
      final hasTts = doc.items.any(
        (i) => i.audioFilePath != null && i.audioFilePath!.isNotEmpty,
      );
      if (_isCurrentMedia(index, mediaKey)) {
        if (_isTtsActive && hasTts) {
          _setActiveVolumeIfNeeded(_settings?.originalVideoVolume ?? 0.25);
          if (!identical(_ttsScheduler?.currentDocument, doc)) {
            _ttsScheduler?.setDocument(doc);
            unawaited(_ttsScheduler?.warmUp(_currentPos.inMilliseconds));
          }
        } else {
          _ttsScheduler?.setDocument(null);
          _setActiveVolumeIfNeeded(1.0);
        }
        if (mounted) setState(() {});
      }
      if (_isTtsActive && hasTts) {
        _scheduleBackgroundTtsRetry(
          docKey: docKey,
          doc: doc,
          voice: _resolveSelectedHongguoVoice(_settings),
        );
      }
      return;
    }

    try {
      final historyRepo = await HistoryRepository.getInstance();
      final items = historyRepo.getHistory();
      HistoryItem? matchItem;
      for (final h in items) {
        if (h.seriesId == seriesId && h.episodeIndex == epIdx) {
          matchItem = h;
          break;
        }
      }

      if (matchItem != null) {
        final doc = await historyRepo.loadSubtitleDocument(matchItem);
        if (doc != null && doc.isNotEmpty && mounted) {
          _episodeDocuments[docKey] = doc;
          final voice = _resolveSelectedHongguoVoice(_settings);
          await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
          await _calibratePlaybackSpeeds(doc);

          final hasTts = doc.items.any(
            (i) => i.audioFilePath != null && i.audioFilePath!.isNotEmpty,
          );
          if (_isCurrentMedia(index, mediaKey)) {
            if (_isTtsActive && hasTts) {
              _setActiveVolumeIfNeeded(_settings?.originalVideoVolume ?? 0.25);
              if (!identical(_ttsScheduler?.currentDocument, doc)) {
                _ttsScheduler?.setDocument(doc);
                unawaited(_ttsScheduler?.warmUp(_currentPos.inMilliseconds));
              }
            } else {
              _ttsScheduler?.setDocument(null);
              _setActiveVolumeIfNeeded(1.0);
            }
            if (mounted) setState(() {});
          }
          if (_isTtsActive &&
              (hasTts || (matchItem.ttsVoice?.trim().isNotEmpty ?? false))) {
            _scheduleBackgroundTtsRetry(
              docKey: docKey,
              doc: doc,
              voice: voice,
            );
          }
        }
      } else {
        // Tập này chưa hề dịch -> Đảm bảo tắt hẳn TTS và volume 100% (không setState thừa)
        if (_isCurrentMedia(index, mediaKey)) {
          _ttsScheduler?.setDocument(null);
          _setActiveVolumeIfNeeded(1.0);
        }
      }
    } catch (e) {
      debugPrint('[HongguoFeedScreen] _checkHistoryForEpisode lỗi: $e');
    }
  }

  /// Khớp tốc độ nói của từng câu âm thanh TTS vào khoảng thời gian phụ đề (không gọi existsSync trên UI thread)
  Future<void> _calibratePlaybackSpeeds(SubtitleDocument doc) async {
    for (final item in doc.items) {
      final path = item.audioFilePath;
      if (path == null || path.isEmpty) continue;
      if (item.audioDurationMs <= 0) {
        final file = File(path);
        if (!await file.exists()) continue;
        final val = await AudioFileValidator.validate(file);
        if (val.isValid && val.durationMs > 0) {
          item.audioDurationMs = val.durationMs;
        }
      }
      if (item.audioDurationMs > 0) {
        item.playbackSpeed = TtsAudioScheduler.calculatePlaybackSpeed(
          audioDurationMs: item.audioDurationMs,
          subtitleDurationMs: item.endMs - item.startMs,
        );
      }
    }
  }

  Future<void> _openSubtitleControlSheet() async {
    final settings = _settings ?? await SettingsRepository.getInstance();
    _settings = settings;
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => SubtitleControlSheet(
        settings: settings,
        onChanged: () => setState(() {}),
        onEditPositionOnVideo: () {
          setState(() {
            _isEditingSubtitlePosition = true;
          });
        },
        isRetranslating: _isTranslatingCurrent,
        onRetranslateSubOnly: () {
          _translateCurrentEpisode(
            enableTts: false,
            forceEnableSubtitles: true,
            forceRetranslate: true,
          );
        },
        onRetranslateWithDubbing: () {
          _translateCurrentEpisode(
            enableTts: true,
            forceEnableSubtitles: true,
            forceRetranslate: true,
          );
        },
      ),
    );
  }

  Future<void> _openDualVolumeSheet() async {
    final settings = _settings ?? await SettingsRepository.getInstance();
    _settings = settings;
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => DualVolumeSheet(
        originalVolume: settings.originalVideoVolume,
        aiVolume: settings.ttsVolume,
        voicePitch: settings.ttsVoicePitch,
        voiceWarmth: settings.ttsVoiceWarmth,
        voiceBrightness: settings.ttsVoiceBrightness,
        ttsSyncOffsetMs: settings.ttsSyncOffsetMs,
        onOriginalVolumeChanged: (val) {
          settings.originalVideoVolume = val;
          if (_isTtsActive) {
            _activeController?.setVolume(val);
          }
          setState(() {});
        },
        onAiVolumeChanged: (val) {
          settings.ttsVolume = val;
          _ttsScheduler?.setVolume(val);
          setState(() {});
        },
        onVoiceToneChanged:
            ({required pitch, required warmth, required brightness}) {
              settings.ttsVoicePitch = pitch;
              settings.ttsVoiceWarmth = warmth;
              settings.ttsVoiceBrightness = brightness;
              unawaited(
                _ttsScheduler?.setVoiceTone(
                  pitch: pitch,
                  warmth: warmth,
                  brightness: brightness,
                ),
              );
            },
        onTtsSyncOffsetChanged: (offsetMs) async {
          settings.ttsSyncOffsetMs = offsetMs;
          await _ttsScheduler?.setSyncOffsetMs(offsetMs);
          if (mounted) setState(() {});
        },
      ),
    );
  }

  /// Bắt đầu phát âm thanh lồng tiếng AI đồng bộ với video
  Future<void> _startTtsPlayback(SubtitleDocument doc) async {
    final pitch = _settings?.ttsVoicePitch ?? 1.0;
    final warmth = _settings?.ttsVoiceWarmth ?? 0.0;
    final brightness = _settings?.ttsVoiceBrightness ?? 0.0;
    final syncOffsetMs = _settings?.ttsSyncOffsetMs ?? 0;
    final hadExistingScheduler = _ttsScheduler != null;
    final wasTtsActive = _isTtsActive;
    _ttsScheduler ??= TtsAudioScheduler.withTone(
      doc,
      pitch: pitch,
      warmth: warmth,
      brightness: brightness,
      syncOffsetMs: syncOffsetMs,
    );
    _ttsScheduler!.setDocument(doc);
    if (hadExistingScheduler && !wasTtsActive) {
      await _ttsScheduler!.recoverBackends(forceRebuild: true);
    }
    await _ttsScheduler!.setSyncOffsetMs(syncOffsetMs);
    await _ttsScheduler!.setVoiceTone(
      pitch: pitch,
      warmth: warmth,
      brightness: brightness,
    );
    await _ttsScheduler!.setVolume(_settings?.ttsVolume ?? 1.0);
    await _ttsScheduler!.setEnabled(true);
    _isTtsActive = true;
    // Tự động giảm âm lượng video gốc khi có giọng đọc tiếng Việt
    await _activeController?.setVolume(_settings?.originalVideoVolume ?? 0.25);
    await _ttsScheduler!.warmUp(_currentPos.inMilliseconds);
    if (mounted) setState(() {});
  }

  /// Dừng phát âm thanh lồng tiếng AI và phục hồi âm lượng video gốc
  Future<void> _stopTtsPlayback() async {
    _isTtsActive = false;
    final scheduler = _ttsScheduler;
    await Future.wait(<Future<void>>[
      if (_activeController != null) _activeController!.setVolume(1.0),
      if (scheduler != null) scheduler.setEnabled(false),
    ]);
    if (mounted) setState(() {});
  }

  /// Chuyển đổi trạng thái Lồng tiếng AI
  Future<void> _toggleTts() async {
    if (_currentIndex < 0 || _currentIndex >= _feedItems.length) return;
    final currentItem = _feedItems[_currentIndex];
    final docKey = _getVideoDocKey(currentItem);
    final doc = _episodeDocuments[docKey];
    final hasTts =
        doc != null &&
        doc.items.any(
          (i) => i.audioFilePath != null && i.audioFilePath!.isNotEmpty,
        );

    if (_isTtsActive && hasTts) {
      await _stopTtsPlayback();
    } else {
      if (doc != null) {
        await _ensureTtsAndPlay(doc, currentItem);
      } else {
        await _translateCurrentEpisode(enableTts: true);
      }
    }
  }

  /// Đảm bảo tất cả câu đã được tạo giọng đọc AI trước khi phát
  Future<void> _ensureTtsAndPlay(
    SubtitleDocument doc,
    FeedDramaPageItem item,
  ) async {
    final settings = _settings ?? await SettingsRepository.getInstance();
    final voice = _resolveSelectedHongguoVoice(settings);

    await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
    final unlinked = doc.items
        .where(
          (i) =>
              (i.audioFilePath == null || i.audioFilePath!.isEmpty) &&
              TtsGenerationManager.isPronounceable(i.translatedText),
        )
        .toList();

    if (unlinked.isNotEmpty) {
      setState(() {
        _isTranslatingCurrent = true;
        _translatingWithTts = true;
        _translationProgress = 0.85;
        _translationStatus = 'Đang lồng tiếng AI (${voice.displayName})...';
      });
      try {
        await TtsGenerationManager().generateAll(
          document: doc,
          voice: voice,
          threadCount: settings.ttsThreadCount,
        );
        await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
        await _calibratePlaybackSpeeds(doc);
      } finally {
        if (mounted) {
          setState(() {
            _isTranslatingCurrent = false;
            _translatingWithTts = false;
          });
        }
      }
    } else {
      await _calibratePlaybackSpeeds(doc);
    }

    final docKey = _getVideoDocKey(item);
    if (_currentIndex >= 0 &&
        _currentIndex < _feedItems.length &&
        _getVideoDocKey(_feedItems[_currentIndex]) == docKey) {
      await _startTtsPlayback(doc);
      _showSubtitles = true;
      unawaited(
        _saveFeedEpisodeToHistory(
          item,
          doc,
          ttsVoice: voice.displayName,
          positionMs: _currentPos.inMilliseconds,
          isPrefetch: false,
        ),
      );
      if (mounted) setState(() {});
    }
    _scheduleBackgroundTtsRetry(
      docKey: docKey,
      doc: doc,
      voice: voice,
      forceRestart: unlinked.isNotEmpty,
    );
  }

  /// Thực thi toàn bộ quy trình Vietsub / Lồng tiếng cho tập hiện tại:
  /// - OCR Hồng Quả (PP-OCRv6 Tiny / PP-OCRv4 Mobile) -> Gemini dịch song ngữ
  /// - Hoặc Gemini Nghe thẳng âm thanh / CapCut STT -> Gemini/CapCut dịch song ngữ
  /// - Tạo TTS nếu người dùng chọn Lồng tiếng
  /// - Lưu vào Lịch sử với tag `isOnlineStream: true` (chỉ lưu khi người dùng bấm dịch)
  Future<void> _translateCurrentEpisode({
    required bool enableTts,
    bool forceEnableSubtitles = false,
    bool forceRetranslate = false,
  }) async {
    if (_currentIndex < 0 || _currentIndex >= _feedItems.length) return;
    final item = _feedItems[_currentIndex];
    final epIdx = item.episodeIndex;
    final seriesId = item.detail.seriesId;
    final docKey = _getVideoDocKey(item);
    final previousDoc = _episodeDocuments[docKey];

    if (forceRetranslate) {
      if (_isTranslatingCurrent) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Đang dịch tập hiện tại, vui lòng chờ...'),
              duration: Duration(seconds: 2),
            ),
          );
        }
        return;
      }
      _ttsRetryCoordinator.cancelForEpisode(docKey);
    }

    // 1. Kiểm tra trong bộ nhớ RAM (bỏ qua khi người dùng yêu cầu Sub lại)
    if (!forceRetranslate && _episodeDocuments.containsKey(docKey)) {
      final doc = _episodeDocuments[docKey]!;
      if (enableTts) {
        await _ensureTtsAndPlay(doc, item);
      } else {
        final nextShow = forceEnableSubtitles ? true : !_showSubtitles;
        setState(() {
          _showSubtitles = nextShow;
        });
        if (nextShow) {
          unawaited(
            _saveFeedEpisodeToHistory(
              item,
              doc,
              positionMs: _currentPos.inMilliseconds,
              isPrefetch: false,
            ),
          );
        }
      }
      return;
    }

    // 2. Kiểm tra trong Lịch sử (HistoryRepository - bỏ qua khi Sub lại)
    if (!forceRetranslate) {
      try {
        final historyRepo = await HistoryRepository.getInstance();
        final items = historyRepo.getHistory();
        HistoryItem? matchItem;
        for (final h in items) {
          if (h.seriesId == seriesId && h.extractedEpisodeIndex == epIdx) {
            matchItem = h;
            break;
          }
        }

        if (matchItem != null) {
          final loadedDoc = await historyRepo.loadSubtitleDocument(matchItem);
          if (loadedDoc != null && loadedDoc.isNotEmpty) {
            _episodeDocuments[docKey] = loadedDoc;
            final voiceType =
                _settings?.hongguoSelectedTtsVoice ??
                VoicePresets.defaultVoice.voiceType;
            await TtsCacheHelper.linkAudioFiles(loadedDoc, voiceType);
            await _calibratePlaybackSpeeds(loadedDoc);
            if (enableTts) {
              await _ensureTtsAndPlay(loadedDoc, item);
            } else {
              setState(() {
                _showSubtitles = true;
              });
              unawaited(
                _persistFeedPlaybackPosition(
                  item,
                  positionMs: _currentPos.inMilliseconds,
                  durationMs: _currentDur.inMilliseconds,
                  force: true,
                ),
              );
            }
            return;
          }
        }
      } catch (e) {
        debugPrint('[HongguoFeed] Lỗi kiểm tra lịch sử: $e');
      }
    }

    // 3. Nếu chưa có phụ đề: Tải video/audio tùy theo chế độ OCR hoặc Audio STT
    if (_isTranslatingCurrent) return;

    final settings = _settings ?? await SettingsRepository.getInstance();
    final engine = settings.resolveHongguoTranslationEngine();
    final useOcr = Platform.isIOS && settings.shouldUseHongguoOcr(engine);
    final useTinyAsr =
        !useOcr && Platform.isIOS && settings.shouldUseHongguoTinyAsr(engine);
    final useDirectAudio =
        !useOcr &&
        !useTinyAsr &&
        settings.shouldUseHongguoGeminiDirectAudio(engine);

    setState(() {
      _isTranslatingCurrent = true;
      _translatingWithTts = enableTts;
      _translationProgress = 0.05;
      _translationStatus = useOcr
          ? 'Đang chuẩn bị video để quét OCR...'
          : (_resolverEngine == 'hf'
                ? 'Đang lấy luồng âm thanh trực tiếp từ HF...'
                : 'Đang phân giải luồng 360p...');
    });

    File? tempMp4;
    File? tempAudio;
    HongguoVideoInfo? videoInfo;
    int hfDurationMs = 0;

    try {
      final tempDir = await getTemporaryDirectory();
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      tempAudio = File(
        '${tempDir.path}/feed_audio_${seriesId}_${epIdx}_$timestamp.m4a',
      );
      var pipelineInputPath = '';

      if (useOcr) {
        final mediaKey = _mediaKey(item);
        final activeSrc = _preloadedSources[mediaKey];
        if (activeSrc != null &&
            activeSrc.isLocalFile &&
            File(activeSrc.url).existsSync()) {
          pipelineInputPath = activeSrc.url;
          videoInfo = activeSrc.videoInfo;
        } else if (_resolverEngine == 'hf') {
          String hfUrl =
              (activeSrc != null &&
                  activeSrc.isFresh &&
                  !activeSrc.isLocalFile &&
                  activeSrc.decryptionKey == null &&
                  activeSrc.url.startsWith('http'))
              ? activeSrc.url
              : '';
          if (hfUrl.isEmpty) {
            final hfStream = await _resolver.resolveDecryptedStreamUrlFromHfApi(
              item.vid,
            );
            hfUrl = hfStream.url;
            hfDurationMs = hfStream.durationMs;
          }
          if (hfUrl.isEmpty) {
            throw StateError('Không thể lấy URL video để quét OCR');
          }
          tempMp4 = File(
            '${tempDir.path}/feed_ocr_hf_${seriesId}_${epIdx}_$timestamp.mp4',
          );
          await MultiThreadDownloader.downloadFile(
            url: hfUrl,
            outputFile: tempMp4,
            headers: NetworkHeaderHelper.getHeadersForUrl(hfUrl),
            concurrency: 4,
            progressCallback: (p, msg) {
              if (!mounted) return;
              setState(() {
                _translationProgress = (0.10 + p * 0.18).clamp(0.10, 0.28);
                _translationStatus =
                    'Đang tải video quét OCR: ${(p * 100).toInt()}%';
              });
            },
          );
          if (!tempMp4.existsSync() || tempMp4.lengthSync() < 1024) {
            throw StateError('Tải video tạm để OCR không thành công');
          }
          pipelineInputPath = tempMp4.path;
        } else {
          videoInfo = await _resolveVideoInfoByEngine(
            item.vid,
            preferLowest: false,
          );
          final streamUrl = videoInfo.realMainUrl;
          if (streamUrl.isEmpty) {
            throw StateError('Không thể lấy URL video để quét OCR');
          }
          tempMp4 = File(
            '${tempDir.path}/feed_ocr_${seriesId}_${epIdx}_$timestamp.mp4',
          );
          if (videoInfo.isDrmProtected) {
            final keyBytes = Uint8List.fromList(
              hex.decode(videoInfo.contentKeyHex),
            );
            final remote = HongguoRemoteVideo(url: streamUrl, contentKey: keyBytes);
            try {
              await remote.streamDecryptedToFile(
                tempMp4,
                onProgress: (p) {
                  if (!mounted) return;
                  setState(() {
                    _translationProgress = (0.10 + p * 0.18).clamp(0.10, 0.28);
                    _translationStatus =
                        'Đang tải video quét OCR: ${(p * 100).toInt()}%';
                  });
                },
              );
            } finally {
              remote.close();
            }
          } else {
            final headers = NetworkHeaderHelper.getHeadersForUrl(streamUrl);
            await MultiThreadDownloader.downloadFile(
              url: streamUrl,
              outputFile: tempMp4,
              headers: headers,
              concurrency: 4,
              progressCallback: (p, msg) {
                if (!mounted) return;
                setState(() {
                  _translationProgress = (0.10 + p * 0.18).clamp(0.10, 0.28);
                  _translationStatus =
                      'Đang tải video quét OCR: ${(p * 100).toInt()}%';
                });
              },
            );
          }
          if (!tempMp4.existsSync() || tempMp4.lengthSync() < 1024) {
            throw StateError('Tải video tạm để OCR không thành công');
          }
          pipelineInputPath = tempMp4.path;
        }
      } else {
      if (_resolverEngine == 'hf') {
        final mediaKey = _mediaKey(item);
        final activeSrc = _preloadedSources[mediaKey];
        String hfUrl =
            (activeSrc != null &&
                activeSrc.isFresh &&
                !activeSrc.isLocalFile &&
                activeSrc.decryptionKey == null &&
                activeSrc.url.startsWith('http'))
            ? activeSrc.url
            : '';
        if (hfUrl.isEmpty) {
          final hfStream = await _resolver.resolveDecryptedStreamUrlFromHfApi(
            item.vid,
          );
          hfUrl = hfStream.url;
          hfDurationMs = hfStream.durationMs;
        }
        if (!mounted) return;
        setState(() {
          _translationProgress = 0.22;
          _translationStatus = 'Đang tách âm thanh trực tiếp từ stream HF...';
        });
        tempMp4 = File(
          '${tempDir.path}/feed_hf_${seriesId}_${epIdx}_$timestamp.mp4',
        );
        await _extractAudioFromCleanHfUrl(
          hfUrl,
          outputAudioPath: tempAudio.path,
          fallbackTempMp4: tempMp4,
          onProgress: (p) {
            if (!mounted) return;
            setState(() {
              _translationProgress = (0.10 + p * 0.15).clamp(0.10, 0.25);
              _translationStatus =
                  'Đang tải luồng sạch HF: ${(p * 100).toInt()}%';
            });
          },
        );
      } else {
        // Bước A: Lấy URL luồng 360p theo đúng chế độ Local / HF+Local
        videoInfo = await _resolveVideoInfoByEngine(
          item.vid,
          preferLowest: true,
        );
        final streamUrl = videoInfo.realMainUrl;
        if (streamUrl.isEmpty) {
          throw StateError('Không thể lấy URL luồng 360p');
        }

        if (!mounted) return;
        setState(() {
          _translationProgress = 0.10;
          _translationStatus = 'Đang tải nhanh 1.28MB...';
        });

        // Bước B: Tải 1.28MB vào file tạm
        tempMp4 = File(
          '${tempDir.path}/feed_360p_${seriesId}_${epIdx}_$timestamp.mp4',
        );

        if (videoInfo.isDrmProtected) {
          final keyBytes = Uint8List.fromList(
            hex.decode(videoInfo.contentKeyHex),
          );
          final remote = HongguoRemoteVideo(url: streamUrl, contentKey: keyBytes);
          try {
            await remote.streamDecryptedToFile(
              tempMp4,
              onProgress: (p) {
                if (!mounted) return;
                setState(() {
                  _translationProgress = (0.10 + p * 0.15).clamp(0.10, 0.25);
                  _translationStatus =
                      'Đang tải & giải mã stream: ${(p * 100).toInt()}%';
                });
              },
            );
          } finally {
            remote.close();
          }
        } else {
          final headers = NetworkHeaderHelper.getHeadersForUrl(streamUrl);
          await MultiThreadDownloader.downloadFile(
            url: streamUrl,
            outputFile: tempMp4,
            headers: headers,
            concurrency: 4,
            progressCallback: (p, msg) {
              if (!mounted) return;
              setState(() {
                _translationProgress = (0.10 + p * 0.15).clamp(0.10, 0.25);
                _translationStatus = 'Đang tải luồng: ${(p * 100).toInt()}%';
              });
            },
          );
        }

        if (!tempMp4.existsSync() || tempMp4.lengthSync() < 1024) {
          throw StateError('Tải tệp video tạm không thành công');
        }

        if (!mounted) return;
        setState(() {
          _translationProgress = 0.28;
          _translationStatus = 'Đang trích xuất audio ~0.1s...';
        });

        // Bước C: Bóc tách audio
        await AudioExtractor.extractAudio(
          videoPath: tempMp4.path,
          outputPath: tempAudio.path,
        );

        try {
          if (tempMp4.existsSync()) {
            await tempMp4.delete();
            tempMp4 = null;
          }
        } catch (_) {}
      }

        final audioPath =
            (tempAudio.existsSync() && tempAudio.lengthSync() > 1024)
            ? tempAudio.path
            : '';
        if (audioPath.isEmpty) {
          throw StateError('Bóc tách âm thanh thất bại');
        }
        pipelineInputPath = audioPath;
      }

      if (!mounted) return;
      setState(() {
        _translationProgress = 0.32;
        _translationStatus = useOcr
            ? 'Đang quét OCR phụ đề cứng...'
            : (useTinyAsr
                  ? 'TinyASR Local đang nghe offline...'
                  : (useDirectAudio
                        ? 'Gemini đang nghe & dịch trực tiếp...'
                        : 'CapCut đang nhận diện giọng nói...'));
      });

      // Bước D: Chạy SubtitlingPipeline
      final pipeline = SubtitlingPipeline(
        apiKeys: settings.geminiApiKeys,
        translationEngine: engine,
        stylePreset: 'Auto',
        customPrompt: settings.resolveHongguoPromptForSeries(seriesId),
        targetLanguage: 'vi-VN',
        geminiThreadCount: settings.geminiThreadCount,
        geminiBatchSize: settings.geminiBatchSize,
        useGeminiDirectAudio: useDirectAudio,
        useHongguoOcr: useOcr,
        useTinyAsrLocal: useTinyAsr,
        hongguoGenrePreset: settings.resolveHongguoGenrePresetForSeries(
          seriesId,
        ),
      );

      final sub = pipeline.progressStream.listen((prog) {
        if (!mounted) return;
        setState(() {
          _translationProgress = (0.32 + prog.progress * 0.50).clamp(
            0.32,
            0.82,
          );
          _translationStatus = prog.message.isNotEmpty
              ? prog.message
              : 'Đang xử lý phụ đề...';
        });
      });

      final manualRealDurationMs =
          await HongguoLocalEngine.resolveEffectiveDurationMs(
            localFilePath: pipelineInputPath,
            vid: item.vid,
            videoInfo: videoInfo,
            apiDurationRaw: hfDurationMs > 0 ? hfDurationMs : null,
            playerDurationMs: _currentDur.inMilliseconds,
          );

      final doc = await pipeline.execute(
        videoPath: pipelineInputPath,
        totalDurationMs: manualRealDurationMs,
        sourceLanguage: useOcr ? settings.hongguoOcrSourceLanguageCode : 'zh-CN',
        seriesId: seriesId,
        episodeIndex: epIdx,
      );
      await sub.cancel();

      // XÓA FILE TẠM SAU KHI DỊCH XONG
      try {
        if (tempAudio.existsSync()) {
          await tempAudio.delete();
          tempAudio = null;
        }
        if (tempMp4 != null && tempMp4.existsSync()) {
          await tempMp4.delete();
          tempMp4 = null;
        }
      } catch (_) {}

      if (doc.isEmpty) {
        throw StateError('Không tìm thấy phụ đề');
      }

      // Khi Sub lại thành công: dọn cache TTS của bản phụ đề cũ trước khi gắn bản mới.
      if (forceRetranslate && previousDoc != null) {
        if (_ttsScheduler != null &&
            identical(_ttsScheduler!.currentDocument, previousDoc)) {
          await _stopTtsPlayback();
        }
        await TtsCacheHelper.deleteDocCache(previousDoc);
      }
      if (forceRetranslate && !enableTts && _isTtsActive) {
        final currentItem =
            (_currentIndex >= 0 && _currentIndex < _feedItems.length)
            ? _feedItems[_currentIndex]
            : null;
        if (currentItem != null && _getVideoDocKey(currentItem) == docKey) {
          await _stopTtsPlayback();
        }
      }

      // Bước E: Nếu người dùng yêu cầu Lồng tiếng
      String? appliedVoice;
      VoiceItem? manualTtsVoice;
      bool manualRanTtsBatch = false;
      if (enableTts) {
        final voice = _resolveSelectedHongguoVoice(settings);
        manualTtsVoice = voice;
        appliedVoice = voice.displayName;

        await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
        final unlinked = doc.items
            .where(
              (i) =>
                  (i.audioFilePath == null || i.audioFilePath!.isEmpty) &&
                  TtsGenerationManager.isPronounceable(i.translatedText),
            )
            .toList();

        if (unlinked.isNotEmpty) {
          manualRanTtsBatch = true;
          if (mounted) {
            setState(() {
              _translationProgress = 0.85;
              _translationStatus =
                  'Đang lồng tiếng AI (${voice.displayName})...';
            });
          }
          await TtsGenerationManager().generateAll(
            document: doc,
            voice: voice,
            threadCount: settings.ttsThreadCount,
          );
          await TtsCacheHelper.linkAudioFiles(doc, voice.voiceType);
        }
        await _calibratePlaybackSpeeds(doc);
      }

      _episodeDocuments[docKey] = doc;

      // Bước F: LƯU LỊCH SỬ XEM (Có cờ isOnlineStream: true)
      // Chỉ khi bấm Vietsub / Lồng tiếng mới lưu vào lịch sử, tag rõ ràng [Lướt Online]
      try {
        final currentItem =
            (_currentIndex >= 0 && _currentIndex < _feedItems.length)
            ? _feedItems[_currentIndex]
            : null;
        final isStillCurrent =
            currentItem != null && _getVideoDocKey(currentItem) == docKey;
        await _saveFeedEpisodeToHistory(
          item,
          doc,
          durationMs: manualRealDurationMs,
          ttsVoice: appliedVoice,
          positionMs: isStillCurrent ? _currentPos.inMilliseconds : null,
          isPrefetch: !isStillCurrent,
        );
      } catch (e) {
        debugPrint('[HongguoFeed] Lỗi lưu lịch sử: $e');
      }

      if (!mounted) return;

      // Chỉ kích hoạt phát nếu người dùng VẪN ĐANG Ở ĐÚNG TẬP NÀY
      if (_currentIndex >= 0 &&
          _currentIndex < _feedItems.length &&
          _getVideoDocKey(_feedItems[_currentIndex]) == docKey) {
        if (enableTts) {
          await _startTtsPlayback(doc);
          _showSubtitles = true;
        } else {
          _showSubtitles = true;
        }

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                forceRetranslate
                    ? (enableTts
                          ? 'Đã sub lại & lồng tiếng tập $epIdx!'
                          : 'Đã sub lại tập $epIdx!')
                    : (enableTts
                          ? 'Đã tạo lồng tiếng & Vietsub tập $epIdx!'
                          : 'Đã tạo Vietsub tập $epIdx!'),
              ),
              backgroundColor: AppTheme.primaryEmerald,
              duration: const Duration(seconds: 2),
            ),
          );
        }
      }
      if (manualTtsVoice != null) {
        _scheduleBackgroundTtsRetry(
          docKey: docKey,
          doc: doc,
          voice: manualTtsVoice,
          forceRestart: manualRanTtsBatch,
        );
      }
    } catch (e) {
      debugPrint('[HongguoFeed] Lỗi dịch tập: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Lỗi tạo phụ đề: $e'),
            backgroundColor: Colors.redAccent,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    } finally {
      // Đảm bảo dọn dẹp file tạm nếu có lỗi
      try {
        if (tempMp4 != null && tempMp4.existsSync()) {
          await tempMp4.delete();
        }
        if (tempAudio != null && tempAudio.existsSync()) {
          await tempAudio.delete();
        }
      } catch (_) {}

      if (mounted) {
        setState(() {
          _isTranslatingCurrent = false;
          _translatingWithTts = false;
        });
      }
    }
  }

  /// Tách track audio trực tiếp qua HTTP Range từ link MP4 sạch trên HF (không tải full file);
  /// chỉ tải tạm khi MediaExtractor trên thiết bị không mở trực tiếp URL HTTP được.
  Future<void> _extractAudioFromCleanHfUrl(
    String cleanMp4Url, {
    required String outputAudioPath,
    required File fallbackTempMp4,
    void Function(double progress)? onProgress,
  }) async {
    try {
      await AudioExtractor.extractAudio(
        videoPath: cleanMp4Url,
        outputPath: outputAudioPath,
      );
      final out = File(outputAudioPath);
      if (out.existsSync() && out.lengthSync() > 1024) {
        return;
      }
    } catch (e) {
      debugPrint(
        '[HongguoFeed] Direct HTTP extractAudio failed ($e), fallback temp download...',
      );
    }

    await MultiThreadDownloader.downloadFile(
      url: cleanMp4Url,
      outputFile: fallbackTempMp4,
      headers: const <String, String>{},
      concurrency: 4,
      progressCallback: (p, _) => onProgress?.call(p),
    );
    if (!fallbackTempMp4.existsSync() || fallbackTempMp4.lengthSync() < 1024) {
      throw StateError('Tải luồng sạch HF không thành công');
    }
    await AudioExtractor.extractAudio(
      videoPath: fallbackTempMp4.path,
      outputPath: outputAudioPath,
    );
    try {
      if (fallbackTempMp4.existsSync()) {
        await fallbackTempMp4.delete();
      }
    } catch (_) {}
  }
}

/// Callback khi chọn tập phim từ Bottom Sheet, kèm theo chi tiết đầy đủ của phim
typedef OnEpisodeSelectedCallback = void Function(
  int episodeIndex,
  HongguoDramaDetail fullDetail,
);
typedef OnTagSelectedCallback = void Function(String tag);

/// Bottom Sheet chọn tập chuẩn ByteDance (Frame 15 Style)
class _ByteDanceEpisodePickerSheet extends StatefulWidget {
  final HongguoDramaDetail detail;
  final int currentEpisode;
  final bool isTranslationEnabled;
  final OnEpisodeSelectedCallback onSelectEpisode;
  final OnTagSelectedCallback? onSelectTag;

  const _ByteDanceEpisodePickerSheet({
    required this.detail,
    required this.currentEpisode,
    this.isTranslationEnabled = true,
    required this.onSelectEpisode,
    this.onSelectTag,
  });

  @override
  State<_ByteDanceEpisodePickerSheet> createState() =>
      _ByteDanceEpisodePickerSheetState();
}

class _ByteDanceEpisodePickerSheetState
    extends State<_ByteDanceEpisodePickerSheet> {
  int _selectedTabIndex = 1; // 0: Giới thiệu (简介), 1: Chọn tập (选集)
  int _selectedRangeIndex =
      0; // Index của dải tập (ví dụ 0 tương ứng 1-30, 1 tương ứng 31-60)
  late HongguoDramaDetail _currentDetail;
  bool _isLoadingDetail = false;
  bool _isCopiedTitle = false;
  Timer? _copyTimer;

  static const int _episodesPerRange = 30;

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  void _copyDramaTitle(String textToCopy) {
    HapticFeedback.lightImpact();
    Clipboard.setData(ClipboardData(text: textToCopy));
    _copyTimer?.cancel();
    setState(() => _isCopiedTitle = true);
    _copyTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _isCopiedTitle = false);
    });
  }

  @override
  void initState() {
    super.initState();
    _currentDetail = widget.detail;
    _selectedRangeIndex = (widget.currentEpisode - 1) ~/ _episodesPerRange;
    _translateSheetMetadata();

    // Tự động tải toàn bộ danh sách tập nếu chi tiết chưa có danh sách tập
    if (_currentDetail.episodes.length <= 1) {
      _loadFullDetail();
    }
  }

  void _translateSheetMetadata() {
    if (!widget.isTranslationEnabled) return;
    final rawTitle = _currentDetail.title.trim();
    if (rawTitle.isNotEmpty &&
        OfflineMlKitTranslator.getCachedTitle(rawTitle) == null) {
      OfflineMlKitTranslator.translateHongguoTitle(rawTitle)
          .then((_) {
            if (mounted) setState(() {});
          })
          .catchError((_) {});
    }
    final rawIntro = _currentDetail.intro.trim();
    if (rawIntro.isNotEmpty &&
        OfflineMlKitTranslator.getCachedIntro(rawIntro) == null) {
      OfflineMlKitTranslator.translateHongguoIntro(rawIntro)
          .then((_) {
            if (mounted) setState(() {});
          })
          .catchError((_) {});
    }
  }

  Future<void> _loadFullDetail() async {
    setState(() => _isLoadingDetail = true);
    try {
      final full = await HongguoResolver().getDramaDetail(
        _currentDetail.seriesId,
      );
      if (mounted && full.episodes.isNotEmpty) {
        setState(() {
          _currentDetail = full;
          _isLoadingDetail = false;
          _selectedRangeIndex =
              (widget.currentEpisode - 1).clamp(0, full.episodes.length - 1) ~/
              _episodesPerRange;
        });
        _translateSheetMetadata();
      } else if (mounted) {
        setState(() => _isLoadingDetail = false);
      }
    } catch (_) {
      if (mounted) setState(() => _isLoadingDetail = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = math.max(
      1,
      math.max(_currentDetail.episodes.length, _currentDetail.totalEpisodes),
    );

    final rangeCount = (total / _episodesPerRange).ceil();
    final title = widget.isTranslationEnabled
        ? (OfflineMlKitTranslator.getCachedTitle(_currentDetail.title) ??
              _currentDetail.title)
        : _currentDetail.title;

    return Container(
      height: MediaQuery.of(context).size.height * 0.65,
      decoration: const BoxDecoration(
        color: Color(0xFF16181D),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        boxShadow: [
          BoxShadow(
            color: Colors.black87,
            blurRadius: 16,
            offset: Offset(0, -4),
          ),
        ],
      ),
      child: Column(
        children: [
          // Drag handle ở giữa
          Container(
            margin: const EdgeInsets.only(top: 10, bottom: 8),
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(2),
            ),
          ),

          // Header: Bìa phim + Tiêu đề + Trọn bộ N tập + Nút đóng (Frame 15 Style)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                // Ảnh bìa nhỏ bo góc
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.network(
                    _currentDetail.cover,
                    width: 46,
                    height: 62,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      width: 46,
                      height: 62,
                      color: const Color(0xFF26282E),
                    ),
                  ),
                ),
                const SizedBox(width: 12),

                // Tiêu đề và tổng số tập (nhấn để sao chép tiêu đề)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _copyDramaTitle(
                          _currentDetail.title.isNotEmpty
                              ? _currentDetail.title
                              : title,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                physics: const BouncingScrollPhysics(),
                                child: MlKitTranslatedText(
                                  text: _currentDetail.title,
                                  enabled: widget.isTranslationEnabled,
                                  maxLines: 1,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 200),
                              child: _isCopiedTitle
                                  ? Container(
                                      key: const ValueKey('copied_badge'),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFF6A00),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.check_rounded,
                                            color: Colors.white,
                                            size: 10,
                                          ),
                                          SizedBox(width: 2),
                                          Text(
                                            'Đã chép',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 9,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  : const Icon(
                                      Icons.copy_rounded,
                                      key: ValueKey('copy_icon'),
                                      color: Colors.white38,
                                      size: 13,
                                    ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _isLoadingDetail
                            ? 'Đang tải danh sách tập...'
                            : 'Trọn bộ $total tập · Miễn phí xem',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),

                // Nút Đóng
                IconButton(
                  icon: const Icon(
                    Icons.close_rounded,
                    color: Colors.white70,
                    size: 20,
                  ),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),

          // Tab Bar chọn: `简介 (Giới thiệu)` | `选集 (Chọn tập)`
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                _buildSheetTab('Giới thiệu', 0),
                const SizedBox(width: 24),
                _buildSheetTab('Chọn tập', 1),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),

          // Nội dung theo Tab
          Expanded(
            child: _selectedTabIndex == 0
                ? _buildSynopsisView(total)
                : _buildEpisodeGridView(total, rangeCount),
          ),
        ],
      ),
    );
  }

  Widget _buildSheetTab(String label, int index) {
    final isSelected = _selectedTabIndex == index;
    return GestureDetector(
      onTap: () => setState(() => _selectedTabIndex = index),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              label,
              style: TextStyle(
                color: isSelected ? Colors.white : Colors.white54,
                fontSize: 14,
                fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
          Container(
            height: 2.5,
            width: 28,
            decoration: BoxDecoration(
              color: isSelected ? const Color(0xFFFF6A00) : Colors.transparent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }

  /// Tab Giới thiệu phim
  Widget _buildSynopsisView(int total) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.detail.tags.isNotEmpty) ...[
            const Row(
              children: [
                Icon(
                  Icons.label_outline_rounded,
                  color: Color(0xFFFF6A00),
                  size: 14,
                ),
                SizedBox(width: 6),
                Text(
                  'Thể loại (chạm để xem thêm phim cùng chủ đề)',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: widget.detail.tags.map((t) {
                final viLabel = HongguoSimilarEngine.getTagLabel(t);
                return ActionChip(
                  avatar: const Icon(
                    Icons.tag_rounded,
                    size: 13,
                    color: Color(0xFFFF6A00),
                  ),
                  label: Text(
                    viLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  backgroundColor: const Color(0xFF26282E),
                  side: const BorderSide(color: Colors.white12, width: 0.8),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  onPressed: () {
                    Navigator.pop(context);
                    widget.onSelectTag?.call(t);
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
          ],
          const Text(
            'Tóm tắt nội dung',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          _currentDetail.intro.isNotEmpty
              ? MlKitTranslatedText(
                  text: _currentDetail.intro,
                  enabled: widget.isTranslationEnabled,
                  isIntro: true,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    height: 1.5,
                  ),
                )
              : const Text(
                  'Hiện chưa có phần giới thiệu chi tiết cho bộ phim này.',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
        ],
      ),
    );
  }

  /// Tab Danh sách tập dạng Lưới 6 cột với dải phân trang (Frame 15 Style)
  Widget _buildEpisodeGridView(int total, int rangeCount) {
    if (_isLoadingDetail && total <= 1) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(
                color: Color(0xFFFF6A00),
                strokeWidth: 2.2,
              ),
            ),
            SizedBox(height: 12),
            Text(
              'Đang kết nối danh sách tập...',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      );
    }

    // Tính toán dải tập hiện tại
    final startEp = _selectedRangeIndex * _episodesPerRange + 1;
    final endEp = math.min(startEp + _episodesPerRange - 1, total);
    final countInRange = endEp - startEp + 1;

    return Column(
      children: [
        // Thanh chọn dải tập nằm ngang: `1-30` | `31-60` | `61-90`...
        if (rangeCount > 1)
          Container(
            height: 42,
            margin: const EdgeInsets.symmetric(vertical: 6),
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: rangeCount,
              itemBuilder: (ctx, i) {
                final rStart = i * _episodesPerRange + 1;
                final rEnd = math.min(rStart + _episodesPerRange - 1, total);
                final isSelected = i == _selectedRangeIndex;

                return GestureDetector(
                  onTap: () => setState(() => _selectedRangeIndex = i),
                  child: Container(
                    margin: const EdgeInsets.only(right: 12),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: isSelected
                          ? const Color(0x33FF6A00)
                          : const Color(0xFF22242A),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: isSelected
                            ? const Color(0xFFFF6A00)
                            : Colors.transparent,
                        width: 1,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '$rStart-$rEnd',
                      style: TextStyle(
                        color: isSelected
                            ? const Color(0xFFFF6A00)
                            : Colors.white70,
                        fontSize: 12,
                        fontWeight: isSelected
                            ? FontWeight.bold
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),

        // Lưới 6 cột các ô tập phim (Frame 15 Style)
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 6,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.0,
            ),
            itemCount: countInRange,
            itemBuilder: (ctx, idx) {
              final epNum = startEp + idx;
              final isPlaying = epNum == widget.currentEpisode;

              return InkWell(
                onTap: () async {
                  var detailToUse = _currentDetail;
                  if (detailToUse.episodes.length <= 1) {
                    try {
                      final fetched = await HongguoResolver().getDramaDetail(
                        detailToUse.seriesId,
                      );
                      if (fetched.episodes.isNotEmpty) {
                        detailToUse = fetched;
                      }
                    } catch (_) {}
                  }
                  widget.onSelectEpisode(epNum, detailToUse);
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  decoration: BoxDecoration(
                    color: isPlaying
                        ? const Color(0x26FF6A00)
                        : const Color(0xFF22242A),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: isPlaying
                          ? const Color(0xFFFF6A00)
                          : const Color(0xFF2C2F36),
                      width: isPlaying ? 1.2 : 0.8,
                    ),
                  ),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // Số tập
                      Text(
                        '$epNum',
                        style: TextStyle(
                          color: isPlaying
                              ? const Color(0xFFFF6A00)
                              : Colors.white,
                          fontWeight: isPlaying
                              ? FontWeight.bold
                              : FontWeight.w500,
                          fontSize: 14,
                        ),
                      ),

                      // Icon sóng nhạc 'ıll' ở góc trên bên phải khi đang phát (Frame 15 Style)
                      if (isPlaying)
                        const Positioned(
                          top: 4,
                          right: 4,
                          child: _EqualizerIcon(),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Icon sóng nhạc Equalizer 'ıll' biểu thị tập đang phát (Frame 15 Style)
class _EqualizerIcon extends StatelessWidget {
  const _EqualizerIcon();

  @override
  Widget build(BuildContext context) {
    return const Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        _EqualizerBar(height: 6),
        SizedBox(width: 1.5),
        _EqualizerBar(height: 10),
        SizedBox(width: 1.5),
        _EqualizerBar(height: 7),
      ],
    );
  }
}

class _EqualizerBar extends StatelessWidget {
  final double height;
  const _EqualizerBar({required this.height});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 2,
      height: height,
      decoration: BoxDecoration(
        color: const Color(0xFFFF6A00),
        borderRadius: BorderRadius.circular(1),
      ),
    );
  }
}

/// Hiển thị bề mặt `Video` trên nền đen thuần (không phủ ảnh bìa lúc tải)
/// và chỉ cập nhật cục bộ theo tỉ lệ khung hình thực để tránh rebuild cả trang.
class _FeedVideoSurface extends StatelessWidget {
  final AppPlayerController? controller;
  final String mediaKey;
  final bool isActiveSurface;
  final bool showVideo;

  const _FeedVideoSurface({
    required this.controller,
    required this.mediaKey,
    required this.isActiveSurface,
    required this.showVideo,
  });

  @override
  Widget build(BuildContext context) {
    final activeCtrl = controller;
    if (!showVideo || activeCtrl == null) {
      return const ColoredBox(color: Colors.black);
    }

    return ValueListenableBuilder<double?>(
      valueListenable: activeCtrl.videoAspectNotifier,
      builder: (context, notifiedRatio, child) {
        final hasReadyAspect = notifiedRatio != null && notifiedRatio > 0;
        final videoAspect = hasReadyAspect ? notifiedRatio : (9 / 16);

        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            Center(
              child: AspectRatio(
                aspectRatio: videoAspect,
                child: child!,
              ),
            ),
          ],
        );
      },
      child: Video(
        key: ValueKey('feed_player_${activeCtrl.hashCode}_$mediaKey'),
        controller: activeCtrl.videoController,
        controls: NoVideoControls,
        fill: Colors.transparent,
        wakelock: isActiveSurface,
        pauseUponEnteringBackgroundMode: false,
      ),
    );
  }
}

class _FeedStandbyEntry {
  final AppPlayerController controller;
  String? mediaKey;
  bool ready = false;
  bool isPreparing = false;
  int requestId = 0;
  Future<void> switchTail = Future<void>.value();

  _FeedStandbyEntry(this.controller);
}

/// Nút "Tự đổi tập" ở cột tác vụ bên phải màn hình Lướt Hồng Quả.
/// Chỉ hiển thị trạng thái sáng/cam & chấm dịch trước khi `isActive == true`.
class HongguoFeedAutoNextButton extends StatelessWidget {
  final bool isActive;
  final bool isPreTranslating;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const HongguoFeedAutoNextButton({
    super.key,
    required this.isActive,
    required this.isPreTranslating,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final activeOrange = const Color(0xFFFF6A00);
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: isActive
                  ? const Color(0x33FF6A00)
                  : Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
              border: Border.all(
                color: isActive ? activeOrange : Colors.white24,
                width: isActive ? 1.5 : 0.6,
              ),
              boxShadow: isActive
                  ? const [BoxShadow(color: Color(0x66FF6A00), blurRadius: 8)]
                  : null,
            ),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  isActive
                      ? Icons.playlist_play_rounded
                      : Icons.skip_next_rounded,
                  color: isActive ? activeOrange : Colors.white,
                  size: 24,
                ),
                if (isActive && isPreTranslating)
                  Positioned(
                    right: -2,
                    top: -2,
                    child: Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: activeOrange,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Tự đổi tập',
            style: TextStyle(
              color: isActive ? activeOrange : Colors.white,
              fontSize: 10,
              fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
              shadows: const [Shadow(color: Colors.black, blurRadius: 2)],
            ),
          ),
        ],
      ),
    );
  }
}
