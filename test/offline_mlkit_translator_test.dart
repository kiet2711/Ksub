import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
