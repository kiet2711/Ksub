import 'dart:io';

import 'package:ksub/data/api/gemini_translator.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/domain/ai/ai_model_registry.dart';
import 'package:ksub/domain/ai/smart_ai_translator.dart';
import 'package:ksub/ui/settings/settings_screen.dart';
import 'package:ksub/ui/theme/app_theme.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _CapturingAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;

  _CapturingAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options);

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
    tempDir = await Directory.systemTemp.createTemp('ksub_gemma_test_');
    SharedPreferences.setMockInitialValues({});
    AiModelRegistry.updateCustomModels(geminiModels: const []);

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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    AiModelRegistry.updateCustomModels(geminiModels: const []);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('registry includes Gemma 4 models and routes provider correctly', () {
    final ids = AiModelRegistry.allGeminiModels.map((m) => m.id).toList();
    expect(ids, contains('gemma-4-26b-a4b-it'));
    expect(ids, contains('gemma-4-31b-it'));

    expect(AiModelRegistry.isGemmaModel('gemma-4-26b-a4b-it'), isTrue);
    expect(AiModelRegistry.isGemmaModel('models/gemma-4-31b-it'), isTrue);
    expect(AiModelRegistry.isGeminiFamily('gemma-4-26b-a4b-it'), isTrue);
    expect(AiModelRegistry.detectProvider('gemma-4-31b-it'), AiProvider.gemini);
    expect(
      AiModelRegistry.normalizeModelId('models/gemma-4-26b-a4b-it'),
      'gemma-4-26b-a4b-it',
    );
  });

  test('SettingsRepository persists custom Gemini models and notifies registry', () async {
    final settings = await SettingsRepository.getInstance();
    var notifications = 0;
    void listener() => notifications++;
    AiModelRegistry.customModelsRevision.addListener(listener);
    addTearDown(() => AiModelRegistry.customModelsRevision.removeListener(listener));

    settings.addCustomGeminiModel('models/gemini-4.0-flash');

    expect(settings.customGeminiModels, contains('gemini-4.0-flash'));
    expect(
      AiModelRegistry.allGeminiModels.map((m) => m.id),
      contains('gemini-4.0-flash'),
    );
    expect(notifications, greaterThanOrEqualTo(1));

    settings.selectedGeminiModel = 'gemini-4.0-flash';
    settings.removeCustomGeminiModel('gemini-4.0-flash');
    expect(settings.customGeminiModels, isNot(contains('gemini-4.0-flash')));
    expect(settings.selectedGeminiModel, 'gemini-3.5-flash-lite');
  });

  test('GeminiTranslator handles Gemma 4 REST format and filters thought parts', () async {
    final capturedBodies = <Map<String, dynamic>>[];
    final dio = Dio();
    dio.httpClientAdapter = _CapturingAdapter((options) async {
      capturedBodies.add(Map<String, dynamic>.from(options.data as Map));
      return ResponseBody.fromString(
        '{"candidates":[{"content":{"parts":[{"thought":true,"text":"thinking..."},{"text":"{\\"items\\":[{\\"id\\":1,\\"translation\\":\\"Xin chao\\"}]}"}]}}]}',
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });

    final translator = GeminiTranslator(
      apiKeys: ['AIzaTestKey'],
      modelId: 'models/gemma-4-26b-a4b-it',
      dio: dio,
    );

    final raw = await translator.callGeminiRestApi(
      '{"items":[{"id":1,"text":"Hello"}]}',
      'System rules',
      'AIzaTestKey',
      requestJson: true,
    );

    expect(raw, '{"items":[{"id":1,"translation":"Xin chao"}]}');
    expect(capturedBodies, hasLength(1));
    final body = capturedBodies.first;
    expect(body.containsKey('systemInstruction'), isFalse);
    final genConfig = body['generationConfig'] as Map;
    expect(genConfig.containsKey('responseSchema'), isFalse);
    expect(genConfig.containsKey('responseMimeType'), isFalse);
    final userText =
        ((body['contents'] as List).first['parts'] as List).first['text']
            as String;
    expect(userText, contains('System rules'));
    expect(userText, contains('Hello'));
  });

  test('SmartAiTranslator preserves Gemma 4 as primary Gemini candidate', () {
    final coordinator = SmartAiTranslator(
      geminiKeys: ['AIzaTestKey'],
      initialModelId: 'gemma-4-31b-it',
    );
    final candidates = coordinator.getCandidateModels(
      AiProvider.gemini,
      'gemma-4-31b-it',
    );
    expect(candidates.first, 'gemma-4-31b-it');
    expect(candidates, containsAll(['gemini-3.1-flash-lite', 'gemini-3.5-flash-lite']));
  });

  test('SmartAiTranslator rotates model on 429 then rotates key on exhaustion', () async {
    final calls = <String>[];
    final dio = Dio();
    dio.httpClientAdapter = _CapturingAdapter((options) async {
      final path = options.uri.path;
      final key = options.uri.queryParameters['key'] ?? '';
      calls.add('$key|$path');

      // Key1 hits 429 on every model; Key2 hits 429 on first model then succeeds on fallback model.
      if (key == 'KEY_1' || path.contains('gemma-4-31b-it')) {
        return ResponseBody.fromString(
          '{"error":{"code":429,"message":"Rate limit"}}',
          429,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
      }

      return ResponseBody.fromString(
        '{"candidates":[{"content":{"parts":[{"text":"{\\"items\\":[{\\"id\\":1,\\"translation\\":\\"Da xoay key va model\\"}]}"}]}}]}',
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });

    final translator = SmartAiTranslator(
      geminiKeys: ['KEY_1', 'KEY_2'],
      initialModelId: 'gemma-4-31b-it',
      enableSmartModelFallback: true,
      enableDualModelBalancing: false,
      dio: dio,
    );

    final doc = SubtitleDocument([
      SubtitleItem(id: 1, startMs: 0, endMs: 1000, originalText: '你好'),
    ]);

    await translator.translateSubtitles(
      document: doc,
      chunkSize: 1,
      threadCount: 1,
      enableCheckpoint: false,
    );

    expect(doc.items.first.translatedText, 'Da xoay key va model');
    expect(
      calls.any((c) => c.startsWith('KEY_1|') && c.contains('gemma-4-31b-it')),
      isTrue,
    );
    expect(
      calls.any((c) => c.startsWith('KEY_1|') && c.contains('gemini-3.5-flash-lite')),
      isTrue,
    );
    expect(
      calls.any((c) => c.startsWith('KEY_2|') && !c.contains('gemma-4-31b-it')),
      isTrue,
    );
  });

  test('SmartAiTranslator recognizes timeout and HTTP 502 server unavailable errors', () {
    expect(
      SmartAiTranslator.isServerUnavailableError(
        Exception(
          'Gemini API lỗi: The request connection took longer than 0:01:30.000000. It was aborted.',
        ),
      ),
      isTrue,
    );
    expect(
      SmartAiTranslator.isServerUnavailableError(
        Exception('Gemini API lỗi HTTP 502: Bad error'),
      ),
      isTrue,
    );
  });

  testWidgets('SettingsScreen allows hot-adding custom model without rebuild', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const SettingsScreen(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('AI Dịch thuật (Gemini)'));
    await tester.pumpAndSettle();

    final verticalScrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('Thêm Model ID mới (không cần build lại app):'),
      200,
      scrollable: verticalScrollable,
    );
    await tester.ensureVisible(
      find.text('Thêm Model ID mới (không cần build lại app):'),
    );
    await tester.pumpAndSettle();

    await tester.enterText(
      find.widgetWithText(TextField, 'vd: gemma-4-12b-it, gemini-4-flash...'),
      'gemma-4-custom-it',
    );
    await tester.ensureVisible(find.text('Thêm'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Thêm'));
    await tester.pumpAndSettle();

    final settings = await SettingsRepository.getInstance();
    expect(settings.customGeminiModels, contains('gemma-4-custom-it'));
    expect(settings.selectedGeminiModel, 'gemma-4-custom-it');
  });
}
