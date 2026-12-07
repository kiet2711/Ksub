import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/api/groq_stt_client.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/domain/ai/ai_model_registry.dart';
import 'package:ksub/domain/ai/smart_stt_orchestrator.dart';
import 'package:ksub/domain/media/audio_chunker.dart';
import 'package:ksub/domain/media/audio_extractor.dart';
import 'package:ksub/ui/bilibili/bilibili_settings_sheet.dart';
import 'package:ksub/ui/hongguo/hongguo_settings_sheet.dart';
import 'package:ksub/ui/settings/settings_screen.dart';
import 'package:ksub/ui/theme/app_theme.dart';
import 'package:ksub/ui/widgets/custom_prompt_editor_sheet.dart';
import 'package:ksub/ui/widgets/stt_engine_selector.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory tempDir;
  final Map<String, String> mockSecureStorage = <String, String>{};

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ksub_groq_stt_test_');
    mockSecureStorage.clear();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    GroqSttRotationPool.shared.reset();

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
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('GroqSttClient', () {
    test('normalizes language codes to ISO-639-1 cleanly', () {
      expect(GroqSttClient.normalizeLanguageCode('zh-CN'), 'zh');
      expect(GroqSttClient.normalizeLanguageCode('zh-TW'), 'zh');
      expect(GroqSttClient.normalizeLanguageCode('en-US'), 'en');
      expect(GroqSttClient.normalizeLanguageCode('ja-JP'), 'ja');
      expect(GroqSttClient.normalizeLanguageCode('ko-KR'), 'ko');
      expect(GroqSttClient.normalizeLanguageCode('vi-VN'), 'vi');
      expect(GroqSttClient.normalizeLanguageCode('auto'), isNull);
      expect(GroqSttClient.normalizeLanguageCode(''), isNull);
    });

    test('transcribeAudioFile posts multipart verbose_json and applies timeOffsetMs', () async {
      final audioFile = File('${tempDir.path}/sample.m4a');
      await audioFile.writeAsBytes(List<int>.filled(64, 1));

      FormData? capturedForm;
      String? capturedAuth;

      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            capturedAuth = options.headers['Authorization']?.toString();
            capturedForm = options.data as FormData;
            handler.resolve(
              Response<String>(
                requestOptions: options,
                statusCode: 200,
                data: jsonEncode(<String, dynamic>{
                  'text': '你好世界 再见',
                  'segments': [
                    {'id': 0, 'start': 0.5, 'end': 2.25, 'text': ' 你好世界 '},
                    {'id': 1, 'start': 3.0, 'end': 4.1, 'text': '再见'},
                  ],
                }),
              ),
            );
          },
        ),
      );

      final client = GroqSttClient(dio: dio);
      final doc = await client.transcribeAudioFile(
        audioFile: audioFile,
        apiKey: 'gsk_test_123456',
        modelId: 'whisper-large-v3-turbo',
        language: 'zh-CN',
        timeOffsetMs: 60000,
      );

      expect(capturedAuth, 'Bearer gsk_test_123456');
      expect(capturedForm, isNotNull);
      final fieldsMap = Map<String, String>.fromEntries(capturedForm!.fields);
      expect(fieldsMap['model'], 'whisper-large-v3-turbo');
      expect(fieldsMap['response_format'], 'verbose_json');
      expect(fieldsMap['timestamp_granularities[]'], 'segment');
      expect(fieldsMap['language'], 'zh');
      expect(capturedForm!.files.length, 1);

      expect(doc.items.length, 2);
      expect(doc.items[0].startMs, 60500);
      expect(doc.items[0].endMs, 62250);
      expect(doc.items[0].originalText, '你好世界');
      expect(doc.items[0].translatedText, '');
      expect(doc.items[1].startMs, 63000);
      expect(doc.items[1].endMs, 64100);
      expect(doc.items[1].originalText, '再见');
    });

    test('parses raw SRT fallback and Groq 429 retry-after hints', () {
      const srtRaw = '''
1
00:00:01,500 --> 00:00:03,000
Xin chào

2
00:00:03,500 --> 00:00:05,000
Tạm biệt
''';
      final doc = GroqSttClient.parseResponseToDocument(
        srtRaw,
        timeOffsetMs: 10000,
      );
      expect(doc.items.length, 2);
      expect(doc.items[0].startMs, 11500);
      expect(doc.items[0].endMs, 13000);
      expect(doc.items[0].originalText, 'Xin chào');

      final retryHeaderErr = DioException(
        requestOptions: RequestOptions(path: '/'),
        response: Response(
          requestOptions: RequestOptions(path: '/'),
          statusCode: 429,
          headers: Headers.fromMap({
            'retry-after': ['7.5'],
          }),
        ),
      );
      expect(
        GroqSttClient.parseRetryAfter(retryHeaderErr),
        const Duration(milliseconds: 7500),
      );
      expect(
        GroqSttClient.parseRetryAfter(
          Exception('Please try again in 4.2s on whisper-large-v3'),
        ),
        const Duration(milliseconds: 4200),
      );
    });
  });

  group('GroqSttRotationPool & SmartSttOrchestrator', () {
    test('rotates Turbo <-> V3 on same key on 429 before switching API keys', () async {
      final pool = GroqSttRotationPool();
      final audioFile = File('${tempDir.path}/chunk0.m4a');
      await audioFile.writeAsString('audio');
      final chunk = AudioChunkInfo(
        index: 0,
        startMs: 0,
        durationMs: 5000,
        file: audioFile,
      );

      final attempts = <String>[];
      final doc = await pool.transcribeChunkWithRotation(
        chunk: chunk,
        apiKeys: const ['gsk_key_1', 'gsk_key_2'],
        preferredModel: AiModelRegistry.groqWhisperTurbo,
        enableModelFallback: true,
        enableDualModelBalancing: false,
        transcribeFn: ({required chunk, required target}) async {
          attempts.add('${target.apiKey}:${target.modelId}');
          if (target.apiKey == 'gsk_key_1' &&
              target.modelId == AiModelRegistry.groqWhisperTurbo) {
            throw DioException(
              requestOptions: RequestOptions(path: '/'),
              response: Response(
                requestOptions: RequestOptions(path: '/'),
                statusCode: 429,
              ),
            );
          }
          return GroqSttClient.parseResponseToDocument(
            jsonEncode({
              'segments': [
                {'start': 0.0, 'end': 1.5, 'text': 'Đã xoay model thành công'},
              ],
            }),
          );
        },
      );

      expect(attempts, [
        'gsk_key_1:whisper-large-v3-turbo',
        'gsk_key_1:whisper-large-v3',
      ]);
      expect(doc.items.single.originalText, 'Đã xoay model thành công');
    });

    test('marks 401 dead keys and rotates straight to healthy key across chunks', () async {
      final pool = GroqSttRotationPool();
      final audioFile = File('${tempDir.path}/chunk_dead.m4a');
      await audioFile.writeAsString('audio');

      final calls = <String>[];
      Future<SubtitleDocument> runChunk(int idx) {
        return pool.transcribeChunkWithRotation(
          chunk: AudioChunkInfo(
            index: idx,
            startMs: idx * 5000,
            durationMs: 5000,
            file: audioFile,
          ),
          apiKeys: const ['gsk_dead_key', 'gsk_alive_key'],
          preferredModel: AiModelRegistry.groqWhisperTurbo,
          enableModelFallback: true,
          enableDualModelBalancing: true,
          slotIndex: idx,
          transcribeFn: ({required chunk, required target}) async {
            calls.add('$idx:${target.apiKey}:${target.modelId}');
            if (target.apiKey == 'gsk_dead_key') {
              throw DioException(
                requestOptions: RequestOptions(path: '/'),
                response: Response(
                  requestOptions: RequestOptions(path: '/'),
                  statusCode: 401,
                ),
              );
            }
            return GroqSttClient.parseResponseToDocument(
              jsonEncode({
                'segments': [
                  {'start': 0.0, 'end': 1.0, 'text': 'OK $idx'},
                ],
              }),
              timeOffsetMs: chunk.startMs,
            );
          },
        );
      }

      final doc0 = await runChunk(0);
      final doc1 = await runChunk(1);

      expect(pool.isKeyDead('gsk_dead_key'), isTrue);
      // Chunk 0 fails once on dead key then skips its alternate model and moves to alive key.
      expect(calls[0], startsWith('0:gsk_dead_key:'));
      expect(calls[1], startsWith('0:gsk_alive_key:'));
      // Chunk 1 skips gsk_dead_key immediately.
      expect(calls[2], startsWith('1:gsk_alive_key:'));
      expect(doc0.items.single.originalText, 'OK 0');
      expect(doc1.items.single.startMs, 5000);
    });

    test('dual-model balancing distributes chunks between turbo and v3', () {
      final evenModels = GroqSttRotationPool.getOrderedModels(
        preferredModel: AiModelRegistry.groqWhisperTurbo,
        enableModelFallback: true,
        enableDualModelBalancing: true,
        slotIndex: 0,
      );
      final oddModels = GroqSttRotationPool.getOrderedModels(
        preferredModel: AiModelRegistry.groqWhisperTurbo,
        enableModelFallback: true,
        enableDualModelBalancing: true,
        slotIndex: 1,
      );
      expect(evenModels, ['whisper-large-v3-turbo', 'whisper-large-v3']);
      expect(oddModels, ['whisper-large-v3', 'whisper-large-v3-turbo']);

      final fixedModels = GroqSttRotationPool.getOrderedModels(
        preferredModel: AiModelRegistry.groqWhisperV3,
        enableModelFallback: false,
        enableDualModelBalancing: false,
        slotIndex: 1,
      );
      expect(fixedModels, ['whisper-large-v3']);
    });

    test('ensureGroqSafeAudioChunks splits oversized files under threshold preserving timestamps', () async {
      final bigFile = File('${tempDir.path}/big.m4a');
      await bigFile.writeAsString('big');
      final chunks = [
        AudioChunkInfo(
          index: 0,
          startMs: 10000,
          durationMs: 300000,
          file: bigFile,
        ),
      ];

      final slicedCalls = <String>[];
      final safe = await SmartSttOrchestrator.ensureGroqSafeAudioChunks(
        chunks: chunks,
        tempDir: tempDir,
        maxBytes: 100,
        fileSizeReader: (_) async => 250,
        subSliceRunner: ({
          required String videoPath,
          required String outputPath,
          required int startMs,
          required int durationMs,
        }) async {
          slicedCalls.add('$startMs:$durationMs');
          await File(outputPath).writeAsString('sub');
          return AudioExtractResult(
            actualStartMs: startMs,
            durationMs: durationMs,
          );
        },
      );

      expect(safe.length, 3);
      expect(slicedCalls, ['0:100000', '100000:100000', '200000:100000']);
      expect(safe[0].startMs, 10000);
      expect(safe[1].startMs, 110000);
      expect(safe[2].startMs, 210000);
    });

    test('transcribeChunks optionally falls back to CapCut when Groq keys are missing and fallback enabled', () async {
      final chunkFile = File('${tempDir.path}/tiny.m4a');
      await chunkFile.writeAsString('audio');
      final chunks = [
        AudioChunkInfo(index: 0, startMs: 0, durationMs: 3000, file: chunkFile),
      ];

      await expectLater(
        SmartSttOrchestrator.transcribeChunks(
          chunks: chunks,
          tempDir: tempDir,
          sttEngine: 'groq',
          groqApiKeys: const [],
          enableGroqCapcutFallback: false,
        ),
        throwsStateError,
      );

      var capcutCalled = false;
      final fallbackItems = await SmartSttOrchestrator.transcribeChunks(
        chunks: chunks,
        tempDir: tempDir,
        sttEngine: 'groq',
        groqApiKeys: const [],
        enableGroqCapcutFallback: true,
        capcutChunkRunner: ({
          required AudioChunkInfo chunk,
          required String language,
          required bool useTranslation,
          required String translationLanguage,
          bool Function()? isCancelled,
        }) async {
          capcutCalled = true;
          return [
            SubtitleItem(
              id: 1,
              startMs: 0,
              endMs: 1000,
              originalText: 'CapCut Fallback',
            ),
          ];
        },
      );

      expect(capcutCalled, isTrue);
      expect(fallbackItems.single.originalText, 'CapCut Fallback');
    });
  });

  group('STT Engine Persistence & UI Widgets', () {
    test('SettingsRepository persists STT engine, Whisper model & rotation switches', () async {
      final s = await SettingsRepository.getInstance();
      expect(s.sttEngine, 'capcut');
      expect(s.groqSttModel, AiModelRegistry.groqWhisperTurbo);
      expect(s.groqSttConcurrency, 3);
      expect(s.enableGroqSttModelFallback, isTrue);
      expect(s.enableGroqSttDualModelBalancing, isTrue);
      expect(s.enableGroqSttCapcutFallback, isFalse);

      s.sttEngine = 'groq';
      s.groqSttModel = AiModelRegistry.groqWhisperV3;
      s.groqSttConcurrency = 7;
      s.enableGroqSttModelFallback = false;
      s.enableGroqSttDualModelBalancing = false;
      s.enableGroqSttCapcutFallback = true;

      expect(s.sttEngine, 'groq');
      expect(s.groqSttModel, 'whisper-large-v3');
      expect(s.groqSttConcurrency, 7);
      expect(s.enableGroqSttModelFallback, isFalse);
      expect(s.enableGroqSttDualModelBalancing, isFalse);
      expect(s.enableGroqSttCapcutFallback, isTrue);

      s.sttEngine = 'invalid_engine';
      expect(s.sttEngine, 'capcut');
    });

    testWidgets('SttEngineSelectorCard switches CapCut/Groq and renders both Whisper models', (tester) async {
      var engine = 'capcut';
      var model = AiModelRegistry.groqWhisperTurbo;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (ctx, setState) => Padding(
                padding: const EdgeInsets.all(16),
                child: SttEngineSelectorCard(
                  sttEngine: engine,
                  groqSttModel: model,
                  groqKeyCount: 2,
                  onSttEngineChanged: (v) => setState(() => engine = v),
                  onGroqSttModelChanged: (m) => setState(() => model = m),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('CapCut STT'), findsOneWidget);
      expect(find.text('Groq Whisper'), findsOneWidget);
      expect(find.byKey(const Key('groq_stt_model_dropdown')), findsNothing);

      await tester.tap(find.byKey(const Key('stt_engine_groq_btn')));
      await tester.pumpAndSettle();

      expect(engine, 'groq');
      expect(find.byKey(const Key('groq_stt_model_dropdown')), findsOneWidget);
      expect(
        find.textContaining('Sẵn sàng 2 Groq Key'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('groq_stt_model_dropdown')));
      await tester.pumpAndSettle();

      expect(find.textContaining('whisper-large-v3-turbo'), findsWidgets);
      expect(find.textContaining('whisper-large-v3'), findsWidgets);

      await tester.tap(find.text('whisper-large-v3').last);
      await tester.pumpAndSettle();
      expect(model, 'whisper-large-v3');
    });

    testWidgets('SettingsScreen expands STT Accordion and switches Groq Whisper controls', (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final s = await SettingsRepository.getInstance();
      s.groqApiKeys = ['gsk_alpha_1111', 'gsk_beta_2222'];

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const SettingsScreen(),
        ),
      );
      await tester.pumpAndSettle();

      final scrollable = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('Nhận diện giọng nói & Xuất SRT (STT)'),
        200,
        scrollable: scrollable,
      );
      await tester.tap(find.text('Nhận diện giọng nói & Xuất SRT (STT)'));
      await tester.pumpAndSettle();

      expect(
        find.text('CƠ CHẾ ĐẢO API KEY & MODEL GROQ WHISPER'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('stt_engine_groq_btn')));
      await tester.pumpAndSettle();
      expect(s.sttEngine, 'groq');
      expect(find.textContaining('Sẵn sàng 2 Groq Key'), findsOneWidget);
    });

    testWidgets('HongguoSettingsSheet and BilibiliSettingsSheet expose CapCut / Groq STT switch', (tester) async {
      tester.view.physicalSize = const Size(760, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final s = await SettingsRepository.getInstance();
      s.sttEngine = 'capcut';

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(body: HongguoSettingsSheet()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('NGUỒN NHẬN DIỆN GIỌNG NÓI (TẠO SRT):'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('stt_engine_groq_btn')));
      await tester.tap(find.byKey(const Key('stt_engine_groq_btn')));
      await tester.pumpAndSettle();
      expect(s.sttEngine, 'groq');

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(body: BilibiliSettingsSheet()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('NGUỒN NHẬN DIỆN GIỌNG NÓI (TẠO SRT):'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('stt_engine_capcut_btn')));
      await tester.tap(find.byKey(const Key('stt_engine_capcut_btn')));
      await tester.pumpAndSettle();
      expect(s.sttEngine, 'capcut');
    });

    test('SettingsRepository resolves direct Groq vs Gemini online translation independently for Hongguo & Bilibili', () async {
      final s = await SettingsRepository.getInstance();
      s.geminiApiKeys = ['gza_gem_1'];
      s.groqApiKeys = ['gsk_groq_1'];
      s.selectedGeminiModel = 'gemini-3.1-flash-lite';
      s.selectedGroqModel = 'qwen/qwen3.8-27b';
      s.hongguoTranslationMode = 'api_online';
      s.bilibiliTranslationMode = 'api_online';
      s.hongguoOnlineProvider = 'groq';
      s.bilibiliOnlineProvider = 'gemini';

      // Hồng Quả ưu tiên Groq -> trả về thẳng model Groq (không qua Gemini)
      expect(s.resolveHongguoTranslationEngine(), 'qwen/qwen3.8-27b');
      // Bilibili vẫn giữ Gemini độc lập
      expect(s.resolveBilibiliTranslationEngine(), 'gemini-3.1-flash-lite');

      // Tắt về CapCut Free
      s.hongguoTranslationMode = 'capcut';
      expect(s.resolveHongguoTranslationEngine(), 'capcut');
    });

    testWidgets('HongguoSettingsSheet and BilibiliSettingsSheet let user pick Groq AI & model directly under API Online', (tester) async {
      tester.view.physicalSize = const Size(760, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final s = await SettingsRepository.getInstance();
      s.geminiApiKeys = ['gem_1'];
      s.groqApiKeys = ['gsk_1'];
      s.hongguoTranslationMode = 'api_online';
      s.hongguoOnlineProvider = 'gemini';
      s.bilibiliTranslationMode = 'api_online';
      s.bilibiliOnlineProvider = 'gemini';
      s.selectedGroqModel = 'openai/gpt-oss-120b';

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(body: HongguoSettingsSheet()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('AI DỊCH ƯU TIÊN (CHẠY THẲNG TỪ ĐẦU):'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const Key('online_ai_provider_groq_btn')),
      );
      await tester.tap(find.byKey(const Key('online_ai_provider_groq_btn')));
      await tester.pumpAndSettle();

      expect(s.hongguoOnlineProvider, 'groq');
      expect(find.textContaining('Gọi thẳng Groq AI trước'), findsOneWidget);

      await tester.ensureVisible(
        find.byKey(const Key('online_ai_model_dropdown')),
      );
      await tester.tap(find.byKey(const Key('online_ai_model_dropdown')));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Qwen 3.8 27B').last);
      await tester.pumpAndSettle();
      expect(s.selectedGroqModel, 'qwen/qwen3.8-27b');
      expect(s.resolveHongguoTranslationEngine(), 'qwen/qwen3.8-27b');

      // Kiểm tra BilibiliSettingsSheet ở chiều rộng điện thoại 390px
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(body: BilibiliSettingsSheet()),
        ),
      );
      await tester.pumpAndSettle();

      expect(s.bilibiliOnlineProvider, 'gemini');
      await tester.ensureVisible(
        find.byKey(const Key('online_ai_provider_groq_btn')),
      );
      await tester.tap(find.byKey(const Key('online_ai_provider_groq_btn')));
      await tester.pumpAndSettle();
      expect(s.bilibiliOnlineProvider, 'groq');
      expect(s.resolveBilibiliTranslationEngine(), 'qwen/qwen3.8-27b');
    });

    testWidgets(
      'CustomPromptEditorSheet renders single text input, reset button, and save without chips or retranslate button',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        String? savedPrompt;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  key: const Key('open_prompt_sheet_btn'),
                  onPressed: () {
                    CustomPromptEditorSheet.show(
                      context,
                      title: 'Prompt cho phim này',
                      subtitle: 'Chỉ áp dụng cho phim này',
                      initialPrompt: 'Prompt ban đầu',
                      defaultPromptValue: 'Prompt mặc định',
                      onSave: (value) => savedPrompt = value,
                    );
                  },
                  child: const Text('Mở'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_prompt_sheet_btn')));
        await tester.pumpAndSettle();

        expect(find.text('Prompt ban đầu'), findsOneWidget);
        expect(find.byType(ActionChip), findsNothing);
        expect(
          find.byKey(const Key('custom_prompt_save_retranslate_btn')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('custom_prompt_reset_btn')));
        await tester.pumpAndSettle();
        final fieldAfterReset = tester.widget<TextField>(
          find.byKey(const Key('custom_prompt_editor_field')),
        );
        expect(fieldAfterReset.controller?.text, 'Prompt mặc định');

        await tester.enterText(
          find.byKey(const Key('custom_prompt_editor_field')),
          'Xưng hô đại hiệp/tiểu muội',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('custom_prompt_save_btn')));
        await tester.pumpAndSettle();

        expect(savedPrompt, 'Xưng hô đại hiệp/tiểu muội');
      },
    );

    test(
      'SettingsRepository isolates per-movie Hongguo prompts from global default and other films',
      () async {
        final s = await SettingsRepository.getInstance();
        expect(s.hongguoCustomPrompt, SettingsRepository.defaultHongguoPrompt);
        expect(s.resolveHongguoPromptForSeries('film_A'), s.hongguoCustomPrompt);
        expect(s.resolveHongguoPromptForSeries('film_B'), s.hongguoCustomPrompt);

        s.setHongguoSeriesPrompt(
          'film_A',
          'Phim cổ trang tu tiên, xưng hô sư tôn / đồ nhi.',
        );

        expect(
          s.resolveHongguoPromptForSeries('film_A'),
          'Phim cổ trang tu tiên, xưng hô sư tôn / đồ nhi.',
        );
        expect(s.hasHongguoSeriesPrompt('film_A'), isTrue);
        // Prompt ngoài & các phim khác giữ nguyên mặc định
        expect(s.hongguoCustomPrompt, SettingsRepository.defaultHongguoPrompt);
        expect(s.hasHongguoSeriesPrompt('film_B'), isFalse);
        expect(
          s.resolveHongguoPromptForSeries('film_B'),
          SettingsRepository.defaultHongguoPrompt,
        );

        // Reset về đúng prompt mặc định -> tự xóa override riêng của film_A
        s.setHongguoSeriesPrompt(
          'film_A',
          SettingsRepository.defaultHongguoPrompt,
        );
        expect(s.hasHongguoSeriesPrompt('film_A'), isFalse);
        expect(
          s.resolveHongguoPromptForSeries('film_A'),
          SettingsRepository.defaultHongguoPrompt,
        );
      },
    );

    testWidgets(
      'BilibiliSettingsSheet opens CustomPromptEditorSheet at phone width and persists prompt',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final s = await SettingsRepository.getInstance();
        // Legacy stored 'Zhihu' normalizes cleanly to 'Auto'
        await s.prefs.setString('selected_style', 'Zhihu');
        expect(s.selectedStyle, 'Auto');

        s.bilibiliTranslationMode = 'api_online';
        s.geminiCustomPrompt = '';
        s.selectedStyle = 'Auto';

        var retranslatedCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: BilibiliSettingsSheet(
                onRecreateSubtitles: () => retranslatedCount++,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('bilibili_prompt_editor_btn')),
        );
        await tester.tap(find.byKey(const Key('bilibili_prompt_editor_btn')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('custom_prompt_editor_field')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('custom_prompt_editor_field')),
          'Phong cách Bilibili hài hước.',
        );
        await tester.pump();
        await tester.ensureVisible(
          find.byKey(const Key('custom_prompt_save_btn')),
        );
        await tester.tap(find.byKey(const Key('custom_prompt_save_btn')));
        await tester.pumpAndSettle();

        expect(s.geminiCustomPrompt, 'Phong cách Bilibili hài hước.');
        expect(s.selectedStyle, 'custom');
        expect(retranslatedCount, 0);
      },
    );
  });
}
