import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/domain/pipeline/subtitling_pipeline.dart';
import 'package:ksub/domain/stt/tinyasr_model_manager.dart';
import 'package:ksub/domain/stt/tinyasr_models.dart';
import 'package:ksub/domain/stt/tinyasr_srt_builder.dart';
import 'package:ksub/domain/stt/tinyasr_stt_service.dart';
import 'package:ksub/ui/widgets/tinyasr_model_manager_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeGzipHttpAdapter implements HttpClientAdapter {
  final Map<String, List<int>> gzPayloads;
  final int? truncateFirstAttemptBytes;
  int requestCount = 0;
  final List<String?> seenRanges = <String?>[];

  _FakeGzipHttpAdapter(this.gzPayloads, {this.truncateFirstAttemptBytes});

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount++;
    final rangeHeader = options.headers['Range']?.toString();
    seenRanges.add(rangeHeader);

    final fileName = options.uri.pathSegments.last;
    final bytes = gzPayloads[fileName];
    if (bytes == null) {
      return ResponseBody.fromString('not found', 404);
    }

    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      final start =
          int.tryParse(rangeHeader.substring(6).replaceAll('-', '')) ?? 0;
      if (start >= bytes.length) {
        return ResponseBody.fromString('range not satisfiable', 416);
      }
      final slice = bytes.sublist(start);
      return ResponseBody.fromBytes(
        slice,
        206,
        headers: {
          Headers.contentLengthHeader: [slice.length.toString()],
          HttpHeaders.contentRangeHeader: [
            'bytes $start-${bytes.length - 1}/${bytes.length}',
          ],
        },
      );
    }

    if (truncateFirstAttemptBytes != null && requestCount == 1) {
      final cut = math.min(truncateFirstAttemptBytes!, bytes.length);
      final partial = bytes.sublist(0, cut);
      return ResponseBody.fromBytes(
        partial,
        200,
        headers: {
          Headers.contentLengthHeader: [bytes.length.toString()],
        },
      );
    }

    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        Headers.contentLengthHeader: [bytes.length.toString()],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

List<int> _randomBytes(int length, int seed) {
  final rng = math.Random(seed);
  return List<int>.generate(length, (_) => rng.nextInt(256));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  group('TinyAsrCatalog language resolution', () {
    test('maps Ksub locales to exact TinyASR packs and language codes', () {
      final zhCn = TinyAsrCatalog.resolveForLanguage('zh-CN');
      expect(zhCn.pack.id, equals('zh'));
      expect(zhCn.langCode, equals('zh-Hans'));

      final zhTw = TinyAsrCatalog.resolveForLanguage('zh-TW');
      expect(zhTw.pack.id, equals('zh'));
      expect(zhTw.langCode, equals('zh-Hant'));

      final yue = TinyAsrCatalog.resolveForLanguage('yue');
      expect(yue.pack.id, equals('yue'));
      expect(yue.langCode, equals('yue'));

      final vi = TinyAsrCatalog.resolveForLanguage('vi-VN');
      expect(vi.pack.id, equals('vi'));
      expect(vi.langCode, equals('vi'));

      final en = TinyAsrCatalog.resolveForLanguage('en-US');
      expect(en.pack.id, equals('en-ru-uk'));
      expect(en.langCode, equals('en'));

      final ja = TinyAsrCatalog.resolveForLanguage('ja-JP');
      expect(ja.pack.id, equals('ja'));
      expect(ja.langCode, equals('ja'));

      final ko = TinyAsrCatalog.resolveForLanguage('ko-KR');
      expect(ko.pack.id, equals('ko'));
      expect(ko.langCode, equals('ko'));

      final csv = TinyAsrCatalog.buildLidCandidatesCsv();
      expect(csv.split(','), containsAll(['zh', 'vi', 'en', 'ja', 'ko', 'yue']));

      final urls = TinyAsrCatalog.downloadUrlsFor('zh.tzf.gz');
      expect(
        urls.first,
        equals(
          'https://huggingface.co/buckets/kietno1/TinyASR-bucket/resolve/zh.tzf.gz',
        ),
      );
      expect(urls.length, equals(3));
    });
  });

  group('TinyAsrSrtBuilder word/character -> SRT', () {
    test('joins Chinese character units with join=true and splits cleanly into SRT cues', () {
      const words = <TinyAsrWord>[
        TinyAsrWord(text: '你', startSec: 0.40, endSec: 0.56, join: false),
        TinyAsrWord(text: '别', startSec: 0.56, endSec: 0.72, join: true),
        TinyAsrWord(text: '走，', startSec: 0.72, endSec: 0.96, join: true),
        TinyAsrWord(text: '我', startSec: 1.00, endSec: 1.12, join: true),
        TinyAsrWord(text: '还', startSec: 1.12, endSec: 1.28, join: true),
        TinyAsrWord(text: '有', startSec: 1.28, endSec: 1.44, join: true),
        TinyAsrWord(text: '话', startSec: 1.44, endSec: 1.60, join: true),
        TinyAsrWord(text: '说。', startSec: 1.60, endSec: 1.88, join: true),
        // Pause gap > 0.55s
        TinyAsrWord(text: '什', startSec: 2.60, endSec: 2.76, join: false),
        TinyAsrWord(text: '么', startSec: 2.76, endSec: 2.92, join: true),
        TinyAsrWord(text: '事？', startSec: 2.92, endSec: 3.24, join: true),
      ];

      final doc = TinyAsrSrtBuilder.buildFromWords(words, language: 'zh-Hans');
      expect(doc.size, equals(2));
      expect(doc.items[0].originalText, equals('你别走，我还有话说。'));
      expect(doc.items[0].startMs, equals(400));
      expect(doc.items[0].endMs, equals(1880));
      expect(doc.items[1].originalText, equals('什么事？'));
      expect(doc.items[1].startMs, equals(2600));
      expect(doc.items[1].endMs, equals(3240));

      final srt = doc.toSrtString('original');
      expect(srt, contains('00:00:00,400 --> 00:00:01,880'));
      expect(srt, contains('你别走，我还有话说。'));
      expect(srt, contains('00:00:02,600 --> 00:00:03,240'));
    });

    test('soft-splits long continuous Vietnamese/Latin speech at commas without overlap', () {
      const words = <TinyAsrWord>[
        TinyAsrWord(text: 'Hôm', startSec: 0.20, endSec: 0.45),
        TinyAsrWord(text: 'nay', startSec: 0.45, endSec: 0.70),
        TinyAsrWord(text: 'trời', startSec: 0.70, endSec: 0.95),
        TinyAsrWord(text: 'mưa', startSec: 0.95, endSec: 1.20),
        TinyAsrWord(text: 'rất', startSec: 1.20, endSec: 1.45),
        TinyAsrWord(text: 'to,', startSec: 1.45, endSec: 1.80),
        TinyAsrWord(text: 'nên', startSec: 1.85, endSec: 2.05),
        TinyAsrWord(text: 'chúng', startSec: 2.05, endSec: 2.30),
        TinyAsrWord(text: 'ta', startSec: 2.30, endSec: 2.50),
        TinyAsrWord(text: 'ở', startSec: 2.50, endSec: 2.70),
        TinyAsrWord(text: 'nhà', startSec: 2.70, endSec: 3.00),
        TinyAsrWord(text: 'xem', startSec: 3.00, endSec: 3.25),
        TinyAsrWord(text: 'phim', startSec: 3.25, endSec: 3.55),
        TinyAsrWord(text: 'nhé.', startSec: 3.55, endSec: 3.95),
      ];

      final doc = TinyAsrSrtBuilder.buildFromWords(
        words,
        language: 'vi',
        config: const TinyAsrSrtConfig(maxCharsLatin: 30),
      );
      expect(doc.size, equals(2));
      expect(doc.items[0].originalText, equals('Hôm nay trời mưa rất to,'));
      expect(doc.items[1].originalText, equals('nên chúng ta ở nhà xem phim nhé.'));
      expect(doc.items[1].startMs, greaterThanOrEqualTo(doc.items[0].endMs));
    });
  });

  group('TinyAsrModelManager download, gunzip & cleanup', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ksub_tinyasr_test_');
      TinyAsrModelManager.instance.testStorageDirectoryOverride = tempDir;
    });

    tearDown(() async {
      TinyAsrModelManager.instance.testStorageDirectoryOverride = null;
      TinyAsrModelManager.instance.testDioOverride = null;
      TinyAsrModelManager.instance.testDisableBundledAssets = false;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('extracts bundled silero_vad and tinylid from assets without HTTP requests', () async {
      final adapter = _FakeGzipHttpAdapter(const {});
      TinyAsrModelManager.instance.testDioOverride = Dio()
        ..httpClientAdapter = adapter;

      expect(await TinyAsrModelManager.instance.isVadBundled(), isTrue);
      expect(await TinyAsrModelManager.instance.isLidBundled(), isTrue);
      expect(await TinyAsrModelManager.instance.isVadInstalled(), isTrue);
      expect(await TinyAsrModelManager.instance.isLidInstalled(), isTrue);

      final vadFile = await TinyAsrModelManager.instance.ensureVadReady();
      final lidFile = await TinyAsrModelManager.instance.ensureLidReady();

      expect(await vadFile.exists(), isTrue);
      expect(await lidFile.exists(), isTrue);
      expect(await vadFile.length(), greaterThan(2 * 1024 * 1024));
      expect(await lidFile.length(), greaterThan(4 * 1024 * 1024));
      expect(adapter.requestCount, equals(0));
    });

    test('downloads and gunzips silero_vad + zh pack atomically and tracks storage', () async {
      TinyAsrModelManager.instance.testDisableBundledAssets = true;
      final rawVad = _randomBytes(600 * 1024, 101);
      final rawZh = _randomBytes(5200 * 1024, 202);
      final dio = Dio()
        ..httpClientAdapter = _FakeGzipHttpAdapter({
          TinyAsrCatalog.vadGzFileName: gzip.encode(rawVad),
          'zh.tzf.gz': gzip.encode(rawZh),
        });
      TinyAsrModelManager.instance.testDioOverride = dio;

      final pack = TinyAsrCatalog.findPackById('zh')!;
      expect(await TinyAsrModelManager.instance.isPackInstalled('zh'), isFalse);

      final files = await TinyAsrModelManager.instance.ensurePackReady(pack);
      expect(await files.vadFile.exists(), isTrue);
      expect(await files.asrFile.exists(), isTrue);
      expect(await files.vadFile.length(), equals(rawVad.length));
      expect(await files.asrFile.length(), equals(rawZh.length));
      expect(await TinyAsrModelManager.instance.isVadInstalled(), isTrue);
      expect(await TinyAsrModelManager.instance.isPackInstalled('zh'), isTrue);
      expect(
        await TinyAsrModelManager.instance.getTotalInstalledBytes(),
        equals(rawVad.length + rawZh.length),
      );

      await TinyAsrModelManager.instance.deletePack('zh');
      expect(await TinyAsrModelManager.instance.isPackInstalled('zh'), isFalse);
      expect(await TinyAsrModelManager.instance.isVadInstalled(), isTrue);

      await TinyAsrModelManager.instance.deleteAllModels();
      expect(await TinyAsrModelManager.instance.getTotalInstalledBytes(), equals(0));
    });

    test('resumes interrupted download via HTTP 206 Range without restarting from byte 0', () async {
      final rawZh = _randomBytes(5200 * 1024, 303);
      final gzZh = gzip.encode(rawZh);
      final cutAt = gzZh.length ~/ 2;
      final adapter = _FakeGzipHttpAdapter(
        {'zh.tzf.gz': gzZh},
        truncateFirstAttemptBytes: cutAt,
      );
      TinyAsrModelManager.instance.testDioOverride = Dio()
        ..httpClientAdapter = adapter;

      final pack = TinyAsrCatalog.findPackById('zh')!;
      final files = await TinyAsrModelManager.instance.ensurePackReady(pack);

      expect(await files.asrFile.length(), equals(rawZh.length));
      expect(adapter.requestCount, equals(2));
      expect(adapter.seenRanges[0], isNull);
      expect(adapter.seenRanges[1], equals('bytes=$cutAt-'));
    });
  });

  group('TinyAsrSttService & SubtitlingPipeline offline flow', () {
    late Directory tempDir;
    late File fakeVideo;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = await Directory.systemTemp.createTemp('ksub_tinyasr_pipe_');
      TinyAsrModelManager.instance.testStorageDirectoryOverride = tempDir;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, (call) async {
            if (call.method == 'readAll') return <String, String>{};
            return '';
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathProviderChannel, (call) async {
            return tempDir.path;
          });

      // Tạo sẵn file model hợp lệ trên ổ đĩa tạm
      final vad = File('${tempDir.path}${Platform.pathSeparator}silero_vad.onnx');
      final lid = File('${tempDir.path}${Platform.pathSeparator}tinylid.bin');
      final zh = File('${tempDir.path}${Platform.pathSeparator}zh.tzf');
      final ja = File('${tempDir.path}${Platform.pathSeparator}ja.tzf');
      await vad.writeAsBytes(List<int>.filled(600 * 1024, 1));
      await lid.writeAsBytes(List<int>.filled(1100 * 1024, 2));
      await zh.writeAsBytes(List<int>.filled(5200 * 1024, 3));
      await ja.writeAsBytes(List<int>.filled(5200 * 1024, 4));

      fakeVideo = File('${tempDir.path}${Platform.pathSeparator}sample.mp4');
      await fakeVideo.writeAsBytes(List<int>.filled(4096, 9));
    });

    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
      TinyAsrModelManager.instance.testStorageDirectoryOverride = null;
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

    test('runs offline through SubtitlingPipeline without API key when translationEngine is none', () async {
      String? capturedLang;
      String? capturedContextTitle;

      final fakeService = TinyAsrSttService(
        availabilityOverride: () async =>
            const TinyAsrAvailability(available: true, version: 10, perfCores: 2),
        transcribeOverride: ({
          required mediaPath,
          required asrPath,
          required vadPath,
          required language,
          required beam,
          contextTitle,
          contextDescription,
          contextCaption,
          onProgress,
        }) async {
          capturedLang = language;
          capturedContextTitle = contextTitle;
          onProgress?.call(
            const TinyAsrProgress(
              stage: 'transcribing',
              progress: 0.5,
              positionSec: 1.5,
              durationSec: 3.0,
              wordCount: 3,
              language: 'zh-Hans',
            ),
          );
          return const TinyAsrTranscriptionResult(
            words: [
              TinyAsrWord(text: '你', startSec: 0.5, endSec: 0.7, join: false),
              TinyAsrWord(text: '好。', startSec: 0.7, endSec: 1.0, join: true),
            ],
            language: 'zh-Hans',
            durationSec: 3.0,
            elapsedMs: 120,
            perfCores: 2,
          );
        },
      );

      final pipeline = SubtitlingPipeline(
        apiKeys: const [],
        translationEngine: 'none',
        useTinyAsrLocal: true,
        tinyAsrService: fakeService,
      );

      final doc = await pipeline.execute(
        videoPath: fakeVideo.path,
        totalDurationMs: 3000,
        title: 'Phim Test',
        sourceLanguage: 'zh-CN',
      );

      expect(capturedLang, equals('zh-Hans'));
      expect(capturedContextTitle, equals('Phim Test'));
      expect(doc.size, equals(1));
      expect(doc.items.first.originalText, equals('你好。'));
    });

    test('supports auto language detection via TinyLID before transcribing', () async {
      String? usedAsrFile;
      String? usedLang;

      final fakeService = TinyAsrSttService(
        availabilityOverride: () async =>
            const TinyAsrAvailability(available: true, version: 10, perfCores: 2),
        detectLangOverride: ({
          required mediaPath,
          required lidPath,
          required vadPath,
          required candidates,
        }) async => const TinyAsrLanguageDetectionResult(
          detected: true,
          language: 'ja',
          confidence: 0.96,
        ),
        transcribeOverride: ({
          required mediaPath,
          required asrPath,
          required vadPath,
          required language,
          required beam,
          contextTitle,
          contextDescription,
          contextCaption,
          onProgress,
        }) async {
          usedAsrFile = asrPath;
          usedLang = language;
          return const TinyAsrTranscriptionResult(
            words: [
              TinyAsrWord(text: 'こんにちは。', startSec: 0.2, endSec: 1.1),
            ],
            language: 'ja',
            durationSec: 2.0,
            elapsedMs: 80,
          );
        },
      );

      final doc = await fakeService.transcribeToSubtitleDocument(
        mediaPath: fakeVideo.path,
        sourceLanguage: 'auto',
      );

      expect(usedLang, equals('ja'));
      expect(usedAsrFile, endsWith('ja.tzf'));
      expect(doc.size, equals(1));
      expect(doc.items.first.originalText, equals('こんにちは。'));
    });

    test('persists TinyASR settings across global, Hongguo, and Bilibili tabs', () async {
      final settings = await SettingsRepository.getInstance();
      settings.sttEngine = 'tinyasr_local';
      settings.tinyAsrBeamWidth = 1;
      settings.tinyAsrMaxCharsCjk = 18;
      settings.hongguoTranslationMode = 'api_online';
      settings.hongguoSubtitleSourceMode = 'tinyasr_local';
      settings.bilibiliSubtitleSource = 'tinyasr_always';

      expect(settings.sttEngine, equals('tinyasr_local'));
      expect(settings.tinyAsrBeamWidth, equals(1));
      expect(settings.tinyAsrMaxCharsCjk, equals(18));
      expect(settings.hongguoSubtitleSourceMode, equals('tinyasr_local'));
      expect(
        settings.shouldUseHongguoTinyAsr('gemini-3.5-flash-lite'),
        isTrue,
      );
      expect(settings.shouldUseHongguoTinyAsr('capcut'), isFalse);
      expect(settings.bilibiliSubtitleSource, equals('tinyasr_always'));
    });
  });

  group('TinyAsrModelManagerSheet widget', () {
    testWidgets('renders featured packs and filters by search query', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final tempDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('ksub_tinyasr_ui_'),
      );
      TinyAsrModelManager.instance.testStorageDirectoryOverride = tempDir;
      addTearDown(() async {
        TinyAsrModelManager.instance.testStorageDirectoryOverride = null;
        try {
          if (tempDir != null && await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        } catch (_) {}
      });

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: TinyAsrModelManagerSheet(highlightPackId: 'zh')),
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        if (find.text('Tiếng Trung (Phổ thông)').evaluate().isNotEmpty) {
          break;
        }
      }

      expect(find.text('Model TinyASR Offline'), findsOneWidget);
      expect(find.text('Silero VAD'), findsOneWidget);
      expect(find.text('TinyLID (Auto)'), findsOneWidget);
      expect(find.text('Tích hợp sẵn (1.9 MB)'), findsOneWidget);
      expect(find.text('Tích hợp sẵn (3.8 MB)'), findsOneWidget);
      expect(find.text('Tiếng Trung (Phổ thông)'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Việt');
      await tester.pump();

      expect(find.text('Tiếng Việt'), findsOneWidget);
      expect(find.text('Tiếng Trung (Phổ thông)'), findsNothing);
    });
  });
}
