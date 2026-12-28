import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ksub/domain/media/hongguo/hongguo_auth_service.dart';
import 'package:ksub/domain/media/hongguo/hongguo_cloud_account_service.dart';
import 'package:ksub/domain/media/hongguo/hongguo_device_service.dart';
import 'package:ksub/domain/media/hongguo/hongguo_discovery_service.dart';
import 'package:ksub/domain/media/hongguo/hongguo_reservation_service.dart';
import 'package:ksub/domain/media/hongguo_resolver.dart';
import 'package:ksub/domain/notification/app_notification_service.dart';
import 'package:ksub/ui/hongguo/hongguo_reservations_sheet.dart';
import 'package:ksub/ui/hongguo/hongguo_screen.dart';
import 'package:ksub/ui/notifications/notification_center_sheet.dart';

class _MockAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  _MockAdapter(this.handler);

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      handler(options);
}

class _FakeSubscribeResolver extends HongguoResolver {
  int getDramaDetailCalls = 0;

  @override
  Future<HongguoBrowseResult> browseList({
    String category = 'category/real-drama',
    String genre = '',
    int page = 1,
  }) async {
    if (category == 'rank/subscribe-drama') {
      return const HongguoBrowseResult(
        items: <HongguoDramaItem>[
          HongguoDramaItem(
            seriesId: '7720663010133412888',
            title: '持械入宋：第十三季',
            cover: '',
            episodeCount: 0,
            tags: <String>['AI剧', '古代'],
            intro: 'Nội dung test mùa 13 sắp lên sóng.',
            metricText: '3304.8万期待',
            subscribeText: '523.3万人预约',
            expectedPublishText: '预计1月15日上线',
            favoriteText: '528收藏',
            rank: 1,
            reservationOnly: true,
            rankType: 'subscribe',
          ),
        ],
        currentPage: 1,
        totalPages: 2,
        totalItems: 40,
      );
    }
    return const HongguoBrowseResult(items: <HongguoDramaItem>[]);
  }

  @override
  Future<HongguoDramaDetail> getDramaDetail(
    String seriesId, {
    HongguoDramaItem? fallbackItem,
  }) async {
    getDramaDetailCalls++;
    throw Exception('Should NOT call /player for reservationOnly drama!');
  }
}

class _FakeDiscovery extends HongguoDiscoveryService {
  _FakeDiscovery() : super.forSubclass();

  @override
  Future<HongguoOfficialFeedPage> fetchOfficialRecommendations({
    HongguoOfficialFeedCursor cursor = const HongguoOfficialFeedCursor(),
  }) async {
    return HongguoOfficialFeedPage(items: const [], nextCursor: cursor);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'hongguo_translate_enabled': false,
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async => null,
        );
    HongguoDeviceService.instance.resetForTesting();
    HongguoCloudAccountService.instance.resetForTesting();
    AppNotificationService.instance.resetForTesting();
    HongguoReservationService.instance.resetForTesting();

    final devDio = Dio();
    devDio.httpClientAdapter = _MockAdapter((_) async {
      return ResponseBody.fromString(
        jsonEncode(<String, dynamic>{
          'device_id_str': '3012345678901234567',
          'install_id_str': '3012345678901234568',
        }),
        200,
      );
    });
    HongguoDeviceService.instance.setDioForTesting(devDio);
  });

  group('Subscribe-drama parsing & Vietnamese formatting', () {
    test('parseDramaListHtml preserves reservationOnly, subscribeText, expectedPublishText, favoriteText', () {
      final payload = <String, dynamic>{
        'loaderData': <String, dynamic>{
          'rank_subscribe-drama/page': <String, dynamic>{
            'content': <String, dynamic>{
              'isSuccess': true,
              'rankList': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': '7720663010133412888',
                  'seriesId': '7720663010133412888',
                  'rank': 1,
                  'title': '持械入宋：第十三季',
                  'cover': '//p3-reading-sign.fqnovelpic.com/poster.jpg',
                  'rankType': 'subscribe',
                  'reservationOnly': true,
                  'primaryMetricText': '3304.8万期待',
                  'favoriteText': '528收藏',
                  'subscribeText': '523.3万人预约',
                  'expectedPublishText': '预计1月15日上线',
                  'tags': <String>['AI剧', '古代'],
                  'description': 'Tóm tắt mùa 13',
                  'episodeVids': <String>[],
                  'episodeCount': 0,
                },
              ],
              'pagination': <String, dynamic>{'pageNum': 1, 'totalPages': 5},
            },
          },
        },
      };
      final html =
          '<html><script>window._ROUTER_DATA = ${jsonEncode(payload)};</script></html>';
      final result = HongguoResolver.parseDramaListHtml(html, 1);

      expect(result.items, hasLength(1));
      final item = result.items.single;
      expect(item.seriesId, '7720663010133412888');
      expect(item.reservationOnly, isTrue);
      expect(item.rankType, 'subscribe');
      expect(item.isUpcomingReservation, isTrue);
      expect(item.subscribeText, '523.3万人预约');
      expect(item.expectedPublishText, '预计1月15日上线');
      expect(item.favoriteText, '528收藏');
      expect(item.cover, 'https://p3-reading-sign.fqnovelpic.com/poster.jpg');
      expect(result.totalPages, 5);
    });

    test('formatters & release date buckets handle real Hongguo strings', () {
      expect(formatHongguoMetricText('3304.8万期待'), '3304.8 vạn mong đợi');
      expect(formatHongguoMetricText('523.3万人预约'), '523.3 vạn đặt trước');
      expect(formatHongguoMetricText('528收藏'), '528 lưu');

      expect(formatHongguoExpectedPublishText('预计1月15日上线'), 'Dự kiến 15/1');
      expect(
        formatHongguoExpectedPublishText('预计3天内上架'),
        'Dự kiến trong 3 ngày',
      );
      expect(
        formatHongguoExpectedPublishText('预计1周内上架'),
        'Dự kiến trong 1 tuần',
      );
      expect(formatHongguoExpectedPublishText('预计1月上线'), 'Dự kiến tháng 1');
      expect(formatHongguoExpectedPublishText('敬请期待'), 'Sắp ra mắt');

      final now = DateTime(2026, 12, 28);
      expect(
        parseHongguoExpectedRelease('预计3天内上架', now: now).bucket,
        HongguoReleaseBucket.soon,
      );
      expect(
        parseHongguoExpectedRelease('预计1月15日上线', now: now).bucket,
        HongguoReleaseBucket.thisMonth,
      );
      expect(
        parseHongguoExpectedRelease('预计1月15日上线', now: now).date,
        DateTime(2027, 1, 15),
      );
      expect(
        parseHongguoExpectedRelease('预计2月上线', now: now).bucket,
        HongguoReleaseBucket.later,
      );
      expect(
        parseHongguoExpectedRelease('敬请期待', now: now).bucket,
        HongguoReleaseBucket.tba,
      );
    });
  });

  group('Cloud reservation sync enhancements', () {
    const creds = HongguoAccountCredentials(
      cookie: 'sessionid=test-only',
      deviceId: '3012345678901234567',
      installId: '3012345678901234568',
    );

    test('paginates subscribe list, parses alternate keys, enriches upcoming, and supports unreserve', () async {
      final serverUpcoming = <String>{'1001'};
      final offsetsSeen = <String>[];
      final opTypesSeen = <int>[];
      final dio = Dio();
      dio.httpClientAdapter = _MockAdapter((options) async {
        final path = options.uri.path;
        if (path == '/reading/user/info/v1/') {
          return ResponseBody.fromString(
            jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'biz_user_id': 'biz_1',
                'user_name': 'Tester',
              },
            }),
            200,
          );
        }
        if (path == '/reading/user/subscribe/list/v0/') {
          final online = options.uri.queryParameters['is_online'] == 'true';
          if (online) {
            // Empty map should safely parse as empty list instead of throwing format error.
            return ResponseBody.fromString('{"code":0,"data":{}}', 200);
          }
          final offset = options.uri.queryParameters['offset'] ?? '0';
          offsetsSeen.add(offset);
          if (offset == '0') {
            return ResponseBody.fromString(
              jsonEncode(<String, dynamic>{
                'code': 0,
                'data': <String, dynamic>{
                  'has_more': true,
                  'next_offset': 20,
                  'subscribe_list': serverUpcoming.contains('1001')
                      ? <Map<String, dynamic>>[
                          <String, dynamic>{
                            'book_data': <String, dynamic>{
                              'book_id': '1001',
                              'expected_publish_text': '预计1月10日上线',
                            },
                          },
                        ]
                      : <Map<String, dynamic>>[],
                },
              }),
              200,
            );
          }
          return ResponseBody.fromString(
            jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <String, dynamic>{
                'has_more': false,
                'subscribe_items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'subscribe_data': <String, dynamic>{
                      'series_id': '1002',
                      'series_name': 'Page 2 Upcoming',
                      'cover_url': '//cdn.example/p2.jpg',
                    },
                  },
                ],
              },
            }),
            200,
          );
        }
        if (path == '/reading/bookapi/multi-detail/v1/') {
          return ResponseBody.fromString(
            jsonEncode(<String, dynamic>{
              'code': 0,
              'data': <Map<String, dynamic>>[
                <String, dynamic>{
                  'book_id': '1001',
                  'book_name': 'Enriched Title 1001',
                  'thumb_url': '//cdn.example/1001.jpg',
                },
              ],
            }),
            200,
          );
        }
        if (path == '/reading/bookapi/search/uncover_subscribe/v1/') {
          opTypesSeen.add(2);
          serverUpcoming.remove('1001');
          return ResponseBody.fromString('{"code":0}', 200);
        }
        return ResponseBody.fromString('{"code":0,"data":{}}', 200);
      });

      final cloud = HongguoCloudAccountService.instance;
      cloud.setDioForTesting(dio);
      await cloud.onLoginSucceeded(creds);

      expect(cloud.state.value.onlineReservationsError, isNull);
      expect(cloud.state.value.upcomingReservationsError, isNull);
      expect(offsetsSeen, <String>['0', '20']);
      expect(cloud.state.value.upcomingReservations.length, 2);
      final first = cloud.state.value.upcomingReservations.firstWhere(
        (r) => r.seriesId == '1001',
      );
      expect(first.title, 'Enriched Title 1001');
      expect(first.cover, 'https://cdn.example/1001.jpg');
      expect(first.releaseTimeText, '预计1月10日上线');

      final removed = await cloud.unreserveSeries('1001');
      expect(removed, isTrue);
      expect(opTypesSeen, <int>[2]);
      expect(cloud.state.value.isReserved('1001'), isFalse);
    });

    test('code 101144 returns clear HIT_SHARK_RULE explanation', () async {
      final dio = Dio();
      dio.httpClientAdapter = _MockAdapter((options) async {
        if (options.uri.path == '/reading/user/info/v1/') {
          return ResponseBody.fromString(
            '{"code":0,"data":{"biz_user_id":"b1","user_name":"U"}}',
            200,
          );
        }
        if (options.uri.path == '/reading/bookapi/search/uncover_subscribe/v1/') {
          return ResponseBody.fromString(
            '{"code":101144,"message":"HIT_SHARK_RULE"}',
            200,
          );
        }
        return ResponseBody.fromString('{"code":0,"data":{}}', 200);
      });

      final cloud = HongguoCloudAccountService.instance;
      cloud.setDioForTesting(dio);
      await cloud.onLoginSucceeded(creds);

      await expectLater(
        () => cloud.reserveSeries('999'),
        throwsA(
          predicate<HongguoAuthException>(
            (e) =>
                e.errorCode == 101144 && e.message.contains('HIT_SHARK_RULE'),
          ),
        ),
      );
    });
  });

  group('AppNotificationService & HongguoReservationService', () {
    test('notification inbox persists, dedupes, marks read, and tracks unread count', () async {
      await AppNotificationService.instance.initialize();
      final inserted1 = await AppNotificationService.instance.push(
        title: 'Phim mới lên sóng',
        body: 'Test 1',
        type: AppNotificationType.release,
        dedupeKey: 'rel_1',
      );
      final insertedDup = await AppNotificationService.instance.push(
        title: 'Phim mới lên sóng',
        body: 'Test 1 duplicate',
        type: AppNotificationType.release,
        dedupeKey: 'rel_1',
      );
      expect(inserted1, isTrue);
      expect(insertedDup, isFalse);
      expect(AppNotificationService.instance.unreadCount.value, 1);

      await AppNotificationService.instance.markAllAsRead();
      expect(AppNotificationService.instance.unreadCount.value, 0);

      // Re-initialize from SharedPreferences
      AppNotificationService.instance.resetForTesting();
      await AppNotificationService.instance.initialize();
      expect(AppNotificationService.instance.notifications.value, hasLength(1));
      expect(AppNotificationService.instance.notifications.value.single.isRead, isTrue);
    });

    test('local reservation falls back gracefully without login and fires notification on release', () async {
      await AppNotificationService.instance.initialize();
      await HongguoReservationService.instance.initialize();

      final upcoming = const HongguoDramaItem(
        seriesId: '7720663010133412888',
        title: '持械入宋：第十三季',
        cover: '',
        episodeCount: 0,
        expectedPublishText: '预计3天内上架',
        reservationOnly: true,
        rankType: 'subscribe',
      );

      final result = await HongguoReservationService.instance.toggleReservation(
        upcoming,
        reserve: true,
      );
      expect(result.isReserved, isTrue);
      expect(result.savedLocally, isTrue);
      expect(result.cloudSynced, isFalse);
      expect(
        HongguoReservationService.instance.state.value.isReserved(
          upcoming.seriesId,
        ),
        isTrue,
      );

      // Simulate drama releasing episodes!
      HongguoReservationService.instance.setReleaseProbeForTesting(
        (sid) async => (
          released: true,
          episodeCount: 60,
          title: '持械入宋：第十三季',
          cover: '',
        ),
      );
      final released = await HongguoReservationService.instance.checkForReleases(
        force: true,
      );
      expect(released, 1);
      expect(
        HongguoReservationService.instance.state.value.onlineItems
            .any((r) => r.seriesId == upcoming.seriesId),
        isTrue,
      );
      expect(AppNotificationService.instance.notifications.value, hasLength(1));
      expect(
        AppNotificationService.instance.notifications.value.single.type,
        AppNotificationType.release,
      );
      expect(
        AppNotificationService.instance.notifications.value.single.payloadRoute,
        'hongguo_series:${upcoming.seriesId}',
      );
    });
  });

  group('UI Widget tests', () {
    testWidgets('Tapping rank/subscribe-drama card opens reservation sheet without calling getDramaDetail',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeResolver = _FakeSubscribeResolver();
      await tester.pumpWidget(
        MaterialApp(
          home: HongguoScreen(
            discoveryService: _FakeDiscovery(),
            resolver: fakeResolver,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      // Open BXH and scroll to Hóng / Đặt Lịch board
      await tester.tap(find.text('BXH'));
      await tester.pump(const Duration(milliseconds: 200));
      final boardChip = find.text('📅 Hóng / Đặt Lịch');
      final boardScrollable = find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is ListView && w.scrollDirection == Axis.horizontal,
        ),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        boardChip,
        160,
        scrollable: boardScrollable,
      );
      await tester.ensureVisible(boardChip);
      await tester.pump();
      await tester.tap(boardChip);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }

      expect(find.text('持械入宋：第十三季'), findsOneWidget);
      await tester.tap(find.text('持械入宋：第十三季'));
      await tester.pumpAndSettle(const Duration(milliseconds: 300));

      // Reservation detail sheet opened & getDramaDetail was NEVER called!
      expect(fakeResolver.getDramaDetailCalls, 0);
      expect(find.text('Đặt trước & Nhắc lịch'), findsOneWidget);
      expect(find.text('Sắp ra mắt'), findsOneWidget);

      await tester.tap(find.text('Đặt trước & Nhắc lịch'));
      await tester.pumpAndSettle(const Duration(milliseconds: 200));
      expect(find.text('Đã đặt trước (Nhấn để hủy)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('HongguoReservationsSheet and NotificationCenterSheet render cleanly without overflow',
        (tester) async {
      tester.view.physicalSize = const Size(375, 812);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await AppNotificationService.instance.push(
        title: '🎉 Phim đặt trước đã lên sóng!',
        body: 'Bộ phim thử nghiệm đã ra mắt trọn bộ 60 tập.',
        type: AppNotificationType.release,
        seriesId: '12345',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Column(
                children: [
                  ElevatedButton(
                    onPressed: () => HongguoReservationsSheet.show(
                      ctx,
                      resolver: _FakeSubscribeResolver(),
                      isTranslationEnabled: false,
                    ),
                    child: const Text('OpenRes'),
                  ),
                  ElevatedButton(
                    onPressed: () => NotificationCenterSheet.show(ctx),
                    child: const Text('OpenNoti'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenRes'));
      await tester.pumpAndSettle(const Duration(milliseconds: 250));
      expect(find.text('Đặt trước & Lịch ra mắt'), findsOneWidget);
      await tester.tap(find.text('Lịch ra mắt'));
      await tester.pumpAndSettle(const Duration(milliseconds: 250));
      expect(find.text('持械入宋：第十三季'), findsOneWidget);
      Navigator.of(tester.element(find.text('Đặt trước & Lịch ra mắt'))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('OpenNoti'));
      await tester.pumpAndSettle(const Duration(milliseconds: 250));
      expect(find.text('🎉 Phim đặt trước đã lên sóng!'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
