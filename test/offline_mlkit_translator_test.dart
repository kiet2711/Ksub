import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/domain/ai/apple_translation_bridge.dart';
import 'package:ksub/domain/ai/offline_mlkit_translator.dart';
import 'package:ksub/ui/widgets/mlkit_translated_text.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    OfflineMlKitTranslator.resetForTesting();
  });

  tearDown(() {
    OfflineMlKitTranslator.resetForTesting();
  });

  group('OfflineMlKitTranslator concurrency & reliability', () {
    test(
      'single-flight initialization runs once across 20 concurrent title translations',
      () async {
        var initCalls = 0;
        final initGate = Completer<void>();

        OfflineMlKitTranslator.debugEnsureZhToViReady = () async {
          initCalls++;
          await initGate.future;
        };
        OfflineMlKitTranslator.debugZhToViHandler = (text) async {
          return 'VI:$text';
        };

        final futures = List.generate(
          20,
          (i) => OfflineMlKitTranslator.translateHongguoTitle('第${i + 1}集 标题'),
        );

        await Future<void>.delayed(Duration.zero);
        expect(initCalls, 1);

        initGate.complete();
        final results = await Future.wait(futures);

        expect(initCalls, 1);
        expect(OfflineMlKitTranslator.isZhToViReady, isTrue);
        for (var i = 0; i < 20; i++) {
          expect(results[i], 'VI:第${i + 1}集 标题');
        }
      },
    );

    test(
      'deduplicates identical in-flight titles and serializes native ML Kit calls',
      () async {
        var activeNativeCalls = 0;
        var maxConcurrentNativeCalls = 0;
        var totalNativeCalls = 0;

        OfflineMlKitTranslator.debugEnsureZhToViReady = () async {};
        OfflineMlKitTranslator.debugZhToViHandler = (text) async {
          totalNativeCalls++;
          activeNativeCalls++;
          if (activeNativeCalls > maxConcurrentNativeCalls) {
            maxConcurrentNativeCalls = activeNativeCalls;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
          activeNativeCalls--;
          return 'Dịch:$text';
        };

        final dupFutures = List.generate(
          10,
          (_) => OfflineMlKitTranslator.translateHongguoTitle('偏执发小'),
        );
        final otherFutures = List.generate(
          5,
          (i) => OfflineMlKitTranslator.translateHongguoTitle('测试视频$i'),
        );

        final dupResults = await Future.wait(dupFutures);
        final otherResults = await Future.wait(otherFutures);

        expect(maxConcurrentNativeCalls, 1);
        expect(totalNativeCalls, 6); // 1 for '偏执发小' + 5 distinct titles
        for (final r in dupResults) {
          expect(r, 'Dịch:偏执发小');
        }
        for (var i = 0; i < 5; i++) {
          expect(otherResults[i], 'Dịch:测试视频$i');
        }
      },
    );

    test(
      'resets init state on failure so retry succeeds and bumps translationRevision',
      () async {
        var attempts = 0;
        OfflineMlKitTranslator.debugEnsureZhToViReady = () async {
          attempts++;
          if (attempts == 1) {
            throw StateError('transient download failure');
          }
        };
        OfflineMlKitTranslator.debugZhToViHandler = (text) async => 'VI:$text';

        final firstResult = await OfflineMlKitTranslator.translateHongguoTitle(
          '第九集',
        );
        expect(firstResult, '第九集');
        expect(OfflineMlKitTranslator.isZhToViReady, isFalse);
        final revBeforeRetry = OfflineMlKitTranslator.translationRevision.value;

        final secondResult = await OfflineMlKitTranslator.translateHongguoTitle(
          '第九集',
        );
        expect(secondResult, 'VI:第九集');
        expect(attempts, 2);
        expect(OfflineMlKitTranslator.isZhToViReady, isTrue);
        expect(
          OfflineMlKitTranslator.translationRevision.value,
          greaterThan(revBeforeRetry),
        );
      },
    );

    testWidgets(
      'MlKitTranslatedText renders cached text at 0ms, ignores parent rebuild spam, and retries on revision',
      (tester) async {
        var handlerCalls = 0;
        var shouldFailFirst = true;

        OfflineMlKitTranslator.debugEnsureZhToViReady = () async {
          if (shouldFailFirst) {
            throw StateError('model warming up');
          }
        };
        OfflineMlKitTranslator.debugZhToViHandler = (text) async {
          handlerCalls++;
          return 'Tập 9 | Bạn thanh mai';
        };

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: _TickingParentHarness(title: '第9集 | 偏执发小'),
            ),
          ),
        );
        await tester.pump();
        // Initially failed -> displays raw title without throwing
        expect(find.text('第9集 | 偏执发小'), findsOneWidget);
        expect(handlerCalls, 0);

        // Spam 10 parent ticks (like 200ms video position updates)
        for (var i = 0; i < 10; i++) {
          await tester.tap(find.text('tick'));
          await tester.pump();
        }
        // Did NOT spam translator on rebuilds
        expect(handlerCalls, 0);

        // Now model becomes ready via another translation call -> bumps revision
        shouldFailFirst = false;
        final warmupFuture = OfflineMlKitTranslator.translateHongguoTitle('预热');
        await tester.pump();
        await tester.pumpAndSettle();
        await warmupFuture;

        expect(find.text('Tập 9 | Bạn thanh mai'), findsOneWidget);
        expect(handlerCalls, 2); // 1 for '预热' + 1 auto-retry for '第9集 | 偏执发小'

        // Mounting a second MlKitTranslatedText with the same title renders cached at 0ms
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MlKitTranslatedText(text: '第9集 | 偏执发小'),
            ),
          ),
        );
        expect(find.text('Tập 9 | Bạn thanh mai'), findsOneWidget);
        expect(handlerCalls, 2);
      },
    );

    test(
      'falls back to online translation and decodes HTML entities when ML Kit returns unchanged Chinese',
      () async {
        var fallbackCalls = 0;
        OfflineMlKitTranslator.debugEnsureZhToViReady = () async {};
        OfflineMlKitTranslator.debugZhToViHandler = (text) async => text;
        OfflineMlKitTranslator.debugOnlineFallbackHandler =
            (text, langPair) async {
          fallbackCalls++;
          expect(langPair, 'zh|vi');
          return 'Ánh bình minh &amp; cô ấy &#39;Tập 2&#39;';
        };

        final result = await OfflineMlKitTranslator.translateHongguoTitle(
          '曙光落于她眼底',
        );
        expect(result, "Ánh bình minh & cô ấy 'Tập 2'");
        expect(fallbackCalls, 1);
        expect(
          OfflineMlKitTranslator.getCachedTitle('曙光落于她眼底'),
          "Ánh bình minh & cô ấy 'Tập 2'",
        );
      },
    );

    testWidgets(
      'MlKitTranslatedText does not infinitely retry unchanged titles after model is ready',
      (tester) async {
        final callsByText = <String, int>{};
        OfflineMlKitTranslator.debugEnsureZhToViReady = () async {};
        OfflineMlKitTranslator.debugZhToViHandler = (text) async {
          callsByText[text] = (callsByText[text] ?? 0) + 1;
          if (text == '无法翻译') return text;
          return 'VI:$text';
        };

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: MlKitTranslatedText(text: '无法翻译'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(callsByText['无法翻译'], 1);
        expect(OfflineMlKitTranslator.isZhToViReady, isTrue);

        // Translating unrelated titles bumps translationRevision repeatedly
        await OfflineMlKitTranslator.translateHongguoTitle('标题甲');
        await OfflineMlKitTranslator.translateHongguoTitle('标题乙');
        await tester.pumpAndSettle();

        expect(callsByText['无法翻译'], 1);
      },
    );

    test(
      'prefers Apple Translation when available and falls back to ML Kit when Apple returns null',
      () async {
        var appleCalls = 0;
        var mlKitCalls = 0;
        AppleTranslationBridge.debugTranslateHandler =
            (text, source, target) async {
          appleCalls++;
          expect(source, 'zh');
          expect(target, 'vi');
          if (text == '苹果翻译标题') return 'Tiêu đề Apple';
          return null;
        };
        OfflineMlKitTranslator.debugEnsureZhToViReady = () async {};
        OfflineMlKitTranslator.debugZhToViHandler = (text) async {
          mlKitCalls++;
          return 'ML:$text';
        };

        final appleOut = await OfflineMlKitTranslator.translateHongguoTitle(
          '苹果翻译标题',
        );
        expect(appleOut, 'Tiêu đề Apple');
        expect(appleCalls, 1);
        expect(mlKitCalls, 0);
        expect(OfflineMlKitTranslator.isZhToViReady, isTrue);

        final fallbackOut = await OfflineMlKitTranslator.translateHongguoTitle(
          '回退标题',
        );
        expect(fallbackOut, 'ML:回退标题');
        expect(appleCalls, 2);
        expect(mlKitCalls, 1);
      },
    );

    test(
      'persists translated titles and intros across restarts with LRU cap and ignores corrupt JSON',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('ksub_tr_cache_');
        addTearDown(() async {
          OfflineMlKitTranslator.debugCacheDirectoryOverride = null;
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        OfflineMlKitTranslator.debugCacheDirectoryOverride = tempDir;
        OfflineMlKitTranslator.debugEnsureZhToViReady = () async {};
        var calls = 0;
        OfflineMlKitTranslator.debugZhToViHandler = (text) async {
          calls++;
          return 'VI:$text';
        };

        await OfflineMlKitTranslator.translateHongguoTitle('曙光落于她眼底');
        await OfflineMlKitTranslator.translateHongguoIntro('这是一段简介内容');
        expect(calls, 2);

        await OfflineMlKitTranslator.flushPersistentCache();
        final cacheFile = File(
          '${tempDir.path}${Platform.pathSeparator}ksub_translation_cache.json',
        );
        expect(await cacheFile.exists(), isTrue);

        // Simulate cold restart (clear RAM, keep override dir)
        OfflineMlKitTranslator.resetForTesting(keepCacheDirOverride: true);
        await OfflineMlKitTranslator.loadPersistentCache();

        expect(
          OfflineMlKitTranslator.getCachedTitle('曙光落于她眼底'),
          'VI:曙光落于她眼底',
        );
        expect(
          OfflineMlKitTranslator.getCachedIntro('这是一段简介内容'),
          'VI:这是一段简介内容',
        );

        // Translating again returns cached immediately with 0 handler calls
        OfflineMlKitTranslator.debugZhToViHandler = (_) async {
          calls++;
          return 'SHOULD_NOT_CALL';
        };
        expect(
          await OfflineMlKitTranslator.translateHongguoTitle('曙光落于她眼底'),
          'VI:曙光落于她眼底',
        );
        expect(
          await OfflineMlKitTranslator.translateHongguoIntro('这是一段简介内容'),
          'VI:这是一段简介内容',
        );
        expect(calls, 2);

        // Verify LRU eviction honors maxTitleCacheEntries
        OfflineMlKitTranslator.resetForTesting(keepCacheDirOverride: true);
        OfflineMlKitTranslator.debugEnsureZhToViReady = () async {};
        OfflineMlKitTranslator.debugZhToViHandler = (text) async => 'T:$text';
        for (var i = 0; i < OfflineMlKitTranslator.maxTitleCacheEntries + 5; i++) {
          await OfflineMlKitTranslator.translateHongguoTitle('片名$i');
        }
        await OfflineMlKitTranslator.flushPersistentCache();
        OfflineMlKitTranslator.resetForTesting(keepCacheDirOverride: true);
        await OfflineMlKitTranslator.loadPersistentCache();
        expect(OfflineMlKitTranslator.getCachedTitle('片名0'), isNull);
        expect(OfflineMlKitTranslator.getCachedTitle('片名4'), isNull);
        expect(
          OfflineMlKitTranslator.getCachedTitle(
            '片名${OfflineMlKitTranslator.maxTitleCacheEntries + 4}',
          ),
          'T:片名${OfflineMlKitTranslator.maxTitleCacheEntries + 4}',
        );

        // Corrupt JSON does not throw
        await cacheFile.writeAsString('{broken json');
        OfflineMlKitTranslator.resetForTesting(keepCacheDirOverride: true);
        await OfflineMlKitTranslator.loadPersistentCache();
        expect(OfflineMlKitTranslator.getCachedTitle('曙光落于她眼底'), isNull);
      },
    );
  });
}

class _TickingParentHarness extends StatefulWidget {
  final String title;

  const _TickingParentHarness({required this.title});

  @override
  State<_TickingParentHarness> createState() => _TickingParentHarnessState();
}

class _TickingParentHarnessState extends State<_TickingParentHarness> {
  int _ticks = 0;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text('tick:$_ticks'),
        TextButton(
          onPressed: () => setState(() => _ticks++),
          child: const Text('tick'),
        ),
        MlKitTranslatedText(text: widget.title),
      ],
    );
  }
}
