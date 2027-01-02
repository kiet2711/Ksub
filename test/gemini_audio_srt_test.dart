import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/api/gemini_audio_srt_client.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/domain/ai/hongguo_prompt_presets.dart';
import 'package:ksub/domain/pipeline/subtitling_pipeline.dart';
import 'package:ksub/ui/hongguo/hongguo_settings_sheet.dart';
import 'package:ksub/ui/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CapturingAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) onRequest;
  _CapturingAdapter(this.onRequest);

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => onRequest(options);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  void setupPlatformMocks(Directory tempDir) {
    final mockSecureStorage = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (call) async {
          final args =
              (call.arguments as Map?)?.cast<dynamic, dynamic>() ?? const {};
          final key = args['key']?.toString() ?? '';
          switch (call.method) {
            case 'read':
              return mockSecureStorage[key];
            case 'write':
              mockSecureStorage[key] = args['value']?.toString() ?? '';
              return null;
            case 'delete':
              mockSecureStorage.remove(key);
              return null;
            case 'readAll':
              return Map<String, String>.from(mockSecureStorage);
            default:
              return null;
          }
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, (_) async => tempDir.path);
  }

  group('SubtitleDocument SRT parsing upgrades', () {
    test('parseSrtTimestamp handles MM:SS,mmm, HH:MM:SS.mmm, HH:MM:SS:mmm, MM:SS:mmm, and rejects invalid', () {
      expect(SubtitleDocument.parseSrtTimestamp('00:01:23,456'), 83456);
      expect(SubtitleDocument.parseSrtTimestamp('01:23,450'), 83450);
      expect(SubtitleDocument.parseSrtTimestamp('01:23.45'), 83450);
      expect(SubtitleDocument.parseSrtTimestamp('00:00:12:250'), 12250);
      expect(SubtitleDocument.parseSrtTimestamp('00:00:05,100 align:start'), 5100);
      expect(SubtitleDocument.tryParseSrtTimestamp('00:05:200'), 5200);
      expect(SubtitleDocument.tryParseSrtTimestamp('01:02:750'), 62750);
      expect(SubtitleDocument.tryParseSrtTimestamp('[00:00:05,100]'), 5100);
      expect(SubtitleDocument.tryParseSrtTimestamp('invalid'), isNull);
      expect(SubtitleDocument.tryParseSrtTimestamp('--:--'), isNull);
      expect(SubtitleDocument.tryParseSrtTimestamp(''), isNull);
      expect(SubtitleDocument.parseSrtTimestamp('invalid'), 0);
    });

    test('parseSrt handles BOM, code fences, and single-newline MM:SS cues', () {
      const raw = '\uFEFF```srt\r\n1\r\n00:01,000 --> 00:03,200\r\nCâu một\r\n2\r\n00:04.500 --> 00:06.000\r\nCâu hai\r\n```';
      final doc = SubtitleDocument.parseSrt(raw);
      expect(doc.size, 2);
      expect(doc.items[0].startMs, 1000);
      expect(doc.items[0].endMs, 3200);
      expect(doc.items[0].translatedText, 'Câu một');
      expect(doc.items[1].startMs, 4500);
      expect(doc.items[1].endMs, 6000);
      expect(doc.items[1].translatedText, 'Câu hai');
    });

    test('getActiveItem handles overlapping cues and identical startMs without returning null', () {
      final doc = SubtitleDocument([
        SubtitleItem(id: 1, startMs: 1000, endMs: 3000, originalText: 'A', translatedText: 'A'),
        SubtitleItem(id: 2, startMs: 1000, endMs: 2000, originalText: 'B', translatedText: 'B'),
        SubtitleItem(id: 3, startMs: 2500, endMs: 4000, originalText: 'C', translatedText: 'C'),
      ]);

      expect(doc.getActiveItem(500), isNull);
      expect(doc.getActiveItem(1500)?.originalText, 'B');
      expect(doc.getActiveItem(2200)?.originalText, 'A');
      expect(doc.getActiveItem(2800)?.originalText, 'C');
      expect(doc.getActiveItem(3500)?.originalText, 'C');
      expect(doc.getActiveItem(4000), isNull);
    });
  });

  group('HongguoPromptPresets', () {
    test('exposes romance_daily, school, ceo_urban, xianxia, historical, auto', () {
      final ids = HongguoPromptPresets.all.map((p) => p.id).toList();
      expect(
        ids,
        containsAll([
          'auto',
          'romance_daily',
          'school',
          'ceo_urban',
          'awakening',
          'xianxia',
          'historical',
        ]),
      );

      final awakeningPrompt = HongguoPromptPresets.buildDirectAudioSystemPrompt(
        genrePresetId: 'awakening',
        targetLanguage: 'Tiếng Việt',
      );
      expect(awakeningPrompt, contains('Dị năng'));
      expect(awakeningPrompt, contains('KHÔNG dùng xưng hô cổ trang hay tu tiên'));

      final schoolPrompt = HongguoPromptPresets.buildDirectAudioSystemPrompt(
        genrePresetId: 'school',
        targetLanguage: 'vi-VN',
        customPrompt: SettingsRepository.defaultHongguoPrompt,
        totalDurationMs: 45200,
      );
      expect(schoolPrompt, contains('sang Tiếng Việt'));
      expect(schoolPrompt, contains('Trường "translatedText" TUYỆT ĐỐI KHÔNG được để lẫn bất kỳ chữ Hán'));
      expect(schoolPrompt, contains('Học đường'));
      expect(schoolPrompt, contains('cậu - tớ'));
      expect(schoolPrompt, contains('45.20 giây'));
      expect(schoolPrompt, isNot(contains('trọng sinh')));

      final customSeriesPrompt =
          HongguoPromptPresets.buildDirectAudioSystemPrompt(
            genrePresetId: 'xianxia',
            targetLanguage: 'Tiếng Việt',
            customPrompt: 'Sư tôn gọi là Thẩm Thanh Thu',
          );
      expect(customSeriesPrompt, contains('Tu tiên'));
      expect(customSeriesPrompt, contains('Sư tôn gọi là Thẩm Thanh Thu'));
      expect(customSeriesPrompt, contains('fictional creative drama'));

      // Người dùng viết nối tiếp vào cuối prompt mặc định -> chỉ chèn đúng phần viết thêm, không lặp mặc định
      final appendedPrompt = HongguoPromptPresets.buildDirectAudioSystemPrompt(
        genrePresetId: 'romance_daily',
        targetLanguage: 'Tiếng Việt',
        customPrompt:
            '${SettingsRepository.defaultHongguoPrompt}\n- Nữ chính tên Lâm Vãn.',
      );
      expect(appendedPrompt, contains('GHI CHÚ RIÊNG TỪ NGƯỜI DÙNG'));
      expect(appendedPrompt, contains('- Nữ chính tên Lâm Vãn.'));
      expect(
        'Văn phong phim ngắn:'.allMatches(appendedPrompt).length,
        1,
      );
    });
  });

  group('GeminiAudioSrtClient', () {
    late Directory tempDir;

    setUp(() async {
      GeminiAudioSrtClient.resetRoundRobinCursor();
      tempDir = await Directory.systemTemp.createTemp('gemini_audio_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('sends 3.5-flash-lite, thinkingLevel high, temperature 0.2, inline audio and parses JSON', () async {
      final audioFile = File('${tempDir.path}/sample.m4a');
      await audioFile.writeAsBytes(List<int>.filled(64, 7));

      final capturedPaths = <String>[];
      Map<String, dynamic>? capturedBody;

      final dio = Dio();
      dio.httpClientAdapter = _CapturingAdapter((options) async {
        capturedPaths.add(options.uri.toString());
        capturedBody = Map<String, dynamic>.from(options.data as Map);
        return ResponseBody.fromString(
          jsonEncode({
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'parts': [
                    {'thought': true, 'text': 'internal reasoning...'},
                    {
                      'text': jsonEncode({
                        'genre': 'Học đường',
                        'speakersSummary': 'Nam sinh & nữ sinh cùng lớp',
                        'segments': [
                          {
                            'index': 1,
                            'startTime': '00:00:01,000',
                            'endTime': '00:00:03,500',
                            'speaker': 'Nữ sinh',
                            'originalText': '你等一下。',
                            'translatedText': 'Cậu đợi một chút.',
                          },
                          {
                            'index': 2,
                            'startTime': '00:00:03,200',
                            'endTime': '00:00:90,000',
                            'speaker': 'Nam sinh',
                            'originalText': '怎么了？',
                            'translatedText': 'Sao thế?',
                          },
                        ],
                      }),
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
      });

      final client = GeminiAudioSrtClient(
        apiKeys: ['KEY_1'],
        dio: dio,
      );

      final doc = await client.transcribeAndTranslate(
        audioFile: audioFile,
        totalDurationMs: 10000,
        genrePresetId: 'school',
      );

      expect(capturedPaths, hasLength(1));
      expect(
        capturedPaths.first,
        contains('models/gemini-3.5-flash-lite:generateContent?key=KEY_1'),
      );

      final genConfig = capturedBody?['generationConfig'] as Map<String, dynamic>;
      expect(genConfig['temperature'], 0.2);
      expect(genConfig['maxOutputTokens'], 32768);
      expect(genConfig['thinkingConfig'], {
        'thinkingLevel': 'high',
        'includeThoughts': false,
      });
      expect(genConfig['responseMimeType'], 'application/json');

      final contents = capturedBody?['contents'] as List<dynamic>;
      final parts = (contents.first as Map)['parts'] as List<dynamic>;
      expect(contents.first is Map, isTrue);
      expect((parts.first as Map).containsKey('inlineData'), isTrue);
      expect((parts.first as Map)['inlineData']['mimeType'], 'audio/m4a');

      expect(doc.size, 2);
      expect(doc.items[0].originalText, '你等一下。');
      expect(doc.items[0].translatedText, 'Cậu đợi một chút.');
      // Kiểm tra chống chồng lấn nhẹ & kẹp không vượt quá 10000ms
      expect(doc.items[0].endMs, 3200);
      expect(doc.items[1].startMs, 3200);
      expect(doc.items[1].endMs, 10000);
    });

    test('rotates keys round-robin, handles HTTP 503 and timeout, and reports concise key status', () async {
      final audioFile = File('${tempDir.path}/sample_rotate.m4a');
      await audioFile.writeAsBytes(List<int>.filled(32, 2));

      final usedKeysRun1 = <String>[];
      final statusesRun1 = <String>[];
      final dio1 = Dio();
      dio1.httpClientAdapter = _CapturingAdapter((options) async {
        final key = options.uri.queryParameters['key'] ?? '';
        usedKeysRun1.add(key);
        if (key == 'KEY_1') {
          return ResponseBody.fromString(
            '{"error":{"code":503,"message":"Service overloaded"}}',
            503,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        if (key == 'KEY_2') {
          throw DioException.receiveTimeout(
            timeout: const Duration(seconds: 150),
            requestOptions: options,
          );
        }
        return ResponseBody.fromString(
          jsonEncode({
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'parts': [
                    {
                      'text': jsonEncode({
                        'segments': [
                          {
                            'index': 1,
                            'startTime': '00:00:01,000',
                            'endTime': '00:00:03,000',
                            'originalText': '你好',
                            'translatedText': 'Xin chào',
                          },
                        ],
                      }),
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
      });

      final client1 = GeminiAudioSrtClient(
        apiKeys: ['KEY_1', 'KEY_2', 'KEY_3'],
        serverErrorBackoff: Duration.zero,
        dio: dio1,
      );

      final doc1 = await client1.transcribeAndTranslate(
        audioFile: audioFile,
        totalDurationMs: 10000,
        onStatus: statusesRun1.add,
      );
      expect(doc1.size, 1);
      expect(usedKeysRun1, ['KEY_1', 'KEY_2', 'KEY_3']);
      expect(statusesRun1, [
        '[Key 1/3] Gemini đang nghe...',
        'Key 1 lỗi HTTP 503 ➔ Đổi Key 2/3...',
        '[Key 2/3 • sau HTTP 503] Gemini đang nghe...',
        'Key 2 lỗi Timeout ➔ Đổi Key 3/3...',
        '[Key 3/3 • sau Timeout] Gemini đang nghe...',
      ]);

      // Lượt gọi tiếp theo bắt đầu từ KEY_2 (round-robin)
      final usedKeysRun2 = <String>[];
      final dio2 = Dio();
      dio2.httpClientAdapter = _CapturingAdapter((options) async {
        usedKeysRun2.add(options.uri.queryParameters['key'] ?? '');
        return ResponseBody.fromString(
          jsonEncode({
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'parts': [
                    {
                      'text': jsonEncode({
                        'segments': [
                          {
                            'index': 1,
                            'startTime': '00:00:00,500',
                            'endTime': '00:00:02,000',
                            'originalText': '走吧',
                            'translatedText': 'Đi thôi',
                          },
                        ],
                      }),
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
      });

      final client2 = GeminiAudioSrtClient(
        apiKeys: ['KEY_1', 'KEY_2', 'KEY_3'],
        serverErrorBackoff: Duration.zero,
        dio: dio2,
      );
      await client2.transcribeAndTranslate(
        audioFile: audioFile,
        totalDurationMs: 10000,
      );
      expect(usedKeysRun2, ['KEY_2']);
    });

    test('parseModelResponse & sanitizeTimeline drop invalid cues, allow +2500ms tolerance, fix HH:MM:00 scaling, and trim <250ms overlap', () {
      final rawBrokenAndTolerance = jsonEncode({
        'segments': [
          {
            'index': 1,
            'startTime': 'invalid',
            'endTime': 'bad',
            'originalText': '垃圾',
            'translatedText': 'Bị lỗi timestamp',
          },
          {
            'index': 2,
            'startTime': '00:00:01,000',
            'endTime': '00:00:03,150',
            'originalText': '第一句',
            'translatedText': 'Câu một',
          },
          {
            'index': 3,
            'startTime': '00:00:03,000',
            'endTime': '00:00:09,500',
            'originalText': '第二句',
            'translatedText': 'Câu hai',
          },
          {
            'index': 4,
            'startTime': '00:00:11,000',
            'endTime': '00:00:12,000',
            'originalText': '第三句',
            'translatedText': 'Câu ba gần cuối',
          },
          {
            'index': 5,
            'startTime': '00:00:25,000',
            'endTime': '00:00:27,000',
            'originalText': '超出',
            'translatedText': 'Bịa quá xa',
          },
        ],
      });

      final doc = GeminiAudioSrtClient.parseModelResponse(
        rawBrokenAndTolerance,
        totalDurationMs: 10000,
      );

      expect(doc.size, 3);
      expect(doc.items[0].translatedText, 'Câu một');
      expect(doc.items[0].endMs, 3000);
      expect(doc.items[1].startMs, 3000);
      expect(doc.items[2].translatedText, 'Câu ba gần cuối');
      expect(doc.items[2].startMs, 9600);
      expect(doc.items[2].endMs, 10000);

      // Kiểm tra sửa lỗi HH:MM:00 trên clip ngắn 30s
      final rawScaled = jsonEncode({
        'segments': [
          {
            'index': 1,
            'startTime': '00:01:00',
            'endTime': '00:04:00',
            'originalText': '走吧',
            'translatedText': 'Đi thôi',
          },
          {
            'index': 2,
            'startTime': '00:05:00',
            'endTime': '00:09:00',
            'originalText': '好',
            'translatedText': 'Được',
          },
        ],
      });
      final fixedDoc = GeminiAudioSrtClient.parseModelResponse(
        rawScaled,
        totalDurationMs: 30000,
      );
      expect(fixedDoc.size, 2);
      expect(fixedDoc.items[0].startMs, 1000);
      expect(fixedDoc.items[0].endMs, 4000);
      expect(fixedDoc.items[1].startMs, 5000);
      expect(fixedDoc.items[1].endMs, 9000);
    });

    test('does NOT fallback to 3.1-flash-lite or other providers when Gemini errors', () async {
      final audioFile = File('${tempDir.path}/sample.m4a');
      await audioFile.writeAsBytes(List<int>.filled(32, 1));

      final calledModels = <String>[];
      final dio = Dio();
      dio.httpClientAdapter = _CapturingAdapter((options) async {
        calledModels.add(options.uri.path);
        return ResponseBody.fromString(
          '{"error":{"code":429,"message":"Quota exceeded"}}',
          429,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      });

      final client = GeminiAudioSrtClient(
        apiKeys: ['KEY_1', 'KEY_2'],
        dio: dio,
      );

      await expectLater(
        () => client.transcribeAndTranslate(
          audioFile: audioFile,
          totalDurationMs: 10000,
        ),
        throwsA(isA<GeminiAudioSrtException>()),
      );

      expect(calledModels, hasLength(2));
      expect(
        calledModels.every((p) => p.contains('gemini-3.5-flash-lite')),
        isTrue,
      );
      expect(
        calledModels.any((p) => p.contains('3.1-flash-lite')),
        isFalse,
      );
    });
  });

  group('SubtitlingPipeline Hongguo Direct Audio integration', () {
    late Directory tempDir;

    setUp(() async {
      GeminiAudioSrtClient.resetRoundRobinCursor();
      SharedPreferences.setMockInitialValues({});
      tempDir = await Directory.systemTemp.createTemp('pipeline_direct_test_');
      setupPlatformMocks(tempDir);
    });

    tearDown(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } catch (_) {}
    });

    test('runs GeminiAudioSrtClient directly and skips CapCut without fallback', () async {
      final audioFile = File('${tempDir.path}/ep1.m4a');
      await audioFile.writeAsBytes(List<int>.filled(48, 3));

      final requestedUrls = <String>[];
      final dio = Dio();
      dio.httpClientAdapter = _CapturingAdapter((options) async {
        requestedUrls.add(options.uri.toString());
        return ResponseBody.fromString(
          jsonEncode({
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'parts': [
                    {
                      'text': jsonEncode({
                        'segments': [
                          {
                            'index': 1,
                            'startTime': '00:00:00,500',
                            'endTime': '00:00:02,500',
                            'originalText': '师尊，我回来了。',
                            'translatedText': 'Sư tôn, đồ nhi đã về.',
                          },
                        ],
                      }),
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
      });

      final directClient = GeminiAudioSrtClient(
        apiKeys: ['GEM_KEY'],
        dio: dio,
      );

      final pipeline = SubtitlingPipeline(
        apiKeys: ['GEM_KEY'],
        translationEngine: 'gemini-3.5-flash-lite',
        useGeminiDirectAudio: true,
        hongguoGenrePreset: 'xianxia',
        geminiAudioClient: directClient,
      );

      final doc = await pipeline.execute(
        videoPath: audioFile.path,
        totalDurationMs: 30000,
        sourceLanguage: 'zh-CN',
        seriesId: 'hg_test_1',
        episodeIndex: 1,
      );

      expect(doc.size, 1);
      expect(doc.items.first.translatedText, 'Sư tôn, đồ nhi đã về.');
      expect(requestedUrls, hasLength(1));
      expect(requestedUrls.first, contains('gemini-3.5-flash-lite'));
      expect(requestedUrls.any((u) => u.contains('capcut')), isFalse);
    });
  });

  group('SettingsRepository & HongguoSettingsSheet defaults', () {
    late Directory tempDir;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      tempDir = await Directory.systemTemp.createTemp('hongguo_settings_test_');
      setupPlatformMocks(tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('SettingsRepository defaults to gemini-3.5-flash-lite and Hongguo OCR', () async {
      final s = await SettingsRepository.getInstance();
      await s.prefs.clear();

      expect(s.selectedModel, 'gemini-3.5-flash-lite');
      expect(s.selectedGeminiModel, 'gemini-3.5-flash-lite');
      expect(s.hongguoSubtitleSourceMode, 'ocr');
      expect(s.shouldUseHongguoOcr('gemini-3.5-flash-lite'), isTrue);
      expect(s.hongguoDirectAudioGemini, isFalse);
      expect(s.hongguoGenrePreset, 'auto');

      s.hongguoSubtitleSourceMode = 'gemini_audio';
      expect(s.hongguoDirectAudioGemini, isTrue);
      expect(s.shouldUseHongguoGeminiDirectAudio('gemini-3.5-flash-lite'), isTrue);
      expect(s.shouldUseHongguoGeminiDirectAudio('gemma-4-26b-a4b-it'), isFalse);
    });

    testWidgets('HongguoSettingsSheet exposes source mode selector and genre chips', (tester) async {
      tester.view.physicalSize = const Size(760, 1280);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final s = await SettingsRepository.getInstance();
      s.hongguoTranslationMode = 'api_online';
      s.hongguoSubtitleSourceMode = 'ocr';
      s.hongguoGenrePreset = 'auto';

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(body: HongguoSettingsSheet()),
        ),
      );
      await tester.pumpAndSettle();

      final audioModeFinder = find.byKey(const Key('hongguo_source_mode_gemini_audio'));
      expect(audioModeFinder, findsOneWidget);
      await tester.ensureVisible(audioModeFinder);
      await tester.tap(audioModeFinder);
      await tester.pumpAndSettle();
      expect(s.hongguoSubtitleSourceMode, 'gemini_audio');
      expect(s.hongguoDirectAudioGemini, isTrue);

      final schoolChip = find.byKey(const Key('hongguo_genre_chip_school'));
      expect(schoolChip, findsOneWidget);
      await tester.ensureVisible(schoolChip);
      await tester.tap(schoolChip);
      await tester.pumpAndSettle();
      expect(s.hongguoGenrePreset, 'school');
    });
  });
}
