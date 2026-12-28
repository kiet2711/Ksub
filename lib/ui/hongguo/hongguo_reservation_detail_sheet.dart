import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/ai/offline_mlkit_translator.dart';
import '../../domain/media/hongguo/hongguo_cloud_account_service.dart';
import '../../domain/media/hongguo/hongguo_discovery_service.dart';
import '../../domain/media/hongguo/hongguo_local_engine.dart';
import '../../domain/media/hongguo/hongguo_reservation_service.dart';
import '../../domain/media/hongguo/hongguo_similar_engine.dart';
import '../../domain/media/hongguo_resolver.dart';
import '../../domain/media/network_header_helper.dart';
import '../theme/app_theme.dart';
import '../widgets/mlkit_translated_text.dart';
import 'hongguo_account_sheet.dart';

/// Trang chi tiết dành riêng cho phim Đặt trước / Sắp ra mắt (`rank/subscribe-drama`,
/// `content_type == 1007`, hoặc mục sắp chiếu trong tài khoản) — tránh gọi `/player/<id>` gây lỗi 404.
class HongguoReservationDetailSheet extends StatefulWidget {
  final HongguoDramaItem drama;
  final bool isTranslationEnabled;
  final void Function(HongguoDramaItem drama)? onOpenReleasedDrama;
  final void Function(String zhTag, HongguoDramaItem drama)? onSelectTag;
  final bool enableBackgroundFetch;

  const HongguoReservationDetailSheet({
    super.key,
    required this.drama,
    this.isTranslationEnabled = true,
    this.onOpenReleasedDrama,
    this.onSelectTag,
    this.enableBackgroundFetch = true,
  });

  static Future<void> show(
    BuildContext context, {
    required HongguoDramaItem drama,
    bool isTranslationEnabled = true,
    void Function(HongguoDramaItem drama)? onOpenReleasedDrama,
    void Function(String zhTag, HongguoDramaItem drama)? onSelectTag,
    bool enableBackgroundFetch = true,
  }) {
    final inheritedTheme = Theme.of(context);
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Theme(
        data: inheritedTheme,
        child: HongguoReservationDetailSheet(
          drama: drama,
          isTranslationEnabled: isTranslationEnabled,
          onOpenReleasedDrama: onOpenReleasedDrama,
          onSelectTag: onSelectTag,
          enableBackgroundFetch: enableBackgroundFetch,
        ),
      ),
    );
  }

  @override
  State<HongguoReservationDetailSheet> createState() =>
      _HongguoReservationDetailSheetState();
}

class _HongguoReservationDetailSheetState
    extends State<HongguoReservationDetailSheet> {
  bool _isTitleExpanded = false;
  bool _isLoadingRelated = false;
  List<HongguoRelatedSeasonItem> _relatedSeasons =
      const <HongguoRelatedSeasonItem>[];
  bool _releasedNow = false;
  int _liveEpisodeCount = 0;
  String? _actionBanner;
  bool _actionIsWarning = false;

  @override
  void initState() {
    super.initState();
    unawaited(HongguoReservationService.instance.initialize());
    if (widget.enableBackgroundFetch) {
      unawaited(_checkIfReleasedNow());
      unawaited(_loadRelatedSeasons());
    }
  }

  Future<void> _checkIfReleasedNow() async {
    final sid = widget.drama.seriesId.trim();
    if (!RegExp(r'^\d+$').hasMatch(sid)) return;
    try {
      final dir = await HongguoLocalEngine.fetchSeriesDirectory(sid);
      if (!mounted || dir == null || dir.episodes.isEmpty) return;
      setState(() {
        _releasedNow = true;
        _liveEpisodeCount = dir.episodes.length;
      });
    } catch (_) {}
  }

  Future<void> _loadRelatedSeasons() async {
    final sid = widget.drama.seriesId.trim();
    if (!RegExp(r'^\d+$').hasMatch(sid)) return;
    setState(() => _isLoadingRelated = true);
    try {
      final bundle = await HongguoDiscoveryService.instance
          .fetchRelatedAndSimilar(
            sid,
            sourceCategory: widget.drama.sourceCategory,
            categoryIds: widget.drama.categoryIds,
            tags: widget.drama.tags,
          );
      if (!mounted) return;
      setState(() {
        _relatedSeasons = bundle.seasons;
        _isLoadingRelated = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _isLoadingRelated = false);
      }
    }
  }

  Future<void> _onToggleReserve(bool currentlyReserved) async {
    HapticFeedback.mediumImpact();
    final res = await HongguoReservationService.instance.toggleReservation(
      widget.drama,
      reserve: !currentlyReserved,
    );
    if (!mounted) return;
    setState(() {
      _actionBanner = res.userMessage;
      _actionIsWarning = res.isReserved && !res.cloudSynced;
    });
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.userMessage),
        duration: const Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final accent = palette.accentFor(AppTabId.hongguo);
    final onAccent = palette.onColor(accent);
    final drama = widget.drama;
    final formattedRelease = formatHongguoExpectedPublishText(
      drama.expectedPublishText,
    );
    final formattedSubscribe = formatHongguoMetricText(drama.subscribeText);
    final formattedExpect = formatHongguoMetricText(drama.metricText);
    final formattedFav = formatHongguoMetricText(drama.favoriteText);

    return ValueListenableBuilder<HongguoReservationState>(
      valueListenable: HongguoReservationService.instance.state,
      builder: (context, resState, _) {
        final record = resState.findById(drama.seriesId);
        final isReserved = record != null;
        final isPending = resState.isPending(drama.seriesId);
        final isCloudSynced = record?.isCloudSynced ?? false;
        final notifyEnabled = record?.notifyOnRelease ?? true;
        final isOnline = _releasedNow || (record?.isOnline ?? false);

        return DraggableScrollableSheet(
          initialChildSize: 0.78,
          minChildSize: 0.45,
          maxChildSize: 0.94,
          expand: false,
          builder: (ctx, scrollController) {
            return Container(
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
              ),
              child: Column(
                children: [
                  Center(
                    child: Container(
                      margin: const EdgeInsets.only(top: 10, bottom: 8),
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: palette.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                      physics: const BouncingScrollPhysics(),
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(14),
                              child: Stack(
                                children: [
                                  _buildCover(palette, drama.cover),
                                  if (drama.rank != null && drama.rank! > 0)
                                    Positioned(
                                      top: 6,
                                      left: 6,
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: drama.rank == 1
                                              ? const Color(0xFFFF4D4F)
                                              : (drama.rank == 2
                                                    ? const Color(0xFFFA8C16)
                                                    : const Color(0xFFFAAD14)),
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Text(
                                          'TOP ${drama.rank}',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  GestureDetector(
                                    onTap: () => setState(
                                      () =>
                                          _isTitleExpanded = !_isTitleExpanded,
                                    ),
                                    child: MlKitTranslatedText(
                                      text: drama.title.isNotEmpty
                                          ? drama.title
                                          : 'Phim #${drama.seriesId}',
                                      enabled: widget.isTranslationEnabled,
                                      maxLines: _isTitleExpanded ? 6 : 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 16.5,
                                        fontWeight: FontWeight.w800,
                                        color: palette.textPrimary,
                                        height: 1.25,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      _statusPill(
                                        label: isOnline
                                            ? 'Đã lên sóng'
                                            : 'Sắp ra mắt',
                                        icon: isOnline
                                            ? Icons.check_circle_rounded
                                            : Icons.event_available_rounded,
                                        color: isOnline
                                            ? const Color(0xFF10B981)
                                            : const Color(0xFFF97316),
                                      ),
                                      if (formattedRelease.isNotEmpty &&
                                          !isOnline)
                                        _statusPill(
                                          label: formattedRelease,
                                          icon: Icons.schedule_rounded,
                                          color: accent,
                                        ),
                                      if (isReserved)
                                        _statusPill(
                                          label: isCloudSynced
                                              ? 'Đã đồng bộ Cloud'
                                              : 'Nhắc trên máy',
                                          icon: isCloudSynced
                                              ? Icons.cloud_done_rounded
                                              : Icons.phone_android_rounded,
                                          color: isCloudSynced
                                              ? const Color(0xFF0EA5E9)
                                              : const Color(0xFF8B5CF6),
                                        ),
                                    ],
                                  ),
                                  if (drama.tags.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 5,
                                      runSpacing: 5,
                                      children: drama.tags.take(6).map((tag) {
                                        final vi =
                                            HongguoSimilarEngine.getTagLabel(
                                              tag,
                                            );
                                        final needsMl =
                                            widget.isTranslationEnabled &&
                                            OfflineMlKitTranslator.containsChinese(
                                              vi,
                                            );
                                        final tagStyle = TextStyle(
                                          fontSize: 10.5,
                                          color: palette.textSecondary,
                                          fontWeight: FontWeight.w500,
                                        );
                                        return InkWell(
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          onTap: widget.onSelectTag == null
                                              ? null
                                              : () {
                                                  Navigator.of(context).pop();
                                                  widget.onSelectTag!(
                                                    tag,
                                                    drama,
                                                  );
                                                },
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: palette.surfaceAlt,
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              border: Border.all(
                                                color: palette.border,
                                                width: 0.7,
                                              ),
                                            ),
                                            child: needsMl
                                                ? MlKitTranslatedText(
                                                    text: vi,
                                                    enabled: true,
                                                    prefix: '#',
                                                    style: tagStyle,
                                                  )
                                                : Text('#$vi', style: tagStyle),
                                          ),
                                        );
                                      }).toList(),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (formattedSubscribe.isNotEmpty ||
                            formattedExpect.isNotEmpty ||
                            formattedFav.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              if (formattedSubscribe.isNotEmpty)
                                Expanded(
                                  child: _metricCard(
                                    palette,
                                    icon: Icons.notifications_active_rounded,
                                    color: const Color(0xFFF97316),
                                    label: 'Đặt trước',
                                    value: formattedSubscribe.replaceAll(
                                      ' đặt trước',
                                      '',
                                    ),
                                  ),
                                ),
                              if (formattedSubscribe.isNotEmpty &&
                                  (formattedExpect.isNotEmpty ||
                                      formattedFav.isNotEmpty))
                                const SizedBox(width: 8),
                              if (formattedExpect.isNotEmpty)
                                Expanded(
                                  child: _metricCard(
                                    palette,
                                    icon: Icons.local_fire_department_rounded,
                                    color: const Color(0xFFEF4444),
                                    label: 'Mong đợi',
                                    value: formattedExpect.replaceAll(
                                      ' mong đợi',
                                      '',
                                    ),
                                  ),
                                ),
                              if (formattedExpect.isNotEmpty &&
                                  formattedFav.isNotEmpty)
                                const SizedBox(width: 8),
                              if (formattedFav.isNotEmpty)
                                Expanded(
                                  child: _metricCard(
                                    palette,
                                    icon: Icons.bookmark_rounded,
                                    color: const Color(0xFF0EA5E9),
                                    label: 'Sưu tầm',
                                    value: formattedFav.replaceAll(' lưu', ''),
                                  ),
                                ),
                            ],
                          ),
                        ],
                        if (_actionBanner != null) ...[
                          const SizedBox(height: 12),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: (_actionIsWarning
                                      ? const Color(0xFFF59E0B)
                                      : const Color(0xFF10B981))
                                  .withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: (_actionIsWarning
                                        ? const Color(0xFFF59E0B)
                                        : const Color(0xFF10B981))
                                    .withValues(alpha: 0.4),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  _actionIsWarning
                                      ? Icons.info_outline_rounded
                                      : Icons.check_circle_outline_rounded,
                                  size: 18,
                                  color: _actionIsWarning
                                      ? const Color(0xFFF59E0B)
                                      : const Color(0xFF10B981),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    _actionBanner!,
                                    style: TextStyle(
                                      color: palette.textPrimary,
                                      fontSize: 12,
                                      height: 1.35,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        if (isReserved && !isOnline) ...[
                          const SizedBox(height: 12),
                          Material(
                            color: palette.surfaceAlt,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                              side: BorderSide(color: palette.border),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 4,
                              ),
                              child: SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                title: Text(
                                  'Thông báo khi phim lên sóng',
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                subtitle: Text(
                                  formattedRelease.isNotEmpty
                                      ? 'Tự nhắc vào $formattedRelease và khi có tập mới'
                                      : 'Tự kiểm tra và báo ngay khi phim phát hành',
                                  style: TextStyle(
                                    color: palette.textMuted,
                                    fontSize: 11.5,
                                  ),
                                ),
                                value: notifyEnabled,
                                activeThumbColor: accent,
                                onChanged: (val) => HongguoReservationService
                                    .instance
                                    .setNotifyOnRelease(
                                      drama.seriesId,
                                      val,
                                      fallbackDrama: drama,
                                    ),
                              ),
                            ),
                          ),
                        ],
                        if (!HongguoCloudAccountService
                            .instance
                            .state
                            .value
                            .isLoggedIn) ...[
                          const SizedBox(height: 10),
                          InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: () => HongguoAccountSheet.show(context),
                            child: Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: palette.surfaceAlt,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: palette.border),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    Icons.cloud_sync_rounded,
                                    size: 18,
                                    color: accent,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Đăng nhập Hồng Quả để đồng bộ đặt trước lên tài khoản đám mây.',
                                      style: TextStyle(
                                        color: palette.textSecondary,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 18,
                                    color: palette.textMuted,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        if (drama.intro.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Text(
                            'Nội dung giới thiệu',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          MlKitTranslatedText(
                            text: drama.intro,
                            enabled: widget.isTranslationEnabled,
                            isIntro: true,
                            style: TextStyle(
                              color: palette.textSecondary,
                              fontSize: 13,
                              height: 1.48,
                            ),
                          ),
                        ],
                        if (_isLoadingRelated ||
                            _relatedSeasons.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Text(
                            'Các phần / mùa liên quan',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 8),
                          if (_isLoadingRelated)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 12),
                              child: Center(
                                child: SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                              ),
                            )
                          else
                            SizedBox(
                              height: 148,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                physics: const BouncingScrollPhysics(),
                                itemCount: _relatedSeasons.length,
                                separatorBuilder: (_, _) =>
                                    const SizedBox(width: 10),
                                itemBuilder: (_, i) {
                                  final s = _relatedSeasons[i];
                                  return SizedBox(
                                    width: 92,
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(10),
                                      onTap: () {
                                        Navigator.of(context).pop();
                                        if (s.upcoming) {
                                          HongguoReservationDetailSheet.show(
                                            context,
                                            drama: s.drama.copyWith(
                                              reservationOnly: true,
                                            ),
                                            isTranslationEnabled:
                                                widget.isTranslationEnabled,
                                            onOpenReleasedDrama:
                                                widget.onOpenReleasedDrama,
                                          );
                                        } else {
                                          widget.onOpenReleasedDrama?.call(
                                            s.drama,
                                          );
                                        }
                                      },
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(10),
                                                  child: _buildMiniCover(
                                                    palette,
                                                    s.drama.cover,
                                                  ),
                                                ),
                                                if (s.seasonLabel.isNotEmpty)
                                                  Positioned(
                                                    top: 4,
                                                    left: 4,
                                                    child: Container(
                                                      padding:
                                                          const EdgeInsets.symmetric(
                                                            horizontal: 5,
                                                            vertical: 2,
                                                          ),
                                                      decoration: BoxDecoration(
                                                        color: Colors.black
                                                            .withValues(
                                                              alpha: 0.72,
                                                            ),
                                                        borderRadius:
                                                            BorderRadius.circular(
                                                              4,
                                                            ),
                                                      ),
                                                      child: Text(
                                                        translateHongguoTag(
                                                          s.seasonLabel,
                                                        ),
                                                        maxLines: 1,
                                                        overflow:
                                                            TextOverflow
                                                                .ellipsis,
                                                        style: const TextStyle(
                                                          color: Colors.white,
                                                          fontSize: 9,
                                                          fontWeight:
                                                              FontWeight.bold,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          MlKitTranslatedText(
                                            text: s.drama.title,
                                            enabled:
                                                widget.isTranslationEnabled,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: palette.textPrimary,
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                  SafeArea(
                    top: false,
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                      decoration: BoxDecoration(
                        color: palette.surface,
                        border: Border(top: BorderSide(color: palette.border)),
                      ),
                      child: Row(
                        children: [
                          if (isOnline)
                            Expanded(
                              child: ElevatedButton.icon(
                                onPressed: () {
                                  Navigator.of(context).pop();
                                  widget.onOpenReleasedDrama?.call(
                                    drama.copyWith(
                                      reservationOnly: false,
                                      episodeCount: _liveEpisodeCount > 0
                                          ? _liveEpisodeCount
                                          : drama.episodeCount,
                                    ),
                                  );
                                },
                                icon: const Icon(Icons.play_arrow_rounded),
                                label: Text(
                                  _liveEpisodeCount > 0
                                      ? 'Đã lên sóng — Xem ngay ($_liveEpisodeCount tập)'
                                      : 'Đã lên sóng — Xem ngay',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF10B981),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  elevation: 0,
                                ),
                              ),
                            )
                          else ...[
                            if (isReserved)
                              Container(
                                margin: const EdgeInsets.only(right: 10),
                                decoration: BoxDecoration(
                                  color: palette.surfaceAlt,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: notifyEnabled
                                        ? accent
                                        : palette.border,
                                  ),
                                ),
                                child: IconButton(
                                  tooltip: notifyEnabled
                                      ? 'Tắt nhắc lịch phim này'
                                      : 'Bật nhắc lịch phim này',
                                  icon: Icon(
                                    notifyEnabled
                                        ? Icons.notifications_active_rounded
                                        : Icons.notifications_off_outlined,
                                    color: notifyEnabled
                                        ? accent
                                        : palette.textMuted,
                                  ),
                                  onPressed: () => HongguoReservationService
                                      .instance
                                      .setNotifyOnRelease(
                                        drama.seriesId,
                                        !notifyEnabled,
                                        fallbackDrama: drama,
                                      ),
                                ),
                              ),
                            Expanded(
                              child: ElevatedButton.icon(
                                onPressed: isPending
                                    ? null
                                    : () => _onToggleReserve(isReserved),
                                icon: isPending
                                    ? SizedBox(
                                        width: 18,
                                        height: 18,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: isReserved
                                              ? palette.textPrimary
                                              : onAccent,
                                        ),
                                      )
                                    : Icon(
                                        isReserved
                                            ? Icons.event_available_rounded
                                            : Icons.notification_add_rounded,
                                        size: 20,
                                      ),
                                label: Text(
                                  isReserved
                                      ? 'Đã đặt trước (Nhấn để hủy)'
                                      : 'Đặt trước & Nhắc lịch',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                  ),
                                ),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: isReserved
                                      ? palette.surfaceAlt
                                      : accent,
                                  foregroundColor: isReserved
                                      ? palette.textPrimary
                                      : onAccent,
                                  side: isReserved
                                      ? BorderSide(color: accent)
                                      : BorderSide.none,
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  elevation: 0,
                                ),
                              ),
                            ),
                          ],
                        ],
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

  Widget _buildCover(AppThemePalette palette, String cover) {
    if (cover.isEmpty) {
      return Container(
        width: 96,
        height: 132,
        color: palette.surfaceAlt,
        child: Icon(Icons.movie_rounded, color: palette.textMuted, size: 32),
      );
    }
    return Image.network(
      cover,
      headers: NetworkHeaderHelper.getHeadersForUrl(cover),
      cacheWidth: 280,
      width: 96,
      height: 132,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => Container(
        width: 96,
        height: 132,
        color: palette.surfaceAlt,
        child: Icon(Icons.movie_rounded, color: palette.textMuted, size: 32),
      ),
    );
  }

  Widget _buildMiniCover(AppThemePalette palette, String cover) {
    if (cover.isEmpty) {
      return Container(
        color: palette.surfaceAlt,
        child: Icon(Icons.movie_rounded, color: palette.textMuted, size: 22),
      );
    }
    return Image.network(
      cover,
      headers: NetworkHeaderHelper.getHeadersForUrl(cover),
      cacheWidth: 220,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => Container(
        color: palette.surfaceAlt,
        child: Icon(Icons.movie_rounded, color: palette.textMuted, size: 22),
      ),
    );
  }

  Widget _statusPill({
    required String label,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.38), width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12.5, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricCard(
    AppThemePalette palette, {
    required IconData icon,
    required Color color,
    required String label,
    required String value,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: palette.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 13.5, color: color),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textMuted,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}
