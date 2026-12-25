import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/ui/player/subtitle_control_sheet.dart';
import 'package:ksub/ui/player/subtitle_overlay.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SettingsRepository settings;

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (MethodCall methodCall) async => '',
        );
    SharedPreferences.setMockInitialValues({});
    settings = await SettingsRepository.getInstance();
  });

  Widget buildSheetHost({
    VoidCallback? onRetranslateSubOnly,
    VoidCallback? onRetranslateWithDubbing,
    VoidCallback? onEditPositionOnVideo,
    bool isRetranslating = false,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  backgroundColor: Colors.transparent,
                  isScrollControlled: true,
                  builder: (_) => SubtitleControlSheet(
                    settings: settings,
                    onChanged: () {},
                    onRetranslateSubOnly: onRetranslateSubOnly,
                    onRetranslateWithDubbing: onRetranslateWithDubbing,
                    onEditPositionOnVideo: onEditPositionOnVideo,
                    isRetranslating: isRetranslating,
                  ),
                );
              },
              child: const Text('Mở bảng'),
            ),
          ),
        ),
      ),
    );
  }

  void configurePortraitViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('Hides retranslate card when callbacks are not provided', (
    tester,
  ) async {
    configurePortraitViewport(tester);
    await tester.pumpWidget(buildSheetHost());
    await tester.tap(find.text('Mở bảng'));
    await tester.pumpAndSettle();

    expect(find.text('Phụ đề'), findsOneWidget);
    expect(find.text('Làm lại tập này'), findsNothing);
    expect(find.text('Dịch lại'), findsNothing);
    expect(find.text('Dịch + lồng tiếng'), findsNothing);
  });

  testWidgets(
    'Shows both retranslate buttons, closes sheet, and invokes matching callbacks',
    (tester) async {
      configurePortraitViewport(tester);
      var subOnlyCount = 0;
      var subDubCount = 0;

      await tester.pumpWidget(
        buildSheetHost(
          onRetranslateSubOnly: () => subOnlyCount++,
          onRetranslateWithDubbing: () => subDubCount++,
        ),
      );

      await tester.tap(find.text('Mở bảng'));
      await tester.pumpAndSettle();

      expect(find.text('Làm lại tập này'), findsOneWidget);
      expect(find.text('Dịch lại'), findsOneWidget);
      expect(find.text('Dịch + lồng tiếng'), findsOneWidget);

      await tester.tap(find.text('Dịch lại'));
      await tester.pumpAndSettle();
      expect(subOnlyCount, equals(1));
      expect(subDubCount, equals(0));
      expect(find.text('Làm lại tập này'), findsNothing);

      await tester.tap(find.text('Mở bảng'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Dịch + lồng tiếng'));
      await tester.pumpAndSettle();
      expect(subOnlyCount, equals(1));
      expect(subDubCount, equals(1));
      expect(find.text('Làm lại tập này'), findsNothing);
    },
  );

  testWidgets('Disables both retranslate buttons while episode is translating', (
    tester,
  ) async {
    configurePortraitViewport(tester);
    var tapped = false;

    await tester.pumpWidget(
      buildSheetHost(
        onRetranslateSubOnly: () => tapped = true,
        onRetranslateWithDubbing: () => tapped = true,
        isRetranslating: true,
      ),
    );

    await tester.tap(find.text('Mở bảng'));
    await tester.pumpAndSettle();

    expect(find.text('Đang dịch lại tập hiện tại...'), findsOneWidget);
    await tester.tap(find.text('Dịch lại'));
    await tester.tap(find.text('Dịch + lồng tiếng'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Làm lại tập này'), findsOneWidget);
  });

  testWidgets(
    'Toggles bilingual mode, adjusts font size, triggers live position editor, and configures background & color',
    (tester) async {
      configurePortraitViewport(tester);
      settings.subtitleFontSize = 13.0;
      settings.subtitleMode = 'translated';
      var editPosCount = 0;

      await tester.pumpWidget(
        buildSheetHost(
          onEditPositionOnVideo: () => editPosCount++,
        ),
      );
      await tester.tap(find.text('Mở bảng'));
      await tester.pumpAndSettle();

      // Song ngữ switch
      expect(find.text('Đang hiện bản dịch'), findsOneWidget);
      await tester.tap(find.byKey(const Key('subtitle_bilingual_switch')));
      await tester.pumpAndSettle();
      expect(settings.subtitleMode, 'bilingual');
      expect(find.text('Đang hiện song ngữ'), findsOneWidget);

      await tester.tap(find.byKey(const Key('subtitle_bilingual_switch')));
      await tester.pumpAndSettle();
      expect(settings.subtitleMode, 'translated');
      expect(find.text('Đang hiện bản dịch'), findsOneWidget);

      // Cỡ chữ stepper
      expect(find.text('13'), findsOneWidget);
      await tester.tap(find.byKey(const Key('sub_font_inc')));
      await tester.pump();
      expect(settings.subtitleFontSize, 14.0);
      expect(find.text('14'), findsOneWidget);

      await tester.tap(find.byKey(const Key('sub_font_dec')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('sub_font_dec')));
      await tester.pump();
      expect(settings.subtitleFontSize, 12.0);
      expect(find.text('12'), findsOneWidget);

      // Nền chữ style picker (Tắt -> Phủ mờ -> Viền đậm)
      await tester.tap(find.byKey(const Key('sub_bg_tile')));
      await tester.pumpAndSettle();
      expect(find.text('Kiểu nền phụ đề'), findsOneWidget);
      expect(find.text('Phủ mờ'), findsOneWidget);
      expect(find.text('Hộp đen'), findsOneWidget);
      expect(find.text('Nền tối'), findsOneWidget);
      expect(find.text('Viền đậm'), findsOneWidget);

      await tester.tap(find.text('Phủ mờ'));
      await tester.pumpAndSettle();
      expect(
        settings.subtitleBackgroundStyle,
        SettingsRepository.subtitleBgFrostedBlur,
      );
      expect(settings.isBlackBoxEnabled, isTrue);
      expect(find.text('Độ mờ'), findsOneWidget);

      await tester.tap(find.text('Viền đậm'));
      await tester.pumpAndSettle();
      expect(
        settings.subtitleBackgroundStyle,
        SettingsRepository.subtitleBgBoldOutline,
      );
      expect(settings.isBlackBoxEnabled, isFalse);

      // Màu chữ swatch
      await tester.ensureVisible(
        find.byKey(const Key('sub_color_swatch_#FFE066')),
      );
      await tester.tap(find.byKey(const Key('sub_color_swatch_#FFE066')));
      await tester.pump();
      expect(settings.subtitleColorHex, '#FFE066');

      // Vị trí tile closes sheet and invokes live position callback
      await tester.ensureVisible(find.byKey(const Key('sub_position_tile')));
      await tester.tap(find.byKey(const Key('sub_position_tile')));
      await tester.pumpAndSettle();
      expect(editPosCount, 1);
      expect(find.text('Phụ đề'), findsNothing);
    },
  );

  testWidgets(
    'SubtitleOverlay renders frosted blur & custom color and SubtitlePositionDemoOverlay updates position live',
    (tester) async {
      configurePortraitViewport(tester);
      settings.subtitleBackgroundStyle =
          SettingsRepository.subtitleBgFrostedBlur;
      settings.subtitleColorHex = '#FFE066';
      settings.subtitleMode = 'translated';
      settings.subtitlePosPortrait = 0.24;

      final doc = SubtitleDocument([
        SubtitleItem(
          id: 1,
          startMs: 0,
          endMs: 2000,
          originalText: '别着凉了',
          translatedText: 'Đừng để bị cảm lạnh.',
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                SubtitleOverlay(
                  document: doc,
                  currentPositionMs: 500,
                  settings: settings,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(BackdropFilter), findsOneWidget);
      final renderedText = tester.widget<Text>(
        find.text('Đừng để bị cảm lạnh.'),
      );
      expect(renderedText.style?.color, const Color(0xFFFFE066));

      var doneCalled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SubtitlePositionDemoOverlay(
                settings: settings,
                onPositionChanged: (newPos, isLandscape) {
                  setState(() {
                    settings.setSubtitlePosition(
                      newPos,
                      isLandscape: isLandscape,
                    );
                  });
                },
                onDone: () => doneCalled = true,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Vị trí (Dọc): 24%'), findsOneWidget);
      expect(find.text('Đừng để bị cảm lạnh.'), findsOneWidget);

      await tester.drag(
        find.byType(SubtitlePositionDemoOverlay),
        const Offset(0, -120),
      );
      await tester.pump();
      expect(settings.getSubtitlePosition(isLandscape: false), greaterThan(0.24));

      await tester.tap(find.text('Mặc định'));
      await tester.pump();
      expect(
        settings.getSubtitlePosition(isLandscape: false),
        closeTo(SettingsRepository.defaultPortraitSubtitlePosition, 0.001),
      );

      await tester.tap(find.text('Xong'));
      await tester.pump();
      expect(doneCalled, isTrue);
    },
  );
}
