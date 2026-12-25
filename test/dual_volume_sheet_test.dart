import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/ui/player/dual_volume_sheet.dart';

void main() {
  testWidgets(
    'DualVolumeSheet updates slider, percentages, and tap-to-mute live inside modal bottom sheet',
    (tester) async {
      double latestOrig = 0.25;
      double latestAi = 1.0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: context,
                    backgroundColor: Colors.transparent,
                    isScrollControlled: true,
                    builder: (_) => DualVolumeSheet(
                      originalVolume: latestOrig,
                      aiVolume: latestAi,
                      onOriginalVolumeChanged: (v) => latestOrig = v,
                      onAiVolumeChanged: (v) => latestAi = v,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Âm thanh'), findsOneWidget);
      expect(find.text('Video gốc'), findsOneWidget);
      expect(find.text('Giọng AI'), findsOneWidget);
      expect(find.text('25%'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      // Tap label on AI volume -> toggles to 0% and back to 100%
      await tester.tap(find.byKey(const Key('ai_vol_mute_toggle')));
      await tester.pump();
      expect(latestAi, 0.0);
      expect(find.text('0%'), findsOneWidget);

      await tester.tap(find.byKey(const Key('ai_vol_mute_toggle')));
      await tester.pump();
      expect(latestAi, 1.0);
      expect(find.text('100%'), findsOneWidget);

      // Drag original video slider to the right -> value and label increase live
      final origSlider = find.byType(Slider).first;
      await tester.drag(origSlider, const Offset(120, 0));
      await tester.pump();

      expect(latestOrig, greaterThan(0.25));
      expect(
        tester.widget<Slider>(origSlider).value,
        closeTo(latestOrig, 0.0001),
      );
      expect(find.text('${(latestOrig * 100).round()}%'), findsOneWidget);
    },
  );

  testWidgets(
    'DualVolumeSheet voice tuning presets and reset update callbacks live',
    (tester) async {
      double latestPitch = 1.0;
      double latestWarmth = 0.0;
      double latestBrightness = 0.0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: context,
                    backgroundColor: Colors.transparent,
                    isScrollControlled: true,
                    builder: (_) => DualVolumeSheet(
                      originalVolume: 0.25,
                      aiVolume: 1.0,
                      voicePitch: latestPitch,
                      voiceWarmth: latestWarmth,
                      voiceBrightness: latestBrightness,
                      onOriginalVolumeChanged: (_) {},
                      onAiVolumeChanged: (_) {},
                      onVoiceToneChanged: ({
                        required pitch,
                        required warmth,
                        required brightness,
                      }) {
                        latestPitch = pitch;
                        latestWarmth = warmth;
                        latestBrightness = brightness;
                      },
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Chất giọng AI'), findsOneWidget);
      await tester.tap(find.text('Bớt the thé'));
      await tester.pump();
      expect(latestPitch, closeTo(0.94, 0.001));
      expect(latestWarmth, closeTo(0.45, 0.001));
      expect(latestBrightness, closeTo(-0.45, 0.001));

      await tester.tap(find.text('Đặt lại'));
      await tester.pump();
      expect(latestPitch, 1.0);
      expect(latestWarmth, 0.0);
      expect(latestBrightness, 0.0);
    },
  );

  testWidgets(
    'DualVolumeSheet cumulative sync offset accumulates fixed total across steps, reopen, custom input, and reset',
    (tester) async {
      int latestOffsetMs = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: context,
                    backgroundColor: Colors.transparent,
                    isScrollControlled: true,
                    builder: (_) => DualVolumeSheet(
                      originalVolume: 0.25,
                      aiVolume: 1.0,
                      ttsSyncOffsetMs: latestOffsetMs,
                      onOriginalVolumeChanged: (_) {},
                      onAiVolumeChanged: (_) {},
                      onTtsSyncOffsetChanged: (offsetMs) async {
                        latestOffsetMs = offsetMs;
                      },
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Đồng bộ giọng đọc'), findsOneWidget);
      expect(find.text('0.0s'), findsOneWidget);
      expect(find.text('Khớp đúng phụ đề'), findsOneWidget);

      // Step +1s, then switch step to 0,1s and step +0,1s -> cumulative +1.1s
      await tester.ensureVisible(find.byKey(const Key('tts_sync_step_1000')));
      await tester.tap(find.byKey(const Key('tts_sync_step_1000')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('tts_sync_increment')));
      await tester.pump();
      expect(latestOffsetMs, 1000);
      expect(find.text('+1.0s'), findsOneWidget);
      expect(find.text('Đọc muộn hơn phụ đề'), findsOneWidget);

      await tester.tap(find.byKey(const Key('tts_sync_step_100')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('tts_sync_increment')));
      await tester.pump();
      expect(latestOffsetMs, 1100);
      expect(find.text('+1.1s'), findsOneWidget);
      expect(find.text('Đọc muộn hơn phụ đề'), findsOneWidget);

      // Close sheet and reopen -> fixed cumulative total +1.1s remains displayed
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('+1.1s'), findsOneWidget);
      expect(find.text('Đọc muộn hơn phụ đề'), findsOneWidget);

      // Optional custom fixed seconds input (tap center readout)
      await tester.ensureVisible(find.byKey(const Key('tts_sync_readout')));
      await tester.tap(find.byKey(const Key('tts_sync_readout')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '-0,3');
      await tester.pump();
      await tester.ensureVisible(find.text('Áp dụng'));
      await tester.tap(find.text('Áp dụng'));
      await tester.pump();
      expect(latestOffsetMs, -300);
      expect(find.text('-0.3s'), findsOneWidget);
      expect(find.text('Đọc sớm hơn phụ đề'), findsOneWidget);

      await tester.ensureVisible(find.text('Về 0s'));
      await tester.tap(find.text('Về 0s'));
      await tester.pump();
      expect(latestOffsetMs, 0);
      expect(find.text('0.0s'), findsOneWidget);
      expect(find.text('Khớp đúng phụ đề'), findsOneWidget);
    },
  );

  testWidgets(
    'DualVolumeSheet preserves cumulative offset during slow async sync callbacks',
    (tester) async {
      int latestOffsetMs = 0;
      final firstCallback = Completer<void>();
      var callCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: context,
                    backgroundColor: Colors.transparent,
                    isScrollControlled: true,
                    builder: (_) => StatefulBuilder(
                      builder: (context, setSheetState) => DualVolumeSheet(
                        originalVolume: 0.25,
                        aiVolume: 1.0,
                        ttsSyncOffsetMs: latestOffsetMs,
                        onOriginalVolumeChanged: (_) {},
                        onAiVolumeChanged: (_) {},
                        onTtsSyncOffsetChanged: (offsetMs) async {
                          callCount++;
                          if (callCount == 1) {
                            await firstCallback.future;
                          }
                          latestOffsetMs = offsetMs;
                          setSheetState(() {});
                        },
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('tts_sync_step_1000')));
      await tester.tap(find.byKey(const Key('tts_sync_step_1000')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('tts_sync_increment')));
      await tester.pump();
      expect(find.text('+1.0s'), findsOneWidget);

      // Before first async callback finishes, switch step to 0,1s and increment again
      await tester.tap(find.byKey(const Key('tts_sync_step_100')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('tts_sync_increment')));
      await tester.pump();
      expect(find.text('+1.1s'), findsOneWidget);

      // Completing first callback must not revert displayed offset from +1.1s back to +1.0s or 0.0s
      firstCallback.complete();
      await tester.pumpAndSettle();
      expect(latestOffsetMs, 1100);
      expect(find.text('+1.1s'), findsOneWidget);
    },
  );
}
