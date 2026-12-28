import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'hongguo_auth_service.dart';
import 'hongguo_device_service.dart';
import 'hongguo_sixgod_signer.dart';
import 'hongguo_v5_constants.dart';

class HongguoCloudProfile {
  final String bizUserId;
  final String userName;
  final String avatarUrl;

  const HongguoCloudProfile({
    required this.bizUserId,
    required this.userName,
    this.avatarUrl = '',
  });
}

class HongguoCloudProgress {
  final String seriesId;
  final String title;
  final String cover;
  final String badge;
  final int totalEpisodes;
  final String episodeId;
  final int episodeIndex; // 1-based trong toàn bộ UI capsub_flutter
  final int positionMs;
  final int durationMs;
  final int updatedAtMs;

  const HongguoCloudProgress({
    required this.seriesId,
    this.title = '',
    this.cover = '',
    this.badge = '',
    this.totalEpisodes = 0,
    required this.episodeId,
    required this.episodeIndex,
    required this.positionMs,
    this.durationMs = 0,
    required this.updatedAtMs,
  });

  HongguoCloudProgress copyWith({
    String? title,
    String? cover,
    String? badge,
    int? totalEpisodes,
  }) {
    return HongguoCloudProgress(
      seriesId: seriesId,
      title: title ?? this.title,
      cover: cover ?? this.cover,
      badge: badge ?? this.badge,
      totalEpisodes: totalEpisodes ?? this.totalEpisodes,
      episodeId: episodeId,
      episodeIndex: episodeIndex,
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAtMs: updatedAtMs,
    );
  }
}

class HongguoCloudFavorite {
  final String seriesId;
  final String title;
  final String cover;
  final String badge;
  final int totalEpisodes;

  const HongguoCloudFavorite({
    required this.seriesId,
    required this.title,
    this.cover = '',
    this.badge = '',
    this.totalEpisodes = 0,
  });
}

class HongguoCloudReservation {
  final String seriesId;
  final String title;
  final String cover;
  final String badge;
  final bool isOnline;
  final String releaseTimeText;
  final String intro;
  final List<String> tags;
  final String subscribeText;
  final String metricText;
  final String favoriteText;
  final int totalEpisodes;
  final List<String> categoryIds;
  final String sourceCategory;

  const HongguoCloudReservation({
    required this.seriesId,
    required this.title,
    this.cover = '',
    this.badge = '',
    required this.isOnline,
    this.releaseTimeText = '',
    this.intro = '',
    this.tags = const <String>[],
    this.subscribeText = '',
    this.metricText = '',
    this.favoriteText = '',
    this.totalEpisodes = 0,
    this.categoryIds = const <String>[],
    this.sourceCategory = '',
  });

  HongguoCloudReservation copyWith({
    String? title,
    String? cover,
    String? badge,
    bool? isOnline,
    String? releaseTimeText,
    String? intro,
    List<String>? tags,
    String? subscribeText,
    String? metricText,
    String? favoriteText,
    int? totalEpisodes,
    List<String>? categoryIds,
    String? sourceCategory,
  }) {
    return HongguoCloudReservation(
      seriesId: seriesId,
      title: title ?? this.title,
      cover: cover ?? this.cover,
      badge: badge ?? this.badge,
      isOnline: isOnline ?? this.isOnline,
      releaseTimeText: releaseTimeText ?? this.releaseTimeText,
      intro: intro ?? this.intro,
      tags: tags ?? this.tags,
      subscribeText: subscribeText ?? this.subscribeText,
      metricText: metricText ?? this.metricText,
      favoriteText: favoriteText ?? this.favoriteText,
      totalEpisodes: totalEpisodes ?? this.totalEpisodes,
      categoryIds: categoryIds ?? this.categoryIds,
      sourceCategory: sourceCategory ?? this.sourceCategory,
    );
  }
}

class HongguoCloudAccountState {
  final int generation;
  final HongguoAccountCredentials? credentials;
  final HongguoCloudProfile? profile;
  final List<HongguoCloudProgress> history;
  final List<HongguoCloudFavorite> favorites;
  final Set<String> favoritePendingIds;
  final List<HongguoCloudReservation> onlineReservations;
  final List<HongguoCloudReservation> upcomingReservations;
  final Set<String> reservationPendingIds;
  final int? lastReservationsSyncAtMs;
  final String? historyError;
  final String? onlineReservationsError;
  final String? upcomingReservationsError;
  final bool isLoading;
  final String? lastError;

  const HongguoCloudAccountState({
    this.generation = 0,
    this.credentials,
    this.profile,
    this.history = const <HongguoCloudProgress>[],
    this.favorites = const <HongguoCloudFavorite>[],
    this.favoritePendingIds = const <String>{},
    this.onlineReservations = const <HongguoCloudReservation>[],
    this.upcomingReservations = const <HongguoCloudReservation>[],
    this.reservationPendingIds = const <String>{},
    this.lastReservationsSyncAtMs,
    this.historyError,
    this.onlineReservationsError,
    this.upcomingReservationsError,
    this.isLoading = false,
    this.lastError,
  });

  bool get isLoggedIn => credentials?.isValid == true;

  bool isFavorite(String seriesId) =>
      favorites.any((f) => f.seriesId == seriesId);

  bool isFavoritePending(String seriesId) =>
      favoritePendingIds.contains(seriesId);

  bool isReserved(String seriesId) =>
      upcomingReservations.any((r) => r.seriesId == seriesId) ||
      onlineReservations.any((r) => r.seriesId == seriesId);

  bool isReservationPending(String seriesId) =>
      reservationPendingIds.contains(seriesId);

  HongguoCloudProgress? progressForSeries(String seriesId) {
    for (final p in history) {
      if (p.seriesId == seriesId) return p;
    }
    return null;
  }

  HongguoCloudAccountState copyWith({
    int? generation,
    HongguoAccountCredentials? credentials,
    bool clearCredentials = false,
    HongguoCloudProfile? profile,
    bool clearProfile = false,
    List<HongguoCloudProgress>? history,
    List<HongguoCloudFavorite>? favorites,
    Set<String>? favoritePendingIds,
    List<HongguoCloudReservation>? onlineReservations,
    List<HongguoCloudReservation>? upcomingReservations,
    Set<String>? reservationPendingIds,
    int? lastReservationsSyncAtMs,
    String? historyError,
    bool clearHistoryError = false,
    String? onlineReservationsError,
    bool clearOnlineError = false,
    String? upcomingReservationsError,
    bool clearUpcomingError = false,
    bool? isLoading,
    String? lastError,
    bool clearError = false,
  }) {
    return HongguoCloudAccountState(
      generation: generation ?? this.generation,
      credentials:
          clearCredentials ? null : (credentials ?? this.credentials),
      profile: clearProfile ? null : (profile ?? this.profile),
      history: history ?? this.history,
      favorites: favorites ?? this.favorites,
      favoritePendingIds: favoritePendingIds ?? this.favoritePendingIds,
      onlineReservations: onlineReservations ?? this.onlineReservations,
      upcomingReservations: upcomingReservations ?? this.upcomingReservations,
      reservationPendingIds:
          reservationPendingIds ?? this.reservationPendingIds,
      lastReservationsSyncAtMs:
          lastReservationsSyncAtMs ?? this.lastReservationsSyncAtMs,
      historyError:
          clearHistoryError ? null : (historyError ?? this.historyError),
      onlineReservationsError: clearOnlineError
          ? null
          : (onlineReservationsError ?? this.onlineReservationsError),
      upcomingReservationsError: clearUpcomingError
          ? null
          : (upcomingReservationsError ?? this.upcomingReservationsError),
      isLoading: isLoading ?? this.isLoading,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }
}

/// Quản lý đồng bộ tài khoản đám mây Hồng Quả (`CloudAccount.kt` & `AccountController.kt`):
/// - Hồ sơ tài khoản (kiểm tra bắt buộc `biz_user_id`, tránh nhầm phiên ẩn danh).
/// - Lịch sử xem đám mây 50 mục + đồng bộ siêu dữ liệu qua `/reading/bookapi/multi-detail/v1/`.
/// - Tủ phim yêu thích 2 chiều kèm đọc kiểm chứng sau khi ghi (`/bookshelf/video/update/v1/` -> `info/v1/`).
/// - Danh sách đặt trước (`is_online=true` và `is_online=false` tách biệt).
/// - Đẩy tiến độ xem lên cloud có debounce 15 giây (`/read_progress/upload/v1/`).
class HongguoCloudAccountService {
  HongguoCloudAccountService._();
  static final HongguoCloudAccountService instance =
      HongguoCloudAccountService._();

  static const String apiBase = 'https://api5-normal-sinfonlinea.fqnovel.com';
  static final RegExp _numericIdRegex = RegExp(r'^[0-9]{1,30}$');

  final ValueNotifier<HongguoCloudAccountState> state =
      ValueNotifier<HongguoCloudAccountState>(
    const HongguoCloudAccountState(),
  );

  Dio? _overrideDio;
  final Dio _defaultDio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 12),
      receiveTimeout: const Duration(seconds: 15),
      validateStatus: (status) => status != null && status < 500,
    ),
  );

  Timer? _debounceTimer;
  HongguoCloudProgress? _pendingUpload;
  int _pendingUploadEpisodeCount = 0;
  String? _lastUploadedSignature;

  Dio get _dio => _overrideDio ?? _defaultDio;

  @visibleForTesting
  void setDioForTesting(Dio? dio) {
    _overrideDio = dio;
  }

  @visibleForTesting
  void resetForTesting() {
    _overrideDio = null;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingUpload = null;
    _lastUploadedSignature = null;
    state.value = const HongguoCloudAccountState();
  }

  /// Khôi phục phiên đăng nhập khi khởi động app / mở trang Hồng Quả.
  Future<void> initialize() async {
    final gen = state.value.generation;
    final creds = await HongguoAuthService.instance.loadCredentials();
    if (gen != state.value.generation || creds == null || !creds.isValid) {
      return;
    }
    state.value = state.value.copyWith(credentials: creds);
    await refreshAll();
  }

  Future<void> onLoginSucceeded(HongguoAccountCredentials credentials) async {
    final nextGen = state.value.generation + 1;
    state.value = HongguoCloudAccountState(
      generation: nextGen,
      credentials: credentials,
      isLoading: true,
    );
    await refreshAll();
  }

  Future<void> logout() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pendingUpload = null;
    _lastUploadedSignature = null;
    await HongguoAuthService.instance.clearCredentials();
    state.value = HongguoCloudAccountState(
      generation: state.value.generation + 1,
    );
  }

  Future<void> refreshAll() async {
    final gen = state.value.generation;
    final creds = state.value.credentials;
    if (creds == null || !creds.isValid) return;

    state.value = state.value.copyWith(isLoading: true, clearError: true);
    try {
      final profile = await fetchProfile(creds);
      if (gen != state.value.generation) return;
      state.value = state.value.copyWith(profile: profile);
    } catch (e) {
      if (gen != state.value.generation) return;
      final isNotProvisioned = e is HongguoAccountNotProvisionedException;
      state.value = state.value.copyWith(
        isLoading: !isNotProvisioned,
        lastError: _sanitizeError(e),
      );
      if (isNotProvisioned) return;
    }

    await Future.wait<void>(<Future<void>>[
      refreshHistory().catchError((_) => const <HongguoCloudProgress>[]),
      refreshFavorites().catchError((_) => const <HongguoCloudFavorite>[]),
      refreshReservations().catchError((_) {}),
    ]);
    if (gen == state.value.generation) {
      state.value = state.value.copyWith(isLoading: false);
    }
  }

  // ==================== HỒ SƠ ====================

  Future<HongguoCloudProfile> fetchProfile([
    HongguoAccountCredentials? explicitCreds,
  ]) async {
    final creds = explicitCreds ?? state.value.credentials;
    if (creds == null || !creds.isValid) {
      throw const HongguoAuthException('Chưa đăng nhập tài khoản Hồng Quả');
    }
    final raw = await _signedRequest(creds, '/reading/user/info/v1/');
    final data = raw['data'];
    if (data is! Map) {
      throw const HongguoAuthException('Hồ sơ tài khoản trống');
    }
    final bizId = data['biz_user_id']?.toString().trim() ?? '';
    if (bizId.isEmpty) {
      throw const HongguoAccountNotProvisionedException();
    }
    return HongguoCloudProfile(
      bizUserId: bizId,
      userName: data['user_name']?.toString() ??
          data['nick_name']?.toString() ??
          'Tài khoản Hồng Quả',
      avatarUrl: data['avatar_url']?.toString() ?? '',
    );
  }

  // ==================== LỊCH SỬ XEM ĐÁM MÂY ====================

  Future<List<HongguoCloudProgress>> refreshHistory() async {
    final gen = state.value.generation;
    final creds = state.value.credentials;
    if (creds == null || !creds.isValid) return const <HongguoCloudProgress>[];

    try {
      var listRaw = await _signedRequest(
        creds,
        '/reading/bookapi/read_progress/list/v1/',
        query: const <String, String>{
          'book_types': '2',
          'limit': '50',
        },
      );
      var rowsRaw = _extractHistoryRows(listRaw);
      var parsed = parseProgressRows(rowsRaw);

      if (parsed.isEmpty && listRaw.isNotEmpty) {
        debugPrint(
          '[HongguoCloud] read_progress/list(book_types=2) trống; keys=${listRaw.keys.toList()}',
        );
        final fallbackRaw = await _signedRequest(
          creds,
          '/reading/bookapi/read_progress/list/v1/',
          query: const <String, String>{
            'limit': '50',
          },
        );
        final fallbackRows = _extractHistoryRows(fallbackRaw);
        parsed = parseProgressRows(fallbackRows, videoOnlyFilter: true);
        if (parsed.isEmpty && fallbackRaw.isNotEmpty) {
          debugPrint(
            '[HongguoCloud] read_progress/list(fallback) trống; keys=${fallbackRaw.keys.toList()}',
          );
        }
      }

      if (parsed.isNotEmpty) {
        final missingIds = parsed
            .where((e) => e.title.isEmpty && _numericIdRegex.hasMatch(e.seriesId))
            .map((e) => e.seriesId)
            .toSet()
            .toList(growable: false);
        if (missingIds.isNotEmpty) {
          try {
            final details = await _fetchMultiDetails(creds, missingIds);
            final favById = <String, HongguoCloudFavorite>{
              for (final f in state.value.favorites) f.seriesId: f,
            };
            parsed = parsed.map((p) {
              final meta = details[p.seriesId];
              final fav = favById[p.seriesId];
              final title = (meta != null && meta.title.isNotEmpty)
                  ? meta.title
                  : (fav?.title ?? '');
              final cover = (meta != null && meta.cover.isNotEmpty)
                  ? meta.cover
                  : (fav?.cover ?? '');
              final epCnt = (meta != null && meta.episodeCount > 0)
                  ? meta.episodeCount
                  : (fav?.totalEpisodes ?? 0);
              return p.copyWith(
                title: title.isNotEmpty ? title : null,
                cover: cover.isNotEmpty ? cover : null,
                totalEpisodes: epCnt > 0 ? epCnt : null,
                badge: epCnt > 0 ? 'Trọn bộ $epCnt tập' : null,
              );
            }).toList(growable: false);
          } catch (e) {
            debugPrint(
              '[HongguoCloud] Bổ sung chi tiết lịch sử lỗi (giữ nguyên danh sách): ${_sanitizeError(e)}',
            );
          }
        }
      }

      if (gen == state.value.generation) {
        state.value = state.value.copyWith(
          history: parsed,
          clearHistoryError: true,
        );
      }
      return parsed;
    } catch (e) {
      debugPrint('[HongguoCloud] refreshHistory lỗi: ${_sanitizeError(e)}');
      if (gen == state.value.generation) {
        state.value = state.value.copyWith(
          historyError: 'Không tải được lịch sử xem (${_sanitizeError(e)})',
        );
      }
      return state.value.history;
    }
  }

  static dynamic _extractHistoryRows(Map<String, dynamic> root) {
    final top = root['video_data'] ??
        root['book_data'] ??
        root['read_progress_list'] ??
        root['progress_list'] ??
        root['data_list'];
    if (top is List) return top;

    final data = root['data'];
    if (data is List) return data;
    if (data is Map) {
      return data['video_data'] ??
          data['book_data'] ??
          data['read_progress_list'] ??
          data['progress_list'] ??
          data['list'] ??
          data['items'] ??
          data['books'] ??
          data['video_list'];
    }
    return null;
  }

  static int _readInt(dynamic value, [int fallback = 0]) {
    if (value == null) return fallback;
    if (value is int) return value;
    if (value is num) return value.toInt();
    final s = value.toString().trim();
    if (s.isEmpty) return fallback;
    return int.tryParse(s) ?? double.tryParse(s)?.toInt() ?? fallback;
  }

  /// Parse dữ liệu `video_data` từ API lịch sử đám mây (giữ chính xác `current_play_time` và chuẩn hoá timestamp sang ms).
  static List<HongguoCloudProgress> parseProgressRows(
    dynamic rows, {
    bool videoOnlyFilter = false,
  }) {
    if (rows is! List) return const <HongguoCloudProgress>[];
    final out = <HongguoCloudProgress>[];
    for (final item in rows) {
      if (item is! Map) continue;
      final nested = item['video_data'] is Map
          ? item['video_data'] as Map
          : (item['book_data'] is Map
                ? item['book_data'] as Map
                : (item['progress_info'] is Map
                      ? item['progress_info'] as Map
                      : item));

      final seriesId = (nested['series_id'] ??
              nested['book_id'] ??
              item['series_id'] ??
              item['book_id'] ??
              nested['drama_id'] ??
              '')
          .toString()
          .trim();
      final vid = (nested['vid'] ??
              nested['item_id'] ??
              nested['video_id'] ??
              item['vid'] ??
              item['item_id'] ??
              '')
          .toString()
          .trim();
      if (seriesId.isEmpty) continue;

      if (videoOnlyFilter) {
        final bookType = _readInt(
          nested['book_type'] ?? item['book_type'],
          vid.isNotEmpty ? 2 : -1,
        );
        if (bookType != 2 && bookType != 3 && vid.isEmpty) {
          continue;
        }
      }

      final vidIndex = _readInt(
        nested['vid_index'] ??
            nested['episode_index'] ??
            item['vid_index'] ??
            item['episode_index'],
        1,
      );
      final epIndex = vidIndex > 0 ? vidIndex : 1;
      final posMs = _readInt(
        nested['current_play_time'] ??
            nested['play_time'] ??
            item['current_play_time'] ??
            item['play_time'],
      );
      final durMs = _readInt(
        nested['current_total_time'] ??
            nested['total_time'] ??
            item['current_total_time'] ??
            item['total_time'],
      );
      var updatedAt = _readInt(
        nested['last_watch_time'] ??
            nested['read_timestamp_ms'] ??
            item['last_watch_time'] ??
            item['read_timestamp_ms'] ??
            nested['modify_time'] ??
            item['modify_time'],
      );
      if (updatedAt > 0 && updatedAt < 100000000000) {
        updatedAt *= 1000;
      }

      final title = (item['series_title'] ??
              nested['series_title'] ??
              nested['book_name'] ??
              item['book_name'] ??
              nested['title'] ??
              item['title'] ??
              '')
          .toString();
      final cover = (item['series_cover_url'] ??
              nested['thumb_url'] ??
              item['thumb_url'] ??
              nested['cover'] ??
              nested['cover_url'] ??
              nested['series_cover'] ??
              item['cover'] ??
              '')
          .toString();

      out.add(
        HongguoCloudProgress(
          seriesId: seriesId,
          title: title,
          cover: cover,
          episodeId: vid,
          episodeIndex: epIndex,
          positionMs: posMs < 0 ? 0 : posMs,
          durationMs: durMs < 0 ? 0 : durMs,
          updatedAtMs: updatedAt,
        ),
      );
    }
    return out;
  }

  // ==================== YÊU THÍCH (TỦ PHIM) + XÁC NHẬN ĐỌC LẠI ====================

  Future<List<HongguoCloudFavorite>> refreshFavorites() async {
    final gen = state.value.generation;
    final creds = state.value.credentials;
    if (creds == null || !creds.isValid) return const <HongguoCloudFavorite>[];

    final raw = await _signedRequest(
      creds,
      '/reading/bookapi/bookshelf/video/info/v1/',
    );
    final data = raw['data'];
    if (data is! Map || !data.containsKey('video_shelf_info')) {
      throw const HongguoAuthException('Định dạng tủ phim yêu thích đã thay đổi');
    }
    final rows = data['video_shelf_info'];
    final result = <HongguoCloudFavorite>[];
    if (rows is List) {
      for (final item in rows) {
        if (item is! Map) continue;
        final video = item['video_data'] is Map ? item['video_data'] as Map : item;
        final id = (video['series_id'] ?? item['series_id'] ?? item['book_id'] ?? '')
            .toString()
            .trim();
        if (id.isEmpty) continue;
        final title = (item['series_title'] ??
                video['series_title'] ??
                video['title'] ??
                item['book_name'] ??
                '')
            .toString();
        final cover = (item['series_cover_url'] ??
                video['cover'] ??
                video['cover_url'] ??
                video['series_cover'] ??
                video['thumb_url'] ??
                item['thumb_url'] ??
                '')
            .toString();
        final epCnt = _readEpisodeCount(video) > 0
            ? _readEpisodeCount(video)
            : _readEpisodeCount(item);
        result.add(
          HongguoCloudFavorite(
            seriesId: id,
            title: title,
            cover: cover,
            totalEpisodes: epCnt,
            badge: epCnt > 0 ? 'Trọn bộ $epCnt tập' : '',
          ),
        );
      }
    }
    if (gen == state.value.generation) {
      final serverIds = result.map((e) => e.seriesId).toSet();
      final nextPending = state.value.favoritePendingIds
          .where((id) => !serverIds.contains(id))
          .toSet();
      state.value = state.value.copyWith(
        favorites: result,
        favoritePendingIds: nextPending,
      );
    }
    return result;
  }

  /// Thêm hoặc xoá khỏi tủ phim cloud kèm read-back verification (idempotent & chống trùng ghi).
  Future<String> setFavorite({
    required String seriesId,
    String title = '',
    required bool add,
  }) async {
    final gen = state.value.generation;
    final creds = state.value.credentials;
    if (creds == null || !creds.isValid) {
      throw const HongguoAuthException('Cần đăng nhập tài khoản để đồng bộ yêu thích');
    }
    if (!_numericIdRegex.hasMatch(seriesId)) {
      throw ArgumentError('Mã phim không hợp lệ');
    }
    if (state.value.isFavoritePending(seriesId)) {
      return 'Đang chờ đồng bộ tủ phim...';
    }

    // Kiểm tra trước trạng thái trên server.
    final currentList = await refreshFavorites();
    if (gen != state.value.generation) return '';
    final alreadyOnShelf = currentList.any((f) => f.seriesId == seriesId);
    if (alreadyOnShelf == add) {
      return add ? 'Đã có trong yêu thích' : 'Đã bỏ yêu thích';
    }

    final entry = <String, dynamic>{
      'book_id': seriesId,
      'book_type': 2,
      'modify_time': DateTime.now().millisecondsSinceEpoch,
      'video_shelf_operate_type': add ? 0 : 1,
      if (!add) 'group_name': '',
    };
    final body = <String, dynamic>{
      'is_cancelled': false,
      'update_bookshelf_video_list': <Map<String, dynamic>>[entry],
      if (add)
        'shark_extra': const <String, String>{
          'enter_from': 'MainFragmentActivity',
          'previous_page': '',
          'page_list': 'MainFragmentActivity',
          'is_active_behavior': 'true',
          'inactive_type': '0',
        },
    };

    final pending = <String>{...state.value.favoritePendingIds, seriesId};
    state.value = state.value.copyWith(favoritePendingIds: pending);

    await _signedRequest(
      creds,
      '/reading/bookapi/bookshelf/video/update/v1/',
      jsonBody: body,
    );

    // Read-back verification theo quy trình AccountFavoriteActionsTest.
    final afterList = await refreshFavorites();
    if (gen != state.value.generation) return '';
    final confirmed = afterList.any((f) => f.seriesId == seriesId) == add;
    if (!confirmed) {
      return add ? 'Đã gửi yêu cầu yêu thích (đang đồng bộ)' : 'Đã gửi yêu cầu bỏ thích';
    }
    final clearedPending = <String>{...state.value.favoritePendingIds}
      ..remove(seriesId);
    state.value = state.value.copyWith(favoritePendingIds: clearedPending);
    return add ? 'Đã lưu vào yêu thích tài khoản' : 'Đã xoá khỏi yêu thích';
  }

  // ==================== ĐẶT TRƯỚC (RESERVATIONS) ====================

  static String _normalizeCoverUrl(String raw) {
    var clean = raw
        .replaceAll(r'\u002F', '/')
        .replaceAll(r'\u0026', '&')
        .replaceAll(r'\/', '/')
        .replaceAll('&amp;', '&')
        .trim();
    if (clean.isEmpty) return '';
    if (clean.startsWith('//')) {
      clean = 'https:$clean';
    } else if (clean.startsWith('http://')) {
      clean = clean.replaceFirst('http://', 'https://');
    }
    return clean;
  }

  static dynamic _extractReservationRows(Map<String, dynamic> root) {
    final top = root['subscribe_items'] ?? root['subscribe_list'];
    if (top is List) return top;

    final data = root['data'];
    if (data == null) return const <dynamic>[];
    if (data is List) return data;
    if (data is Map) {
      if (data.isEmpty) return const <dynamic>[];
      final direct = data['subscribe_items'] ??
          data['subscribe_list'] ??
          data['items'] ??
          data['list'] ??
          data['video_data'] ??
          data['video_list'] ??
          data['calendar_items'];
      if (direct is List) return direct;
      if (direct == null &&
          (data.containsKey('subscribe_items') ||
              data.containsKey('subscribe_list') ||
              data.containsKey('items') ||
              data.containsKey('list') ||
              data.containsKey('has_more'))) {
        return const <dynamic>[];
      }
      return null;
    }
    return null;
  }

  static List<String> _extractReservationTags(Map<dynamic, dynamic> map) {
    final tags = <String>[];
    final seen = <String>{};
    void addTag(dynamic raw) {
      final s = (raw ?? '').toString().trim();
      if (s.isNotEmpty && s != 'null' && seen.add(s)) {
        tags.add(s);
      }
    }

    final rawTags = map['tags'];
    if (rawTags is List) {
      for (final t in rawTags) {
        addTag(t);
      }
    }
    final rawCats = map['category_list'];
    if (rawCats is List) {
      for (final c in rawCats) {
        if (c is Map) addTag(c['name']);
      }
    }
    final rawSchema = map['category_schema'];
    List? schemaList;
    if (rawSchema is List) {
      schemaList = rawSchema;
    } else if (rawSchema is String && rawSchema.trim().startsWith('[')) {
      try {
        final decoded = jsonDecode(rawSchema);
        if (decoded is List) schemaList = decoded;
      } catch (_) {}
    }
    if (schemaList != null) {
      for (final entry in schemaList) {
        if (entry is Map) addTag(entry['name']);
      }
    }
    return tags;
  }

  static List<String> _extractCategoryIds(Map<dynamic, dynamic> map) {
    final ids = <String>[];
    final seen = <String>{};
    void addId(dynamic raw) {
      final s = (raw ?? '').toString().trim();
      if (s.isNotEmpty && s != '0' && s != 'null' && seen.add(s)) {
        ids.add(s);
      }
    }

    final rawCats = map['category_list'];
    if (rawCats is List) {
      for (final c in rawCats) {
        if (c is Map) addId(c['category_id'] ?? c['id']);
      }
    }
    final rawSchema = map['category_schema'];
    List? schemaList;
    if (rawSchema is List) {
      schemaList = rawSchema;
    } else if (rawSchema is String && rawSchema.trim().startsWith('[')) {
      try {
        final decoded = jsonDecode(rawSchema);
        if (decoded is List) schemaList = decoded;
      } catch (_) {}
    }
    if (schemaList != null) {
      for (final entry in schemaList) {
        if (entry is Map) addId(entry['category_id'] ?? entry['id']);
      }
    }
    return ids;
  }

  @visibleForTesting
  static List<HongguoCloudReservation> parseReservationRows(
    dynamic items, {
    required bool online,
  }) {
    if (items is! List) return const <HongguoCloudReservation>[];
    final parsed = <HongguoCloudReservation>[];
    final seen = <String>{};
    for (final row in items) {
      if (row is! Map) continue;
      final sub = row['subscribe_data'] is Map
          ? row['subscribe_data'] as Map
          : (row['video_data'] is Map
                ? row['video_data'] as Map
                : (row['book_data'] is Map ? row['book_data'] as Map : row));
      final sid = (sub['series_id'] ??
              sub['book_id'] ??
              sub['item_id'] ??
              row['series_id'] ??
              row['book_id'] ??
              row['item_id'] ??
              '')
          .toString()
          .trim();
      if (sid.isEmpty || !seen.add(sid)) continue;
      final title = (sub['title'] ??
              sub['series_title'] ??
              sub['series_name'] ??
              sub['book_name'] ??
              row['series_title'] ??
              row['title'] ??
              row['book_name'] ??
              '')
          .toString()
          .trim();
      final cover = _normalizeCoverUrl(
        (sub['cover'] ??
                sub['series_cover'] ??
                sub['series_cover_url'] ??
                sub['cover_url'] ??
                sub['thumb_url'] ??
                row['series_cover_url'] ??
                row['thumb_url'] ??
                row['cover'] ??
                '')
            .toString(),
      );
      final epCnt = _readEpisodeCount(sub) > 0
          ? _readEpisodeCount(sub)
          : _readEpisodeCount(row);
      final releaseText = (sub['release_time_str'] ??
              sub['expected_publish_text'] ??
              sub['expectedPublishText'] ??
              sub['publish_time_str'] ??
              sub['online_time_str'] ??
              sub['sub_title'] ??
              row['release_time_str'] ??
              row['expected_publish_text'] ??
              '')
          .toString()
          .trim();
      final intro = (sub['series_intro'] ??
              sub['abstract'] ??
              sub['description'] ??
              sub['intro'] ??
              row['abstract'] ??
              '')
          .toString()
          .trim();
      final tags = _extractReservationTags(sub);
      final fallbackTags =
          tags.isNotEmpty ? tags : _extractReservationTags(row);
      final catIds = _extractCategoryIds(sub);
      final fallbackCatIds =
          catIds.isNotEmpty ? catIds : _extractCategoryIds(row);
      final subscribeText = (sub['subscribe_text'] ??
              sub['subscribe_count_str'] ??
              row['subscribe_text'] ??
              '')
          .toString()
          .trim();
      final metricText = (sub['primary_metric_text'] ??
              sub['heat_text'] ??
              sub['rec_text'] ??
              '')
          .toString()
          .trim();
      final favoriteText =
          (sub['favorite_text'] ?? row['favorite_text'] ?? '').toString().trim();

      parsed.add(
        HongguoCloudReservation(
          seriesId: sid,
          title: title,
          cover: cover,
          badge: epCnt > 0 ? 'Trọn bộ $epCnt tập' : '',
          isOnline: online,
          releaseTimeText: releaseText,
          intro: intro,
          tags: fallbackTags,
          subscribeText: subscribeText,
          metricText: metricText,
          favoriteText: favoriteText,
          totalEpisodes: epCnt,
          categoryIds: fallbackCatIds,
        ),
      );
    }
    return parsed;
  }

  Future<void> refreshReservations() async {
    final gen = state.value.generation;
    final creds = state.value.credentials;
    if (creds == null || !creds.isValid) return;

    await Future.wait<void>(<Future<void>>[
      _fetchReservationsCategory(creds, online: true, generation: gen),
      _fetchReservationsCategory(creds, online: false, generation: gen),
    ]);
    if (gen == state.value.generation) {
      state.value = state.value.copyWith(
        lastReservationsSyncAtMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  Future<void> _fetchReservationsCategory(
    HongguoAccountCredentials creds, {
    required bool online,
    required int generation,
  }) async {
    try {
      const pageSize = 20;
      const maxPages = 5;
      var offset = 0;
      var subscribeOffset = 0;
      final collected = <HongguoCloudReservation>[];
      final seenIds = <String>{};

      for (var page = 0; page < maxPages; page++) {
        final raw = await _signedRequest(
          creds,
          '/reading/user/subscribe/list/v0/',
          query: <String, String>{
            'offset': offset.toString(),
            'limit': pageSize.toString(),
            'is_online': online.toString(),
            'tab_type': '13',
            'subscribe_order_type': '0',
            'swipe_type': '0',
            'need_calendar_schema': 'false',
            'subscribe_offset': subscribeOffset.toString(),
          },
        );
        final items = _extractReservationRows(raw);
        if (items == null) {
          final data = raw['data'];
          final keys = data is Map ? data.keys.toList() : raw.keys.toList();
          debugPrint(
            '[HongguoCloud] subscribe/list(online=$online) schema lạ: keys=$keys',
          );
          throw HongguoAuthException(
            'Danh sách đặt trước có định dạng lạ (keys=${keys.join(",")})',
          );
        }

        final pageItems = parseReservationRows(items, online: online);
        var addedThisPage = 0;
        for (final item in pageItems) {
          if (seenIds.add(item.seriesId)) {
            collected.add(item);
            addedThisPage++;
          }
        }

        final dataMap = raw['data'] is Map ? raw['data'] as Map : const {};
        final hasMoreRaw = dataMap['has_more'];
        final hasMore = hasMoreRaw == true ||
            hasMoreRaw?.toString() == 'true' ||
            hasMoreRaw?.toString() == '1';
        final nextOffset = _readInt(
          dataMap['next_offset'] ?? dataMap['offset'],
          offset + pageItems.length,
        );
        final nextSubOffset = _readInt(
          dataMap['next_subscribe_offset'] ?? dataMap['subscribe_offset'],
          subscribeOffset + pageItems.length,
        );

        if (addedThisPage == 0 ||
            !hasMore ||
            (pageItems.length < pageSize && hasMoreRaw == null)) {
          break;
        }
        if (nextOffset <= offset && nextSubOffset <= subscribeOffset) {
          break;
        }
        offset = nextOffset > offset ? nextOffset : offset + pageSize;
        subscribeOffset = nextSubOffset > subscribeOffset
            ? nextSubOffset
            : subscribeOffset + pageSize;
      }

      var parsed = collected;
      if (parsed.isNotEmpty) {
        final missing = parsed
            .where(
              (r) =>
                  (r.title.isEmpty ||
                      r.cover.isEmpty ||
                      (online && r.badge.isEmpty)) &&
                  _numericIdRegex.hasMatch(r.seriesId),
            )
            .map((r) => r.seriesId)
            .toSet()
            .toList(growable: false);
        if (missing.isNotEmpty) {
          try {
            final details = await _fetchMultiDetails(creds, missing);
            parsed = parsed.map((r) {
              final d = details[r.seriesId];
              if (d == null) return r;
              final epCnt =
                  r.totalEpisodes > 0 ? r.totalEpisodes : d.episodeCount;
              return r.copyWith(
                title: r.title.isNotEmpty ? r.title : d.title,
                cover: r.cover.isNotEmpty
                    ? r.cover
                    : _normalizeCoverUrl(d.cover),
                totalEpisodes: epCnt,
                badge: r.badge.isNotEmpty
                    ? r.badge
                    : (epCnt > 0 ? 'Trọn bộ $epCnt tập' : ''),
              );
            }).toList(growable: false);
          } catch (_) {}
        }
      }

      if (generation != state.value.generation) return;
      if (online) {
        state.value = state.value.copyWith(
          onlineReservations: parsed,
          clearOnlineError: true,
        );
      } else {
        state.value = state.value.copyWith(
          upcomingReservations: parsed,
          clearUpcomingError: true,
        );
      }
    } catch (e) {
      if (generation != state.value.generation) return;
      final msg = 'Đọc danh sách đặt trước thất bại (${_sanitizeError(e)})';
      if (online) {
        state.value = state.value.copyWith(onlineReservationsError: msg);
      } else {
        state.value = state.value.copyWith(upcomingReservationsError: msg);
      }
    }
  }

  /// Đặt trước trên tài khoản Hồng Quả Cloud (`op_type = 1`) và đọc kiểm chứng lại danh sách.
  Future<bool> reserveSeries(String seriesId) async {
    return setReservation(seriesId, reserve: true);
  }

  /// Hủy đặt trước trên tài khoản Hồng Quả Cloud (`op_type = 2`) và đọc kiểm chứng lại danh sách.
  Future<bool> unreserveSeries(String seriesId) async {
    return setReservation(seriesId, reserve: false);
  }

  /// Gửi thao tác đặt trước (`reserve: true`) hoặc hủy đặt trước (`reserve: false`).
  /// Trả về `true` nếu trạng thái trên server đã khớp sau khi đọc lại danh sách.
  Future<bool> setReservation(
    String seriesId, {
    required bool reserve,
  }) async {
    final creds = state.value.credentials;
    if (creds == null || !creds.isValid) {
      if (!reserve) return false;
      throw const HongguoAuthException(
        'Chưa đăng nhập tài khoản Hồng Quả để đồng bộ đặt trước',
      );
    }
    final cleanId = seriesId.trim();
    final idInt = int.tryParse(cleanId);
    if (idInt == null) return false;
    if (state.value.isReservationPending(cleanId)) {
      return state.value.isReserved(cleanId) == reserve;
    }

    final pending = <String>{...state.value.reservationPendingIds, cleanId};
    state.value = state.value.copyWith(reservationPendingIds: pending);
    try {
      await _signedRequest(
        creds,
        '/reading/bookapi/search/uncover_subscribe/v1/',
        jsonBody: <String, dynamic>{
          'item_id': idInt,
          'item_type': 3,
          'op_type': reserve ? 1 : 2,
          'subscribe_source': 0,
        },
        gzipBody: true,
      );
      await refreshReservations();
      final exists = state.value.isReserved(cleanId);
      return reserve ? exists : !exists;
    } finally {
      final cleared = <String>{...state.value.reservationPendingIds}
        ..remove(cleanId);
      state.value = state.value.copyWith(reservationPendingIds: cleared);
    }
  }

  // ==================== ĐỒNG BỘ TIẾN ĐỘ XEM (DEBOUNCED UPLOAD) ====================

  /// Lên lịch đẩy tiến độ lên cloud (gom 15s để tránh gọi mạng liên tục khi đang phát).
  void scheduleProgressUpload(
    HongguoCloudProgress progress, {
    int episodeCount = 0,
  }) {
    if (!state.value.isLoggedIn) return;
    _pendingUpload = progress;
    _pendingUploadEpisodeCount = episodeCount;
    _debounceTimer ??= Timer(const Duration(seconds: 15), () {
      _debounceTimer = null;
      unawaited(flushPendingProgress());
    });
  }

  Future<void> flushPendingProgress() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final pending = _pendingUpload;
    if (pending == null || !state.value.isLoggedIn) return;
    _pendingUpload = null;
    try {
      await uploadProgressNow(pending, episodeCount: _pendingUploadEpisodeCount);
    } catch (e) {
      debugPrint('[HongguoCloud] Upload tiến độ nền lỗi: ${_sanitizeError(e)}');
    }
  }

  /// Đẩy tiến độ xem lên cloud ngay lập tức (dùng khi tạm dừng, chuyển tập, thoát màn hình).
  Future<void> uploadProgressNow(
    HongguoCloudProgress progress, {
    int episodeCount = 0,
  }) async {
    final creds = state.value.credentials;
    if (creds == null || !creds.isValid) return;
    if (!_numericIdRegex.hasMatch(progress.seriesId) ||
        !_numericIdRegex.hasMatch(progress.episodeId)) {
      return;
    }

    final sig =
        '${progress.seriesId}:${progress.episodeId}:${progress.episodeIndex}:${progress.positionMs ~/ 2000}';
    if (_lastUploadedSignature == sig) return;

    final rate = progress.durationMs > 0
        ? (progress.positionMs / progress.durationMs).clamp(0.0, 1.0)
        : 0.0;

    final entry = <String, dynamic>{
      'book_id': progress.seriesId,
      'item_id': progress.episodeId,
      'vid_index': progress.episodeIndex > 0 ? progress.episodeIndex : 1,
      'current_play_time': progress.positionMs < 0 ? 0 : progress.positionMs,
      'current_total_time': progress.durationMs < 0 ? 0 : progress.durationMs,
      'episode_count': episodeCount,
      'read_timestamp_ms': progress.updatedAtMs,
      'book_type': 2,
      'progress_rate': rate.toString(),
      'player_cumulative_total_duration':
          progress.positionMs < 0 ? 0 : progress.positionMs,
    };

    await _signedRequest(
      creds,
      '/reading/bookapi/read_progress/upload/v1/',
      jsonBody: <String, dynamic>{
        'books': <Map<String, dynamic>>[entry],
        'write_mode': 1,
      },
    );
    _lastUploadedSignature = sig;
  }

  // ==================== NETWORK HELPERS ====================

  Future<Map<String, ({String title, String cover, int episodeCount})>>
      _fetchMultiDetails(
    HongguoAccountCredentials creds,
    List<String> seriesIds,
  ) async {
    if (seriesIds.isEmpty) {
      return const <String, ({String title, String cover, int episodeCount})>{};
    }
    final map = <String, ({String title, String cover, int episodeCount})>{};
    const chunkSize = 20;
    for (var i = 0; i < seriesIds.length; i += chunkSize) {
      final chunk = seriesIds.sublist(
        i,
        (i + chunkSize) > seriesIds.length ? seriesIds.length : (i + chunkSize),
      );
      try {
        final raw = await _signedRequest(
          creds,
          '/reading/bookapi/multi-detail/v1/',
          query: <String, String>{
            'book_id': chunk.join(','),
            'book_type': '2',
          },
        );
        final rows = raw['data'] ?? raw['book_data'];
        if (rows is List) {
          for (final row in rows) {
            if (row is! Map) continue;
            final id =
                (row['book_id'] ?? row['series_id'] ?? '').toString().trim();
            if (id.isEmpty) continue;
            map[id] = (
              title: (row['book_name'] ??
                      row['series_title'] ??
                      row['title'] ??
                      '')
                  .toString(),
              cover: (row['thumb_url'] ??
                      row['series_cover'] ??
                      row['series_cover_url'] ??
                      row['cover_url'] ??
                      '')
                  .toString(),
              episodeCount: _readEpisodeCount(row),
            );
          }
        }
      } catch (e) {
        debugPrint(
          '[HongguoCloud] _fetchMultiDetails batch lỗi: ${_sanitizeError(e)}',
        );
      }
    }
    return map;
  }

  Future<Map<String, dynamic>> _signedRequest(
    HongguoAccountCredentials creds,
    String path, {
    Map<String, String> query = const <String, String>{},
    Map<String, dynamic>? jsonBody,
    bool gzipBody = false,
  }) async {
    final device = await HongguoDeviceService.instance.getOrRegisterDevice();
    final effectiveDid = (creds.deviceId.isNotEmpty && creds.deviceId != '0')
        ? creds.deviceId
        : device.deviceId;
    final effectiveIid = (creds.installId.isNotEmpty && creds.installId != '0')
        ? creds.installId
        : device.installId;

    final isPost = jsonBody != null;
    final List<int>? wireBytes;
    if (isPost) {
      final rawBytes = utf8.encode(jsonEncode(jsonBody));
      wireBytes = gzipBody ? gzip.encode(rawBytes) : rawBytes;
    } else {
      wireBytes = null;
    }

    // Đồng bộ tham số thiết bị chuẩn (aid=8662, app_name=novelread, version...)
    // theo CloudAccount.kt; thiếu các tham số này server trả mã 100103.
    final versionCode = isPost ? '73932' : '72232';
    final versionName = isPost ? '7.3.9.32' : '7.2.2.32';
    final mergedQuery = <String, String>{
      ...HongguoV5Constants.v3DeviceDefaults,
      'version_code': versionCode,
      'manifest_version_code': versionCode,
      'update_version_code': versionCode,
      'pv_player': versionCode,
      'version_name': versionName,
      'device_id': effectiveDid,
      'iid': effectiveIid,
      ...query,
    };

    final baseUri = Uri.parse('$apiBase$path').replace(
      queryParameters: mergedQuery,
    );

    final signed = HongguoSixgodSigner.signRequest(
      url: baseUri.toString(),
      body: wireBytes,
      deviceId: effectiveDid,
      installId: effectiveIid,
      includeHelios: true,
      versionName: versionName,
      userAgentOverride:
          isPost ? HongguoV5Constants.videoUa : HongguoV5Constants.appUa,
    );

    final headers = <String, String>{
      ...signed.headers,
      'Cookie': creds.cookie,
      'Accept-Encoding': 'gzip',
    };

    final Response<String> res;
    if (wireBytes != null) {
      if (gzipBody) {
        headers['Content-Encoding'] = 'gzip';
      }
      res = await _dio.post<String>(
        signed.signedUrl,
        data: Stream<List<int>>.fromIterable(<List<int>>[wireBytes]),
        options: Options(
          headers: <String, dynamic>{
            ...headers,
            Headers.contentLengthHeader: wireBytes.length,
          },
          responseType: ResponseType.plain,
        ),
      );
    } else {
      res = await _dio.get<String>(
        signed.signedUrl,
        options: Options(headers: headers, responseType: ResponseType.plain),
      );
    }

    final text = res.data ?? '';
    final stage = switch (path) {
      '/reading/user/info/v1/' => 'Hồ sơ tài khoản',
      '/reading/bookapi/read_progress/list/v1/' => 'Lịch sử xem đám mây',
      '/reading/bookapi/multi-detail/v1/' => 'Chi tiết phim đám mây',
      '/reading/user/subscribe/list/v0/' => 'Danh sách đặt trước',
      '/reading/bookapi/search/uncover_subscribe/v1/' => 'Thao tác đặt trước',
      _ => 'Tài khoản đám mây',
    };
    if (text.trim().isEmpty) {
      throw HongguoAuthException(
        '$stage trả về phản hồi rỗng (HTTP ${res.statusCode ?? 0}/0B)',
      );
    }

    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw HongguoAuthException('$stage trả dữ liệu không hợp lệ');
    }
    if (decoded is! Map) {
      throw HongguoAuthException('$stage sai cấu trúc dữ liệu');
    }
    final root = Map<String, dynamic>.from(decoded);
    final code = _readInt(root['code']);
    if (code != 0) {
      if (code == 101144) {
        throw const HongguoAuthException(
          'Máy chủ Hồng Quả chặn đồng bộ ghi (HIT_SHARK_RULE • mã 101144). Bạn vẫn có thể lưu nhắc lịch trên máy.',
          errorCode: 101144,
        );
      }
      final serverMsg = (root['message'] ?? root['msg'] ?? '').toString().trim();
      final detail = serverMsg.isNotEmpty ? ' • $serverMsg' : '';
      throw HongguoAuthException(
        '$stage bị từ chối (mã lỗi $code$detail)',
        errorCode: code,
      );
    }
    return root;
  }

  static int _readEpisodeCount(Map<dynamic, dynamic> row) {
    for (final key in const <String>[
      'episode_cnt',
      'episode_count',
      'drama_chapter_number',
    ]) {
      final v = _readInt(row[key]);
      if (v > 0) return v;
    }
    return 0;
  }

  static String _sanitizeError(Object error) {
    final s = error.toString();
    if (s.contains('sessionid') || s.contains('https://')) {
      return 'Lỗi kết nối máy chủ tài khoản Hồng Quả';
    }
    return s;
  }
}
