import 'package:flutter/material.dart';

typedef VoiceToneChangedCallback = void Function({
  required double pitch,
  required double warmth,
  required double brightness,
});

/// Custom white-centered slider thumb with colored outer ring matching dark cinema UI.
class _RingedSliderThumbShape extends SliderComponentShape {
  final Color ringColor;
  final double radius;

  const _RingedSliderThumbShape({
    required this.ringColor,
    this.radius = 9.0,
  });

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      Size.fromRadius(radius);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final canvas = context.canvas;
    final shadowPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.35)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3);
    canvas.drawCircle(center.translate(0, 1), radius, shadowPaint);

    final ringPaint = Paint()
      ..color = ringColor
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, radius, ringPaint);

    final innerPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, (radius - 2.6).clamp(2.0, radius), innerPaint);
  }
}

class DualVolumeSheet extends StatefulWidget {
  final double originalVolume;
  final double aiVolume;
  final ValueChanged<double> onOriginalVolumeChanged;
  final ValueChanged<double> onAiVolumeChanged;
  final double? voicePitch;
  final double? voiceWarmth;
  final double? voiceBrightness;
  final VoiceToneChangedCallback? onVoiceToneChanged;
  final int? ttsSyncOffsetMs;
  final Future<void> Function(int offsetMs)? onTtsSyncOffsetChanged;

  const DualVolumeSheet({
    super.key,
    required this.originalVolume,
    required this.aiVolume,
    required this.onOriginalVolumeChanged,
    required this.onAiVolumeChanged,
    this.voicePitch,
    this.voiceWarmth,
    this.voiceBrightness,
    this.onVoiceToneChanged,
    this.ttsSyncOffsetMs,
    this.onTtsSyncOffsetChanged,
  });

  @override
  State<DualVolumeSheet> createState() => _DualVolumeSheetState();
}

class _DualVolumeSheetState extends State<DualVolumeSheet> {
  static const int _minSyncOffsetMs = -5000;
  static const int _maxSyncOffsetMs = 5000;

  static const Color _sheetBg = Color(0xFF171921);
  static const Color _cardBg = Color(0xFF20232E);
  static const Color _recessedBg = Color(0xFF151720);
  static const Color _activeSegmentBg = Color(0xFF2B3040);
  static const Color _btnBg = Color(0xFF272B3A);
  static const Color _mintAccent = Color(0xFF46DA98);
  static const Color _blueAccent = Color(0xFF66B2FF);
  static const Color _mutedText = Color(0xFF8E95A9);
  static const Color _labelText = Color(0xFF9EA5B8);
  static const Color _inactiveTrack = Color(0xFF323646);

  static const List<({String label, double pitch, double warmth, double brightness})>
      _voicePresets = [
    (label: 'Mặc định', pitch: 1.0, warmth: 0.0, brightness: 0.0),
    (label: 'Bớt the thé', pitch: 0.94, warmth: 0.45, brightness: -0.45),
    (label: 'Trầm ấm', pitch: 0.88, warmth: 0.65, brightness: -0.25),
    (label: 'Trong rõ', pitch: 1.04, warmth: -0.10, brightness: 0.40),
  ];

  static const List<({String label, int stepMs})> _syncSteps = [
    (label: '0,1s', stepMs: 100),
    (label: '0,5s', stepMs: 500),
    (label: '1s', stepMs: 1000),
  ];

  final TextEditingController _syncOffsetController = TextEditingController();
  late double _originalVolume;
  late double _aiVolume;
  double _lastNonZeroOriginalVolume = 0.68;
  double _lastNonZeroAiVolume = 1.0;

  late double _voicePitch;
  late double _voiceWarmth;
  late double _voiceBrightness;

  late int _ttsSyncOffsetMs;
  int _syncStepMs = 100;
  bool _showCustomSyncInput = false;
  int? _queuedSyncOffsetMs;
  bool _isSyncLoopRunning = false;

  @override
  void initState() {
    super.initState();
    _originalVolume = widget.originalVolume.clamp(0.0, 1.0);
    _aiVolume = widget.aiVolume.clamp(0.0, 1.0);
    if (_originalVolume > 0.01) {
      _lastNonZeroOriginalVolume = _originalVolume;
    }
    if (_aiVolume > 0.01) {
      _lastNonZeroAiVolume = _aiVolume;
    }
    _voicePitch = (widget.voicePitch ?? 1.0).clamp(0.75, 1.25);
    _voiceWarmth = (widget.voiceWarmth ?? 0.0).clamp(-1.0, 1.0);
    _voiceBrightness = (widget.voiceBrightness ?? 0.0).clamp(-1.0, 1.0);
    _ttsSyncOffsetMs = (widget.ttsSyncOffsetMs ?? 0).clamp(
      _minSyncOffsetMs,
      _maxSyncOffsetMs,
    );
  }

  @override
  void dispose() {
    _syncOffsetController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant DualVolumeSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.originalVolume != widget.originalVolume) {
      _originalVolume = widget.originalVolume.clamp(0.0, 1.0);
      if (_originalVolume > 0.01) {
        _lastNonZeroOriginalVolume = _originalVolume;
      }
    }
    if (oldWidget.aiVolume != widget.aiVolume) {
      _aiVolume = widget.aiVolume.clamp(0.0, 1.0);
      if (_aiVolume > 0.01) {
        _lastNonZeroAiVolume = _aiVolume;
      }
    }
    if (oldWidget.voicePitch != widget.voicePitch && widget.voicePitch != null) {
      _voicePitch = widget.voicePitch!.clamp(0.75, 1.25);
    }
    if (oldWidget.voiceWarmth != widget.voiceWarmth &&
        widget.voiceWarmth != null) {
      _voiceWarmth = widget.voiceWarmth!.clamp(-1.0, 1.0);
    }
    if (oldWidget.voiceBrightness != widget.voiceBrightness &&
        widget.voiceBrightness != null) {
      _voiceBrightness = widget.voiceBrightness!.clamp(-1.0, 1.0);
    }
    if (oldWidget.ttsSyncOffsetMs != widget.ttsSyncOffsetMs &&
        widget.ttsSyncOffsetMs != null &&
        !_isSyncLoopRunning &&
        _queuedSyncOffsetMs == null) {
      _ttsSyncOffsetMs = widget.ttsSyncOffsetMs!.clamp(
        _minSyncOffsetMs,
        _maxSyncOffsetMs,
      );
    }
  }

  void _updateOriginalVolume(double val) {
    final clamped = val.clamp(0.0, 1.0);
    setState(() {
      _originalVolume = clamped;
      if (clamped > 0.01) {
        _lastNonZeroOriginalVolume = clamped;
      }
    });
    widget.onOriginalVolumeChanged(clamped);
  }

  void _updateAiVolume(double val) {
    final clamped = val.clamp(0.0, 1.0);
    setState(() {
      _aiVolume = clamped;
      if (clamped > 0.01) {
        _lastNonZeroAiVolume = clamped;
      }
    });
    widget.onAiVolumeChanged(clamped);
  }

  void _toggleOriginalMute() {
    _updateOriginalVolume(
      _originalVolume > 0.005 ? 0.0 : _lastNonZeroOriginalVolume,
    );
  }

  void _toggleAiMute() {
    _updateAiVolume(_aiVolume > 0.005 ? 0.0 : _lastNonZeroAiVolume);
  }

  void _updateVoiceTone({
    double? pitch,
    double? warmth,
    double? brightness,
  }) {
    setState(() {
      if (pitch != null) _voicePitch = pitch.clamp(0.75, 1.25);
      if (warmth != null) _voiceWarmth = warmth.clamp(-1.0, 1.0);
      if (brightness != null) _voiceBrightness = brightness.clamp(-1.0, 1.0);
    });
    widget.onVoiceToneChanged?.call(
      pitch: _voicePitch,
      warmth: _voiceWarmth,
      brightness: _voiceBrightness,
    );
  }

  String _formatSignedPct(double v) {
    final pct = (v * 100).round();
    if (pct > 0) return '+$pct%';
    return '$pct%';
  }

  String _formatFixedSeconds(int absMs) {
    final seconds = absMs / 1000.0;
    if (absMs % 100 == 0) {
      return seconds.toStringAsFixed(1);
    }
    return seconds
        .toStringAsFixed(2)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  String _formatSyncOffsetDisplay(int offsetMs) {
    if (offsetMs == 0) return '0.0s';
    if (offsetMs > 0) return '+${_formatFixedSeconds(offsetMs)}s';
    return '-${_formatFixedSeconds(offsetMs.abs())}s';
  }

  String _syncOffsetSubtitle(int offsetMs) {
    if (offsetMs == 0) return 'Khớp đúng phụ đề';
    if (offsetMs > 0) return 'Đọc muộn hơn phụ đề';
    return 'Đọc sớm hơn phụ đề';
  }

  Future<void> _applySyncOffsetMs(int targetOffsetMs) async {
    final clamped = targetOffsetMs.clamp(_minSyncOffsetMs, _maxSyncOffsetMs);
    setState(() {
      _ttsSyncOffsetMs = clamped;
    });
    final callback = widget.onTtsSyncOffsetChanged;
    if (callback == null) return;

    _queuedSyncOffsetMs = clamped;
    if (_isSyncLoopRunning) return;
    _isSyncLoopRunning = true;
    try {
      while (_queuedSyncOffsetMs != null) {
        final next = _queuedSyncOffsetMs!;
        _queuedSyncOffsetMs = null;
        await callback(next);
      }
    } finally {
      _isSyncLoopRunning = false;
    }
  }

  Future<void> _applyCustomSyncOffset() async {
    FocusScope.of(context).unfocus();
    final raw = _syncOffsetController.text
        .trim()
        .replaceAll(RegExp(r'[sS]|giây|giay', caseSensitive: false), '')
        .trim()
        .replaceAll(',', '.');
    final seconds = double.tryParse(raw);
    if (seconds == null || !seconds.isFinite) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Nhập số giây hợp lệ. Ví dụ: 1.1 hoặc -0,3.'),
        ),
      );
      return;
    }
    setState(() => _showCustomSyncInput = false);
    await _applySyncOffsetMs((seconds * 1000).round());
  }

  SliderThemeData _buildSliderTheme(BuildContext context, Color accentColor) {
    return SliderTheme.of(context).copyWith(
      trackHeight: 4.5,
      activeTrackColor: accentColor,
      inactiveTrackColor: _inactiveTrack,
      overlayColor: accentColor.withValues(alpha: 0.16),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
      thumbShape: _RingedSliderThumbShape(ringColor: accentColor, radius: 9.0),
      trackShape: const RoundedRectSliderTrackShape(),
    );
  }

  Widget _buildSingleLineSliderRow({
    required BuildContext context,
    required String label,
    required String valueText,
    required double value,
    required double min,
    required double max,
    required Color accentColor,
    required ValueChanged<double> onChanged,
    VoidCallback? onLabelTap,
    Key? labelTapKey,
  }) {
    final labelWidget = SizedBox(
      width: 78,
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: _labelText,
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
    final valueWidget = SizedBox(
      width: 50,
      child: Text(
        valueText,
        textAlign: TextAlign.right,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
    );

    return SizedBox(
      height: 38,
      child: Row(
        children: [
          if (onLabelTap != null)
            GestureDetector(
              key: labelTapKey,
              behavior: HitTestBehavior.opaque,
              onTap: onLabelTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: labelWidget,
              ),
            )
          else
            labelWidget,
          Expanded(
            child: SliderTheme(
              data: _buildSliderTheme(context, accentColor),
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                onChanged: onChanged,
              ),
            ),
          ),
          if (onLabelTap != null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onLabelTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: valueWidget,
              ),
            )
          else
            valueWidget,
        ],
      ),
    );
  }

  Widget _buildVolumeCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.04)),
      ),
      child: Column(
        children: [
          _buildSingleLineSliderRow(
            context: context,
            label: 'Video gốc',
            valueText: '${(_originalVolume * 100).round()}%',
            value: _originalVolume,
            min: 0.0,
            max: 1.0,
            accentColor: _blueAccent,
            onChanged: _updateOriginalVolume,
            onLabelTap: _toggleOriginalMute,
            labelTapKey: const Key('orig_vol_mute_toggle'),
          ),
          const SizedBox(height: 4),
          _buildSingleLineSliderRow(
            context: context,
            label: 'Giọng AI',
            valueText: '${(_aiVolume * 100).round()}%',
            value: _aiVolume,
            min: 0.0,
            max: 1.0,
            accentColor: _mintAccent,
            onChanged: _updateAiVolume,
            onLabelTap: _toggleAiMute,
            labelTapKey: const Key('ai_vol_mute_toggle'),
          ),
        ],
      ),
    );
  }

  Widget _buildVoiceTuningCard(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.04)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Chất giọng AI',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _updateVoiceTone(
                  pitch: 1.0,
                  warmth: 0.0,
                  brightness: 0.0,
                ),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                  child: Text(
                    'Đặt lại',
                    style: TextStyle(
                      color: _mutedText,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: _recessedBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: _voicePresets.map((preset) {
                final selected =
                    (_voicePitch - preset.pitch).abs() < 0.015 &&
                    (_voiceWarmth - preset.warmth).abs() < 0.03 &&
                    (_voiceBrightness - preset.brightness).abs() < 0.03;
                return Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _updateVoiceTone(
                      pitch: preset.pitch,
                      warmth: preset.warmth,
                      brightness: preset.brightness,
                    ),
                    child: Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: selected ? _activeSegmentBg : Colors.transparent,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          preset.label,
                          maxLines: 1,
                          style: TextStyle(
                            color: selected ? _mintAccent : _mutedText,
                            fontSize: 12.5,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 10),
          _buildSingleLineSliderRow(
            context: context,
            label: 'Cao độ',
            valueText: '${_voicePitch.toStringAsFixed(2)}x',
            value: _voicePitch,
            min: 0.75,
            max: 1.25,
            accentColor: _mintAccent,
            onChanged: (v) => _updateVoiceTone(pitch: v),
          ),
          const SizedBox(height: 2),
          _buildSingleLineSliderRow(
            context: context,
            label: 'Độ ấm',
            valueText: _formatSignedPct(_voiceWarmth),
            value: _voiceWarmth,
            min: -1.0,
            max: 1.0,
            accentColor: _mintAccent,
            onChanged: (v) => _updateVoiceTone(warmth: v),
          ),
          const SizedBox(height: 2),
          _buildSingleLineSliderRow(
            context: context,
            label: 'Độ sáng',
            valueText: _formatSignedPct(_voiceBrightness),
            value: _voiceBrightness,
            min: -1.0,
            max: 1.0,
            accentColor: _mintAccent,
            onChanged: (v) => _updateVoiceTone(brightness: v),
          ),
        ],
      ),
    );
  }

  Widget _buildSyncOffsetCard(BuildContext context) {
    final valueColor = _ttsSyncOffsetMs == 0
        ? Colors.white
        : (_ttsSyncOffsetMs > 0 ? _mintAccent : _blueAccent);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.04)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Đồng bộ giọng đọc',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _ttsSyncOffsetMs == 0
                    ? null
                    : () {
                        _syncOffsetController.clear();
                        setState(() => _showCustomSyncInput = false);
                        _applySyncOffsetMs(0);
                      },
                child: Opacity(
                  opacity: _ttsSyncOffsetMs == 0 ? 0.45 : 1.0,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    child: Text(
                      'Về 0s',
                      style: TextStyle(
                        color: _mutedText,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Main large stepper [ - ]   0.0s / Khớp đúng phụ đề   [ + ]
          Row(
            children: [
              _buildSyncAdjustButton(
                key: const Key('tts_sync_decrement'),
                icon: Icons.remove_rounded,
                enabled: _ttsSyncOffsetMs > _minSyncOffsetMs,
                onTap: () => _applySyncOffsetMs(_ttsSyncOffsetMs - _syncStepMs),
              ),
              Expanded(
                child: GestureDetector(
                  key: const Key('tts_sync_readout'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    setState(() {
                      _showCustomSyncInput = !_showCustomSyncInput;
                      if (_showCustomSyncInput) {
                        _syncOffsetController.text =
                            (_ttsSyncOffsetMs / 1000.0).toStringAsFixed(1);
                      }
                    });
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _formatSyncOffsetDisplay(_ttsSyncOffsetMs),
                          style: TextStyle(
                            color: valueColor,
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _syncOffsetSubtitle(_ttsSyncOffsetMs),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: _mutedText,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              _buildSyncAdjustButton(
                key: const Key('tts_sync_increment'),
                icon: Icons.add_rounded,
                enabled: _ttsSyncOffsetMs < _maxSyncOffsetMs,
                onTap: () => _applySyncOffsetMs(_ttsSyncOffsetMs + _syncStepMs),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Step selector: Bước  [ 0,1s | 0,5s | 1s ]
          Row(
            children: [
              const Text(
                'Bước chỉnh',
                style: TextStyle(
                  color: _mutedText,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: _recessedBg,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: _syncSteps.map((step) {
                      final selected = _syncStepMs == step.stepMs;
                      return Expanded(
                        child: GestureDetector(
                          key: Key('tts_sync_step_${step.stepMs}'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => setState(() => _syncStepMs = step.stepMs),
                          child: Container(
                            height: 28,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: selected
                                  ? _activeSegmentBg
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              step.label,
                              style: TextStyle(
                                color: selected ? _mintAccent : _mutedText,
                                fontSize: 12,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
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

          if (_showCustomSyncInput) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _syncOffsetController,
                    keyboardType: const TextInputType.numberWithOptions(
                      signed: true,
                      decimal: true,
                    ),
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: _recessedBg,
                      hintText: 'Nhập giây cố định (vd: 1.1 hoặc -0,3)',
                      hintStyle: const TextStyle(
                        color: _mutedText,
                        fontSize: 12,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: Colors.white12),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: Colors.white12),
                      ),
                    ),
                    onSubmitted: (_) => _applyCustomSyncOffset(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _applyCustomSyncOffset,
                  style: FilledButton.styleFrom(
                    backgroundColor: _mintAccent,
                    foregroundColor: const Color(0xFF0D1117),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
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
    );
  }

  Widget _buildSyncAdjustButton({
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
          width: 52,
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _btnBg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: Colors.white, size: 20),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final isLandscape = media.orientation == Orientation.landscape;
    final maxHeight = media.size.height * 0.90;
    final bottomInset = media.viewInsets.bottom;
    final hasVoiceTone = widget.onVoiceToneChanged != null;
    final hasSyncOffset = widget.onTtsSyncOffsetChanged != null;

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
              constraints: BoxConstraints(maxWidth: isLandscape ? 760 : 520),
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
                          'Âm thanh',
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

                  _buildVolumeCard(context),

                  if (isLandscape && hasVoiceTone && hasSyncOffset) ...[
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: _buildVoiceTuningCard(context)),
                        const SizedBox(width: 12),
                        Expanded(child: _buildSyncOffsetCard(context)),
                      ],
                    ),
                  ] else ...[
                    if (hasVoiceTone) ...[
                      const SizedBox(height: 12),
                      _buildVoiceTuningCard(context),
                    ],
                    if (hasSyncOffset) ...[
                      const SizedBox(height: 12),
                      _buildSyncOffsetCard(context),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
