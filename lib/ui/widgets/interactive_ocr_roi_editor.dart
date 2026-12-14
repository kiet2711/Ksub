import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/ocr/hongguo_ocr_service.dart';
import '../theme/app_theme.dart';

enum _RoiDragHandle {
  none,
  move,
  topLeft,
  topRight,
  bottomLeft,
  bottomRight,
  top,
  bottom,
  left,
  right,
}

/// Lớp phủ kéo & co giãn vùng quét OCR bằng tay (touch-friendly corners/edges + drag-to-move).
class InteractiveOcrRoiOverlay extends StatefulWidget {
  final OcrRoiRect roi;
  final ValueChanged<OcrRoiRect> onChanged;
  final ValueChanged<OcrRoiRect>? onChangeEnd;
  final Color accentColor;

  const InteractiveOcrRoiOverlay({
    super.key,
    required this.roi,
    required this.onChanged,
    this.onChangeEnd,
    this.accentColor = const Color(0xFFFF6A00),
  });

  @override
  State<InteractiveOcrRoiOverlay> createState() =>
      _InteractiveOcrRoiOverlayState();
}

class _InteractiveOcrRoiOverlayState extends State<InteractiveOcrRoiOverlay> {
  _RoiDragHandle _activeHandle = _RoiDragHandle.none;
  Offset _dragStartPos = Offset.zero;
  OcrRoiRect _dragStartRoi = OcrRoiRect.shortDramaBottom;

  _RoiDragHandle _hitTest(Offset pos, Size size) {
    final rect = Rect.fromLTWH(
      widget.roi.x * size.width,
      widget.roi.y * size.height,
      widget.roi.width * size.width,
      widget.roi.height * size.height,
    );

    const cornerHit = 32.0;
    const edgeHit = 24.0;

    if ((pos - rect.topLeft).distance <= cornerHit) {
      return _RoiDragHandle.topLeft;
    }
    if ((pos - rect.topRight).distance <= cornerHit) {
      return _RoiDragHandle.topRight;
    }
    if ((pos - rect.bottomLeft).distance <= cornerHit) {
      return _RoiDragHandle.bottomLeft;
    }
    if ((pos - rect.bottomRight).distance <= cornerHit) {
      return _RoiDragHandle.bottomRight;
    }

    final inHorizBand =
        pos.dx >= rect.left - cornerHit && pos.dx <= rect.right + cornerHit;
    final inVertBand =
        pos.dy >= rect.top - cornerHit && pos.dy <= rect.bottom + cornerHit;

    if (inHorizBand && (pos.dy - rect.top).abs() <= edgeHit) {
      return _RoiDragHandle.top;
    }
    if (inHorizBand && (pos.dy - rect.bottom).abs() <= edgeHit) {
      return _RoiDragHandle.bottom;
    }
    if (inVertBand && (pos.dx - rect.left).abs() <= edgeHit) {
      return _RoiDragHandle.left;
    }
    if (inVertBand && (pos.dx - rect.right).abs() <= edgeHit) {
      return _RoiDragHandle.right;
    }

    if (rect.inflate(10).contains(pos)) {
      return _RoiDragHandle.move;
    }
    return _RoiDragHandle.none;
  }

  void _onPanStart(DragStartDetails details, Size size) {
    final handle = _hitTest(details.localPosition, size);
    if (handle == _RoiDragHandle.none) return;
    HapticFeedback.selectionClick();
    setState(() {
      _activeHandle = handle;
      _dragStartPos = details.localPosition;
      _dragStartRoi = widget.roi;
    });
  }

  void _onPanUpdate(DragUpdateDetails details, Size size) {
    if (_activeHandle == _RoiDragHandle.none ||
        size.width <= 0 ||
        size.height <= 0) {
      return;
    }

    final dx = (details.localPosition.dx - _dragStartPos.dx) / size.width;
    final dy = (details.localPosition.dy - _dragStartPos.dy) / size.height;

    final startL = _dragStartRoi.x;
    final startT = _dragStartRoi.y;
    final startR = _dragStartRoi.x + _dragStartRoi.width;
    final startB = _dragStartRoi.y + _dragStartRoi.height;
    const minW = OcrRoiRect.minWidth;
    const minH = OcrRoiRect.minHeight;

    var left = startL;
    var top = startT;
    var right = startR;
    var bottom = startB;

    switch (_activeHandle) {
      case _RoiDragHandle.move:
        final nx = (startL + dx).clamp(0.0, 1.0 - _dragStartRoi.width);
        final ny = (startT + dy).clamp(0.0, 1.0 - _dragStartRoi.height);
        widget.onChanged(
          OcrRoiRect.clamped(nx, ny, _dragStartRoi.width, _dragStartRoi.height),
        );
        return;

      case _RoiDragHandle.topLeft:
        left = (startL + dx).clamp(0.0, startR - minW);
        top = (startT + dy).clamp(0.0, startB - minH);
      case _RoiDragHandle.topRight:
        right = (startR + dx).clamp(startL + minW, 1.0);
        top = (startT + dy).clamp(0.0, startB - minH);
      case _RoiDragHandle.bottomLeft:
        left = (startL + dx).clamp(0.0, startR - minW);
        bottom = (startB + dy).clamp(startT + minH, 1.0);
      case _RoiDragHandle.bottomRight:
        right = (startR + dx).clamp(startL + minW, 1.0);
        bottom = (startB + dy).clamp(startT + minH, 1.0);
      case _RoiDragHandle.top:
        top = (startT + dy).clamp(0.0, startB - minH);
      case _RoiDragHandle.bottom:
        bottom = (startB + dy).clamp(startT + minH, 1.0);
      case _RoiDragHandle.left:
        left = (startL + dx).clamp(0.0, startR - minW);
      case _RoiDragHandle.right:
        right = (startR + dx).clamp(startL + minW, 1.0);
      case _RoiDragHandle.none:
        return;
    }

    widget.onChanged(
      OcrRoiRect.clamped(left, top, right - left, bottom - top),
    );
  }

  void _onPanEnd(DragEndDetails details) {
    if (_activeHandle == _RoiDragHandle.none) return;
    setState(() => _activeHandle = _RoiDragHandle.none);
    widget.onChangeEnd?.call(widget.roi);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) => _onPanStart(d, size),
          onPanUpdate: (d) => _onPanUpdate(d, size),
          onPanEnd: _onPanEnd,
          onPanCancel: () {
            setState(() => _activeHandle = _RoiDragHandle.none);
            widget.onChangeEnd?.call(widget.roi);
          },
          child: CustomPaint(
            size: size,
            painter: _RoiOverlayPainter(
              roi: widget.roi,
              accentColor: widget.accentColor,
              isDragging: _activeHandle != _RoiDragHandle.none,
            ),
          ),
        );
      },
    );
  }
}

class _RoiOverlayPainter extends CustomPainter {
  final OcrRoiRect roi;
  final Color accentColor;
  final bool isDragging;

  const _RoiOverlayPainter({
    required this.roi,
    required this.accentColor,
    required this.isDragging,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(
      roi.x * size.width,
      roi.y * size.height,
      roi.width * size.width,
      roi.height * size.height,
    );

    // 1. Vùng tối mờ bên ngoài khung ROI
    final scrimPath = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(RRect.fromRectAndRadius(rect, const Radius.circular(6)));
    canvas.drawPath(
      scrimPath,
      Paint()..color = Colors.black.withValues(alpha: 0.54),
    );

    // 2. Đường viền vùng quét chính
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(6)),
      Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = isDragging ? 2.4 : 1.8,
    );

    // 3. Đường căn giữa giúp đặt đúng dòng chữ
    final midY = rect.center.dy;
    canvas.drawLine(
      Offset(rect.left + 8, midY),
      Offset(rect.right - 8, midY),
      Paint()
        ..color = accentColor.withValues(alpha: 0.28)
        ..strokeWidth = 0.8,
    );

    // 4. 4 góc L-bracket rõ nét để kéo chéo
    final handlePaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round;

    const cornerLen = 14.0;
    // Top-left
    canvas.drawLine(
      rect.topLeft,
      rect.topLeft + const Offset(cornerLen, 0),
      handlePaint,
    );
    canvas.drawLine(
      rect.topLeft,
      rect.topLeft + const Offset(0, cornerLen),
      handlePaint,
    );
    // Top-right
    canvas.drawLine(
      rect.topRight,
      rect.topRight + const Offset(-cornerLen, 0),
      handlePaint,
    );
    canvas.drawLine(
      rect.topRight,
      rect.topRight + const Offset(0, cornerLen),
      handlePaint,
    );
    // Bottom-left
    canvas.drawLine(
      rect.bottomLeft,
      rect.bottomLeft + const Offset(cornerLen, 0),
      handlePaint,
    );
    canvas.drawLine(
      rect.bottomLeft,
      rect.bottomLeft + const Offset(0, -cornerLen),
      handlePaint,
    );
    // Bottom-right
    canvas.drawLine(
      rect.bottomRight,
      rect.bottomRight + const Offset(-cornerLen, 0),
      handlePaint,
    );
    canvas.drawLine(
      rect.bottomRight,
      rect.bottomRight + const Offset(0, -cornerLen),
      handlePaint,
    );

    // 5. Thanh nắm ở 4 cạnh giúp kéo dọc/ngang cực dễ
    final pillPaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 3.6
      ..strokeCap = StrokeCap.round;

    const pillHalf = 12.0;
    if (rect.width >= 48) {
      canvas.drawLine(
        Offset(rect.center.dx - pillHalf, rect.top),
        Offset(rect.center.dx + pillHalf, rect.top),
        pillPaint,
      );
      canvas.drawLine(
        Offset(rect.center.dx - pillHalf, rect.bottom),
        Offset(rect.center.dx + pillHalf, rect.bottom),
        pillPaint,
      );
    }
    if (rect.height >= 40) {
      final vHalf = (rect.height * 0.22).clamp(6.0, 12.0);
      canvas.drawLine(
        Offset(rect.left, rect.center.dy - vHalf),
        Offset(rect.left, rect.center.dy + vHalf),
        pillPaint,
      );
      canvas.drawLine(
        Offset(rect.right, rect.center.dy - vHalf),
        Offset(rect.right, rect.center.dy + vHalf),
        pillPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RoiOverlayPainter oldDelegate) {
    return oldDelegate.roi != roi ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.isDragging != isDragging;
  }
}

/// Thẻ chỉnh vùng quét OCR bằng tay: kéo khung, kéo góc/cạnh, chọn nhanh preset hoặc thử trên video mẫu.
class InteractiveOcrRoiCard extends StatefulWidget {
  final OcrRoiRect roi;
  final ValueChanged<OcrRoiRect> onChanged;
  final String? initialSampleVideoPath;
  final int initialSampleTimeMs;
  final double previewWidth;
  final Color? accentColor;

  const InteractiveOcrRoiCard({
    super.key,
    required this.roi,
    required this.onChanged,
    this.initialSampleVideoPath,
    this.initialSampleTimeMs = 3000,
    this.previewWidth = 195,
    this.accentColor,
  });

  static Future<OcrRoiRect?> showSheet(
    BuildContext context, {
    required OcrRoiRect initialRoi,
    String? sampleVideoPath,
    int sampleTimeMs = 3000,
    Color accentColor = const Color(0xFFFF4D2D),
  }) async {
    var current = initialRoi;
    return showModalBottomSheet<OcrRoiRect>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        final palette = AppThemePalette.of(ctx);
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return Container(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.90,
              ),
              padding: EdgeInsets.fromLTRB(
                18,
                12,
                18,
                18 + MediaQuery.of(ctx).viewInsets.bottom,
              ),
              decoration: palette.sheetDecorationFor(AppTabId.hongguo),
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 42,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: palette.textMuted.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    Row(
                      children: [
                        Icon(
                          Icons.crop_free_rounded,
                          color: accentColor,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Chỉnh vùng quét OCR bằng tay',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => Navigator.of(ctx).pop(current),
                          child: Text(
                            'Xong',
                            style: TextStyle(
                              color: accentColor,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Flexible(
                      child: SingleChildScrollView(
                        child: InteractiveOcrRoiCard(
                          roi: current,
                          initialSampleVideoPath: sampleVideoPath,
                          initialSampleTimeMs: sampleTimeMs,
                          previewWidth: 225,
                          accentColor: accentColor,
                          onChanged: (next) {
                            setSheetState(() => current = next);
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  State<InteractiveOcrRoiCard> createState() => _InteractiveOcrRoiCardState();
}

class _InteractiveOcrRoiCardState extends State<InteractiveOcrRoiCard> {
  String? _videoPath;
  OcrFramePreview? _preview;
  bool _loadingFrame = false;
  String? _frameError;
  int _selectedTimeMs = 3000;

  @override
  void initState() {
    super.initState();
    _selectedTimeMs = widget.initialSampleTimeMs;
    if (widget.initialSampleVideoPath != null &&
        widget.initialSampleVideoPath!.isNotEmpty) {
      _videoPath = widget.initialSampleVideoPath;
      _loadFrame(_selectedTimeMs);
    }
  }

  Future<void> _pickSampleVideo() async {
    try {
      final result = await FilePicker.pickFiles(type: FileType.video);
      final path = result.isNotEmpty ? result.first.path : null;
      if (path == null || path.isEmpty) return;
      if (!mounted) return;
      setState(() {
        _videoPath = path;
        _frameError = null;
      });
      await _loadFrame(3000);
    } catch (e) {
      if (!mounted) return;
      setState(() => _frameError = 'Không chọn được video: $e');
    }
  }

  Future<void> _loadFrame(int timeMs) async {
    final path = _videoPath;
    if (path == null || path.isEmpty || !Platform.isIOS) return;
    if (!File(path).existsSync()) return;

    setState(() {
      _loadingFrame = true;
      _frameError = null;
    });
    try {
      final preview = await HongguoOcrService.instance.extractFrame(
        videoPath: path,
        timeMs: timeMs,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _selectedTimeMs = preview.timeMs;
        _loadingFrame = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingFrame = false;
        _frameError = 'Không lấy được khung hình: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final accent =
        widget.accentColor ?? palette.accentFor(AppTabId.hongguo);
    final aspect = (_preview != null &&
            _preview!.width > 0 &&
            _preview!.height > 0)
        ? (_preview!.width / _preview!.height).clamp(0.45, 2.2)
        : (9 / 16);

    final presets = <({String label, OcrRoiRect rect})>[
      (label: 'Short Drama dưới', rect: OcrRoiRect.shortDramaBottom),
      (label: 'Sát đáy', rect: OcrRoiRect.nearBottom),
      (label: 'Giữa', rect: OcrRoiRect.middle),
      (label: 'Toàn hình', rect: OcrRoiRect.fullFrame),
    ];

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.touch_app_rounded, color: accent, size: 16),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Kéo bên trong để di chuyển • Kéo góc/cạnh để đổi kích thước',
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                onPressed: () {
                  HapticFeedback.selectionClick();
                  widget.onChanged(OcrRoiRect.shortDramaBottom);
                },
                child: Text(
                  'Mặc định',
                  style: TextStyle(
                    color: palette.readableAccent(accent),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Center(
            child: SizedBox(
              width: widget.previewWidth,
              child: AspectRatio(
                aspectRatio: aspect,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (_preview != null)
                        Image.memory(
                          _preview!.jpegBytes,
                          fit: BoxFit.fill,
                          gaplessPlayback: true,
                        )
                      else
                        _buildDramaMockBackdrop(),
                      InteractiveOcrRoiOverlay(
                        roi: widget.roi,
                        accentColor: accent,
                        onChanged: widget.onChanged,
                      ),
                      if (_loadingFrame)
                        const ColoredBox(
                          color: Colors.black38,
                          child: Center(
                            child: SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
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
          if (_preview != null && _preview!.durationMs > 500) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Text(
                  '${(_selectedTimeMs / 1000.0).toStringAsFixed(1)}s',
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: _selectedTimeMs
                        .clamp(0, _preview!.durationMs)
                        .toDouble(),
                    min: 0,
                    max: _preview!.durationMs.toDouble(),
                    activeColor: accent,
                    onChanged: (v) {
                      setState(() => _selectedTimeMs = v.round());
                    },
                    onChangeEnd: (v) => _loadFrame(v.round()),
                  ),
                ),
              ],
            ),
          ],
          if (_frameError != null) ...[
            const SizedBox(height: 4),
            Text(
              _frameError!,
              style: const TextStyle(color: Colors.orange, fontSize: 11),
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: palette.border),
            ),
            child: Text(
              widget.roi.describePercent(),
              textAlign: TextAlign.center,
              style: TextStyle(
                color: palette.textPrimary,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: presets.map((preset) {
              final selected = widget.roi == preset.rect;
              return ChoiceChip(
                label: Text(
                  preset.label,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected
                        ? palette.readableAccent(accent)
                        : palette.textPrimary,
                  ),
                ),
                selected: selected,
                selectedColor: accent.withValues(alpha: 0.16),
                backgroundColor: palette.surface,
                side: BorderSide(color: selected ? accent : palette.border),
                visualDensity: VisualDensity.compact,
                onSelected: (_) {
                  HapticFeedback.selectionClick();
                  widget.onChanged(preset.rect);
                },
              );
            }).toList(growable: false),
          ),
          if (Platform.isIOS) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: palette.readableAccent(accent),
                side: BorderSide(color: palette.border),
                visualDensity: VisualDensity.compact,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: _pickSampleVideo,
              icon: const Icon(Icons.video_library_outlined, size: 16),
              label: Text(
                _preview != null
                    ? 'Đổi video mẫu thử khung quét'
                    : 'Thử trên 1 video có sẵn (iPhone)',
                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildDramaMockBackdrop() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF1F2433),
            Color(0xFF141822),
            Color(0xFF0D0F16),
          ],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.movie_filter_rounded,
                  size: 38,
                  color: Colors.white.withValues(alpha: 0.18),
                ),
                const SizedBox(height: 6),
                Text(
                  'Khung 9:16 Hồng Quả',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.32),
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          // Ví dụ vị trí phụ đề cứng chuẩn short drama (khoảng 68% - 82% chiều cao)
          Align(
            alignment: const Alignment(0, 0.48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: const Text(
                  '别怕，有我在\n没人敢动你！',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                    shadows: [
                      Shadow(color: Colors.black, blurRadius: 4),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
