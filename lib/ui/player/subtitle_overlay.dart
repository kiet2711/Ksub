import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';

import '../../data/model/subtitle_document.dart';
import '../../data/repository/settings_repository.dart';

/// Parses a CSS-style hex color string (`#RRGGBB` or `#AARRGGBB`) into a [Color].
Color parseSubtitleColorHex(String hex) {
  var cleaned = hex.trim().replaceFirst('#', '').toUpperCase();
  if (cleaned.length == 6) {
    cleaned = 'FF$cleaned';
  }
  if (cleaned.length != 8) {
    return Colors.white;
  }
  final parsed = int.tryParse(cleaned, radix: 16);
  if (parsed == null) {
    return Colors.white;
  }
  return Color(parsed);
}

({
  bool isLandscape,
  double usableTravel,
  double normalizedPos,
  double bottomOffset,
}) _computeSubtitlePositionMetrics({
  required BoxConstraints constraints,
  required EdgeInsets mediaPadding,
  required SettingsRepository settings,
}) {
  final isLandscape = constraints.maxWidth > constraints.maxHeight;
  final safeBottom = math.max(12.0, mediaPadding.bottom + 8.0);
  final safeTop = math.max(16.0, mediaPadding.top + 8.0);
  // Chừa chiều cao ước lượng của hộp chữ để kéo lên 100% (sát nóc) không bị tràn khỏi màn.
  final estimatedSubHeight = settings.subtitleFontSize * 1.35 * 2 + 16.0;
  final usableTravel = math.max(
    40.0,
    constraints.maxHeight - safeBottom - safeTop - estimatedSubHeight,
  );
  final normalizedPos = settings.getSubtitlePosition(isLandscape: isLandscape);
  final bottomOffset = safeBottom + normalizedPos * usableTravel;
  return (
    isLandscape: isLandscape,
    usableTravel: usableTravel,
    normalizedPos: normalizedPos,
    bottomOffset: bottomOffset,
  );
}

/// Renders subtitle text with the configured color, font, and background style.
class SubtitleStyledBox extends StatelessWidget {
  final String text;
  final SettingsRepository settings;
  final double maxWidth;

  const SubtitleStyledBox({
    super.key,
    required this.text,
    required this.settings,
    required this.maxWidth,
  });

  @override
  Widget build(BuildContext context) {
    final opacity = settings.blackBoxOpacity.clamp(0.0, 1.0);
    final fontSize = settings.subtitleFontSize;
    final fontFamily = settings.selectedFontFamily.isNotEmpty
        ? settings.selectedFontFamily
        : null;
    final textColor = parseSubtitleColorHex(settings.subtitleColorHex);
    final bgStyle = settings.subtitleBackgroundStyle;
    final effectiveMaxWidth = math.max(120.0, maxWidth);

    final fillStyle = TextStyle(
      fontFamily: fontFamily,
      color: textColor,
      fontSize: fontSize,
      fontWeight: FontWeight.bold,
      height: 1.3,
      shadows: bgStyle == SettingsRepository.subtitleBgNone
          ? const [
              Shadow(
                color: Colors.black,
                offset: Offset(1, 1),
                blurRadius: 3,
              ),
              Shadow(
                color: Colors.black87,
                offset: Offset(-0.5, -0.5),
                blurRadius: 2,
              ),
            ]
          : (bgStyle == SettingsRepository.subtitleBgBoldOutline
              ? null
              : const [
                  Shadow(
                    color: Colors.black54,
                    offset: Offset(0, 1),
                    blurRadius: 2,
                  ),
                ]),
    );

    if (bgStyle == SettingsRepository.subtitleBgBoldOutline) {
      final strokeStyle = TextStyle(
        fontFamily: fontFamily,
        fontSize: fontSize,
        fontWeight: FontWeight.bold,
        height: 1.3,
        foreground: Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = (fontSize * 0.22).clamp(2.6, 5.0)
          ..strokeJoin = StrokeJoin.round
          ..color = Colors.black,
      );
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: effectiveMaxWidth),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Text(text, textAlign: TextAlign.center, style: strokeStyle),
              Text(text, textAlign: TextAlign.center, style: fillStyle),
            ],
          ),
        ),
      );
    }

    final textChild = Text(
      text,
      textAlign: TextAlign.center,
      style: fillStyle,
    );

    if (bgStyle == SettingsRepository.subtitleBgFrostedBlur) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: effectiveMaxWidth),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: Colors.black.withValues(
                  alpha: (opacity * 0.55).clamp(0.18, 0.72),
                ),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.14),
                ),
              ),
              child: textChild,
            ),
          ),
        ),
      );
    }

    if (bgStyle == SettingsRepository.subtitleBgSoftPill) {
      return Container(
        constraints: BoxConstraints(maxWidth: effectiveMaxWidth),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: const Color(0xFF14161F).withValues(
            alpha: (opacity * 0.72).clamp(0.24, 0.82),
          ),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: textChild,
      );
    }

    if (bgStyle == SettingsRepository.subtitleBgBlackBox) {
      return Container(
        constraints: BoxConstraints(maxWidth: effectiveMaxWidth),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: opacity),
          borderRadius: BorderRadius.circular(6),
        ),
        child: textChild,
      );
    }

    return Container(
      constraints: BoxConstraints(maxWidth: effectiveMaxWidth),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: textChild,
    );
  }
}

class SubtitleOverlay extends StatelessWidget {
  final SubtitleDocument document;
  final int currentPositionMs;
  final SettingsRepository settings;
  final void Function(double newNormalizedPos, bool isLandscape)? onDragPosition;

  const SubtitleOverlay({
    super.key,
    required this.document,
    required this.currentPositionMs,
    required this.settings,
    this.onDragPosition,
  });

  @override
  Widget build(BuildContext context) {
    final activeItem = document.getActiveItem(currentPositionMs);
    final mode = settings.subtitleMode;
    final text = mode == 'off' ? '' : (activeItem?.getDisplayText(mode) ?? '');

    if (text.trim().isEmpty) {
      return const SizedBox.shrink();
    }

    final mediaPadding = MediaQuery.paddingOf(context);

    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final metrics = _computeSubtitlePositionMetrics(
            constraints: constraints,
            mediaPadding: mediaPadding,
            settings: settings,
          );

          return Stack(
            fit: StackFit.expand,
            children: [
              Positioned(
                left: 16,
                right: 16,
                bottom: metrics.bottomOffset,
                child: Center(
                  child: onDragPosition != null
                      ? GestureDetector(
                          onVerticalDragUpdate: (details) {
                            final nextPos = (metrics.normalizedPos -
                                    (details.delta.dy / metrics.usableTravel))
                                .clamp(0.0, 1.0);
                            onDragPosition!(nextPos, metrics.isLandscape);
                          },
                          child: SubtitleStyledBox(
                            text: text,
                            settings: settings,
                            maxWidth: constraints.maxWidth - 32,
                          ),
                        )
                      : IgnorePointer(
                          child: SubtitleStyledBox(
                            text: text,
                            settings: settings,
                            maxWidth: constraints.maxWidth - 32,
                          ),
                        ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Interactive demo subtitle overlay rendered directly on top of the video
/// so users can drag subtitle vertical position live and see styling changes.
class SubtitlePositionDemoOverlay extends StatelessWidget {
  static const Color _mintAccent = Color(0xFF46DA98);
  static const Color _surface = Color(0xFF171921);
  static const Color _btnSurface = Color(0xFF272B3A);

  final SettingsRepository settings;
  final void Function(double newPos, bool isLandscape) onPositionChanged;
  final VoidCallback onDone;

  const SubtitlePositionDemoOverlay({
    super.key,
    required this.settings,
    required this.onPositionChanged,
    required this.onDone,
  });

  String _demoSubtitleText() {
    switch (settings.subtitleMode) {
      case 'bilingual':
        return 'Đừng để bị cảm lạnh.\n别着凉了';
      case 'original':
        return '别着凉了';
      default:
        return 'Đừng để bị cảm lạnh.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final mediaPadding = MediaQuery.paddingOf(context);
    final demoText = _demoSubtitleText();

    return LayoutBuilder(
      builder: (context, constraints) {
        final metrics = _computeSubtitlePositionMetrics(
          constraints: constraints,
          mediaPadding: mediaPadding,
          settings: settings,
        );
        final defaultPos = SettingsRepository.defaultSubtitlePosition(
          isLandscape: metrics.isLandscape,
        );
        final orientationLabel = metrics.isLandscape ? 'Ngang' : 'Dọc';
        final pct = (metrics.normalizedPos * 100).round();

        return Stack(
          fit: StackFit.expand,
          children: [
            // Full-area vertical drag surface over video
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: (details) {
                final nextPos = (metrics.normalizedPos -
                        (details.delta.dy / metrics.usableTravel))
                    .clamp(0.0, 1.0);
                onPositionChanged(nextPos, metrics.isLandscape);
              },
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.34),
              ),
            ),

            // Horizontal guide line & live demo subtitle pill
            Positioned(
              left: 16,
              right: 16,
              bottom: metrics.bottomOffset,
              child: IgnorePointer(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                          height: 1,
                          color: _mintAccent.withValues(alpha: 0.45),
                        ),
                        Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: _mintAccent.withValues(alpha: 0.85),
                              width: 1.3,
                            ),
                            color: _surface.withValues(alpha: 0.25),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.unfold_more_rounded,
                                color: _mintAccent,
                                size: 18,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: SubtitleStyledBox(
                                  text: demoText,
                                  settings: settings,
                                  maxWidth: constraints.maxWidth - 76,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            // Compact floating top toolbar
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: _surface.withValues(alpha: 0.94),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.12),
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.45),
                              blurRadius: 16,
                              offset: const Offset(0, 6),
                            ),
                          ],
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Vị trí ($orientationLabel): $pct%',
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 1),
                                  const Text(
                                    'Kéo lên / xuống trên video',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Color(0xFF8E95A9),
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            _buildToolbarIconBtn(
                              icon: Icons.arrow_downward_rounded,
                              tooltip: 'Hạ xuống',
                              onTap: () => onPositionChanged(
                                (metrics.normalizedPos - 0.02).clamp(0.0, 1.0),
                                metrics.isLandscape,
                              ),
                            ),
                            const SizedBox(width: 4),
                            _buildToolbarIconBtn(
                              icon: Icons.arrow_upward_rounded,
                              tooltip: 'Nâng lên',
                              onTap: () => onPositionChanged(
                                (metrics.normalizedPos + 0.02).clamp(0.0, 1.0),
                                metrics.isLandscape,
                              ),
                            ),
                            const SizedBox(width: 6),
                            GestureDetector(
                              onTap: () => onPositionChanged(
                                defaultPos,
                                metrics.isLandscape,
                              ),
                              child: Container(
                                height: 32,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: _btnSurface,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Text(
                                  'Mặc định',
                                  style: TextStyle(
                                    color: Colors.white70,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            GestureDetector(
                              onTap: onDone,
                              child: Container(
                                height: 32,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: _mintAccent,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Text(
                                  'Xong',
                                  style: TextStyle(
                                    color: Color(0xFF0D1117),
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildToolbarIconBtn({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 30,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _btnSurface,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, color: Colors.white, size: 16),
        ),
      ),
    );
  }
}
