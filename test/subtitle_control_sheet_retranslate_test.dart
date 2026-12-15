import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/ui/player/subtitle_control_sheet.dart';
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
                  isScrollControlled: true,
                  builder: (_) => SubtitleControlSheet(
                    settings: settings,
                    onChanged: () {},
                    onRetranslateSubOnly: onRetranslateSubOnly,
                    onRetranslateWithDubbing: onRetranslateWithDubbing,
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

    expect(find.text('Tạo Lại Phụ Đề Tập Này'), findsNothing);
    expect(find.text('Sub lại (Vietsub)'), findsNothing);
    expect(find.text('Sub + Lồng tiếng lại'), findsNothing);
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

      expect(find.text('Tạo Lại Phụ Đề Tập Này'), findsOneWidget);
      expect(find.text('Sub lại (Vietsub)'), findsOneWidget);
      expect(find.text('Sub + Lồng tiếng lại'), findsOneWidget);

      await tester.tap(find.text('Sub lại (Vietsub)'));
      await tester.pumpAndSettle();
      expect(subOnlyCount, equals(1));
      expect(subDubCount, equals(0));
      expect(find.text('Tạo Lại Phụ Đề Tập Này'), findsNothing);

      await tester.tap(find.text('Mở bảng'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sub + Lồng tiếng lại'));
      await tester.pumpAndSettle();
      expect(subOnlyCount, equals(1));
      expect(subDubCount, equals(1));
      expect(find.text('Tạo Lại Phụ Đề Tập Này'), findsNothing);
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

    expect(find.text('Đang dịch tập hiện tại...'), findsOneWidget);
    await tester.tap(find.text('Sub lại (Vietsub)'));
    await tester.tap(find.text('Sub + Lồng tiếng lại'));
    await tester.pumpAndSettle();

    expect(tapped, isFalse);
    expect(find.text('Tạo Lại Phụ Đề Tập Này'), findsOneWidget);
  });
}
