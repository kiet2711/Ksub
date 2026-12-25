import 'package:flutter/material.dart';

import '../../data/repository/settings_repository.dart';
import '../theme/app_theme.dart';
import 'subtitle_overlay.dart';

class SubtitleControlSheet extends StatefulWidget {
  final SettingsRepository settings;
  final VoidCallback onChanged;
  final Future<void> Function(int offsetMs)? onShiftTimeline;
  final Future<void> Function()? onResetTimelineToOriginal;
  final VoidCallback? onRetranslateSubOnly;
  final VoidCallback? onRetranslateWithDubbing;
  final VoidCallback? onEditPositionOnVideo;
  final bool isRetranslating;

  const SubtitleControlSheet({
    super.key,
    required this.settings,
    required this.onChanged,
    this.onShiftTimeline,
    this.onResetTimelineToOriginal,
    this.onRetranslateSubOnly,
    this.onRetranslateWithDubbing,
    this.onEditPositionOnVideo,
    this.isRetranslating = false,
  });

  @override
  State<SubtitleControlSheet> createState() => _SubtitleControlSheetState();
}

class _SubtitleControlSheetState extends State<SubtitleControlSheet> {
  static const Color _sheetBg = Color(0xFF171921);
  static const Color _cardBg = Color(0xFF20232E);
  static const Color _recessedBg = Color(0xFF151720);
  static const Color _btnBg = Color(0xFF2A2E3D);
  static const Color _mintAccent = Color(0xFF46DA98);
  static const Color _mutedText = Color(0xFF8E95A9);
  static const Color _darkOnMint = Color(0xFF0D1117);

  static const List<({String style, String shortLabel, String label})>
      _bgStyleOptions = [
    (
      style: SettingsRepository.subtitleBgNone,
      shortLabel: 'Tắt',
      label: 'Tắt',
    ),
    (
      style: SettingsRepository.subtitleBgFrostedBlur,
      shortLabel: 'Phủ mờ',
      label: 'Phủ mờ',
    ),
    (
      style: SettingsRepository.subtitleBgBlackBox,
      shortLabel: 'Hộp đen',
      label: 'Hộp đen',
    ),
    (
      style: SettingsRepository.subtitleBgSoftPill,
      shortLabel: 'Nền tối',
      label: 'Nền tối',
    ),
    (
      style: SettingsRepository.subtitleBgBoldOutline,
      shortLabel: 'Viền đậm',
      label: 'Viền đậm',
    ),
  ];

  SettingsRepository get _settings => widget.settings;
  final TextEditingController _timelineController = TextEditingController();
  bool _isShiftingTimeline = false;
  bool _showBgPicker = false;
  bool _showInlinePosition = false;
  bool _showAdvanced = false;

  @override
  void dispose() {
    _timelineController.dispose();
    super.dispose();
  }

  void _notify() {
    setState(() {});
    widget.onChanged();
  }

  String _modeStatusSubtitle(String mode) {
    switch (mode) {
      case 'bilingual':
        return 'Đang hiện song ngữ';
      case 'original':
        return 'Đang hiện tiếng gốc';
      case 'off':
      case 'none':
        return 'Đang tắt phụ đề';
      default:
        return 'Đang hiện bản dịch';
    }
  }

  String _bgStyleShortLabel(String style) {
    for (final opt in _bgStyleOptions) {
      if (opt.style == style) return opt.shortLabel;
    }
    return 'Tắt';
  }

  bool _styleSupportsOpacity(String style) {
    return style == SettingsRepository.subtitleBgFrostedBlur ||
        style == SettingsRepository.subtitleBgBlackBox ||
        style == SettingsRepository.subtitleBgSoftPill;
  }

  Future<void> _shiftTimeline(int offsetMs) async {
    final callback = widget.onShiftTimeline;
    if (callback == null || offsetMs == 0 || _isShiftingTimeline) return;
    setState(() => _isShiftingTimeline = true);
    try {
      await callback(offsetMs);
      if (!mounted) return;
      final seconds = offsetMs.abs() / 1000;
      final value = seconds == seconds.roundToDouble()
          ? seconds.toStringAsFixed(0)
          : seconds.toStringAsFixed(2);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            offsetMs < 0
                ? 'Đã cho toàn bộ phụ đề sớm hơn $value giây.'
                : 'Đã cho toàn bộ phụ đề muộn hơn $value giây.',
          ),
          backgroundColor: AppTheme.primaryEmerald,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Không thể lưu thời gian phụ đề: $error'),
          backgroundColor: Colors.redAccent,
        ),
      );
    } finally {
      if (mounted) setState(() => _isShiftingTimeline = false);
    }
  }

  Future<void> _applyCustomTimelineShift() async {
    FocusScope.of(context).unfocus();
    final raw = _timelineController.text
        .trim()
        .replaceAll(RegExp(r'[sS]|giây|giay', caseSensitive: false), '')
        .trim()
        .replaceAll(',', '.');
    final seconds = double.tryParse(raw);
    if (seconds == null || !seconds.isFinite || seconds == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Nhập số giây khác 0. Ví dụ: -1 hoặc 0,5.'),
        ),
      );
      return;
    }
    await _shiftTimeline((seconds * 1000).round());
  }

  Future<void> _resetToOriginal() async {
    final callback = widget.onResetTimelineToOriginal;
    if (callback == null || _isShiftingTimeline) return;
    setState(() => _isShiftingTimeline = true);
    try {
      await callback();
      if (!mounted) return;
      _timelineController.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('✅ Đã chỉnh thời gian về file gốc ban đầu.'),
          backgroundColor: AppTheme.primaryEmerald,
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Không thể khôi phục file gốc: $error'),
          backgroundColor: Colors.redAccent,
        ),
      );
    } finally {
      if (mounted) setState(() => _isShiftingTimeline = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final isLandscape = media.orientation == Orientation.landscape;
    final maxHeight = media.size.height * 0.90;
    final bottomInset = media.viewInsets.bottom;

    final hasRetranslateActions =
        widget.onRetranslateSubOnly != null ||
        widget.onRetranslateWithDubbing != null;
    final hasAdvancedTools =
        _settings.customFonts.isNotEmpty ||
        widget.onShiftTimeline != null ||
        widget.onResetTimelineToOriginal != null;

    final currentPos = _settings.getSubtitlePosition(isLandscape: isLandscape);
    final defaultPos = SettingsRepository.defaultSubtitlePosition(
      isLandscape: isLandscape,
    );
    final orientationLabel = isLandscape ? 'Ngang' : 'Dọc';
    final isBilingual = _settings.subtitleMode == 'bilingual';
    final currentBgStyle = _settings.subtitleBackgroundStyle;
    final activeColorHex = _settings.subtitleColorHex.trim().toUpperCase();

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: _sheetBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(16, 10, 16, 20 + bottomInset),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Grabber bar
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: const Color(0xFF3E4354),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Header
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Phụ đề',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                          ),
                        ),
                      ),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => Navigator.pop(context),
                        child: const Padding(
                          padding: EdgeInsets.all(6),
                          child: Icon(
                            Icons.close_rounded,
                            color: _mutedText,
                            size: 22,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),

                  // Card 1: Làm lại tập này
                  if (hasRetranslateActions) ...[
                    _buildRetranslateCard(context),
                    const SizedBox(height: 12),
                  ],

                  // Card 2: Song ngữ toggle
                  _buildBilingualCard(isBilingual),
                  const SizedBox(height: 12),

                  // Row 3: 3 compact tiles (Cỡ chữ | Vị trí | Nền chữ)
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: _buildFontSizeTile()),
                        const SizedBox(width: 10),
                        Expanded(child: _buildPositionTile(currentPos)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _buildBackgroundTile(currentBgStyle),
                        ),
                      ],
                    ),
                  ),

                  // Inline expandable background picker
                  if (_showBgPicker) ...[
                    const SizedBox(height: 12),
                    _buildBackgroundPickerCard(currentBgStyle),
                  ],

                  // Inline fallback position slider (when host doesn't provide video drag demo)
                  if (_showInlinePosition &&
                      widget.onEditPositionOnVideo == null) ...[
                    const SizedBox(height: 12),
                    _buildInlinePositionCard(
                      currentPos: currentPos,
                      defaultPos: defaultPos,
                      orientationLabel: orientationLabel,
                      isLandscape: isLandscape,
                    ),
                  ],

                  const SizedBox(height: 12),

                  // Row 4: Màu chữ strip card
                  _buildColorPickerCard(activeColorHex),

                  // Optional Advanced footer (VideoPlayerScreen timeline sync / fonts)
                  if (hasAdvancedTools) ...[
                    const SizedBox(height: 12),
                    _buildAdvancedSection(),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRetranslateCard(BuildContext context) {
    final disabled = widget.isRetranslating;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.04)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Làm lại tập này',
            style: TextStyle(
              color: Colors.white,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (disabled) ...[
            const SizedBox(height: 4),
            const Text(
              'Đang dịch lại tập hiện tại...',
              style: TextStyle(
                color: Color(0xFFFFB74D),
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              if (widget.onRetranslateSubOnly != null)
                Expanded(
                  child: Opacity(
                    opacity: disabled ? 0.45 : 1.0,
                    child: SizedBox(
                      height: 44,
                      child: OutlinedButton(
                        onPressed: disabled
                            ? null
                            : () {
                                Navigator.pop(context);
                                widget.onRetranslateSubOnly!();
                              },
                        style: OutlinedButton.styleFrom(
                          backgroundColor: const Color(0xFF191C26),
                          foregroundColor: _mintAccent,
                          disabledForegroundColor: _mintAccent,
                          side: const BorderSide(
                            color: _mintAccent,
                            width: 1.2,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const Text(
                          'Dịch lại',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (widget.onRetranslateSubOnly != null &&
                  widget.onRetranslateWithDubbing != null)
                const SizedBox(width: 10),
              if (widget.onRetranslateWithDubbing != null)
                Expanded(
                  child: Opacity(
                    opacity: disabled ? 0.45 : 1.0,
                    child: SizedBox(
                      height: 44,
                      child: FilledButton(
                        onPressed: disabled
                            ? null
                            : () {
                                Navigator.pop(context);
                                widget.onRetranslateWithDubbing!();
                              },
                        style: FilledButton.styleFrom(
                          backgroundColor: _mintAccent,
                          foregroundColor: _darkOnMint,
                          disabledBackgroundColor: _mintAccent,
                          disabledForegroundColor: _darkOnMint,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                        child: const Text(
                          'Dịch + lồng tiếng',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBilingualCard(bool isBilingual) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _settings.subtitleMode = isBilingual ? 'translated' : 'bilingual';
        _notify();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: _cardBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.white.withValues(alpha: 0.04)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Song ngữ',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _modeStatusSubtitle(_settings.subtitleMode),
                    style: const TextStyle(
                      color: _mutedText,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Semantics(
              toggled: isBilingual,
              label: 'Song ngữ',
              child: AnimatedContainer(
                key: const Key('subtitle_bilingual_switch'),
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                width: 48,
                height: 28,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: isBilingual ? _mintAccent : const Color(0xFF333848),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: AnimatedAlign(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment:
                      isBilingual ? Alignment.centerRight : Alignment.centerLeft,
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.28),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFontSizeTile() {
    final fontSize = _settings.subtitleFontSize.clamp(5.0, 30.0);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.04)),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text(
            'Cỡ chữ',
            style: TextStyle(
              color: _mutedText,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 10),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildStepperMiniBtn(
                  key: const Key('sub_font_dec'),
                  icon: Icons.remove_rounded,
                  enabled: fontSize > 5.0,
                  onTap: () {
                    _settings.subtitleFontSize =
                        (fontSize - 1.0).clamp(5.0, 30.0);
                    _notify();
                  },
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '${fontSize.round()}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                _buildStepperMiniBtn(
                  key: const Key('sub_font_inc'),
                  icon: Icons.add_rounded,
                  enabled: fontSize < 30.0,
                  onTap: () {
                    _settings.subtitleFontSize =
                        (fontSize + 1.0).clamp(5.0, 30.0);
                    _notify();
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepperMiniBtn({
    required Key key,
    required IconData icon,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      key: key,
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? onTap : null,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.35,
        child: Container(
          width: 26,
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _btnBg,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(icon, color: Colors.white, size: 15),
        ),
      ),
    );
  }

  Widget _buildPositionTile(double currentPos) {
    final pct = (currentPos * 100).round();
    final isExpanded =
        _showInlinePosition && widget.onEditPositionOnVideo == null;
    return GestureDetector(
      key: const Key('sub_position_tile'),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (widget.onEditPositionOnVideo != null) {
          Navigator.pop(context);
          widget.onEditPositionOnVideo!();
        } else {
          setState(() {
            _showInlinePosition = !_showInlinePosition;
            _showBgPicker = false;
          });
        }
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        decoration: BoxDecoration(
          color: _cardBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isExpanded
                ? _mintAccent.withValues(alpha: 0.7)
                : Colors.white.withValues(alpha: 0.04),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Vị trí',
              style: TextStyle(
                color: _mutedText,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 26,
              child: Center(
                child: Text(
                  '$pct%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBackgroundTile(String currentBgStyle) {
    final isActive =
        _showBgPicker || currentBgStyle != SettingsRepository.subtitleBgNone;
    return GestureDetector(
      key: const Key('sub_bg_tile'),
      behavior: HitTestBehavior.opaque,
      onTap: () {
        setState(() {
          _showBgPicker = !_showBgPicker;
          _showInlinePosition = false;
        });
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        decoration: BoxDecoration(
          color: _cardBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: _showBgPicker
                ? _mintAccent.withValues(alpha: 0.75)
                : Colors.white.withValues(alpha: 0.04),
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Nền chữ',
              style: TextStyle(
                color: _mutedText,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 26,
              child: Center(
                child: Text(
                  _bgStyleShortLabel(currentBgStyle),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isActive && _showBgPicker
                        ? _mintAccent
                        : Colors.white,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBackgroundPickerCard(String currentBgStyle) {
    final supportsOpacity = _styleSupportsOpacity(currentBgStyle);
    final opacity = _settings.blackBoxOpacity.clamp(0.2, 1.0);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Kiểu nền phụ đề',
            style: TextStyle(
              color: _mutedText,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _bgStyleOptions.map((opt) {
              final selected = currentBgStyle == opt.style;
              return GestureDetector(
                onTap: () {
                  _settings.subtitleBackgroundStyle = opt.style;
                  _notify();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? _mintAccent.withValues(alpha: 0.14)
                        : _recessedBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: selected
                          ? _mintAccent
                          : Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Text(
                    opt.label,
                    style: TextStyle(
                      color: selected ? _mintAccent : Colors.white70,
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
          if (supportsOpacity) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                const Text(
                  'Độ mờ',
                  style: TextStyle(
                    color: _mutedText,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 4,
                      activeTrackColor: _mintAccent,
                      inactiveTrackColor: const Color(0xFF323646),
                      thumbColor: Colors.white,
                      overlayColor: _mintAccent.withValues(alpha: 0.16),
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 7.5,
                      ),
                    ),
                    child: Slider(
                      value: opacity,
                      min: 0.2,
                      max: 1.0,
                      onChanged: (val) {
                        _settings.blackBoxOpacity = val;
                        _notify();
                      },
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 38,
                  child: Text(
                    '${(opacity * 100).round()}%',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildInlinePositionCard({
    required double currentPos,
    required double defaultPos,
    required String orientationLabel,
    required bool isLandscape,
  }) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.05)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Vị trí ($orientationLabel): ${(currentPos * 100).round()}%',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () {
                  _settings.setSubtitlePosition(
                    defaultPos,
                    isLandscape: isLandscape,
                  );
                  _notify();
                },
                child: const Text(
                  'Mặc định',
                  style: TextStyle(
                    color: _mutedText,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _buildStepperMiniBtn(
                key: const Key('sub_pos_dec'),
                icon: Icons.arrow_downward_rounded,
                enabled: currentPos > 0.0,
                onTap: () {
                  _settings.setSubtitlePosition(
                    (currentPos - 0.05).clamp(0.0, 1.0),
                    isLandscape: isLandscape,
                  );
                  _notify();
                },
              ),
              const SizedBox(width: 6),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 4,
                    activeTrackColor: const Color(0xFF66B2FF),
                    inactiveTrackColor: const Color(0xFF323646),
                    thumbColor: Colors.white,
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 7.5,
                    ),
                  ),
                  child: Slider(
                    value: currentPos,
                    min: 0.0,
                    max: 1.0,
                    onChanged: (val) {
                      _settings.setSubtitlePosition(
                        val,
                        isLandscape: isLandscape,
                      );
                      _notify();
                    },
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _buildStepperMiniBtn(
                key: const Key('sub_pos_inc'),
                icon: Icons.arrow_upward_rounded,
                enabled: currentPos < 1.0,
                onTap: () {
                  _settings.setSubtitlePosition(
                    (currentPos + 0.05).clamp(0.0, 1.0),
                    isLandscape: isLandscape,
                  );
                  _notify();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildColorPickerCard(String activeColorHex) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.04)),
      ),
      child: Row(
        children: [
          const Text(
            'Màu chữ',
            style: TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: SettingsRepository.subtitleColorPresets.map((preset) {
                  final presetHex = preset.hex.toUpperCase();
                  final isSelected = activeColorHex == presetHex;
                  final swatchColor = parseSubtitleColorHex(preset.hex);
                  return Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Tooltip(
                      message: preset.label,
                      child: GestureDetector(
                        key: Key('sub_color_swatch_${preset.hex}'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          _settings.subtitleColorHex = presetHex;
                          _notify();
                        },
                        child: Container(
                          width: 28,
                          height: 28,
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isSelected
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.14),
                              width: isSelected ? 2.0 : 1.0,
                            ),
                          ),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: swatchColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvancedSection() {
    return Container(
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.04)),
      ),
      child: Column(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _showAdvanced = !_showAdvanced),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Nâng cao',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Icon(
                    _showAdvanced
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    color: _mutedText,
                    size: 20,
                  ),
                ],
              ),
            ),
          ),
          if (_showAdvanced) ...[
            const Divider(color: Color(0xFF2B2F3D), height: 1),
            Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Chế độ hiển thị bổ sung cho màn hình phát chuẩn
                  const Text(
                    'Chế độ hiển thị khác',
                    style: TextStyle(
                      color: _mutedText,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _buildModePill('translated', 'Chỉ bản dịch'),
                      _buildModePill('bilingual', 'Song ngữ'),
                      _buildModePill('original', 'Chỉ tiếng gốc'),
                      _buildModePill('off', 'Tắt phụ đề'),
                    ],
                  ),
                  if (_settings.customFonts.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Phông chữ',
                          style: TextStyle(color: _mutedText, fontSize: 13),
                        ),
                        DropdownButton<String>(
                          value: _settings.selectedFontFamily.isEmpty
                              ? ''
                              : (_settings.customFonts.contains(
                                      _settings.selectedFontFamily,
                                    )
                                    ? _settings.selectedFontFamily
                                    : ''),
                          dropdownColor: _cardBg,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                          ),
                          underline: const SizedBox.shrink(),
                          items: [
                            const DropdownMenuItem(
                              value: '',
                              child: Text('Mặc định hệ thống'),
                            ),
                            ..._settings.customFonts.map(
                              (f) => DropdownMenuItem(
                                value: f,
                                child: Text(
                                  f.length > 20 ? '${f.substring(0, 18)}…' : f,
                                  style: TextStyle(fontFamily: f),
                                ),
                              ),
                            ),
                          ],
                          onChanged: (val) {
                            if (val != null) {
                              _settings.selectedFontFamily = val;
                              _notify();
                            }
                          },
                        ),
                      ],
                    ),
                  ],
                  if (widget.onShiftTimeline != null ||
                      widget.onResetTimelineToOriginal != null) ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Dịch thời gian phụ đề (SRT)',
                            style: TextStyle(
                              color: _mutedText,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (widget.onResetTimelineToOriginal != null)
                          GestureDetector(
                            onTap:
                                _isShiftingTimeline ? null : _resetToOriginal,
                            child: const Text(
                              'Về gốc',
                              style: TextStyle(
                                color: Color(0xFFFFB74D),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _buildTimelineButton('-0,5s', -500),
                        _buildTimelineButton('-0,1s', -100),
                        _buildTimelineButton('+0,1s', 100),
                        _buildTimelineButton('+0,5s', 500),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _timelineController,
                            enabled: !_isShiftingTimeline,
                            keyboardType: const TextInputType.numberWithOptions(
                              signed: true,
                              decimal: true,
                            ),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              filled: true,
                              fillColor: _recessedBg,
                              hintText: 'Số giây tùy chỉnh (-1 hoặc 0,5)',
                              hintStyle: const TextStyle(
                                color: _mutedText,
                                fontSize: 12,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: const BorderSide(
                                  color: Colors.white12,
                                ),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: const BorderSide(
                                  color: Colors.white12,
                                ),
                              ),
                            ),
                            onSubmitted: (_) => _applyCustomTimelineShift(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton(
                          onPressed: _isShiftingTimeline
                              ? null
                              : _applyCustomTimelineShift,
                          style: FilledButton.styleFrom(
                            backgroundColor: _mintAccent,
                            foregroundColor: _darkOnMint,
                          ),
                          child: const Text(
                            'Áp dụng',
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildModePill(String mode, String label) {
    final selected = _settings.subtitleMode == mode;
    return GestureDetector(
      onTap: () {
        _settings.subtitleMode = mode;
        _notify();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? _mintAccent.withValues(alpha: 0.14) : _recessedBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? _mintAccent : Colors.white.withValues(alpha: 0.08),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? _mintAccent : Colors.white70,
            fontSize: 12.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildTimelineButton(String label, int offsetMs) {
    return GestureDetector(
      onTap: _isShiftingTimeline ? null : () => _shiftTimeline(offsetMs),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: _recessedBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: offsetMs < 0 ? const Color(0xFF66B2FF) : _mintAccent,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}
