import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../notification/app_notification_service.dart';
import '../hongguo_resolver.dart';
import 'hongguo_cloud_account_service.dart';
import 'hongguo_discovery_service.dart';
import 'hongguo_local_engine.dart';

class LocalHongguoReservation {
  final String seriesId;
  final String title;
  final String cover;
  final String intro;
  final List<String> tags;
  final String expectedPublishText;
  final String subscribeText;
  final String metricText;
  final String favoriteText;
  final int totalEpisodes;
  final List<String> categoryIds;
  final String sourceCategory;
  final bool notifyOnRelease;
  final bool isReleased;
  final bool cloudSynced;
  final int reservedAtMs;

  const LocalHongguoReservation({
    required this.seriesId,
    required this.title,
    this.cover = '',
    this.intro = '',
    this.tags = const <String>[],
    this.expectedPublishText = '',
    this.subscribeText = '',
    this.metricText = '',
    this.favoriteText = '',
    this.totalEpisodes = 0,
    this.categoryIds = const <String>[],
    this.sourceCategory = '',
    this.notifyOnRelease = true,
    this.isReleased = false,
    this.cloudSynced = false,
    required this.reservedAtMs,
  });

  LocalHongguoReservation copyWith({
    String? title,
    String? cover,
    String? intro,
    List<String>? tags,
    String? expectedPublishText,
    String? subscribeText,
    String? metricText,
    String? favoriteText,
    int? totalEpisodes,
    List<String>? categoryIds,
    String? sourceCategory,
    bool? notifyOnRelease,
    bool? isReleased,
    bool? cloudSynced,
  }) {
    return LocalHongguoReservation(
      seriesId: seriesId,
      title: title ?? this.title,
      cover: cover ?? this.cover,
      intro: intro ?? this.intro,
      tags: tags ?? this.tags,
      expectedPublishText: expectedPublishText ?? this.expectedPublishText,
      subscribeText: subscribeText ?? this.subscribeText,
      metricText: metricText ?? this.metricText,
      favoriteText: favoriteText ?? this.favoriteText,
      totalEpisodes: totalEpisodes ?? this.totalEpisodes,
      categoryIds: categoryIds ?? this.categoryIds,
      sourceCategory: sourceCategory ?? this.sourceCategory,
      notifyOnRelease: notifyOnRelease ?? this.notifyOnRelease,
      isReleased: isReleased ?? this.isReleased,
      cloudSynced: cloudSynced ?? this.cloudSynced,
      reservedAtMs: reservedAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'seriesId': seriesId,
    'title': title,
    'cover': cover,
    'intro': intro,
    'tags': tags,
    'expectedPublishText': expectedPublishText,
    'subscribeText': subscribeText,
    'metricText': metricText,
    'favoriteText': favoriteText,
    'totalEpisodes': totalEpisodes,
    'categoryIds': categoryIds,
    'sourceCategory': sourceCategory,
    'notifyOnRelease': notifyOnRelease,
    'isReleased': isReleased,
    'cloudSynced': cloudSynced,
    'reservedAtMs': reservedAtMs,
  };

  factory LocalHongguoReservation.fromJson(Map<String, dynamic> json) {
    return LocalHongguoReservation(
      seriesId: (json['seriesId'] ?? '').toString().trim(),
      title: (json['title'] ?? '').toString(),
      cover: (json['cover'] ?? '').toString(),
      intro: (json['intro'] ?? '').toString(),
      tags: (json['tags'] is List)
          ? (json['tags'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      expectedPublishText: (json['expectedPublishText'] ?? '').toString(),
      subscribeText: (json['subscribeText'] ?? '').toString(),
      metricText: (json['metricText'] ?? '').toString(),
      favoriteText: (json['favoriteText'] ?? '').toString(),
      totalEpisodes: (json['totalEpisodes'] as num?)?.toInt() ?? 0,
      categoryIds: (json['categoryIds'] is List)
          ? (json['categoryIds'] as List).map((e) => e.toString()).toList()
          : const <String>[],
      sourceCategory: (json['sourceCategory'] ?? '').toString(),
      notifyOnRelease: json['notifyOnRelease'] != false,
      isReleased: json['isReleased'] == true,
      cloudSynced: json['cloudSynced'] == true,
      reservedAtMs: (json['reservedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Dữ liệu hợp nhất giữa Đặt trước trên Cloud Hồng Quả và Nhắc lịch lưu trên máy.
class UnifiedHongguoReservation {
  final String seriesId;
  final String title;
  final String cover;
  final String intro;
  final List<String> tags;
  final String expectedPublishText;
  final String subscribeText;
  final String metricText;
  final String favoriteText;
  final int totalEpisodes;
  final List<String> categoryIds;
  final String sourceCategory;
  final bool isOnline;
  final bool isCloudSynced;
  final bool isLocalSaved;
  final bool notifyOnRelease;
  final int reservedAtMs;

  const UnifiedHongguoReservation({
    required this.seriesId,
    required this.title,
    this.cover = '',
    this.intro = '',
    this.tags = const <String>[],
    this.expectedPublishText = '',
    this.subscribeText = '',
    this.metricText = '',
    this.favoriteText = '',
    this.totalEpisodes = 0,
    this.categoryIds = const <String>[],
    this.sourceCategory = '',
    required this.isOnline,
    required this.isCloudSynced,
    required this.isLocalSaved,
    required this.notifyOnRelease,
    this.reservedAtMs = 0,
  });

  HongguoDramaItem toDramaItem() => HongguoDramaItem(
    seriesId: seriesId,
    title: title,
    cover: cover,
    episodeCount: totalEpisodes,
    tags: tags,
    intro: intro,
    metricText: metricText,
    sourceCategory: sourceCategory,
    categoryIds: categoryIds,
    reservationOnly: !isOnline,
    rankType: isOnline ? '' : 'subscribe',
    subscribeText: subscribeText,
    expectedPublishText: expectedPublishText,
    favoriteText: favoriteText,
  );
}

class HongguoReservationState {
  final List<UnifiedHongguoReservation> upcomingItems;
  final List<UnifiedHongguoReservation> onlineItems;
  final Set<String> pendingIds;
  final bool isCheckingReleases;
  final int? lastReleaseCheckAtMs;
  final String? cloudOnlineError;
  final String? cloudUpcomingError;

  const HongguoReservationState({
    this.upcomingItems = const <UnifiedHongguoReservation>[],
    this.onlineItems = const <UnifiedHongguoReservation>[],
    this.pendingIds = const <String>{},
    this.isCheckingReleases = false,
    this.lastReleaseCheckAtMs,
    this.cloudOnlineError,
    this.cloudUpcomingError,
  });

  List<UnifiedHongguoReservation> get allItems => <UnifiedHongguoReservation>[
    ...onlineItems,
    ...upcomingItems,
  ];

  int get totalCount => onlineItems.length + upcomingItems.length;

  bool isReserved(String seriesId) =>
      upcomingItems.any((r) => r.seriesId == seriesId) ||
      onlineItems.any((r) => r.seriesId == seriesId);

  bool isPending(String seriesId) => pendingIds.contains(seriesId);

  UnifiedHongguoReservation? findById(String seriesId) {
    for (final r in onlineItems) {
      if (r.seriesId == seriesId) return r;
    }
    for (final r in upcomingItems) {
      if (r.seriesId == seriesId) return r;
    }
    return null;
  }
}

class HongguoReservationToggleResult {
  final bool isReserved;
  final bool cloudSynced;
  final bool savedLocally;
  final String? cloudError;
  final String userMessage;

  const HongguoReservationToggleResult({
    required this.isReserved,
    required this.cloudSynced,
    required this.savedLocally,
    this.cloudError,
    required this.userMessage,
  });
}

typedef HongguoReleaseProbeFn =
    Future<({bool released, int episodeCount, String title, String cover})?>
    Function(String seriesId);

/// Quản lý thống nhất Đặt trước Cloud + Nhắc lịch trên máy + Kiểm tra phim lên sóng.
class HongguoReservationService {
  HongguoReservationService._();
  static final HongguoReservationService instance =
      HongguoReservationService._();

  static const String _storageKey = 'ksub_hongguo_reservations_v1';
  static const String _knownCloudUpcomingKey =
      'ksub_hongguo_known_upcoming_v1';
  static const int _maxLocalItems = 200;
  static const int _maxProbesPerSweep = 6;
  static const Duration _minCheckInterval = Duration(minutes: 15);

  final ValueNotifier<HongguoReservationState> state =
      ValueNotifier<HongguoReservationState>(const HongguoReservationState());

  final Map<String, LocalHongguoReservation> _localMap =
      <String, LocalHongguoReservation>{};
  final Set<String> _knownCloudUpcomingIds = <String>{};
  final Set<String> _pendingIds = <String>{};

  bool _initialized = false;
  bool _cloudListenerBound = false;
  bool _isCheckingReleases = false;
  int? _lastReleaseCheckAtMs;
  Timer? _periodicTimer;
  HongguoReleaseProbeFn? _probeOverride;

  @visibleForTesting
  void setReleaseProbeForTesting(HongguoReleaseProbeFn? probe) {
    _probeOverride = probe;
  }

  @visibleForTesting
  void resetForTesting() {
    _periodicTimer?.cancel();
    _periodicTimer = null;
    _probeOverride = null;
    if (_cloudListenerBound) {
      HongguoCloudAccountService.instance.state.removeListener(_onCloudChanged);
      _cloudListenerBound = false;
    }
    _initialized = false;
    _isCheckingReleases = false;
    _lastReleaseCheckAtMs = null;
    _localMap.clear();
    _knownCloudUpcomingIds.clear();
    _pendingIds.clear();
    state.value = const HongguoReservationState();
  }

  Future<void> initialize({bool startPeriodicTimer = false}) async {
    if (!_cloudListenerBound) {
      HongguoCloudAccountService.instance.state.addListener(_onCloudChanged);
      _cloudListenerBound = true;
    }
    if (startPeriodicTimer) {
      _startPeriodicCheckIfNeeded();
    }
    if (_initialized) {
      return;
    }
    _initialized = true;
    try {
      final sp = await SharedPreferences.getInstance();
      final rawList = sp.getStringList(_storageKey) ?? const <String>[];
      _localMap.clear();
      for (final raw in rawList) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            final item = LocalHongguoReservation.fromJson(
              Map<String, dynamic>.from(decoded),
            );
            if (item.seriesId.isNotEmpty) {
              _localMap[item.seriesId] = item;
            }
          }
        } catch (_) {}
      }
      _knownCloudUpcomingIds
        ..clear()
        ..addAll(sp.getStringList(_knownCloudUpcomingKey) ?? const <String>[]);
    } catch (e) {
      debugPrint('[HongguoReservation] initialize lỗi: $e');
    }
    _recomputeState();
    if (startPeriodicTimer) {
      _startPeriodicCheckIfNeeded();
    }
  }

  void _startPeriodicCheckIfNeeded() {
    if (_periodicTimer != null) return;
    _periodicTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      unawaited(checkForReleases());
    });
  }

  void _onCloudChanged() {
    final cloudState = HongguoCloudAccountService.instance.state.value;
    unawaited(_detectCloudReleaseTransitions(cloudState));
    _recomputeState();
  }

  Future<void> _detectCloudReleaseTransitions(
    HongguoCloudAccountState cloudState,
  ) async {
    final newlyReleased = <HongguoCloudReservation>[];
    for (final online in cloudState.onlineReservations) {
      final local = _localMap[online.seriesId];
      final wasKnownUpcoming =
          _knownCloudUpcomingIds.contains(online.seriesId) ||
          (local != null && !local.isReleased);
      if (wasKnownUpcoming) {
        newlyReleased.add(online);
        _knownCloudUpcomingIds.remove(online.seriesId);
        if (local != null) {
          _localMap[online.seriesId] = local.copyWith(
            isReleased: true,
            cloudSynced: true,
            title: online.title.isNotEmpty ? online.title : local.title,
            cover: online.cover.isNotEmpty ? online.cover : local.cover,
            totalEpisodes: online.totalEpisodes > 0
                ? online.totalEpisodes
                : local.totalEpisodes,
          );
        }
      }
    }
    for (final upcoming in cloudState.upcomingReservations) {
      _knownCloudUpcomingIds.add(upcoming.seriesId);
      final local = _localMap[upcoming.seriesId];
      if (local != null && !local.cloudSynced) {
        _localMap[upcoming.seriesId] = local.copyWith(
          cloudSynced: true,
          title: local.title.isNotEmpty ? local.title : upcoming.title,
          cover: local.cover.isNotEmpty ? local.cover : upcoming.cover,
          expectedPublishText: local.expectedPublishText.isNotEmpty
              ? local.expectedPublishText
              : upcoming.releaseTimeText,
        );
      }
    }
    if (newlyReleased.isNotEmpty) {
      await _persistLocal();
      await _persistKnownUpcoming();
      for (final res in newlyReleased) {
        final local = _localMap[res.seriesId];
        if (local != null && !local.notifyOnRelease) continue;
        final label = res.title.isNotEmpty ? res.title : 'Phim #${res.seriesId}';
        await AppNotificationService.instance.push(
          title: '🎉 Phim đặt trước đã lên sóng!',
          body: res.totalEpisodes > 0
              ? '"$label" đã ra mắt trọn bộ ${res.totalEpisodes} tập. Nhấn để xem ngay!'
              : '"$label" đã chính thức lên sóng. Nhấn để xem ngay!',
          type: AppNotificationType.release,
          seriesId: res.seriesId,
          payloadRoute: 'hongguo_series:${res.seriesId}',
          coverUrl: res.cover,
          badgeText: res.totalEpisodes > 0 ? '${res.totalEpisodes} tập' : 'Mới',
          dedupeKey: 'hg_release_${res.seriesId}',
        );
      }
    } else if (cloudState.upcomingReservations.isNotEmpty) {
      await _persistKnownUpcoming();
    }
  }

  /// Bật hoặc tắt đặt trước cho một phim (đồng bộ Cloud nếu có đăng nhập + lưu nhắc lịch trên máy).
  Future<HongguoReservationToggleResult> toggleReservation(
    HongguoDramaItem drama, {
    bool? reserve,
  }) async {
    if (!_initialized) {
      await initialize();
    }
    final sid = drama.seriesId.trim();
    if (sid.isEmpty) {
      return const HongguoReservationToggleResult(
        isReserved: false,
        cloudSynced: false,
        savedLocally: false,
        userMessage: 'Mã phim không hợp lệ',
      );
    }

    final currentlyReserved = state.value.isReserved(sid);
    final wantReserve = reserve ?? !currentlyReserved;
    _pendingIds.add(sid);
    _recomputeState();

    final cloud = HongguoCloudAccountService.instance;
    final isLoggedIn = cloud.state.value.isLoggedIn;
    var cloudSynced = false;
    String? cloudError;

    try {
      if (wantReserve) {
        if (isLoggedIn) {
          try {
            cloudSynced = await cloud.reserveSeries(sid);
            if (!cloudSynced) {
              cloudError =
                  'Tài khoản đã gửi yêu cầu nhưng máy chủ chưa xác nhận mục này.';
            }
          } catch (e) {
            cloudError = e.toString();
          }
        } else {
          cloudError =
              'Chưa đăng nhập Hồng Quả — đã lưu nhắc lịch ngay trên máy.';
        }

        final existing = _localMap[sid];
        final record = LocalHongguoReservation(
          seriesId: sid,
          title: drama.title.isNotEmpty ? drama.title : (existing?.title ?? ''),
          cover: drama.cover.isNotEmpty ? drama.cover : (existing?.cover ?? ''),
          intro: drama.intro.isNotEmpty ? drama.intro : (existing?.intro ?? ''),
          tags: drama.tags.isNotEmpty
              ? drama.tags
              : (existing?.tags ?? const <String>[]),
          expectedPublishText: drama.expectedPublishText.isNotEmpty
              ? drama.expectedPublishText
              : (existing?.expectedPublishText ?? ''),
          subscribeText: drama.subscribeText.isNotEmpty
              ? drama.subscribeText
              : (existing?.subscribeText ?? ''),
          metricText: drama.metricText.isNotEmpty
              ? drama.metricText
              : (existing?.metricText ?? ''),
          favoriteText: drama.favoriteText.isNotEmpty
              ? drama.favoriteText
              : (existing?.favoriteText ?? ''),
          totalEpisodes: drama.episodeCount > 0
              ? drama.episodeCount
              : (existing?.totalEpisodes ?? 0),
          categoryIds: drama.categoryIds.isNotEmpty
              ? drama.categoryIds
              : (existing?.categoryIds ?? const <String>[]),
          sourceCategory: drama.sourceCategory.isNotEmpty
              ? drama.sourceCategory
              : (existing?.sourceCategory ?? ''),
          notifyOnRelease: true,
          isReleased: existing?.isReleased ?? false,
          cloudSynced: cloudSynced,
          reservedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        _localMap[sid] = record;
        _trimLocalMap();
        await _persistLocal();
        await _scheduleReminderFor(record);

        final msg = cloudSynced
            ? 'Đã đặt trước & đồng bộ tài khoản Hồng Quả'
            : (isLoggedIn
                  ? 'Đã lưu nhắc lịch trên máy (Cloud chưa nhận: $cloudError)'
                  : 'Đã lưu nhắc lịch trên máy — sẽ báo khi phim lên sóng');
        return HongguoReservationToggleResult(
          isReserved: true,
          cloudSynced: cloudSynced,
          savedLocally: true,
          cloudError: cloudSynced ? null : cloudError,
          userMessage: msg,
        );
      } else {
        if (isLoggedIn && cloud.state.value.isReserved(sid)) {
          try {
            final removed = await cloud.unreserveSeries(sid);
            if (!removed) {
              cloudError = 'Máy chủ chưa xác nhận hủy đặt trước trên Cloud.';
            }
          } catch (e) {
            cloudError = e.toString();
          }
        }
        _localMap.remove(sid);
        _knownCloudUpcomingIds.remove(sid);
        await _persistLocal();
        await _persistKnownUpcoming();
        await AppNotificationService.instance.cancelScheduledNotification(
          'hg_release_$sid',
        );
        final msg = cloudError == null
            ? 'Đã hủy đặt trước'
            : 'Đã gỡ nhắc lịch trên máy ($cloudError)';
        return HongguoReservationToggleResult(
          isReserved: cloud.state.value.isReserved(sid),
          cloudSynced: cloud.state.value.isReserved(sid),
          savedLocally: false,
          cloudError: cloudError,
          userMessage: msg,
        );
      }
    } finally {
      _pendingIds.remove(sid);
      _recomputeState();
    }
  }

  /// Bật/tắt thông báo nhắc lịch ra mắt cho từng phim riêng lẻ.
  Future<void> setNotifyOnRelease(
    String seriesId,
    bool enabled, {
    HongguoDramaItem? fallbackDrama,
  }) async {
    if (!_initialized) await initialize();
    final existing = _localMap[seriesId];
    if (existing != null) {
      final updated = existing.copyWith(notifyOnRelease: enabled);
      _localMap[seriesId] = updated;
      await _persistLocal();
      if (enabled) {
        await _scheduleReminderFor(updated);
      } else {
        await AppNotificationService.instance.cancelScheduledNotification(
          'hg_release_$seriesId',
        );
      }
    } else if (fallbackDrama != null) {
      final cloud = HongguoCloudAccountService.instance.state.value;
      final created = LocalHongguoReservation(
        seriesId: seriesId,
        title: fallbackDrama.title,
        cover: fallbackDrama.cover,
        intro: fallbackDrama.intro,
        tags: fallbackDrama.tags,
        expectedPublishText: fallbackDrama.expectedPublishText,
        subscribeText: fallbackDrama.subscribeText,
        metricText: fallbackDrama.metricText,
        favoriteText: fallbackDrama.favoriteText,
        totalEpisodes: fallbackDrama.episodeCount,
        categoryIds: fallbackDrama.categoryIds,
        sourceCategory: fallbackDrama.sourceCategory,
        notifyOnRelease: enabled,
        cloudSynced: cloud.isReserved(seriesId),
        reservedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      _localMap[seriesId] = created;
      await _persistLocal();
      if (enabled) {
        await _scheduleReminderFor(created);
      }
    }
    _recomputeState();
  }

  Future<void> _scheduleReminderFor(LocalHongguoReservation record) async {
    if (!record.notifyOnRelease || record.isReleased) return;
    final parsed = parseHongguoExpectedRelease(record.expectedPublishText);
    final date = parsed.date;
    if (date == null) return;
    final triggerAt = DateTime(date.year, date.month, date.day, 9, 0);
    if (triggerAt.isBefore(DateTime.now().add(const Duration(minutes: 1)))) {
      return;
    }
    final label = record.title.isNotEmpty
        ? record.title
        : 'Phim #${record.seriesId}';
    await AppNotificationService.instance.scheduleNotification(
      id: 'hg_release_${record.seriesId}',
      title: '⏰ Phim đặt trước dự kiến ra mắt hôm nay',
      body: 'Kiểm tra ngay "$label" trên Ksub!',
      triggerAt: triggerAt,
      payloadRoute: 'hongguo_series:${record.seriesId}',
    );
  }

  /// Đồng bộ Cloud (nếu đã đăng nhập) và kiểm tra phim nào đã lên sóng / sắp ra mắt hôm nay.
  Future<int> checkForReleases({bool force = false}) async {
    if (!_initialized) await initialize();
    if (_isCheckingReleases) return 0;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (!force &&
        _lastReleaseCheckAtMs != null &&
        nowMs - _lastReleaseCheckAtMs! < _minCheckInterval.inMilliseconds) {
      return 0;
    }

    _isCheckingReleases = true;
    _recomputeState();
    var newlyReleasedCount = 0;

    try {
      final cloud = HongguoCloudAccountService.instance;
      if (cloud.state.value.isLoggedIn) {
        await cloud.refreshReservations();
      }

      // Kiểm tra trực tiếp tối đa 6 phim sắp chiếu để phát hiện phim mới lên sóng
      // (hữu ích khi chỉ lưu trên máy hoặc Cloud chưa cập nhật).
      final upcomingCandidates = state.value.upcomingItems
          .where((u) => !u.isOnline && RegExp(r'^\d+$').hasMatch(u.seriesId))
          .take(_maxProbesPerSweep)
          .toList(growable: false);

      final probeFn = _probeOverride ?? _defaultReleaseProbe;
      final now = DateTime.now();
      final dayKey = '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';

      for (final item in upcomingCandidates) {
        try {
          final probed = await probeFn(item.seriesId);
          if (probed != null && probed.released) {
            newlyReleasedCount++;
            final existing = _localMap[item.seriesId];
            final updated = (existing ??
                    LocalHongguoReservation(
                      seriesId: item.seriesId,
                      title: item.title,
                      cover: item.cover,
                      intro: item.intro,
                      tags: item.tags,
                      expectedPublishText: item.expectedPublishText,
                      subscribeText: item.subscribeText,
                      metricText: item.metricText,
                      favoriteText: item.favoriteText,
                      cloudSynced: item.isCloudSynced,
                      notifyOnRelease: item.notifyOnRelease,
                      reservedAtMs: item.reservedAtMs,
                    ))
                .copyWith(
                  isReleased: true,
                  title: probed.title.isNotEmpty ? probed.title : null,
                  cover: probed.cover.isNotEmpty ? probed.cover : null,
                  totalEpisodes:
                      probed.episodeCount > 0 ? probed.episodeCount : null,
                );
            _localMap[item.seriesId] = updated;
            await _persistLocal();
            if (updated.notifyOnRelease) {
              final label = updated.title.isNotEmpty
                  ? updated.title
                  : 'Phim #${updated.seriesId}';
              await AppNotificationService.instance.push(
                title: '🎉 Phim đặt trước đã lên sóng!',
                body: updated.totalEpisodes > 0
                    ? '"$label" đã có ${updated.totalEpisodes} tập. Nhấn để xem & dịch ngay!'
                    : '"$label" đã chính thức lên sóng. Nhấn để xem ngay!',
                type: AppNotificationType.release,
                seriesId: updated.seriesId,
                payloadRoute: 'hongguo_series:${updated.seriesId}',
                coverUrl: updated.cover,
                badgeText: updated.totalEpisodes > 0
                    ? '${updated.totalEpisodes} tập'
                    : 'Mới',
                dedupeKey: 'hg_release_${updated.seriesId}',
              );
            }
            continue;
          }
        } catch (_) {}

        // Nhắc nếu ngày dự kiến là hôm nay hoặc ngày mai
        if (item.notifyOnRelease && item.expectedPublishText.isNotEmpty) {
          final parsed = parseHongguoExpectedRelease(
            item.expectedPublishText,
            now: now,
          );
          final target = parsed.date;
          if (target != null) {
            final today = DateTime(now.year, now.month, now.day);
            final diffDays = DateTime(
              target.year,
              target.month,
              target.day,
            ).difference(today).inDays;
            if (diffDays == 0 || diffDays == 1) {
              final whenLabel = diffDays == 0 ? 'hôm nay' : 'ngày mai';
              final label =
                  item.title.isNotEmpty ? item.title : 'Phim #${item.seriesId}';
              await AppNotificationService.instance.push(
                title: '⏰ Sắp ra mắt $whenLabel',
                body:
                    '"$label" (${formatHongguoExpectedPublishText(item.expectedPublishText)}) sắp lên sóng!',
                type: AppNotificationType.upcomingReminder,
                seriesId: item.seriesId,
                payloadRoute: 'hongguo_series:${item.seriesId}',
                coverUrl: item.cover,
                badgeText: diffDays == 0 ? 'Hôm nay' : 'Ngày mai',
                dedupeKey: 'hg_soon_${item.seriesId}_$dayKey',
              );
            }
          }
        }
      }

      _lastReleaseCheckAtMs = DateTime.now().millisecondsSinceEpoch;
      return newlyReleasedCount;
    } finally {
      _isCheckingReleases = false;
      _recomputeState();
    }
  }

  Future<({bool released, int episodeCount, String title, String cover})?>
  _defaultReleaseProbe(String seriesId) async {
    final dir = await HongguoLocalEngine.fetchSeriesDirectory(seriesId);
    if (dir == null || dir.episodes.isEmpty) return null;
    return (
      released: true,
      episodeCount: dir.episodes.length,
      title: dir.title,
      cover: dir.cover,
    );
  }

  void _recomputeState() {
    final cloud = HongguoCloudAccountService.instance.state.value;
    final onlineMap = <String, UnifiedHongguoReservation>{};
    final upcomingMap = <String, UnifiedHongguoReservation>{};

    // 1. Đưa các mục Cloud vào trước
    for (final c in cloud.onlineReservations) {
      final local = _localMap[c.seriesId];
      onlineMap[c.seriesId] = UnifiedHongguoReservation(
        seriesId: c.seriesId,
        title: c.title.isNotEmpty ? c.title : (local?.title ?? ''),
        cover: c.cover.isNotEmpty ? c.cover : (local?.cover ?? ''),
        intro: c.intro.isNotEmpty ? c.intro : (local?.intro ?? ''),
        tags: c.tags.isNotEmpty ? c.tags : (local?.tags ?? const <String>[]),
        expectedPublishText: c.releaseTimeText.isNotEmpty
            ? c.releaseTimeText
            : (local?.expectedPublishText ?? ''),
        subscribeText: c.subscribeText.isNotEmpty
            ? c.subscribeText
            : (local?.subscribeText ?? ''),
        metricText: c.metricText.isNotEmpty
            ? c.metricText
            : (local?.metricText ?? ''),
        favoriteText: c.favoriteText.isNotEmpty
            ? c.favoriteText
            : (local?.favoriteText ?? ''),
        totalEpisodes: c.totalEpisodes > 0
            ? c.totalEpisodes
            : (local?.totalEpisodes ?? 0),
        categoryIds: c.categoryIds.isNotEmpty
            ? c.categoryIds
            : (local?.categoryIds ?? const <String>[]),
        sourceCategory: c.sourceCategory.isNotEmpty
            ? c.sourceCategory
            : (local?.sourceCategory ?? ''),
        isOnline: true,
        isCloudSynced: true,
        isLocalSaved: local != null,
        notifyOnRelease: local?.notifyOnRelease ?? true,
        reservedAtMs: local?.reservedAtMs ?? 0,
      );
    }

    for (final c in cloud.upcomingReservations) {
      if (onlineMap.containsKey(c.seriesId)) continue;
      final local = _localMap[c.seriesId];
      final unified = UnifiedHongguoReservation(
        seriesId: c.seriesId,
        title: c.title.isNotEmpty ? c.title : (local?.title ?? ''),
        cover: c.cover.isNotEmpty ? c.cover : (local?.cover ?? ''),
        intro: c.intro.isNotEmpty ? c.intro : (local?.intro ?? ''),
        tags: c.tags.isNotEmpty ? c.tags : (local?.tags ?? const <String>[]),
        expectedPublishText: c.releaseTimeText.isNotEmpty
            ? c.releaseTimeText
            : (local?.expectedPublishText ?? ''),
        subscribeText: c.subscribeText.isNotEmpty
            ? c.subscribeText
            : (local?.subscribeText ?? ''),
        metricText: c.metricText.isNotEmpty
            ? c.metricText
            : (local?.metricText ?? ''),
        favoriteText: c.favoriteText.isNotEmpty
            ? c.favoriteText
            : (local?.favoriteText ?? ''),
        totalEpisodes: c.totalEpisodes > 0
            ? c.totalEpisodes
            : (local?.totalEpisodes ?? 0),
        categoryIds: c.categoryIds.isNotEmpty
            ? c.categoryIds
            : (local?.categoryIds ?? const <String>[]),
        sourceCategory: c.sourceCategory.isNotEmpty
            ? c.sourceCategory
            : (local?.sourceCategory ?? ''),
        isOnline: local?.isReleased ?? false,
        isCloudSynced: true,
        isLocalSaved: local != null,
        notifyOnRelease: local?.notifyOnRelease ?? true,
        reservedAtMs: local?.reservedAtMs ?? 0,
      );
      if (unified.isOnline) {
        onlineMap[c.seriesId] = unified;
      } else {
        upcomingMap[c.seriesId] = unified;
      }
    }

    // 2. Bổ sung các mục nhắc lịch chỉ lưu trên máy
    for (final local in _localMap.values) {
      if (onlineMap.containsKey(local.seriesId) ||
          upcomingMap.containsKey(local.seriesId)) {
        continue;
      }
      final unified = UnifiedHongguoReservation(
        seriesId: local.seriesId,
        title: local.title,
        cover: local.cover,
        intro: local.intro,
        tags: local.tags,
        expectedPublishText: local.expectedPublishText,
        subscribeText: local.subscribeText,
        metricText: local.metricText,
        favoriteText: local.favoriteText,
        totalEpisodes: local.totalEpisodes,
        categoryIds: local.categoryIds,
        sourceCategory: local.sourceCategory,
        isOnline: local.isReleased,
        isCloudSynced: false,
        isLocalSaved: true,
        notifyOnRelease: local.notifyOnRelease,
        reservedAtMs: local.reservedAtMs,
      );
      if (unified.isOnline) {
        onlineMap[local.seriesId] = unified;
      } else {
        upcomingMap[local.seriesId] = unified;
      }
    }

    final upcomingList = upcomingMap.values.toList()
      ..sort((a, b) => b.reservedAtMs.compareTo(a.reservedAtMs));
    final onlineList = onlineMap.values.toList()
      ..sort((a, b) => b.reservedAtMs.compareTo(a.reservedAtMs));

    state.value = HongguoReservationState(
      upcomingItems: List<UnifiedHongguoReservation>.unmodifiable(upcomingList),
      onlineItems: List<UnifiedHongguoReservation>.unmodifiable(onlineList),
      pendingIds: Set<String>.unmodifiable(<String>{
        ..._pendingIds,
        ...cloud.reservationPendingIds,
      }),
      isCheckingReleases: _isCheckingReleases,
      lastReleaseCheckAtMs: _lastReleaseCheckAtMs,
      cloudOnlineError: cloud.onlineReservationsError,
      cloudUpcomingError: cloud.upcomingReservationsError,
    );
  }

  void _trimLocalMap() {
    if (_localMap.length <= _maxLocalItems) return;
    final sorted = _localMap.values.toList()
      ..sort((a, b) => b.reservedAtMs.compareTo(a.reservedAtMs));
    _localMap
      ..clear()
      ..addEntries(sorted.take(_maxLocalItems).map((e) => MapEntry(e.seriesId, e)));
  }

  Future<void> _persistLocal() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final encoded = _localMap.values
          .map((e) => jsonEncode(e.toJson()))
          .toList(growable: false);
      await sp.setStringList(_storageKey, encoded);
    } catch (_) {}
  }

  Future<void> _persistKnownUpcoming() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList(
        _knownCloudUpcomingKey,
        _knownCloudUpcomingIds.toList(growable: false),
      );
    } catch (_) {}
  }
}
