import 'package:flutter/material.dart';

import '../../domain/media/bilibili_resolver.dart';
import '../theme/app_theme.dart';
import '../widgets/mlkit_translated_text.dart';

class BilibiliSeasonSheet extends StatelessWidget {
  final BilibiliUgcSeason season;
  final String currentBvid;
  final void Function(BilibiliUgcEpisode episode) onSelectEpisode;
  final bool translateTitles;

  const BilibiliSeasonSheet({
    super.key,
    required this.season,
    required this.currentBvid,
    required this.onSelectEpisode,
    this.translateTitles = true,
  });

  static Future<void> show({
    required BuildContext context,
    required BilibiliUgcSeason season,
    required String currentBvid,
    required void Function(BilibiliUgcEpisode episode) onSelectEpisode,
    bool translateTitles = true,
  }) {
    final palette = AppThemeController.instance.palette;
    return showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => Theme(
        data: buildAppTheme(palette),
        child: BilibiliSeasonSheet(
          season: season,
          currentBvid: currentBvid,
          onSelectEpisode: onSelectEpisode,
          translateTitles: translateTitles,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppThemeController.instance,
      builder: (context, _) {
        final palette = AppThemeController.instance.palette;
        final accent = palette.accentFor(AppTabId.bilibili);
        final readableAccent = palette.readableAccent(accent);

        return Container(
          height: MediaQuery.of(context).size.height * 0.75,
          decoration: palette.sheetDecorationFor(AppTabId.bilibili, radius: 20),
          child: Column(
            children: [
              // Drag handle
              Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(top: 10, bottom: 8),
                decoration: BoxDecoration(
                  color: palette.textMuted.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),

              // Header Hợp tập
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Icon(
                        Icons.video_library_rounded,
                        color: readableAccent,
                        size: 18,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          MlKitTranslatedText(
                            text: season.title,
                            enabled: translateTitles,
                            prefix: translateTitles ? 'Hợp tập: ' : '合集 · ',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Tổng cộng ${season.episodes.length} tập',
                            style: TextStyle(
                              color: palette.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.close_rounded,
                        color: palette.textMuted,
                        size: 20,
                      ),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              Divider(color: palette.border, height: 1),

              // Danh sách tập
              Expanded(
                child: ListView.builder(
                  padding: EdgeInsets.fromLTRB(
                    14,
                    8,
                    14,
                    MediaQuery.paddingOf(context).bottom + 12,
                  ),
                  itemCount: season.episodes.length,
                  itemBuilder: (ctx, index) {
                    final ep = season.episodes[index];
                    final isCurrent = ep.bvid == currentBvid;

                    return InkWell(
                      onTap: () {
                        Navigator.pop(context);
                        if (!isCurrent) {
                          onSelectEpisode(ep);
                        }
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: isCurrent
                              ? accent.withValues(
                                  alpha: palette.isDark ? 0.16 : 0.11,
                                )
                              : palette.surface.withValues(
                                  alpha: palette.isDark ? 0.92 : 0.9,
                                ),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isCurrent ? accent : palette.border,
                            width: isCurrent ? 1.3 : 1,
                          ),
                        ),
                        child: Row(
                          children: [
                            // Số thứ tự hoặc icon equalizer nếu đang phát
                            Container(
                              width: 32,
                              alignment: Alignment.center,
                              child: isCurrent
                                  ? Icon(
                                      Icons.graphic_eq_rounded,
                                      color: readableAccent,
                                      size: 18,
                                    )
                                  : Text(
                                      '${index + 1}',
                                      style: TextStyle(
                                        color: palette.textMuted,
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                            ),
                            const SizedBox(width: 8),

                            // Thumbnail nhỏ
                            if (ep.cover.isNotEmpty) ...[
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: SizedBox(
                                  width: 64,
                                  height: 38,
                                  child: Image.network(
                                    ep.cover,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, _, _) => Container(
                                      color: palette.surfaceAlt,
                                      child: Icon(
                                        Icons.movie_rounded,
                                        size: 16,
                                        color: palette.textMuted,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                            ],

                            // Tiêu đề tập
                            Expanded(
                              child: MlKitTranslatedText(
                                text: ep.title,
                                enabled: translateTitles,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: isCurrent
                                      ? readableAccent
                                      : palette.textPrimary,
                                  fontSize: 12.5,
                                  fontWeight: isCurrent
                                      ? FontWeight.bold
                                      : FontWeight.w500,
                                ),
                              ),
                            ),

                            if (ep.durationSeconds > 0) ...[
                              const SizedBox(width: 8),
                              Text(
                                BilibiliAnimeItem.formatDuration(
                                  ep.durationSeconds,
                                ),
                                style: TextStyle(
                                  color: palette.textMuted,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
