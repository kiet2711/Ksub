import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ksub/data/model/subtitle_document.dart';
import 'package:ksub/data/model/subtitle_item.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/domain/media/hongguo/hongguo_cloud_account_service.dart';
import 'package:ksub/domain/media/hongguo_resolver.dart';
import 'package:ksub/ui/hongguo/feed/hongguo_feed_screen.dart';
import 'package:ksub/ui/player/subtitle_overlay.dart';
import 'package:ksub/ui/theme/app_theme.dart';

HongguoDramaItem _sampleDrama() {
  return const HongguoDramaItem(
    seriesId: 'drama-1',
    title: 'Phim Test',
    cover: '',
    episodeCount: 3,
    vidList: ['vid-1', 'vid-2', 'vid-3'],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => null,
        );
    SharedPreferences.setMockInitialValues(<String, Object>{
      'hongguo_feed_tab': 'discover',
      'hongguo_translate_enabled': false,
    });
    HongguoCloudAccountService.instance.resetForTesting();
  });

  test('resolveHongguoFeedAutoNextOnBootstrap resets to false on normal feed', () {
    expect(
      resolveHongguoFeedAutoNextOnBootstrap(
        isDramaEpisodeMode: false,
        persistedSetting: true,
      ),
      isFalse,
    );
    expect(
      resolveHongguoFeedAutoNextOnBootstrap(
        isDramaEpisodeMode: true,
        persistedSetting: true,
      ),
      isTrue,
    );
    expect(
      resolveHongguoFeedAutoNextOnBootstrap(
        isDramaEpisodeMode: true,
        persistedSetting: false,
      ),
      isFalse,
    );
  });

  test(
    'shouldActivateHongguoPageImmediately activates ready standby during scroll and defers non-standby while scrolling',
    () {
      expect(
        shouldActivateHongguoPageImmediately(
          hasStandbyReady: true,
          isPageScrolling: true,
        ),
        isTrue,
      );
      expect(
        shouldActivateHongguoPageImmediately(
          hasStandbyReady: true,
          isPageScrolling: false,
        ),
        isTrue,
      );
      expect(
        shouldActivateHongguoPageImmediately(
          hasStandbyReady: false,
          isPageScrolling: false,
        ),
        isTrue,
      );
      expect(
        shouldActivateHongguoPageImmediately(
          hasStandbyReady: false,
          isPageScrolling: true,
        ),
        isFalse,
      );
    },
  );

  test(
    'shouldUseInstantAutoNextJump jumps immediately in landscape fullscreen and animates in portrait',
    () {
      expect(
        shouldUseInstantAutoNextJump(isLandscapeFullscreen: true),
        isTrue,
      );
      expect(
        shouldUseInstantAutoNextJump(isLandscapeFullscreen: false),
        isFalse,
      );
    },
  );

  testWidgets('HongguoFeedAutoNextButton hides pre-translate dot when OFF', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.black,
          body: HongguoFeedAutoNextButton(
            isActive: false,
            isPreTranslating: true,
            onTap: () {},
          ),
        ),
      ),
    );

    expect(find.text('Tự đổi tập'), findsOneWidget);
    expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);
    expect(find.byIcon(Icons.playlist_play_rounded), findsNothing);
    final icon = tester.widget<Icon>(find.byIcon(Icons.skip_next_rounded));
    expect(icon.color, equals(Colors.white));

    // No orange pre-translating dot should be rendered when inactive.
    final orangeDots = tester.widgetList<Container>(find.byType(Container)).where(
      (c) {
        final dec = c.decoration;
        return dec is BoxDecoration &&
            dec.shape == BoxShape.circle &&
            dec.color == const Color(0xFFFF6A00);
      },
    );
    expect(orangeDots, isEmpty);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.black,
          body: HongguoFeedAutoNextButton(
            isActive: true,
            isPreTranslating: true,
            onTap: () {},
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.playlist_play_rounded), findsOneWidget);
    expect(find.byIcon(Icons.skip_next_rounded), findsNothing);
    final activeDots = tester.widgetList<Container>(find.byType(Container)).where(
      (c) {
        final dec = c.decoration;
        return dec is BoxDecoration &&
            dec.shape == BoxShape.circle &&
            dec.color == const Color(0xFFFF6A00);
      },
    );
    expect(activeDots, hasLength(1));
  });

  testWidgets(
    'normal discover feed always bootstraps Auto-Next as OFF even if stale setting was true',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'hongguo_feed_tab': 'discover',
        'hongguo_translate_enabled': false,
        'hongguo_auto_next_ep': true,
      });

      await tester.pumpWidget(
        MaterialApp(
          home: HongguoFeedScreen(
            discoverDramas: <HongguoDramaItem>[_sampleDrama()],
            enablePlayer: false,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Tự đổi tập'), findsOneWidget);
      expect(find.byIcon(Icons.skip_next_rounded), findsOneWidget);
      expect(find.byIcon(Icons.playlist_play_rounded), findsNothing);

      final settings = await SettingsRepository.getInstance();
      expect(settings.hongguoAutoNextEpisode, isFalse);
    },
  );

  testWidgets(
    'exiting drama episode mode resets Auto-Next button to OFF on normal discover feed',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: HongguoFeedScreen(
            discoverDramas: <HongguoDramaItem>[_sampleDrama()],
            enablePlayer: false,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      final buttonFinder = find.byType(HongguoFeedAutoNextButton);
      final offIconFinder = find.descendant(
        of: buttonFinder,
        matching: find.byIcon(Icons.skip_next_rounded),
      );
      final onIconFinder = find.descendant(
        of: buttonFinder,
        matching: find.byIcon(Icons.playlist_play_rounded),
      );

      expect(offIconFinder, findsOneWidget);
      expect(onIconFinder, findsNothing);

      // Tap Auto-Next on discover feed -> enters Drama Episode Mode & turns ON.
      await tester.tap(buttonFinder);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Chọn tập · Trọn bộ 3 tập · Miễn phí'), findsOneWidget);
      expect(onIconFinder, findsOneWidget);
      expect(offIconFinder, findsNothing);
      final settings = await SettingsRepository.getInstance();
      expect(settings.hongguoAutoNextEpisode, isTrue);

      // Exit Drama Episode Mode back to normal Discover Feed via `< Tập ...` button.
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Xem trọn bộ · Toàn bộ 3 tập'), findsOneWidget);
      expect(find.text('Tự đổi tập'), findsOneWidget);
      expect(offIconFinder, findsOneWidget);
      expect(onIconFinder, findsNothing);
      expect(settings.hongguoAutoNextEpisode, isFalse);

      // Also verify system back from Drama Episode Mode resets Auto-Next to OFF.
      await tester.tap(buttonFinder);
      await tester.pump(const Duration(milliseconds: 200));
      expect(onIconFinder, findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Xem trọn bộ · Toàn bộ 3 tập'), findsOneWidget);
      expect(offIconFinder, findsOneWidget);
      expect(onIconFinder, findsNothing);
      expect(settings.hongguoAutoNextEpisode, isFalse);
    },
  );

  testWidgets(
    'long-pressing video opens per-movie prompt editor that leaves global prompt and other films unchanged',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const drama2 = HongguoDramaItem(
        seriesId: 'drama-2',
        title: 'Phim Khác',
        cover: '',
        episodeCount: 2,
        vidList: ['vid-201', 'vid-202'],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: HongguoFeedScreen(
            discoverDramas: <HongguoDramaItem>[_sampleDrama(), drama2],
            enablePlayer: false,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));

      // Nhấn giữ vùng giữa video để mở Cài đặt nhanh
      await tester.longPressAt(const Offset(206, 457));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const Key('feed_quick_prompt_btn')),
      );
      await tester.tap(find.byKey(const Key('feed_quick_prompt_btn')));
      await tester.pumpAndSettle();

      // Đảm bảo chỉ có 1 ô nhập chữ duy nhất, không có chip gợi ý hay nút Dịch lại
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(ActionChip), findsNothing);
      expect(find.textContaining('Dịch lại'), findsNothing);

      final settings = await SettingsRepository.getInstance();
      final initialField = tester.widget<TextField>(
        find.byKey(const Key('custom_prompt_editor_field')),
      );
      expect(
        initialField.controller?.text,
        SettingsRepository.defaultHongguoPrompt,
      );

      await tester.enterText(
        find.byKey(const Key('custom_prompt_editor_field')),
        'Phim 1: Xưng hô thiếu gia / tiểu thư, giữ tên Diệp Phàm.',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('custom_prompt_save_btn')));
      await tester.pumpAndSettle();

      expect(
        settings.getHongguoSeriesPrompt('drama-1'),
        'Phim 1: Xưng hô thiếu gia / tiểu thư, giữ tên Diệp Phàm.',
      );
      expect(
        settings.hongguoCustomPrompt,
        SettingsRepository.defaultHongguoPrompt,
      );
      expect(
        settings.resolveHongguoPromptForSeries('drama-2'),
        SettingsRepository.defaultHongguoPrompt,
      );
      expect(find.text('Đã chỉnh riêng'), findsOneWidget);

      // Mở lại -> bấm Reset mặc định -> Lưu -> phim 1 quay về mặc định
      await tester.tap(find.byKey(const Key('feed_quick_prompt_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_prompt_reset_btn')));
      await tester.pumpAndSettle();
      final resetField = tester.widget<TextField>(
        find.byKey(const Key('custom_prompt_editor_field')),
      );
      expect(
        resetField.controller?.text,
        SettingsRepository.defaultHongguoPrompt,
      );

      await tester.tap(find.byKey(const Key('custom_prompt_save_btn')));
      await tester.pumpAndSettle();
      expect(settings.hasHongguoSeriesPrompt('drama-1'), isFalse);
      expect(
        settings.resolveHongguoPromptForSeries('drama-1'),
        SettingsRepository.defaultHongguoPrompt,
      );

      // Kiểm tra chip thể loại lưu riêng cho từng phim (chọn Tu tiên cho drama-1 -> drama-2 vẫn là auto)
      final xianxiaChip = find.byKey(const Key('feed_genre_chip_xianxia'));
      await tester.ensureVisible(xianxiaChip);
      await tester.pumpAndSettle();
      await tester.tap(xianxiaChip);
      await tester.pumpAndSettle();
      expect(
        settings.resolveHongguoGenrePresetForSeries('drama-1'),
        'xianxia',
      );
      expect(
        settings.resolveHongguoGenrePresetForSeries('drama-2'),
        'auto',
      );
      expect(settings.hongguoGenrePreset, 'auto');

      // Đặt lại về Tự động -> xóa lưu riêng của drama-1
      final autoChip = find.byKey(const Key('feed_genre_chip_auto'));
      await tester.ensureVisible(autoChip);
      await tester.pumpAndSettle();
      await tester.tap(autoChip);
      await tester.pumpAndSettle();
      expect(settings.hasHongguoSeriesGenrePreset('drama-1'), isFalse);
      expect(
        settings.resolveHongguoGenrePresetForSeries('drama-1'),
        'auto',
      );
    },
  );

  testWidgets(
    'HongguoFeedScreen enforces light status bar icons over black background and restores theme style on pop',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      tester.view.viewPadding = const FakeViewPadding(top: 44);
      tester.view.padding = const FakeViewPadding(top: 44);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.view.resetViewPadding();
        tester.view.resetPadding();
      });

      AppThemeController.instance.resetForTesting();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: AppTabBackdrop(
            tab: AppTabId.hongguo,
            child: Builder(
              builder: (context) => Scaffold(
                backgroundColor: Colors.transparent,
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => HongguoFeedScreen(
                            discoverDramas: <HongguoDramaItem>[_sampleDrama()],
                            enablePlayer: false,
                          ),
                        ),
                      );
                    },
                    child: const Text('Open Feed'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(SystemChrome.latestStyle?.statusBarBrightness, Brightness.light);
      expect(
        SystemChrome.latestStyle?.statusBarIconBrightness,
        Brightness.dark,
      );

      await tester.tap(find.text('Open Feed'));
      await tester.pumpAndSettle();

      expect(
        find.byWidgetPredicate(
          (w) =>
              w is AnnotatedRegion<SystemUiOverlayStyle> &&
              w.value == darkCinemaOverlayStyle,
        ),
        findsOneWidget,
      );
      expect(SystemChrome.latestStyle?.statusBarBrightness, Brightness.dark);
      expect(
        SystemChrome.latestStyle?.statusBarIconBrightness,
        Brightness.light,
      );

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(SystemChrome.latestStyle?.statusBarBrightness, Brightness.light);
      expect(
        SystemChrome.latestStyle?.statusBarIconBrightness,
        Brightness.dark,
      );
    },
  );

  testWidgets(
    'long-pressing dubbing button on HongguoFeedScreen opens DualVolumeSheet with global TTS sync offset',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final settings = await SettingsRepository.getInstance();
      settings.ttsSyncOffsetMs = -100;
      addTearDown(() => settings.ttsSyncOffsetMs = 0);

      await tester.pumpWidget(
        MaterialApp(
          home: HongguoFeedScreen(
            discoverDramas: <HongguoDramaItem>[_sampleDrama()],
            enablePlayer: false,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));

      final dubbingFinder = find.byIcon(Icons.record_voice_over_rounded);
      expect(dubbingFinder, findsOneWidget);

      await tester.longPress(dubbingFinder);
      await tester.pumpAndSettle();

      expect(find.text('Đồng bộ giọng đọc'), findsOneWidget);
      expect(find.text('-0.1s'), findsOneWidget);
      expect(find.text('Đọc sớm hơn phụ đề'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('tts_sync_decrement')));
      await tester.tap(find.byKey(const Key('tts_sync_decrement')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('tts_sync_decrement')));
      await tester.pump();

      expect(find.text('-0.3s'), findsOneWidget);
      expect(settings.ttsSyncOffsetMs, -300);
    },
  );

  testWidgets(
    'HongguoFeedScreen landscape hides controls by default, reveals scrubber, play/pause and 3 right buttons immediately on tap, and auto-hides after 3s',
    (tester) async {
      tester.view.physicalSize = const Size(915, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: HongguoFeedScreen(
            discoverDramas: <HongguoDramaItem>[_sampleDrama()],
            enablePlayer: false,
            initialLandscapeFullscreen: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));

      // Landscape starts with bottom scrubber, play/pause, and right 3 buttons hidden
      expect(find.byKey(const Key('hongguo_feed_scrubber')), findsNothing);
      expect(
        find.byKey(const Key('hongguo_feed_landscape_play_pause')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('hongguo_feed_landscape_right_actions')),
        findsNothing,
      );

      // Tap video area (off-center) -> reveals immediately without 300ms double-tap delay
      await tester.tapAt(const Offset(200, 200));
      await tester.pump();
      expect(find.byKey(const Key('hongguo_feed_scrubber')), findsOneWidget);
      expect(
        find.byKey(const Key('hongguo_feed_landscape_play_pause')),
        findsOneWidget,
      );
      final rightActions = find.byKey(
        const Key('hongguo_feed_landscape_right_actions'),
      );
      expect(rightActions, findsOneWidget);
      expect(
        find.descendant(of: rightActions, matching: find.text('Vietsub')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: rightActions, matching: find.text('Lồng tiếng')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: rightActions, matching: find.text('Tự đổi tập')),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 200));

      // Auto-hides smoothly after 3 seconds (+ 120ms reverse fade)
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('hongguo_feed_scrubber')), findsNothing);
      expect(
        find.byKey(const Key('hongguo_feed_landscape_play_pause')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('hongguo_feed_landscape_right_actions')),
        findsNothing,
      );

      // Tap to show again immediately, then tap video area again -> fades out smoothly
      await tester.tapAt(const Offset(200, 200));
      await tester.pump();
      expect(find.byKey(const Key('hongguo_feed_scrubber')), findsOneWidget);
      expect(
        find.byKey(const Key('hongguo_feed_landscape_right_actions')),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tapAt(const Offset(200, 200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('hongguo_feed_scrubber')), findsNothing);
      expect(
        find.byKey(const Key('hongguo_feed_landscape_right_actions')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'HongguoFeedScreen does not render cover Image backdrop while video is loading',
    (tester) async {
      const dramaWithCover = HongguoDramaItem(
        seriesId: 'drama-cover-test',
        title: 'Phim Có Ảnh Bìa',
        cover: 'https://example.com/poster.jpg',
        episodeCount: 2,
        vidList: ['vid-1', 'vid-2'],
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: HongguoFeedScreen(
            discoverDramas: <HongguoDramaItem>[dramaWithCover],
            enablePlayer: false,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));

      // Khung bề mặt video phải dùng nền đen thuần, không hiển thị ảnh bìa Image.network.
      expect(find.byType(Image), findsNothing);
    },
  );

  testWidgets(
    'HongguoFeedScreen uses native PageView physics when unlocked and NeverScrollableScrollPhysics when landscape locked',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: HongguoFeedScreen(
            discoverDramas: <HongguoDramaItem>[_sampleDrama()],
            enablePlayer: false,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      final portraitPageView = tester.widget<PageView>(find.byType(PageView));
      expect(portraitPageView.physics, isNull);

      await tester.pumpWidget(
        MaterialApp(
          home: HongguoFeedScreen(
            key: const ValueKey('landscape_feed_physics'),
            discoverDramas: <HongguoDramaItem>[_sampleDrama()],
            enablePlayer: false,
            initialLandscapeFullscreen: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 250));

      final landscapePageView = tester.widget<PageView>(find.byType(PageView));
      expect(landscapePageView.physics, isA<NeverScrollableScrollPhysics>());
    },
  );

  testWidgets(
    'SubtitleOverlay ignores pointer when onDragPosition is null so vertical PageView swipes pass through',
    (tester) async {
      final settings = await SettingsRepository.getInstance();
      final doc = SubtitleDocument(<SubtitleItem>[
        SubtitleItem(
          id: 1,
          startMs: 0,
          endMs: 5000,
          originalText: '你好',
          translatedText: 'Xin chào',
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                SubtitleOverlay(
                  document: doc,
                  currentPositionMs: 1000,
                  settings: settings,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Xin chào'), findsOneWidget);
      final overlayFinder = find.byType(SubtitleOverlay);
      expect(
        find.descendant(
          of: overlayFinder,
          matching: find.byType(GestureDetector),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: overlayFinder,
          matching: find.byType(IgnorePointer),
        ),
        findsOneWidget,
      );
    },
  );
}
