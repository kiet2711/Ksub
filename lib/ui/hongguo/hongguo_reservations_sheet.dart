import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/media/hongguo/hongguo_cloud_account_service.dart';
import '../../domain/media/hongguo/hongguo_discovery_service.dart';
import '../../domain/media/hongguo/hongguo_reservation_service.dart';
import '../../domain/media/hongguo_resolver.dart';
import '../../domain/media/network_header_helper.dart';
import '../notifications/notification_center_sheet.dart';
import '../theme/app_theme.dart';
import '../widgets/mlkit_translated_text.dart';
import 'hongguo_account_sheet.dart';
import 'hongguo_reservation_detail_sheet.dart';

/// Trung tâm Đặt trước & Lịch ra mắt kiểu Hồng Quả gốc:
/// - Sắp ra mắt (Cloud + Nhắc trên máy, bật/tắt chuông, hủy đặt trước)
/// - Đã lên sóng (mở xem & Vietsub ngay)
/// - Lịch ra mắt / BXH Đặt trước (`rank/subscribe-drama` 5 trang, lọc theo kho & gom theo mốc thời gian)
class HongguoReservationsSheet extends StatefulWidget {
  final bool isTranslationEnabled;
  final HongguoResolver? resolver;
  final void Function(HongguoDramaItem drama)? onOpenReleasedDrama;
  final void Function(String payloadRoute)? onNotificationNavigate;
  final int initialTabIndex;
  final bool autoLoadCalendar;

  const HongguoReservationsSheet({
    super.key,
    this.isTranslationEnabled = true,
    this.resolver,
    this.onOpenReleasedDrama,
    this.onNotificationNavigate,
    this.initialTabIndex = 0,
    this.autoLoadCalendar = true,
  });

  static Future<void> show(
    BuildContext context, {
    bool isTranslationEnabled = true,
    HongguoResolver? resolver,
    void Function(HongguoDramaItem drama)? onOpenReleasedDrama,
    void Function(String payloadRoute)? onNotificationNavigate,
    int initialTabIndex = 0,
  }) {
    final inheritedTheme = Theme.of(context);
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Theme(
        data: inheritedTheme,
        child: HongguoReservationsSheet(
          isTranslationEnabled: isTranslationEnabled,
          resolver: resolver,
          onOpenReleasedDrama: onOpenReleasedDrama,
          onNotificationNavigate: onNotificationNavigate,
          initialTabIndex: initialTabIndex,
        ),
      ),
    );
  }

  @override
  State<HongguoReservationsSheet> createState() =>
      _HongguoReservationsSheetState();
}

class _HongguoReservationsSheetState extends State<HongguoReservationsSheet>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late final HongguoResolver _resolver = widget.resolver ?? HongguoResolver();

  List<HongguoDramaItem> _calendarItems = <HongguoDramaItem>[];
  bool _calendarLoading = false;
  bool _calendarLoadingMore = false;
  String? _calendarError;
  int _calendarPage = 1;
  int _calendarTotalPages = 1;
  String _calendarKindFilter = 'all'; // all, real, comic, ai

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.initialTabIndex.clamp(0, 2),
    );
    unawaited(HongguoReservationService.instance.initialize());
    if (widget.autoLoadCalendar) {
      unawaited(_loadCalendarPage(1));
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadCalendarPage(int page) async {
    if (page == 1) {
      setState(() {
        _calendarLoading = true;
        _calendarError = null;
      });
    } else {
      if (_calendarLoadingMore) return;
      setState(() => _calendarLoadingMore = true);
    }

    try {
      final res = await _resolver.browseList(
        category: 'rank/subscribe-drama',
        page: page,
      );
      if (!mounted) return;
      final normalized = res.items
          .map(
            (d) => d.copyWith(
              reservationOnly: true,
              rankType: d.rankType.isNotEmpty ? d.rankType : 'subscribe',
            ),
          )
          .toList(growable: false);
      setState(() {
        _calendarPage = res.currentPage;
        _calendarTotalPages = res.totalPages > 0 ? res.totalPages : 1;
        if (page == 1) {
          _calendarItems = normalized;
          _calendarLoading = false;
        } else {
          final seen = _calendarItems.map((e) => e.seriesId).toSet();
          _calendarItems = <HongguoDramaItem>[
            ..._calendarItems,
            ...normalized.where((e) => seen.add(e.seriesId)),
          ];
          _calendarLoadingMore = false;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _calendarLoading = false;
        _calendarLoadingMore = false;
        _calendarError = 'Không tải được lịch ra mắt: $e';
      });
    }
  }

  Future<void> _syncAndCheck() async {
    HapticFeedback.lightImpact();
    final releasedCount = await HongguoReservationService.instance
        .checkForReleases(force: true);
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          releasedCount > 0
              ? '🎉 Phát hiện $releasedCount phim đặt trước đã lên sóng!'
              : 'Đã đồng bộ & kiểm tra trạng thái lên sóng mới nhất.',
        ),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  List<HongguoDramaItem> _filteredCalendar() {
    if (_calendarKindFilter == 'all') return _calendarItems;
    return _calendarItems.where((item) {
      final src = item.sourceCategory.isNotEmpty
          ? item.sourceCategory
          : HongguoResolver.inferSourceCategoryFromIds(
              item.categoryIds,
              tags: item.tags,
            );
      return switch (_calendarKindFilter) {
        'real' => src == 'category/real-drama',
        'comic' => src == 'category/comic-drama',
        'ai' => src == 'category/ai-drama',
        _ => true,
      };
    }).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final accent = palette.accentFor(AppTabId.hongguo);

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.90,
      ),
      decoration: BoxDecoration(
        color: palette.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: ValueListenableBuilder<HongguoReservationState>(
        valueListenable: HongguoReservationService.instance.state,
        builder: (context, resState, _) {
          return Column(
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
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF97316).withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.event_available_rounded,
                        color: Color(0xFFF97316),
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Đặt trước & Lịch ra mắt',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          ValueListenableBuilder<HongguoCloudAccountState>(
                            valueListenable:
                                HongguoCloudAccountService.instance.state,
                            builder: (_, cloudState, _) {
                              return Text(
                                cloudState.isLoggedIn
                                    ? 'Đồng bộ Cloud + Nhắc lịch trên máy'
                                    : 'Đang lưu nhắc lịch trên máy (Chưa đăng nhập)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.textMuted,
                                  fontSize: 11.5,
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Kiểm tra lên sóng & đồng bộ',
                      onPressed: resState.isCheckingReleases
                          ? null
                          : _syncAndCheck,
                      icon: resState.isCheckingReleases
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: accent,
                              ),
                            )
                          : Icon(
                              Icons.sync_rounded,
                              color: palette.textSecondary,
                            ),
                    ),
                    NotificationBellButton(
                      compact: true,
                      onTap: () => NotificationCenterSheet.show(
                        context,
                        onNavigatePayload: widget.onNotificationNavigate,
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close_rounded, color: palette.textMuted),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              TabBar(
                controller: _tabController,
                indicatorColor: accent,
                labelColor: accent,
                unselectedLabelColor: palette.textMuted,
                dividerColor: palette.border,
                labelStyle: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
                tabs: [
                  Tab(text: 'Sắp ra mắt (${resState.upcomingItems.length})'),
                  Tab(text: 'Đã lên sóng (${resState.onlineItems.length})'),
                  const Tab(text: 'Lịch ra mắt'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    _buildUpcomingTab(palette, accent, resState),
                    _buildOnlineTab(palette, accent, resState),
                    _buildCalendarTab(palette, accent, resState),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildUpcomingTab(
    AppThemePalette palette,
    Color accent,
    HongguoReservationState resState,
  ) {
    final items = resState.upcomingItems;
    final hasError = resState.cloudUpcomingError != null;
    final isLoggedIn =
        HongguoCloudAccountService.instance.state.value.isLoggedIn;

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        if (!isLoggedIn)
          _infoBanner(
            palette,
            icon: Icons.cloud_off_rounded,
            color: accent,
            text:
                'Đăng nhập tài khoản Hồng Quả để đồng bộ mục đặt trước từ app gốc.',
            actionLabel: 'Đăng nhập',
            onAction: () => HongguoAccountSheet.show(context),
          ),
        if (hasError)
          _infoBanner(
            palette,
            icon: Icons.error_outline_rounded,
            color: Colors.redAccent,
            text: resState.cloudUpcomingError!,
            actionLabel: 'Thử lại',
            onAction: () =>
                HongguoCloudAccountService.instance.refreshReservations(),
          ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 20),
            child: Column(
              children: [
                Icon(
                  Icons.event_note_rounded,
                  size: 46,
                  color: palette.textMuted,
                ),
                const SizedBox(height: 10),
                Text(
                  'Chưa có phim nào trong danh sách đặt trước',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Mở tab "Lịch ra mắt" hoặc BXH Hóng / Đặt lịch để đặt trước phim mới sắp chiếu.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: palette.textMuted, fontSize: 12.5),
                ),
                const SizedBox(height: 14),
                ElevatedButton.icon(
                  onPressed: () => _tabController.animateTo(2),
                  icon: const Icon(Icons.calendar_month_rounded, size: 18),
                  label: const Text('Xem lịch ra mắt'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: palette.onColor(accent),
                    elevation: 0,
                  ),
                ),
              ],
            ),
          )
        else
          for (final item in items) ...[
            _buildReservationTile(palette, accent, item, resState),
            const SizedBox(height: 8),
          ],
      ],
    );
  }

  Widget _buildOnlineTab(
    AppThemePalette palette,
    Color accent,
    HongguoReservationState resState,
  ) {
    final items = resState.onlineItems;
    final hasError = resState.cloudOnlineError != null;

    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        if (hasError)
          _infoBanner(
            palette,
            icon: Icons.error_outline_rounded,
            color: Colors.redAccent,
            text: resState.cloudOnlineError!,
            actionLabel: 'Thử lại',
            onAction: () =>
                HongguoCloudAccountService.instance.refreshReservations(),
          ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 20),
            child: Column(
              children: [
                Icon(
                  Icons.live_tv_rounded,
                  size: 46,
                  color: palette.textMuted,
                ),
                const SizedBox(height: 10),
                Text(
                  'Chưa có phim đặt trước nào lên sóng',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Khi phim sắp chiếu phát hành tập đầu tiên, app sẽ tự chuyển vào đây và gửi thông báo.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: palette.textMuted, fontSize: 12.5),
                ),
              ],
            ),
          )
        else
          for (final item in items) ...[
            _buildReservationTile(palette, accent, item, resState),
            const SizedBox(height: 8),
          ],
      ],
    );
  }

  Widget _buildReservationTile(
    AppThemePalette palette,
    Color accent,
    UnifiedHongguoReservation item,
    HongguoReservationState resState,
  ) {
    final isPending = resState.isPending(item.seriesId);
    final releaseLabel = formatHongguoExpectedPublishText(
      item.expectedPublishText,
    );
    final syncLabel = item.isCloudSynced ? 'Cloud' : 'Trên máy';
    final syncColor = item.isCloudSynced
        ? const Color(0xFF0EA5E9)
        : const Color(0xFF8B5CF6);

    return Material(
      color: palette.surfaceAlt,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          if (item.isOnline) {
            Navigator.of(context).pop();
            widget.onOpenReleasedDrama?.call(item.toDramaItem());
          } else {
            HongguoReservationDetailSheet.show(
              context,
              drama: item.toDramaItem(),
              isTranslationEnabled: widget.isTranslationEnabled,
              onOpenReleasedDrama: (d) {
                Navigator.of(context).pop();
                widget.onOpenReleasedDrama?.call(d);
              },
            );
          }
        },
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: palette.border),
          ),
          child: Row(
            children: [
              _coverThumb(palette, item.cover),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    MlKitTranslatedText(
                      text: item.title.isNotEmpty
                          ? item.title
                          : 'Phim #${item.seriesId}',
                      enabled: widget.isTranslationEnabled,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: syncColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            syncLabel,
                            style: TextStyle(
                              color: syncColor,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (item.isOnline)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF10B981)
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              item.totalEpisodes > 0
                                  ? 'Đã lên sóng · ${item.totalEpisodes} tập'
                                  : 'Đã lên sóng',
                              style: const TextStyle(
                                color: Color(0xFF10B981),
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          )
                        else if (releaseLabel.isNotEmpty)
                          Text(
                            releaseLabel,
                            style: TextStyle(
                              color: palette.textSecondary,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (item.isOnline)
                Icon(Icons.play_circle_fill_rounded, color: accent, size: 30)
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: item.notifyOnRelease
                          ? 'Tắt thông báo phim này'
                          : 'Bật thông báo phim này',
                      icon: Icon(
                        item.notifyOnRelease
                            ? Icons.notifications_active_rounded
                            : Icons.notifications_off_outlined,
                        size: 20,
                        color: item.notifyOnRelease
                            ? accent
                            : palette.textMuted,
                      ),
                      onPressed: () => HongguoReservationService.instance
                          .setNotifyOnRelease(
                            item.seriesId,
                            !item.notifyOnRelease,
                            fallbackDrama: item.toDramaItem(),
                          ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: 'Hủy đặt trước',
                      icon: isPending
                          ? SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: accent,
                              ),
                            )
                          : Icon(
                              Icons.delete_outline_rounded,
                              size: 20,
                              color: palette.textMuted,
                            ),
                      onPressed: isPending
                          ? null
                          : () => HongguoReservationService.instance
                              .toggleReservation(
                                item.toDramaItem(),
                                reserve: false,
                              ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCalendarTab(
    AppThemePalette palette,
    Color accent,
    HongguoReservationState resState,
  ) {
    final onAccent = palette.onColor(accent);
    final filtered = _filteredCalendar();

    final soon = <HongguoDramaItem>[];
    final thisMonth = <HongguoDramaItem>[];
    final later = <HongguoDramaItem>[];
    final tba = <HongguoDramaItem>[];

    for (final item in filtered) {
      final bucket = parseHongguoExpectedRelease(
        item.expectedPublishText,
      ).bucket;
      switch (bucket) {
        case HongguoReleaseBucket.soon:
          soon.add(item);
        case HongguoReleaseBucket.thisMonth:
          thisMonth.add(item);
        case HongguoReleaseBucket.later:
          later.add(item);
        case HongguoReleaseBucket.tba:
          tba.add(item);
      }
    }

    const filters = <({String id, String label})>[
      (id: 'all', label: 'Tất cả'),
      (id: 'real', label: '🎬 Người thật'),
      (id: 'comic', label: '🎨 Hoạt hình'),
      (id: 'ai', label: '🤖 Phim AI'),
    ];

    return Column(
      children: [
        SizedBox(
          height: 44,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
            itemCount: filters.length,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (_, i) {
              final f = filters[i];
              final sel = _calendarKindFilter == f.id;
              return ChoiceChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  f.label,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: sel ? onAccent : palette.textSecondary,
                    fontWeight: sel ? FontWeight.bold : FontWeight.w500,
                  ),
                ),
                selected: sel,
                selectedColor: accent,
                backgroundColor: palette.surfaceAlt,
                side: BorderSide(color: sel ? accent : palette.border),
                showCheckmark: false,
                onSelected: (_) => setState(() => _calendarKindFilter = f.id),
              );
            },
          ),
        ),
        Expanded(
          child: _calendarLoading
              ? Center(child: CircularProgressIndicator(color: accent))
              : _calendarError != null && _calendarItems.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _calendarError!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.redAccent),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: () => _loadCalendarPage(1),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Thử lại'),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                  children: [
                    if (soon.isNotEmpty)
                      ..._buildCalendarSection(
                        palette,
                        accent,
                        '🔥 Sắp lên sóng (7 ngày tới)',
                        soon,
                        resState,
                      ),
                    if (thisMonth.isNotEmpty)
                      ..._buildCalendarSection(
                        palette,
                        accent,
                        '📅 Dự kiến trong tháng',
                        thisMonth,
                        resState,
                      ),
                    if (later.isNotEmpty)
                      ..._buildCalendarSection(
                        palette,
                        accent,
                        '🗓️ Dự kiến thời gian tới',
                        later,
                        resState,
                      ),
                    if (tba.isNotEmpty)
                      ..._buildCalendarSection(
                        palette,
                        accent,
                        '⏳ Sắp công bố ngày chiếu',
                        tba,
                        resState,
                      ),
                    if (filtered.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 40),
                        child: Center(
                          child: Text(
                            'Chưa có phim phù hợp bộ lọc này.',
                            style: TextStyle(color: palette.textMuted),
                          ),
                        ),
                      ),
                    if (_calendarPage < _calendarTotalPages)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: OutlinedButton(
                          onPressed: _calendarLoadingMore
                              ? null
                              : () => _loadCalendarPage(_calendarPage + 1),
                          child: _calendarLoadingMore
                              ? SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: accent,
                                  ),
                                )
                              : Text(
                                  'Tải thêm lịch ra mắt (Trang ${_calendarPage + 1}/$_calendarTotalPages)',
                                ),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  List<Widget> _buildCalendarSection(
    AppThemePalette palette,
    Color accent,
    String title,
    List<HongguoDramaItem> items,
    HongguoReservationState resState,
  ) {
    final onAccent = palette.onColor(accent);
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(2, 10, 2, 6),
        child: Text(
          '$title (${items.length})',
          style: TextStyle(
            color: palette.textPrimary,
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
      for (final drama in items) ...[
        Builder(
          builder: (_) {
            final isReserved = resState.isReserved(drama.seriesId);
            final isPending = resState.isPending(drama.seriesId);
            final rel = formatHongguoExpectedPublishText(
              drama.expectedPublishText,
            );
            final sub = formatHongguoMetricText(drama.subscribeText);
            return Material(
              color: palette.surfaceAlt,
              borderRadius: BorderRadius.circular(14),
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => HongguoReservationDetailSheet.show(
                  context,
                  drama: drama,
                  isTranslationEnabled: widget.isTranslationEnabled,
                  onOpenReleasedDrama: (d) {
                    Navigator.of(context).pop();
                    widget.onOpenReleasedDrama?.call(d);
                  },
                ),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: palette.border),
                  ),
                  child: Row(
                    children: [
                      _coverThumb(palette, drama.cover),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            MlKitTranslatedText(
                              text: drama.title,
                              enabled: widget.isTranslationEnabled,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: palette.textPrimary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 4),
                            if (rel.isNotEmpty)
                              Text(
                                rel,
                                style: const TextStyle(
                                  color: Color(0xFFF97316),
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            if (sub.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                sub,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.textMuted,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        height: 34,
                        child: ElevatedButton(
                          onPressed: isPending
                              ? null
                              : () async {
                                  HapticFeedback.selectionClick();
                                  final result = await HongguoReservationService
                                      .instance
                                      .toggleReservation(
                                        drama,
                                        reserve: !isReserved,
                                      );
                                  if (!mounted) return;
                                  ScaffoldMessenger.of(context)
                                      .hideCurrentSnackBar();
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(result.userMessage),
                                      duration: const Duration(seconds: 2),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                },
                          style: ElevatedButton.styleFrom(
                            backgroundColor: isReserved
                                ? palette.surface
                                : accent,
                            foregroundColor: isReserved
                                ? palette.textSecondary
                                : onAccent,
                            side: isReserved
                                ? BorderSide(color: palette.border)
                                : BorderSide.none,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: Text(
                            isReserved ? 'Đã hẹn' : 'Đặt trước',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 8),
      ],
    ];
  }

  Widget _infoBanner(
    AppThemePalette palette, {
    required IconData icon,
    required Color color,
    required String text,
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: palette.textPrimary, fontSize: 12),
            ),
          ),
          TextButton(
            onPressed: onAction,
            child: Text(
              actionLabel,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _coverThumb(AppThemePalette palette, String url) {
    if (url.isEmpty) {
      return Container(
        width: 48,
        height: 64,
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(Icons.movie_rounded, color: palette.textMuted, size: 22),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.network(
        url,
        headers: NetworkHeaderHelper.getHeadersForUrl(url),
        cacheWidth: 160,
        width: 48,
        height: 64,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => Container(
          width: 48,
          height: 64,
          color: palette.surface,
          child: Icon(Icons.movie_rounded, color: palette.textMuted, size: 22),
        ),
      ),
    );
  }
}
