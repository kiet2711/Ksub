import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/domain/ai/ai_model_registry.dart';
import 'package:ksub/domain/ai/smart_ai_translator.dart';

void main() {
  group('SmartAiTranslator Tests', () {
    test('getCandidateModels returns ordered models prioritizing requested model', () {
      final translator = SmartAiTranslator(
        geminiKeys: ['gem-key-1'],
        groqKeys: ['groq-key-1'],
        initialModelId: 'gemini-3.1-flash-lite',
      );

      final geminiCandidates = translator.getCandidateModels(
        AiProvider.gemini,
        'gemini-3.1-flash-lite',
      );
      expect(
        geminiCandidates,
        equals([
          'gemini-3.1-flash-lite',
          'gemini-3.5-flash-lite',
          'gemma-4-26b-a4b-it',
          'gemma-4-31b-it',
        ]),
      );

      final geminiCandidatesReversed = translator.getCandidateModels(
        AiProvider.gemini,
        'gemini-3.5-flash-lite',
      );
      expect(
        geminiCandidatesReversed,
        equals([
          'gemini-3.5-flash-lite',
          'gemini-3.1-flash-lite',
          'gemma-4-26b-a4b-it',
          'gemma-4-31b-it',
        ]),
      );

      final groqCandidates = translator.getCandidateModels(
        AiProvider.groq,
        'openai/gpt-oss-120b',
      );
      expect(
        groqCandidates,
        equals(['openai/gpt-oss-120b', 'openai/gpt-oss-20b', 'qwen/qwen3.8-27b']),
      );
    });

    test('isRateLimitError and isDeadKeyError classify HTTP and string errors accurately', () {
      // 429 Rate limit
      final rateLimitDio = DioException(
        requestOptions: RequestOptions(path: '/'),
        response: Response(
          requestOptions: RequestOptions(path: '/'),
          statusCode: 429,
        ),
      );
      expect(SmartAiTranslator.isRateLimitError(rateLimitDio), isTrue);
      expect(SmartAiTranslator.isRateLimitError(Exception('RESOURCE_EXHAUSTED')), isTrue);
      expect(SmartAiTranslator.isRateLimitError(Exception('rate_limit_exceeded')), isTrue);

      // Dead key errors: 400 (API_KEY_INVALID), 401, 403
      final invalidKeyDio = DioException(
        requestOptions: RequestOptions(path: '/'),
        response: Response(
          requestOptions: RequestOptions(path: '/'),
          statusCode: 400,
          data: {'error': {'message': 'API_KEY_INVALID'}},
        ),
      );
      expect(SmartAiTranslator.isDeadKeyError(invalidKeyDio), isTrue);

      final unauthorizedDio = DioException(
        requestOptions: RequestOptions(path: '/'),
        response: Response(
          requestOptions: RequestOptions(path: '/'),
          statusCode: 401,
        ),
      );
      expect(SmartAiTranslator.isDeadKeyError(unauthorizedDio), isTrue);

      final forbiddenDio = DioException(
        requestOptions: RequestOptions(path: '/'),
        response: Response(
          requestOptions: RequestOptions(path: '/'),
          statusCode: 403,
        ),
      );
      expect(SmartAiTranslator.isDeadKeyError(forbiddenDio), isTrue);
    });

    test('isTargetAvailable tracks dead keys and cooldowns properly', () {
      final translator = SmartAiTranslator(
        geminiKeys: ['key-1', 'key-2'],
        groqKeys: ['groq-1'],
      );

      final target1 = const TranslationTarget(
        provider: AiProvider.gemini,
        apiKey: 'key-1',
        modelId: 'gemini-3.1-flash-lite',
      );

      expect(translator.isTargetAvailable(target1), isTrue);

      // Set cooldown on target1
      translator.markCooldown(target1, duration: const Duration(seconds: 30));
      expect(translator.isTargetAvailable(target1), isFalse);

      // Target with different model on same key is still available
      final target1AlternativeModel = const TranslationTarget(
        provider: AiProvider.gemini,
        apiKey: 'key-1',
        modelId: 'gemini-3.5-flash-lite',
      );
      expect(translator.isTargetAvailable(target1AlternativeModel), isTrue);

      // Mark key as dead
      translator.markDeadKey('key-1');
      expect(translator.isTargetAvailable(target1AlternativeModel), isFalse);
    });

    test('fallback from model 3.1 to 3.5 on SAME KEY when 429 occurs', () async {
      final requestedModels = <String>[];
      final requestedKeys = <String>[];

      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final uri = options.uri.toString();
            if (uri.contains('gemini-3.1-flash-lite')) {
              requestedModels.add('gemini-3.1-flash-lite');
              requestedKeys.add(options.uri.queryParameters['key'] ?? '');
              return handler.reject(
                DioException(
                  requestOptions: options,
                  response: Response(
                    requestOptions: options,
                    statusCode: 429,
                    data: 'RESOURCE_EXHAUSTED',
                  ),
                ),
              );
            } else if (uri.contains('gemini-3.5-flash-lite')) {
              requestedModels.add('gemini-3.5-flash-lite');
              requestedKeys.add(options.uri.queryParameters['key'] ?? '');
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'candidates': [
                      {
                        'content': {
                          'parts': [
                            {
                              'text':
                                  '1\n00:00:01,000 --> 00:00:03,000\nXin chào bạn\n\n',
                            },
                          ],
                        },
                      },
                    ],
                  },
                ),
              );
            }
            return handler.next(options);
          },
        ),
      );

      final translator = SmartAiTranslator(
        geminiKeys: ['gem-key-A', 'gem-key-B'],
        groqKeys: ['groq-key-1'],
        initialModelId: 'gemini-3.1-flash-lite',
        enableSmartModelFallback: true,
        dio: dio,
      );

      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 1000,
          endMs: 3000,
          originalText: 'Hello friend',
        ),
      ]);

      final result = await translator.translateSubtitles(
        document: doc,
        threadCount: 1,
      );

      expect(result.items.first.translatedText, equals('Xin chào bạn'));
      // Verify that 3.1 was tried first, then 3.5 on the SAME key ('gem-key-A')
      expect(requestedModels, equals(['gemini-3.1-flash-lite', 'gemini-3.5-flash-lite']));
      expect(requestedKeys, equals(['gem-key-A', 'gem-key-A']));
    });

    test('Cross-provider fallback to Groq when all Gemini models fail with 429', () async {
      final providersCalled = <String>[];

      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final uri = options.uri.toString();
            if (uri.contains('googleapis.com')) {
              providersCalled.add('gemini');
              return handler.reject(
                DioException(
                  requestOptions: options,
                  response: Response(
                    requestOptions: options,
                    statusCode: 429,
                    data: 'RESOURCE_EXHAUSTED',
                  ),
                ),
              );
            } else if (uri.contains('api.groq.com')) {
              providersCalled.add('groq');
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'choices': [
                      {
                        'message': {
                          'content':
                              '1\n00:00:01,000 --> 00:00:03,000\nBản dịch từ Groq AI\n\n',
                        },
                      },
                    ],
                  },
                ),
              );
            }
            return handler.next(options);
          },
        ),
      );

      final translator = SmartAiTranslator(
        geminiKeys: ['gem-key-1'],
        groqKeys: ['groq-key-1'],
        initialModelId: 'gemini-3.1-flash-lite',
        enableCrossProviderFallback: true,
        dio: dio,
      );

      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 1000,
          endMs: 3000,
          originalText: 'Hello world',
        ),
      ]);

      final result = await translator.translateSubtitles(
        document: doc,
        threadCount: 1,
      );

      expect(result.items.first.translatedText, equals('Bản dịch từ Groq AI'));
      expect(providersCalled, contains('gemini'));
      expect(providersCalled, contains('groq'));
    });

    test('Punctuation-only response (. or ?) automatically falls back to original text or interjection', () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'candidates': [
                    {
                      'content': {
                        'parts': [
                          {
                            'text':
                                '1\n00:00:01,000 --> 00:00:03,000\n.\n\n'
                                '2\n00:00:03,500 --> 00:00:05,000\n...\n\n',
                          },
                        ],
                      },
                    },
                  ],
                },
              ),
            );
          },
        ),
      );

      final translator = SmartAiTranslator(
        geminiKeys: ['gem-key-1'],
        initialModelId: 'gemini-3.1-flash-lite',
        dio: dio,
      );

      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 1000,
          endMs: 3000,
          originalText: '你到底想怎么样！', // Câu thoại dài bị Gemini trả về dấu "."
        ),
        SubtitleItem(
          id: 2,
          startMs: 3500,
          endMs: 5000,
          originalText: '啊', // Thán từ ngắn bị trả về "..."
        ),
      ]);

      final result = await translator.translateSubtitles(
        document: doc,
        threadCount: 1,
      );

      // Câu thoại dài không bị để lại dấu chấm "." mà fallback về câu gốc
      expect(result.items[0].translatedText, equals('你到底想怎么样！'));
      // Thán từ ngắn "啊" được tra bảng interjection thành "A!"
      expect(result.items[1].translatedText, equals('A!'));
    });

    test('translateItems translates a map of failed items properly', () async {
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'candidates': [
                    {
                      'content': {
                        'parts': [
                          {
                            'text':
                                '1\n00:00:00,000 --> 00:00:01,000\nTôi hiểu rồi\n\n'
                                '2\n00:00:00,000 --> 00:00:01,000\nĐược thôi\n\n',
                          },
                        ],
                      },
                    },
                  ],
                },
              ),
            );
          },
        ),
      );

      final translator = SmartAiTranslator(
        geminiKeys: ['gem-key-1'],
        initialModelId: 'gemini-3.1-flash-lite',
        dio: dio,
      );

      final map = {1: '我明白了', 2: '好吧'};
      final results = await translator.translateItems(items: map);

      expect(results[1], equals('Tôi hiểu rồi'));
      expect(results[2], equals('Được thôi'));
    });

    test('Fast cross-provider circuit breaker switches to Groq after 2 consecutive Gemini timeouts', () async {
      final providersCalled = <String>[];
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final uri = options.uri.toString();
            if (uri.contains('googleapis.com')) {
              providersCalled.add('gemini');
              return handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.receiveTimeout,
                  message: 'The request took longer than 35000ms',
                ),
              );
            } else if (uri.contains('api.groq.com')) {
              providersCalled.add('groq');
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'choices': [
                      {
                        'message': {
                          'content': '1\n00:00:00,000 --> 00:00:01,000\nNhảy nhanh sang Groq\n',
                        },
                      },
                    ],
                  },
                ),
              );
            }
            return handler.next(options);
          },
        ),
      );

      final translator = SmartAiTranslator(
        geminiKeys: ['gem-1', 'gem-2', 'gem-3'],
        groqKeys: ['groq-1'],
        initialModelId: 'gemini-3.1-flash-lite',
        enableCrossProviderFallback: true,
        dio: dio,
      );

      final doc = SubtitleDocument([
        SubtitleItem(id: 1, startMs: 0, endMs: 1000, originalText: 'Fast failover'),
      ]);
      final result = await translator.translateSubtitles(
        document: doc,
        threadCount: 1,
      );

      expect(result.items.first.translatedText, 'Nhảy nhanh sang Groq');
      expect(providersCalled, equals(['gemini', 'gemini', 'groq']));
    });

    test(
      'Groq direct mode keeps selected lead model without mixing small 20b model and sends unified Vietnamese user prompt',
      () async {
        final modelsCalled = <String>[];
        final systemPrompts = <String>[];
        final userPrompts = <String>[];

        final dio = Dio();
        dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              final data = Map<String, dynamic>.from(options.data as Map);
              final model = data['model'] as String;
              final messages = (data['messages'] as List)
                  .map((e) => Map<String, dynamic>.from(e as Map))
                  .toList();
              final systemContent = messages[0]['content'] as String;
              final userContent = messages[1]['content'] as String;

              modelsCalled.add(model);
              systemPrompts.add(systemContent);
              userPrompts.add(userContent);

              final jsonStart = userContent.indexOf('{');
              final decoded = jsonDecode(
                userContent.substring(jsonStart).trim(),
              );
              final payloadItems = decoded is Map
                  ? (decoded['items'] as List? ?? const [])
                  : (decoded as List);

              final buffer = StringBuffer();
              for (final entry in payloadItems) {
                final id = (entry as Map)['id'];
                buffer.writeln(id);
                buffer.writeln('00:00:00,000 --> 00:00:01,000');
                buffer.writeln('Dịch $id');
                buffer.writeln();
              }

              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'choices': [
                      {
                        'message': {'content': buffer.toString()},
                      },
                    ],
                  },
                ),
              );
            },
          ),
        );

        final translator = SmartAiTranslator(
          geminiKeys: const [],
          groqKeys: const ['gsk-1', 'gsk-2'],
          initialModelId: 'openai/gpt-oss-120b',
          enableDualModelBalancing: true,
          dio: dio,
        );

        final doc = SubtitleDocument(
          List.generate(
            15,
            (i) => SubtitleItem(
              id: i + 1,
              startMs: i * 1000,
              endMs: (i + 1) * 1000,
              originalText: '第${i + 1}句测试台词',
            ),
          ),
        );

        final result = await translator.translateSubtitles(
          document: doc,
          chunkSize: 5,
          threadCount: 3,
          stylePreset: 'Auto',
          customPrompt: 'Giữ nguyên danh xưng Tổng tài.',
        );

        expect(modelsCalled.length, equals(3));
        expect(modelsCalled.toSet(), equals({'openai/gpt-oss-120b'}));
        expect(
          systemPrompts.every(
            (s) =>
                s.contains('BỐI CẢNH TÁC PHẨM') &&
                !s.contains('Zhihu vả mặt kịch tính'),
          ),
          isTrue,
        );
        expect(
          userPrompts.every(
            (u) => u.contains('PHIÊN ÂM TẤT CẢ HỌ TÊN NHÂN VẬT SANG HÁN VIỆT'),
          ),
          isTrue,
        );
        expect(result.items.length, equals(15));
        expect(result.items.first.translatedText, equals('Dịch 1'));
        expect(result.items.last.translatedText, equals('Dịch 15'));
      },
    );
  });
}
