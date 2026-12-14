import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/domain/ocr/hongguo_ocr_service.dart';
import 'package:ksub/domain/pipeline/subtitling_pipeline.dart';
import 'package:ksub/ui/bilibili/bilibili_settings_sheet.dart';
import 'package:ksub/ui/hongguo/hongguo_settings_sheet.dart';
import 'package:ksub/ui/settings/settings_screen.dart';
import 'package:ksub/ui/theme/app_theme.dart';
import 'package:ksub/ui/widgets/interactive_ocr_roi_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeHongguoOcrService extends HongguoOcrService {
  String? capturedModelId;
  String? capturedOnnxEp;
  int? capturedFps;
  String? capturedLanguage;
  OcrRoiRect? capturedRoi;

  _FakeHongguoOcrService() : super(isIosOverride: true);

  @override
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
    capturedModelId = modelId;
    capturedOnnxEp = onnxEp;
    capturedFps = fps;
    capturedLanguage = languageMode;
    capturedRoi = roi;

    onProgress?.call(
      const OcrScanProgress(
        currentFrame: 5,
        totalFrames: 10,
        ocrCalls: 3,
        skipped: 2,
        elapsedMs: 180,
        liveText: '别怕，有我在！',
        displayName: 'PP-OCRv6 Tiny (XNNPACK)',
      ),
    );

    return SubtitleDocument([
      SubtitleItem(
        id: 1,
        startMs: 500,
        endMs: 2200,
        originalText: '别怕，有我在！',
      ),
    ]);
  }
}

class _FakeGeminiAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode({
        'candidates': [
          {
            'content': {
              'parts': [
                {
                  'text': '{"items":[{"id":1,"translation":"Đừng sợ, có tôi ở đây!"}]}',
                },
              ],
            },
          },
        ],
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ksub_ocr_test_');
    SharedPreferences.setMockInitialValues({});

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async {
          if (call.method == 'readAll') return <String, String>{};
          return '';
        });

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (call) async {
          return tempDir.path;
        });
  });

  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 60));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('Hongguo OCR Settings & Migration', () {
    test('SettingsRepository defaults to v6_tiny, xnnpack, 3 fps, zh-Hans and bottom ROI', () async {
      final s = await SettingsRepository.getInstance();
      await s.prefs.clear();

      expect(s.hongguoSubtitleSourceMode, 'ocr');
      expect(s.hongguoOcrModel, 'paddle_v6_tiny');
      expect(s.hongguoOcrOnnxEp, 'xnnpack');
      expect(s.hongguoOcrFps, 3);
      expect(s.hongguoOcrLanguage, 'zh-Hans');
      expect(s.hongguoOcrSourceLanguageCode, 'zh-CN');
      expect(s.hongguoOcrEnableFrameDiff, isTrue);
      expect(s.hongguoOcrRoi, OcrRoiRect.shortDramaBottom);
      expect(s.shouldUseHongguoOcr('gemini-3.5-flash-lite'), isTrue);
      expect(s.shouldUseHongguoOcr('gemma-4-26b-a4b-it'), isTrue);
      expect(s.shouldUseHongguoOcr('capcut'), isFalse);
    });

    test('SettingsRepository clamps FPS/ROI, keeps CoreML+Fallback & migrates legacy Groq selected_model', () async {
      final s = await SettingsRepository.getInstance();
      await s.prefs.setString('selected_model', 'openai/gpt-oss-120b');
      expect(s.selectedModel, 'gemini-3.5-flash-lite');

      s.hongguoOcrModel = 'paddle_v4_mobile';
      expect(s.hongguoOcrModel, 'paddle_v4_mobile');
      s.hongguoOcrModel = 'paddle_v5_mobile';
      expect(s.hongguoOcrModel, 'paddle_v6_tiny');

      s.hongguoOcrOnnxEp = 'coreml';
      expect(s.hongguoOcrOnnxEp, 'coreml');
      s.hongguoOcrOnnxEp = 'cpu';
      expect(s.hongguoOcrOnnxEp, 'cpu');
      s.hongguoOcrOnnxEp = 'invalid';
      expect(s.hongguoOcrOnnxEp, 'xnnpack');

      s.hongguoOcrFps = 0;
      expect(s.hongguoOcrFps, 1);
      s.hongguoOcrFps = 99;
      expect(s.hongguoOcrFps, 6);

      s.hongguoOcrLanguage = 'zh-Hant';
      expect(s.hongguoOcrSourceLanguageCode, 'zh-TW');
      s.hongguoOcrLanguage = 'auto';
      expect(s.hongguoOcrLanguage, 'auto');

      s.hongguoOcrRoi = OcrRoiRect.clamped(-0.5, 0.95, 2.0, 0.01);
      expect(s.hongguoOcrRoi.x, 0.0);
      expect(s.hongguoOcrRoi.width, 1.0);
      expect(s.hongguoOcrRoi.height, OcrRoiRect.minHeight);
      expect(s.hongguoOcrRoi.bottom, closeTo(1.0, 1e-6));
    });
  });

  group('OCR & Zero-Groq UI Verification', () {
    testWidgets('SettingsScreen exposes Hongguo OCR card, FPS, CoreML+Fallback, manual ROI, and NO Groq', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final s = await SettingsRepository.getInstance();
      await s.prefs.clear();

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const SettingsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Groq'), findsNothing);
      expect(find.text('AI Dịch thuật (Gemini)'), findsOneWidget);
      expect(find.text('OCR Phụ đề cứng (Hồng Quả)'), findsOneWidget);

      await tester.tap(find.text('OCR Phụ đề cứng (Hồng Quả)'));
      await tester.pumpAndSettle();

      expect(find.text('PP-OCRv6 Tiny'), findsOneWidget);
      expect(find.text('PP-OCRv4 Mobile'), findsOneWidget);
      expect(find.text('XNNPACK'), findsOneWidget);
      expect(find.text('CoreML + Fallback'), findsOneWidget);
      expect(find.text('CPU'), findsOneWidget);
      expect(find.text('3 FPS (Mặc định)'), findsOneWidget);
      expect(find.text('Tiếng Trung (Mặc định)'), findsOneWidget);

      await tester.ensureVisible(find.text('CoreML + Fallback'));
      await tester.tap(find.text('CoreML + Fallback'));
      await tester.pumpAndSettle();
      expect(s.hongguoOcrOnnxEp, 'coreml');

      final verticalScrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Sát đáy'),
        200,
        scrollable: verticalScrollable,
      );
      await tester.ensureVisible(find.text('Sát đáy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sát đáy'));
      await tester.pumpAndSettle();
      expect(s.hongguoOcrRoi, OcrRoiRect.nearBottom);
    });

    testWidgets('InteractiveOcrRoiOverlay supports direct finger drag to reposition ROI', (tester) async {
      var roi = OcrRoiRect.shortDramaBottom;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                height: 400,
                child: InteractiveOcrRoiOverlay(
                  roi: roi,
                  onChanged: (next) => roi = next,
                ),
              ),
            ),
          ),
        ),
      );

      // Drag from inside the ROI box upward by 40px (-0.10 in Y)
      final overlayTopLeft = tester.getTopLeft(find.byType(InteractiveOcrRoiOverlay));
      await tester.dragFrom(overlayTopLeft + const Offset(100, 296), const Offset(0, -40));
      await tester.pump();

      expect(roi.y, lessThan(OcrRoiRect.shortDramaBottom.y));
      expect(roi.height, closeTo(OcrRoiRect.shortDramaBottom.height, 0.02));
    });

    testWidgets('HongguoSettingsSheet exposes OCR controls while BilibiliSettingsSheet has neither Groq nor OCR', (tester) async {
      tester.view.physicalSize = const Size(760, 1280);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(body: HongguoSettingsSheet()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Groq'), findsNothing);
      expect(find.text('OCR Phụ đề cứng'), findsOneWidget);
      expect(find.text('Gemini Audio'), findsOneWidget);
      expect(find.text('CapCut STT'), findsOneWidget);
      expect(find.byKey(const Key('hongguo_open_roi_editor_btn')), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(body: BilibiliSettingsSheet()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Groq'), findsNothing);
      expect(find.text('OCR Phụ đề cứng'), findsNothing);
      expect(find.textContaining('Paddle'), findsNothing);
    });
  });

  group('SubtitlingPipeline Hongguo OCR Flow', () {
    test('useHongguoOcr scans video with PaddleOCR config and translates via Gemini', () async {
      final s = await SettingsRepository.getInstance();
      await s.prefs.clear();
      s.geminiApiKeys = ['AIzaTestKey'];
      s.hongguoSubtitleSourceMode = 'ocr';
      s.hongguoOcrModel = 'paddle_v4_mobile';
      s.hongguoOcrOnnxEp = 'coreml';
      s.hongguoOcrFps = 4;
      s.hongguoOcrLanguage = 'zh-Hans';
      s.hongguoOcrRoi = OcrRoiRect.nearBottom;

      final dummyVideo = File('${tempDir.path}/ep1.mp4');
      await dummyVideo.writeAsBytes([0, 1, 2, 3, 4]);

      final fakeOcr = _FakeHongguoOcrService();
      final dio = Dio()..httpClientAdapter = _FakeGeminiAdapter();

      final pipeline = SubtitlingPipeline(
        apiKeys: const ['AIzaTestKey'],
        translationEngine: 'gemini-3.5-flash-lite',
        useHongguoOcr: true,
        ocrService: fakeOcr,
        translatorDio: dio,
      );

      final result = await pipeline.execute(
        videoPath: dummyVideo.path,
        totalDurationMs: 10000,
        sourceLanguage: 'zh-CN',
        seriesId: 'series_1',
        episodeIndex: 1,
      );

      expect(fakeOcr.capturedModelId, 'paddle_v4_mobile');
      expect(fakeOcr.capturedOnnxEp, 'coreml');
      expect(fakeOcr.capturedFps, 4);
      expect(fakeOcr.capturedLanguage, 'zh-Hans');
      expect(fakeOcr.capturedRoi, OcrRoiRect.nearBottom);

      expect(result.size, 1);
      expect(result.items.first.originalText, '别怕，有我在！');
      expect(result.items.first.translatedText, 'Đừng sợ, có tôi ở đây!');
    });
  });
}
