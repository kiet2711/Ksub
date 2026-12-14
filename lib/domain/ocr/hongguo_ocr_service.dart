import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../data/model/subtitle_document.dart';
import '../../data/model/subtitle_item.dart';

class OcrRoiRect {
  static const double minWidth = 0.12;
  static const double minHeight = 0.08;

  final double x;
  final double y;
  final double width;
  final double height;

  const OcrRoiRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  static const OcrRoiRect shortDramaBottom = OcrRoiRect(
    x: 0.05,
    y: 0.62,
    width: 0.90,
    height: 0.24,
  );

  static const OcrRoiRect nearBottom = OcrRoiRect(
    x: 0.04,
    y: 0.72,
    width: 0.92,
    height: 0.22,
  );

  static const OcrRoiRect middle = OcrRoiRect(
    x: 0.05,
    y: 0.42,
    width: 0.90,
    height: 0.24,
  );

  static const OcrRoiRect fullFrame = OcrRoiRect(
    x: 0.0,
    y: 0.0,
    width: 1.0,
    height: 1.0,
  );

  factory OcrRoiRect.clamped(double x, double y, double width, double height) {
    final w = width.clamp(minWidth, 1.0).toDouble();
    final h = height.clamp(minHeight, 1.0).toDouble();
    final cx = x.clamp(0.0, 1.0 - w).toDouble();
    final cy = y.clamp(0.0, 1.0 - h).toDouble();
    return OcrRoiRect(x: cx, y: cy, width: w, height: h);
  }

  factory OcrRoiRect.fromMap(Map<dynamic, dynamic>? map) {
    if (map == null) return shortDramaBottom;
    return OcrRoiRect.clamped(
      (map['x'] as num?)?.toDouble() ?? shortDramaBottom.x,
      (map['y'] as num?)?.toDouble() ?? shortDramaBottom.y,
      (map['width'] as num?)?.toDouble() ?? shortDramaBottom.width,
      (map['height'] as num?)?.toDouble() ?? shortDramaBottom.height,
    );
  }

  double get right => (x + width).clamp(0.0, 1.0).toDouble();
  double get bottom => (y + height).clamp(0.0, 1.0).toDouble();

  Map<String, double> toMap() => <String, double>{
    'x': x,
    'y': y,
    'width': width,
    'height': height,
  };

  String describePercent() =>
      'Ngang ${(x * 100).round()}%–${(right * 100).round()}% • Dọc ${(y * 100).round()}%–${(bottom * 100).round()}%';

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OcrRoiRect &&
        (other.x - x).abs() < 1e-6 &&
        (other.y - y).abs() < 1e-6 &&
        (other.width - width).abs() < 1e-6 &&
        (other.height - height).abs() < 1e-6;
  }

  @override
  int get hashCode => Object.hash(
    x.toStringAsFixed(4),
    y.toStringAsFixed(4),
    width.toStringAsFixed(4),
    height.toStringAsFixed(4),
  );
}

class OcrScanProgress {
  final int currentFrame;
  final int totalFrames;
  final int ocrCalls;
  final int skipped;
  final int elapsedMs;
  final String liveText;
  final String displayName;

  const OcrScanProgress({
    required this.currentFrame,
    required this.totalFrames,
    required this.ocrCalls,
    required this.skipped,
    required this.elapsedMs,
    required this.liveText,
    required this.displayName,
  });

  double get fraction =>
      totalFrames > 0 ? (currentFrame / totalFrames).clamp(0.0, 1.0) : 0.0;

  factory OcrScanProgress.fromMap(Map<dynamic, dynamic> map) {
    return OcrScanProgress(
      currentFrame: (map['currentFrame'] as num?)?.toInt() ?? 0,
      totalFrames: (map['totalFrames'] as num?)?.toInt() ?? 0,
      ocrCalls: (map['ocrCalls'] as num?)?.toInt() ?? 0,
      skipped: (map['skipped'] as num?)?.toInt() ?? 0,
      elapsedMs: (map['elapsedMs'] as num?)?.toInt() ?? 0,
      liveText: map['liveText']?.toString() ?? '',
      displayName: map['displayName']?.toString() ?? '',
    );
  }
}

class OcrFramePreview {
  final int durationMs;
  final int width;
  final int height;
  final double fps;
  final int timeMs;
  final Uint8List jpegBytes;

  const OcrFramePreview({
    required this.durationMs,
    required this.width,
    required this.height,
    required this.fps,
    required this.timeMs,
    required this.jpegBytes,
  });

  factory OcrFramePreview.fromMap(Map<dynamic, dynamic> map) {
    final rawBytes = map['jpegBytes'];
    final bytes = rawBytes is Uint8List
        ? rawBytes
        : Uint8List.fromList((rawBytes as List<dynamic>).cast<int>());
    return OcrFramePreview(
      durationMs: (map['durationMs'] as num?)?.toInt() ?? 0,
      width: (map['width'] as num?)?.toInt() ?? 0,
      height: (map['height'] as num?)?.toInt() ?? 0,
      fps: (map['fps'] as num?)?.toDouble() ?? 30.0,
      timeMs: (map['timeMs'] as num?)?.toInt() ?? 0,
      jpegBytes: bytes,
    );
  }
}

/// Điều phối quét OCR phụ đề cứng trên iOS qua PaddleOCR (`PP-OCRv6 Tiny` / `PP-OCRv4 Mobile`).
class HongguoOcrService {
  static final HongguoOcrService instance = HongguoOcrService();

  final MethodChannel _methodChannel;
  final EventChannel _progressChannel;
  final bool? isIosOverride;

  HongguoOcrService({
    MethodChannel? methodChannel,
    EventChannel? progressChannel,
    this.isIosOverride,
  }) : _methodChannel = methodChannel ?? const MethodChannel('com.ksub.app/ocr'),
       _progressChannel =
           progressChannel ?? const EventChannel('com.ksub.app/ocr_progress');

  bool get _isIos => isIosOverride ?? Platform.isIOS;

  Future<SubtitleDocument> scanVideo({
    required String videoPath,
    required String modelId,
    required String onnxEp,
    required int fps,
    required String languageMode,
    required OcrRoiRect roi,
    bool enableFrameDiff = true,
    double diffThreshold = 2.5,
    bool Function()? isCancelled,
    void Function(OcrScanProgress progress)? onProgress,
  }) async {
    if (!_isIos) {
      throw StateError(
        'Quét OCR phụ đề cứng (PP-OCRv6 Tiny / v4 Mobile) hiện chỉ hỗ trợ trên iOS.',
      );
    }
    if (isCancelled?.call() == true) {
      throw StateError('Đã huỷ tác vụ');
    }

    StreamSubscription<dynamic>? progressSub;
    if (onProgress != null) {
      progressSub = _progressChannel.receiveBroadcastStream().listen((event) {
        if (event is Map) {
          onProgress(OcrScanProgress.fromMap(event));
        }
      }, onError: (_) {});
    }

    try {
      final raw = await _methodChannel.invokeMethod<dynamic>('scanVideo', {
        'videoPath': videoPath,
        'engineId': modelId,
        'onnxEp': onnxEp,
        'fps': fps.clamp(1, 6),
        'languageMode': languageMode,
        'enableFrameDiff': enableFrameDiff,
        'diffThreshold': diffThreshold,
        'roi': roi.toMap(),
      });

      if (isCancelled?.call() == true) {
        throw StateError('Đã huỷ tác vụ');
      }
      if (raw is! Map) {
        throw StateError('Kết quả OCR từ native không hợp lệ.');
      }

      final rawCues = (raw['cues'] as List<dynamic>? ?? const []);
      final items = <SubtitleItem>[];
      for (final entry in rawCues) {
        if (entry is! Map) continue;
        final text = (entry['text']?.toString() ?? '').trim();
        if (text.isEmpty) continue;
        final startMs = (entry['startMs'] as num?)?.toInt() ?? 0;
        final endMs = (entry['endMs'] as num?)?.toInt() ?? (startMs + 500);
        items.add(
          SubtitleItem(
            id: items.length + 1,
            startMs: startMs,
            endMs: endMs > startMs ? endMs : startMs + 500,
            originalText: text,
            translatedText: '',
          ),
        );
      }

      final doc = SubtitleDocument(items);
      doc.reindex();
      return doc;
    } finally {
      await progressSub?.cancel();
    }
  }

  Future<void> cancelScan() async {
    if (!_isIos) return;
    try {
      await _methodChannel.invokeMethod<dynamic>('cancelScan');
    } catch (_) {}
  }

  Future<OcrFramePreview> extractFrame({
    required String videoPath,
    int timeMs = 3000,
  }) async {
    if (!_isIos) {
      throw StateError('Trích xuất khung hình video OCR hiện chỉ hỗ trợ trên iOS.');
    }
    final raw = await _methodChannel.invokeMethod<dynamic>('extractFrame', {
      'videoPath': videoPath,
      'timeMs': timeMs,
    });
    if (raw is! Map) {
      throw StateError('Không thể trích xuất khung hình xem trước.');
    }
    return OcrFramePreview.fromMap(raw);
  }
}
