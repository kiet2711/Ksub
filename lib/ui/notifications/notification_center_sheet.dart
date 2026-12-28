import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/media/network_header_helper.dart';
import '../../domain/notification/app_notification_service.dart';
import '../theme/app_theme.dart';

/// Nút chuông thông báo dùng chung kèm chấm đỏ số thông báo chưa đọc.
class NotificationBellButton extends StatelessWidget {
  final VoidCallback onTap;
  final bool compact;
  final bool bordered;

  const NotificationBellButton({
    super.key,
    required this.onTap,
    this.compact = false,
    this.bordered = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    return ValueListenableBuilder<int>(
      valueListenable: AppNotificationService.instance.unreadCount,
      builder: (_, unread, _) {
        final badgeText = unread > 99 ? '99+' : '$unread';
        final iconWidget = Stack(
          clipBehavior: Clip.none,
          children: [
            Icon(
              unread > 0
                  ? Icons.notifications_active_rounded
                  : Icons.notifications_outlined,
              size: compact ? 20 : 21,
              color: unread > 0 ? palette.textPrimary : palette.textSecondary,
            ),
            if (unread > 0)
              Positioned(
                right: -5,
                top: -5,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  constraints: const BoxConstraints(minWidth: 16),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEF4444),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: palette.surface, width: 1.2),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    badgeText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                      height: 1.1,
                    ),
                  ),
                ),
              ),
          ],
        );

        if (bordered) {
          return Tooltip(
            message: 'Thông báo',
            child: Material(
              color: palette.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(compact ? 12 : 14),
                side: BorderSide(color: palette.border),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(compact ? 12 : 14),
                onTap: () {
                  HapticFeedback.selectionClick();
                  onTap();
                },
                child: SizedBox(
                  width: compact ? 34 : 40,
                  height: compact ? 34 : 40,
                  child: Center(child: iconWidget),
                ),
              ),
            ),
          );
        }

        return IconButton(
          tooltip: 'Thông báo',
          visualDensity: compact ? VisualDensity.compact : null,
          onPressed: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          icon: iconWidget,
        );
      },
    );
  }
}

/// Trung tâm Thông báo toàn app Ksub + Cài đặt nhắc lịch & thông báo hệ thống.
class NotificationCenterSheet extends StatefulWidget {
  final void Function(String payloadRoute)? onNavigatePayload;
  final bool openSettingsInitially;

  const NotificationCenterSheet({
    super.key,
    this.onNavigatePayload,
    this.openSettingsInitially = false,
  });

  static Future<void> show(
    BuildContext context, {
    void Function(String payloadRoute)? onNavigatePayload,
    bool openSettingsInitially = false,
  }) {
    final inheritedTheme = Theme.of(context);
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Theme(
        data: inheritedTheme,
        child: NotificationCenterSheet(
          onNavigatePayload: onNavigatePayload,
          openSettingsInitially: openSettingsInitially,
        ),
      ),
    );
  }

  @override
  State<NotificationCenterSheet> createState() =>
      _NotificationCenterSheetState();
}

class _NotificationCenterSheetState extends State<NotificationCenterSheet> {
  bool _showSettings = false;
  String _filter = 'all'; // all, unread, release, ai

  @override
  void initState() {
    super.initState();
    _showSettings = widget.openSettingsInitially;
    unawaited(AppNotificationService.instance.initialize());
    unawaited(AppNotificationService.instance.checkSystemPermission());
  }

  List<AppNotificationItem> _applyFilter(List<AppNotificationItem> items) {
    return switch (_filter) {
      'unread' => items.where((n) => !n.isRead).toList(growable: false),
      'release' => items
          .where(
            (n) =>
                n.type == AppNotificationType.release ||
                n.type == AppNotificationType.upcomingReminder,
          )
          .toList(growable: false),
      'ai' => items
          .where(
            (n) =>
                n.type == AppNotificationType.processingDone ||
                n.type == AppNotificationType.processingError,
          )
          .toList(growable: false),
      _ => items,
    };
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final accent = palette.accentFor(AppTabId.studio);

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: palette.border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
            child: Row(
              children: [
                if (_showSettings)
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.arrow_back_rounded,
                      color: palette.textPrimary,
                    ),
                    onPressed: () => setState(() => _showSettings = false),
                  )
                else
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Icons.notifications_rounded,
                      color: accent,
                      size: 20,
                    ),
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _showSettings ? 'Cài đặt thông báo' : 'Thông báo',
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (!_showSettings)
                        ValueListenableBuilder<int>(
                          valueListenable:
                              AppNotificationService.instance.unreadCount,
                          builder: (_, unread, _) => Text(
                            unread > 0
                                ? '$unread thông báo chưa đọc'
                                : 'Bạn đã xem hết thông báo mới',
                            style: TextStyle(
                              color: palette.textMuted,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (!_showSettings) ...[
                  IconButton(
                    tooltip: 'Đánh dấu tất cả đã đọc',
                    icon: Icon(
                      Icons.done_all_rounded,
                      color: palette.textSecondary,
                      size: 20,
                    ),
                    onPressed: () =>
                        AppNotificationService.instance.markAllAsRead(),
                  ),
                  IconButton(
                    tooltip: 'Cài đặt thông báo',
                    icon: Icon(
                      Icons.tune_rounded,
                      color: palette.textSecondary,
                      size: 20,
                    ),
                    onPressed: () => setState(() => _showSettings = true),
                  ),
                ],
                IconButton(
                  icon: Icon(Icons.close_rounded, color: palette.textMuted),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          Divider(color: palette.border, height: 1),
          Expanded(
            child: _showSettings
                ? _buildSettingsView(palette, accent)
                : _buildInboxView(palette, accent),
          ),
        ],
      ),
    );
  }

  Widget _buildInboxView(AppThemePalette palette, Color accent) {
    final onAccent = palette.onColor(accent);
    const filters = <({String id, String label})>[
      (id: 'all', label: 'Tất cả'),
      (id: 'unread', label: 'Chưa đọc'),
      (id: 'release', label: 'Lên sóng'),
      (id: 'ai', label: 'Xử lý AI'),
    ];

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final f in filters) ...[
                        ChoiceChip(
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            f.label,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: _filter == f.id
                                  ? onAccent
                                  : palette.textSecondary,
                              fontWeight: _filter == f.id
                                  ? FontWeight.bold
                                  : FontWeight.w500,
                            ),
                          ),
                          selected: _filter == f.id,
                          selectedColor: accent,
                          backgroundColor: palette.surfaceAlt,
                          side: BorderSide(
                            color: _filter == f.id ? accent : palette.border,
                          ),
                          showCheckmark: false,
                          onSelected: (_) => setState(() => _filter = f.id),
                        ),
                        const SizedBox(width: 6),
                      ],
                    ],
                  ),
                ),
              ),
              TextButton(
                onPressed: () => AppNotificationService.instance.clearAll(),
                child: Text(
                  'Xóa hết',
                  style: TextStyle(color: palette.textMuted, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ValueListenableBuilder<List<AppNotificationItem>>(
            valueListenable: AppNotificationService.instance.notifications,
            builder: (_, allItems, _) {
              final items = _applyFilter(allItems);
              if (items.isEmpty) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.notifications_none_rounded,
                          size: 46,
                          color: palette.textMuted,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Chưa có thông báo nào',
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Thông báo phim đặt trước lên sóng, nhắc lịch ra mắt và kết quả xử lý AI sẽ hiện tại đây.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: palette.textMuted,
                            fontSize: 12.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              return ListView.separated(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 24),
                itemCount: items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (_, i) {
                  final item = items[i];
                  return Dismissible(
                    key: ValueKey(item.id),
                    direction: DismissDirection.endToStart,
                    background: Container(
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 18),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.delete_outline_rounded,
                        color: Colors.redAccent,
                      ),
                    ),
                    onDismissed: (_) =>
                        AppNotificationService.instance.remove(item.id),
                    child: _buildNotificationTile(palette, accent, item),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildNotificationTile(
    AppThemePalette palette,
    Color accent,
    AppNotificationItem item,
  ) {
    final color = switch (item.type) {
      AppNotificationType.release => const Color(0xFF10B981),
      AppNotificationType.upcomingReminder => const Color(0xFFF97316),
      AppNotificationType.processingDone => const Color(0xFF0EA5E9),
      AppNotificationType.processingError => Colors.redAccent,
      AppNotificationType.watchBreak => const Color(0xFF8B5CF6),
      AppNotificationType.system => accent,
    };
    final icon = switch (item.type) {
      AppNotificationType.release => Icons.celebration_rounded,
      AppNotificationType.upcomingReminder => Icons.alarm_rounded,
      AppNotificationType.processingDone => Icons.check_circle_rounded,
      AppNotificationType.processingError => Icons.error_outline_rounded,
      AppNotificationType.watchBreak => Icons.self_improvement_rounded,
      AppNotificationType.system => Icons.notifications_rounded,
    };

    return Material(
      color: item.isRead
          ? palette.surfaceAlt
          : color.withValues(alpha: palette.isDark ? 0.14 : 0.08),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          unawaited(AppNotificationService.instance.markAsRead(item.id));
          final route = item.payloadRoute.isNotEmpty
              ? item.payloadRoute
              : (item.seriesId.isNotEmpty
                    ? 'hongguo_series:${item.seriesId}'
                    : '');
          if (route.isNotEmpty && widget.onNavigatePayload != null) {
            Navigator.of(context).pop();
            widget.onNavigatePayload!(route);
          }
        },
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: item.isRead
                  ? palette.border
                  : color.withValues(alpha: 0.42),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (item.coverUrl.isNotEmpty)
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(
                    item.coverUrl,
                    headers: NetworkHeaderHelper.getHeadersForUrl(
                      item.coverUrl,
                    ),
                    cacheWidth: 140,
                    width: 40,
                    height: 54,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        _typeIconBox(color, icon),
                  ),
                )
              else
                _typeIconBox(color, icon),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 13.5,
                              fontWeight: item.isRead
                                  ? FontWeight.w600
                                  : FontWeight.w800,
                            ),
                          ),
                        ),
                        if (!item.isRead)
                          Container(
                            width: 8,
                            height: 8,
                            margin: const EdgeInsets.only(left: 6),
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.body,
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12.2,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            item.badgeText.isNotEmpty
                                ? item.badgeText
                                : item.type.label,
                            style: TextStyle(
                              color: color,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _formatRelativeTime(item.createdAtMs),
                          style: TextStyle(
                            color: palette.textMuted,
                            fontSize: 10.5,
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
  }

  Widget _typeIconBox(Color color, IconData icon) {
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(icon, color: color, size: 20),
    );
  }

  Widget _buildSettingsView(AppThemePalette palette, Color accent) {
    return ValueListenableBuilder<AppNotificationSettings>(
      valueListenable: AppNotificationService.instance.settings,
      builder: (_, s, _) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            ValueListenableBuilder<String>(
              valueListenable:
                  AppNotificationService.instance.systemPermissionStatus,
              builder: (_, status, _) {
                final granted = status == 'granted';
                final color = granted
                    ? const Color(0xFF10B981)
                    : const Color(0xFFF59E0B);
                return Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: color.withValues(alpha: 0.35)),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        granted
                            ? Icons.verified_user_rounded
                            : Icons.notifications_off_rounded,
                        color: color,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          granted
                              ? 'Đã cấp quyền thông báo hệ thống'
                              : 'Chưa cấp quyền thông báo hệ thống — bạn sẽ không thấy banner ngoài màn hình khóa.',
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontSize: 12.2,
                          ),
                        ),
                      ),
                      if (!granted)
                        TextButton(
                          onPressed: () async {
                            final ok = await AppNotificationService.instance
                                .requestSystemPermission();
                            if (!ok) {
                              await AppNotificationService.instance
                                  .openSystemNotificationSettings();
                            }
                          },
                          child: Text(
                            'Cấp quyền',
                            style: TextStyle(
                              color: color,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
            _settingsCard(
              palette,
              children: [
                SwitchListTile(
                  title: Text(
                    'Bật thông báo Ksub',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  subtitle: Text(
                    'Bật/tắt toàn bộ hộp thư và nhắc lịch',
                    style: TextStyle(color: palette.textMuted, fontSize: 12),
                  ),
                  value: s.enabled,
                  activeThumbColor: accent,
                  onChanged: (v) => AppNotificationService.instance
                      .updateSettings(s.copyWith(enabled: v)),
                ),
                Divider(color: palette.border, height: 1),
                SwitchListTile(
                  title: Text(
                    'Banner thông báo ngoài app',
                    style: TextStyle(color: palette.textPrimary),
                  ),
                  subtitle: Text(
                    'Hiển thị thông báo hệ thống Android / iOS',
                    style: TextStyle(color: palette.textMuted, fontSize: 12),
                  ),
                  value: s.systemPushEnabled,
                  activeThumbColor: accent,
                  onChanged: s.enabled
                      ? (v) => AppNotificationService.instance.updateSettings(
                          s.copyWith(systemPushEnabled: v),
                        )
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 12),
            _settingsCard(
              palette,
              children: [
                SwitchListTile(
                  title: Text(
                    'Phim đặt trước lên sóng',
                    style: TextStyle(color: palette.textPrimary),
                  ),
                  subtitle: Text(
                    'Báo ngay khi phim đã hẹn phát hành tập mới',
                    style: TextStyle(color: palette.textMuted, fontSize: 12),
                  ),
                  value: s.releaseAlertsEnabled,
                  activeThumbColor: accent,
                  onChanged: s.enabled
                      ? (v) => AppNotificationService.instance.updateSettings(
                          s.copyWith(releaseAlertsEnabled: v),
                        )
                      : null,
                ),
                Divider(color: palette.border, height: 1),
                SwitchListTile(
                  title: Text(
                    'Nhắc trước ngày dự kiến',
                    style: TextStyle(color: palette.textPrimary),
                  ),
                  subtitle: Text(
                    'Nhắc khi phim sắp ra mắt trong hôm nay hoặc ngày mai',
                    style: TextStyle(color: palette.textMuted, fontSize: 12),
                  ),
                  value: s.upcomingReminderEnabled,
                  activeThumbColor: accent,
                  onChanged: s.enabled
                      ? (v) => AppNotificationService.instance.updateSettings(
                          s.copyWith(upcomingReminderEnabled: v),
                        )
                      : null,
                ),
                Divider(color: palette.border, height: 1),
                SwitchListTile(
                  title: Text(
                    'Hoàn tất / Lỗi xử lý AI',
                    style: TextStyle(color: palette.textPrimary),
                  ),
                  subtitle: Text(
                    'Báo khi tạo phụ đề hoặc lồng tiếng xong',
                    style: TextStyle(color: palette.textMuted, fontSize: 12),
                  ),
                  value: s.processingAlertsEnabled,
                  activeThumbColor: accent,
                  onChanged: s.enabled
                      ? (v) => AppNotificationService.instance.updateSettings(
                          s.copyWith(processingAlertsEnabled: v),
                        )
                      : null,
                ),
                Divider(color: palette.border, height: 1),
                SwitchListTile(
                  title: Text(
                    'Nhắc nghỉ ngơi khi xem phim',
                    style: TextStyle(color: palette.textPrimary),
                  ),
                  subtitle: Text(
                    'Tương tự nhắc nghỉ mắt (休息提醒) trên Hồng Quả gốc',
                    style: TextStyle(color: palette.textMuted, fontSize: 12),
                  ),
                  value: s.watchBreakReminderEnabled,
                  activeThumbColor: accent,
                  onChanged: s.enabled
                      ? (v) => AppNotificationService.instance.updateSettings(
                          s.copyWith(watchBreakReminderEnabled: v),
                        )
                      : null,
                ),
                if (s.watchBreakReminderEnabled)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Wrap(
                      spacing: 8,
                      children: [
                        for (final mins in const <int>[30, 45, 60, 90])
                          ChoiceChip(
                            label: Text('$mins phút'),
                            selected: s.watchBreakMinutes == mins,
                            selectedColor: accent,
                            labelStyle: TextStyle(
                              fontSize: 12,
                              color: s.watchBreakMinutes == mins
                                  ? palette.onColor(accent)
                                  : palette.textSecondary,
                            ),
                            showCheckmark: false,
                            onSelected: (_) => AppNotificationService.instance
                                .updateSettings(
                                  s.copyWith(watchBreakMinutes: mins),
                                ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () async {
                final ok = await AppNotificationService.instance.push(
                  title: '🔔 Thông báo thử nghiệm Ksub',
                  body:
                      'Hệ thống thông báo in-app & banner đã sẵn sàng cho phim đặt trước và xử lý AI!',
                  type: AppNotificationType.system,
                  badgeText: 'Thử nghiệm',
                  forceSystemBanner: true,
                );
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      ok
                          ? 'Đã gửi thông báo thử nghiệm!'
                          : 'Không gửi được thông báo thử nghiệm.',
                    ),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              },
              icon: const Icon(Icons.notifications_active_outlined, size: 18),
              label: const Text('Gửi thông báo thử'),
            ),
          ],
        );
      },
    );
  }

  Widget _settingsCard(
    AppThemePalette palette, {
    required List<Widget> children,
  }) {
    return Material(
      color: palette.surfaceAlt,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(children: children),
    );
  }

  static String _formatRelativeTime(int timestampMs) {
    if (timestampMs <= 0) return '';
    final diff = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(timestampMs),
    );
    if (diff.inSeconds < 60) return 'Vừa xong';
    if (diff.inMinutes < 60) return '${diff.inMinutes} phút trước';
    if (diff.inHours < 24) return '${diff.inHours} giờ trước';
    if (diff.inDays < 7) return '${diff.inDays} ngày trước';
    final d = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    return '${d.day}/${d.month}/${d.year}';
  }
}
