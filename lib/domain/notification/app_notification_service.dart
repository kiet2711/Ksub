import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Phân loại thông báo trong trung tâm thông báo Ksub.
enum AppNotificationType {
  release('release'),
  upcomingReminder('upcoming_reminder'),
  processingDone('processing_done'),
  processingError('processing_error'),
  watchBreak('watch_break'),
  system('system');

  final String key;
  const AppNotificationType(this.key);

  static AppNotificationType fromKey(String? raw) {
    for (final t in AppNotificationType.values) {
      if (t.key == raw) return t;
    }
    return AppNotificationType.system;
  }

  String get label => switch (this) {
    AppNotificationType.release => 'Lên sóng',
    AppNotificationType.upcomingReminder => 'Nhắc lịch',
    AppNotificationType.processingDone => 'Xử lý AI',
    AppNotificationType.processingError => 'Lỗi AI',
    AppNotificationType.watchBreak => 'Nghỉ ngơi',
    AppNotificationType.system => 'Hệ thống',
  };
}

/// Một mục thông báo lưu trong hộp thư in-app.
class AppNotificationItem {
  final String id;
  final String title;
  final String body;
  final AppNotificationType type;
  final int createdAtMs;
  final bool isRead;
  final String seriesId;
  final String payloadRoute;
  final String coverUrl;
  final String badgeText;
  final String dedupeKey;

  const AppNotificationItem({
    required this.id,
    required this.title,
    required this.body,
    required this.type,
    required this.createdAtMs,
    this.isRead = false,
    this.seriesId = '',
    this.payloadRoute = '',
    this.coverUrl = '',
    this.badgeText = '',
    this.dedupeKey = '',
  });

  AppNotificationItem copyWith({
    bool? isRead,
    String? title,
    String? body,
    String? badgeText,
  }) {
    return AppNotificationItem(
      id: id,
      title: title ?? this.title,
      body: body ?? this.body,
      type: type,
      createdAtMs: createdAtMs,
      isRead: isRead ?? this.isRead,
      seriesId: seriesId,
      payloadRoute: payloadRoute,
      coverUrl: coverUrl,
      badgeText: badgeText ?? this.badgeText,
      dedupeKey: dedupeKey,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'body': body,
    'type': type.key,
    'createdAtMs': createdAtMs,
    'isRead': isRead,
    'seriesId': seriesId,
    'payloadRoute': payloadRoute,
    'coverUrl': coverUrl,
    'badgeText': badgeText,
    'dedupeKey': dedupeKey,
  };

  factory AppNotificationItem.fromJson(Map<String, dynamic> json) {
    return AppNotificationItem(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      body: (json['body'] ?? '').toString(),
      type: AppNotificationType.fromKey(json['type']?.toString()),
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      isRead: json['isRead'] == true,
      seriesId: (json['seriesId'] ?? '').toString(),
      payloadRoute: (json['payloadRoute'] ?? '').toString(),
      coverUrl: (json['coverUrl'] ?? '').toString(),
      badgeText: (json['badgeText'] ?? '').toString(),
      dedupeKey: (json['dedupeKey'] ?? '').toString(),
    );
  }
}

/// Cài đặt thông báo toàn ứng dụng.
class AppNotificationSettings {
  final bool enabled;
  final bool systemPushEnabled;
  final bool releaseAlertsEnabled;
  final bool upcomingReminderEnabled;
  final bool processingAlertsEnabled;
  final bool watchBreakReminderEnabled;
  final int watchBreakMinutes;

  const AppNotificationSettings({
    this.enabled = true,
    this.systemPushEnabled = true,
    this.releaseAlertsEnabled = true,
    this.upcomingReminderEnabled = true,
    this.processingAlertsEnabled = true,
    this.watchBreakReminderEnabled = false,
    this.watchBreakMinutes = 60,
  });

  AppNotificationSettings copyWith({
    bool? enabled,
    bool? systemPushEnabled,
    bool? releaseAlertsEnabled,
    bool? upcomingReminderEnabled,
    bool? processingAlertsEnabled,
    bool? watchBreakReminderEnabled,
    int? watchBreakMinutes,
  }) {
    return AppNotificationSettings(
      enabled: enabled ?? this.enabled,
      systemPushEnabled: systemPushEnabled ?? this.systemPushEnabled,
      releaseAlertsEnabled: releaseAlertsEnabled ?? this.releaseAlertsEnabled,
      upcomingReminderEnabled:
          upcomingReminderEnabled ?? this.upcomingReminderEnabled,
      processingAlertsEnabled:
          processingAlertsEnabled ?? this.processingAlertsEnabled,
      watchBreakReminderEnabled:
          watchBreakReminderEnabled ?? this.watchBreakReminderEnabled,
      watchBreakMinutes:
          (watchBreakMinutes ?? this.watchBreakMinutes).clamp(15, 240),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'enabled': enabled,
    'systemPushEnabled': systemPushEnabled,
    'releaseAlertsEnabled': releaseAlertsEnabled,
    'upcomingReminderEnabled': upcomingReminderEnabled,
    'processingAlertsEnabled': processingAlertsEnabled,
    'watchBreakReminderEnabled': watchBreakReminderEnabled,
    'watchBreakMinutes': watchBreakMinutes,
  };

  factory AppNotificationSettings.fromJson(Map<String, dynamic> json) {
    return AppNotificationSettings(
      enabled: json['enabled'] != false,
      systemPushEnabled: json['systemPushEnabled'] != false,
      releaseAlertsEnabled: json['releaseAlertsEnabled'] != false,
      upcomingReminderEnabled: json['upcomingReminderEnabled'] != false,
      processingAlertsEnabled: json['processingAlertsEnabled'] != false,
      watchBreakReminderEnabled: json['watchBreakReminderEnabled'] == true,
      watchBreakMinutes:
          ((json['watchBreakMinutes'] as num?)?.toInt() ?? 60).clamp(15, 240),
    );
  }
}

/// Trung tâm quản lý thông báo in-app + thông báo hệ thống (Android/iOS) của Ksub.
/// Không phụ thuộc plugin bên ngoài — dùng MethodChannel `com.ksub.app/notifications`.
class AppNotificationService {
  AppNotificationService._();
  static final AppNotificationService instance = AppNotificationService._();

  static const MethodChannel _channel = MethodChannel(
    'com.ksub.app/notifications',
  );
  static const String _itemsKey = 'ksub_notifications_v1';
  static const String _settingsKey = 'ksub_notification_settings_v1';
  static const int _maxStoredItems = 100;

  final ValueNotifier<List<AppNotificationItem>> notifications =
      ValueNotifier<List<AppNotificationItem>>(const <AppNotificationItem>[]);
  final ValueNotifier<int> unreadCount = ValueNotifier<int>(0);
  final ValueNotifier<AppNotificationSettings> settings =
      ValueNotifier<AppNotificationSettings>(const AppNotificationSettings());
  final ValueNotifier<String> systemPermissionStatus = ValueNotifier<String>(
    'unknown',
  );

  void Function(String payloadRoute)? onNotificationTap;
  String? _pendingLaunchPayload;
  bool _initialized = false;
  bool _channelHandlerBound = false;
  int _continuousWatchStartMs = 0;
  int _lastBreakNotifiedAtMs = 0;

  bool get _isMobilePlatform => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  @visibleForTesting
  void resetForTesting() {
    _initialized = false;
    _pendingLaunchPayload = null;
    _continuousWatchStartMs = 0;
    _lastBreakNotifiedAtMs = 0;
    onNotificationTap = null;
    notifications.value = const <AppNotificationItem>[];
    unreadCount.value = 0;
    settings.value = const AppNotificationSettings();
    systemPermissionStatus.value = 'unknown';
  }

  Future<void> initialize() async {
    _bindChannelHandlerIfNeeded();
    if (_initialized) return;
    _initialized = true;

    try {
      final sp = await SharedPreferences.getInstance();
      final rawSettings = sp.getString(_settingsKey);
      if (rawSettings != null && rawSettings.trim().isNotEmpty) {
        final decoded = jsonDecode(rawSettings);
        if (decoded is Map) {
          settings.value = AppNotificationSettings.fromJson(
            Map<String, dynamic>.from(decoded),
          );
        }
      }
      final rawItems = sp.getStringList(_itemsKey) ?? const <String>[];
      final loaded = <AppNotificationItem>[];
      for (final s in rawItems) {
        try {
          final decoded = jsonDecode(s);
          if (decoded is Map) {
            final item = AppNotificationItem.fromJson(
              Map<String, dynamic>.from(decoded),
            );
            if (item.id.isNotEmpty) {
              loaded.add(item);
            }
          }
        } catch (_) {}
      }
      loaded.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
      _emitItems(loaded.take(_maxStoredItems).toList(growable: false));
    } catch (e) {
      debugPrint('[AppNotification] initialize lỗi: $e');
    }

    if (_isMobilePlatform) {
      unawaited(checkSystemPermission());
      try {
        final initialPayload = await _channel.invokeMethod<String>(
          'getInitialNotificationPayload',
        );
        if (initialPayload != null && initialPayload.trim().isNotEmpty) {
          _dispatchTap(initialPayload.trim());
        }
      } catch (_) {}
    }
  }

  void _bindChannelHandlerIfNeeded() {
    if (_channelHandlerBound) return;
    _channelHandlerBound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onNotificationTap') {
        final payload = call.arguments?.toString().trim() ?? '';
        if (payload.isNotEmpty) {
          _dispatchTap(payload);
        }
      }
    });
  }

  void _dispatchTap(String payload) {
    final cb = onNotificationTap;
    if (cb != null) {
      cb(payload);
    } else {
      _pendingLaunchPayload = payload;
    }
  }

  /// Tiêu thụ payload từ thông báo mở app (khi UI đã sẵn sàng nhận điều hướng).
  String? consumePendingTapPayload() {
    final p = _pendingLaunchPayload;
    _pendingLaunchPayload = null;
    return p;
  }

  Future<String> checkSystemPermission() async {
    if (!_isMobilePlatform) {
      systemPermissionStatus.value = 'granted';
      return 'granted';
    }
    try {
      final res = await _channel.invokeMethod<String>('checkPermission');
      final status = (res == 'granted' || res == 'denied') ? res! : 'unknown';
      systemPermissionStatus.value = status;
      return status;
    } catch (_) {
      return systemPermissionStatus.value;
    }
  }

  Future<bool> requestSystemPermission() async {
    if (!_isMobilePlatform) {
      systemPermissionStatus.value = 'granted';
      return true;
    }
    try {
      final granted =
          await _channel.invokeMethod<bool>('requestPermission') ?? false;
      systemPermissionStatus.value = granted ? 'granted' : 'denied';
      return granted;
    } catch (_) {
      return false;
    }
  }

  Future<void> openSystemNotificationSettings() async {
    if (!_isMobilePlatform) return;
    try {
      await _channel.invokeMethod<void>('openNotificationSettings');
    } catch (_) {}
  }

  Future<void> updateSettings(AppNotificationSettings next) async {
    settings.value = next;
    if (!next.watchBreakReminderEnabled) {
      _continuousWatchStartMs = 0;
    }
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_settingsKey, jsonEncode(next.toJson()));
    } catch (_) {}
  }

  bool _isTypeEnabled(AppNotificationType type) {
    final s = settings.value;
    if (!s.enabled) return false;
    return switch (type) {
      AppNotificationType.release => s.releaseAlertsEnabled,
      AppNotificationType.upcomingReminder => s.upcomingReminderEnabled,
      AppNotificationType.processingDone ||
      AppNotificationType.processingError => s.processingAlertsEnabled,
      AppNotificationType.watchBreak => s.watchBreakReminderEnabled,
      AppNotificationType.system => true,
    };
  }

  /// Đẩy thông báo mới vào hộp thư in-app và hiển thị banner hệ thống nếu được phép.
  /// Trả về `true` nếu thông báo được thêm mới (không bị chặn cài đặt hoặc trùng `dedupeKey`).
  Future<bool> push({
    required String title,
    required String body,
    required AppNotificationType type,
    String seriesId = '',
    String payloadRoute = '',
    String coverUrl = '',
    String badgeText = '',
    String dedupeKey = '',
    bool forceSystemBanner = false,
  }) async {
    if (!_initialized) {
      await initialize();
    }
    if (!forceSystemBanner && !_isTypeEnabled(type)) {
      return false;
    }

    final cleanDedupe = dedupeKey.trim();
    if (cleanDedupe.isNotEmpty &&
        notifications.value.any((n) => n.dedupeKey == cleanDedupe)) {
      return false;
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final item = AppNotificationItem(
      id: '${now}_${notifications.value.length}',
      title: title.trim(),
      body: body.trim(),
      type: type,
      createdAtMs: now,
      isRead: false,
      seriesId: seriesId.trim(),
      payloadRoute: payloadRoute.trim(),
      coverUrl: coverUrl.trim(),
      badgeText: badgeText.trim(),
      dedupeKey: cleanDedupe,
    );

    final next = <AppNotificationItem>[
      item,
      ...notifications.value,
    ].take(_maxStoredItems).toList(growable: false);
    _emitItems(next);
    await _persistItems(next);

    if (forceSystemBanner ||
        (settings.value.enabled && settings.value.systemPushEnabled)) {
      await _showSystemBanner(item);
    }
    return true;
  }

  Future<void> _showSystemBanner(AppNotificationItem item) async {
    if (!_isMobilePlatform) return;
    try {
      await _channel.invokeMethod<void>('showNotification', <String, dynamic>{
        'id': item.id.hashCode & 0x7fffffff,
        'title': item.title,
        'body': item.body,
        'payload': item.payloadRoute.isNotEmpty
            ? item.payloadRoute
            : (item.seriesId.isNotEmpty ? 'hongguo_series:${item.seriesId}' : ''),
      });
    } catch (e) {
      debugPrint('[AppNotification] showNotification lỗi: $e');
    }
  }

  /// Lên lịch thông báo hệ thống nhắc ngày dự kiến lên sóng (best-effort trên Android/iOS).
  Future<void> scheduleNotification({
    required String id,
    required String title,
    required String body,
    required DateTime triggerAt,
    String payloadRoute = '',
  }) async {
    if (!_isMobilePlatform) return;
    if (!settings.value.enabled ||
        !settings.value.systemPushEnabled ||
        !settings.value.upcomingReminderEnabled) {
      return;
    }
    if (triggerAt.isBefore(DateTime.now().add(const Duration(seconds: 15)))) {
      return;
    }
    try {
      await _channel.invokeMethod<void>(
        'scheduleNotification',
        <String, dynamic>{
          'key': id,
          'id': id.hashCode & 0x7fffffff,
          'title': title,
          'body': body,
          'triggerAtMs': triggerAt.millisecondsSinceEpoch,
          'payload': payloadRoute,
        },
      );
    } catch (e) {
      debugPrint('[AppNotification] scheduleNotification lỗi: $e');
    }
  }

  Future<void> cancelScheduledNotification(String id) async {
    if (!_isMobilePlatform) return;
    try {
      await _channel.invokeMethod<void>(
        'cancelNotification',
        <String, dynamic>{
          'key': id,
          'id': id.hashCode & 0x7fffffff,
        },
      );
    } catch (_) {}
  }

  /// Nhắc nghỉ ngơi khi xem phim liên tục (tương tự 健康观剧 của Hồng Quả gốc).
  Future<void> trackActiveViewingSession({bool active = true}) async {
    if (!settings.value.enabled || !settings.value.watchBreakReminderEnabled) {
      _continuousWatchStartMs = 0;
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!active) {
      _continuousWatchStartMs = 0;
      return;
    }
    if (_continuousWatchStartMs == 0) {
      _continuousWatchStartMs = now;
      return;
    }
    final thresholdMs = settings.value.watchBreakMinutes * 60 * 1000;
    if (now - _continuousWatchStartMs >= thresholdMs &&
        now - _lastBreakNotifiedAtMs >= thresholdMs) {
      _lastBreakNotifiedAtMs = now;
      _continuousWatchStartMs = now;
      await push(
        title: 'Đã xem phim ${settings.value.watchBreakMinutes} phút',
        body: 'Bạn hãy nghỉ mắt vài phút rồi tiếp tục thưởng thức phim nhé!',
        type: AppNotificationType.watchBreak,
        dedupeKey: 'break_${now ~/ thresholdMs}',
      );
    }
  }

  Future<void> markAsRead(String id) async {
    final next = notifications.value
        .map((n) => n.id == id ? n.copyWith(isRead: true) : n)
        .toList(growable: false);
    _emitItems(next);
    await _persistItems(next);
  }

  Future<void> markAllAsRead() async {
    if (unreadCount.value == 0) return;
    final next = notifications.value
        .map((n) => n.isRead ? n : n.copyWith(isRead: true))
        .toList(growable: false);
    _emitItems(next);
    await _persistItems(next);
  }

  Future<void> remove(String id) async {
    final next = notifications.value
        .where((n) => n.id != id)
        .toList(growable: false);
    _emitItems(next);
    await _persistItems(next);
  }

  Future<void> clearAll() async {
    _emitItems(const <AppNotificationItem>[]);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.remove(_itemsKey);
    } catch (_) {}
  }

  void _emitItems(List<AppNotificationItem> items) {
    notifications.value = List<AppNotificationItem>.unmodifiable(items);
    unreadCount.value = items.where((n) => !n.isRead).length;
  }

  Future<void> _persistItems(List<AppNotificationItem> items) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setStringList(
        _itemsKey,
        items.map((e) => jsonEncode(e.toJson())).toList(growable: false),
      );
    } catch (_) {}
  }
}
