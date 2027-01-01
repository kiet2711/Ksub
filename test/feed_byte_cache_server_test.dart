import 'dart:io';
import 'dart:typed_data';

import 'package:ksub/domain/media/hongguo/feed_byte_cache_server.dart';
import 'package:ksub/domain/media/hongguo/hongguo_feed_warmup_service.dart';
import 'package:ksub/domain/media/hongguo/hongguo_playback_routes.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer upstreamServer;
  late Directory tempDir;
  late Uint8List payload;
  var upstreamRangeHits = 0;

  setUp(() async {
    upstreamRangeHits = 0;
    // 2.2 MB deterministic pseudo-random bytes (covers 5 chunks of 512KB).
    payload = Uint8List(2200 * 1024);
    for (var i = 0; i < payload.length; i++) {
      payload[i] = (i * 31 + 17) & 0xFF;
    }

    tempDir = await Directory.systemTemp.createTemp('feed_byte_cache_test_');
    FeedByteCacheServer.instance.testCacheDirectoryOverride = tempDir;
    FeedByteCacheServer.instance.allowLoopbackUpstreamForTesting = true;

    upstreamServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstreamServer.listen((HttpRequest req) async {
      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
      if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
        upstreamRangeHits++;
        final parts = rangeHeader.substring(6).split('-');
        final start = int.parse(parts[0]);
        final end = parts[1].isNotEmpty
            ? int.parse(parts[1]).clamp(start, payload.length - 1)
            : payload.length - 1;
        final slice = payload.sublist(start, end + 1);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${payload.length}',
        );
        req.response.headers.set(
          HttpHeaders.contentLengthHeader,
          slice.length.toString(),
        );
        req.response.add(slice);
        await req.response.close();
      } else {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(
          HttpHeaders.contentLengthHeader,
          payload.length.toString(),
        );
        req.response.add(payload);
        await req.response.close();
      }
    });
  });

  tearDown(() async {
    await FeedByteCacheServer.instance.stopForTesting();
    FeedByteCacheServer.instance.testCacheDirectoryOverride = null;
    FeedByteCacheServer.instance.allowLoopbackUpstreamForTesting = false;
    HongguoPlaybackRoutes.instance.reset();
    await upstreamServer.close(force: true);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'preloads 1.5MB cleanly, serves cached ranges with 0 extra upstream hits, and streams tail identically',
    () async {
      final upstreamUrl =
          'http://127.0.0.1:${upstreamServer.port}/video/ep1_1080p.mp4?sign=abc';
      final server = FeedByteCacheServer.instance;
      await server.ensureStarted();

      // 1. Preload first 1.5MB (3 chunks x 512KB)
      await server.preloadFirstBytes(
        url: upstreamUrl,
        cacheKeyHint: 'series1_1_vid1',
      );
      expect(upstreamRangeHits, 3);

      // 2. Same rendition with rotated query signature reuses exact cached chunks!
      final rotatedUrl =
          'http://127.0.0.1:${upstreamServer.port}/video/ep1_1080p.mp4?sign=xyz_new';
      final localUrl = server.registerStream(
        url: rotatedUrl,
        cacheKeyHint: 'series1_1_vid1',
      );

      final client = HttpClient();
      try {
        // Request a middle range inside preloaded 1.5MB -> 0 extra upstream requests!
        final req1 = await client.getUrl(Uri.parse(localUrl));
        req1.headers.set(HttpHeaders.rangeHeader, 'bytes=400000-1200000');
        final res1 = await req1.close();
        expect(res1.statusCode, HttpStatus.partialContent);
        final bytes1 = await res1.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(bytes1, equals(payload.sublist(400000, 1200001)));
        expect(upstreamRangeHits, 3);

        // Request full stream 0..EOF -> fetches only remaining 2 tail chunks (hits 3 -> 5)
        final req2 = await client.getUrl(Uri.parse(localUrl));
        final res2 = await req2.close();
        expect(res2.statusCode, HttpStatus.ok);
        final bytes2 = await res2.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(bytes2.length, payload.length);
        expect(bytes2, equals(payload));
        expect(upstreamRangeHits, 5);

        // Wait briefly for async disk flush, then clear RAM cache -> verify Disk cache hit!
        await Future<void>.delayed(const Duration(milliseconds: 120));
        await server.clearRamCache();
        final req3 = await client.getUrl(Uri.parse(localUrl));
        req3.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1048575');
        final res3 = await req3.close();
        expect(res3.statusCode, HttpStatus.partialContent);
        final bytes3 = await res3.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(bytes3, equals(payload.sublist(0, 1048576)));
        expect(upstreamRangeHits, 5);
      } finally {
        client.close(force: true);
      }
    },
  );

  test(
    'distinct renditions for same series/episode do not collide and cancelled preload stops early',
    () async {
      final id1080 = FeedByteCacheServer.buildStreamId(
        url: 'https://cdn.example.com/v/1080p.mp4?token=1',
        cacheKeyHint: 's1_1_v1',
      );
      final id720 = FeedByteCacheServer.buildStreamId(
        url: 'https://cdn.example.com/v/720p.mp4?token=1',
        cacheKeyHint: 's1_1_v1',
      );
      expect(id1080, isNot(equals(id720)));

      final cancelToken = CancelToken()..cancel('user scrolled');
      await FeedByteCacheServer.instance.preloadFirstBytes(
        url: 'http://127.0.0.1:${upstreamServer.port}/video/cancel.mp4',
        cancelToken: cancelToken,
      );
      expect(upstreamRangeHits, 0);
    },
  );

  test(
    'automatically fails over to backupUrl when primary returns 403 and streams cold cache pass-through cleanly',
    () async {
      final failingServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      var failingHits = 0;
      failingServer.listen((HttpRequest req) async {
        failingHits++;
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
      });

      addTearDown(() async {
        await failingServer.close(force: true);
      });

      final server = FeedByteCacheServer.instance;
      final primaryUrl =
          'http://127.0.0.1:${failingServer.port}/expired/ep2.mp4?expire=1';
      final backupUrl =
          'http://127.0.0.1:${upstreamServer.port}/backup/ep2.mp4?expire=9999999999';

      final localUrl = await server.registerStreamReady(
        url: primaryUrl,
        backupUrls: <String>[backupUrl],
        cacheKeyHint: 'failover_ep2',
      );

      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(localUrl));
        final res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(bytes.length, payload.length);
        expect(bytes, equals(payload));
        expect(failingHits, greaterThanOrEqualTo(1));
        expect(upstreamRangeHits, 5);
      } finally {
        client.close(force: true);
      }
    },
  );

  test(
    'returns HTTP 403 immediately when all candidate URLs are expired instead of redirecting to dead URL',
    () async {
      final deadServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      deadServer.listen((HttpRequest req) async {
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
      });
      addTearDown(() async {
        await deadServer.close(force: true);
      });

      final localUrl = await FeedByteCacheServer.instance.registerStreamReady(
        url: 'http://127.0.0.1:${deadServer.port}/dead/ep3.mp4',
        cacheKeyHint: 'dead_ep3',
      );

      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(localUrl));
        req.followRedirects = false;
        final res = await req.close();
        await res.drain<void>();
        expect(res.statusCode, HttpStatus.forbidden);
      } finally {
        client.close(force: true);
      }
    },
  );

  test(
    'HongguoFeedPreparedSource parses CDN expire timestamp and respects safety margin',
    () {
      final futureTs =
          (DateTime.now().add(const Duration(minutes: 10)).millisecondsSinceEpoch ~/
              1000);
      final nearExpiryTs =
          (DateTime.now().add(const Duration(seconds: 30)).millisecondsSinceEpoch ~/
              1000);
      final pastTs =
          (DateTime.now().subtract(const Duration(minutes: 5)).millisecondsSinceEpoch ~/
              1000);

      final freshSrc = HongguoFeedPreparedSource(
        url: 'https://v3-reading.qznovelvod.com/a.mp4?expire=$futureTs',
        backupUrls: const <String>[
          'https://v11-reading.qznovelvod.com/a.mp4?expire=9999999999',
        ],
      );
      expect(freshSrc.expiresAt, isNotNull);
      expect(freshSrc.isFresh, isTrue);
      expect(freshSrc.orderedCandidateUrls, hasLength(2));

      final nearExpirySrc = HongguoFeedPreparedSource(
        url: 'https://v3-reading.qznovelvod.com/b.mp4?url_expire=$nearExpiryTs',
      );
      expect(nearExpirySrc.isFresh, isFalse);

      final expiredSrc = HongguoFeedPreparedSource(
        url: 'https://v3-reading.qznovelvod.com/c.mp4?expires=$pastTs',
      );
      expect(expiredSrc.isFresh, isFalse);

      HongguoPlaybackRoutes.instance.markFailed(freshSrc.url);
      expect(freshSrc.orderedCandidateUrls.first, freshSrc.backupUrls.first);
    },
  );

  test(
    'FeedByteCacheServer.resolvePreloadBudget scales preload window for 1080P/auto vs <=720P',
    () {
      final b1080 = FeedByteCacheServer.resolvePreloadBudget('1080');
      expect(b1080.standbyInitialBytes, FeedByteCacheServer.defaultPreloadBytes);
      expect(b1080.standbyTargetBytes, FeedByteCacheServer.hdStandbyPreloadBytes);
      expect(b1080.aheadBytes, FeedByteCacheServer.hdAheadPreloadBytes);

      final bAuto = FeedByteCacheServer.resolvePreloadBudget('auto');
      expect(bAuto.standbyInitialBytes, FeedByteCacheServer.defaultPreloadBytes);
      expect(bAuto.standbyTargetBytes, FeedByteCacheServer.hdStandbyPreloadBytes);
      expect(bAuto.aheadBytes, FeedByteCacheServer.hdAheadPreloadBytes);

      final b720 = FeedByteCacheServer.resolvePreloadBudget('720');
      expect(b720.standbyInitialBytes, FeedByteCacheServer.fastPreloadBytes);
      expect(b720.standbyTargetBytes, FeedByteCacheServer.standbyPreloadBytes);
      expect(b720.aheadBytes, FeedByteCacheServer.fastPreloadBytes);

      final b480 = FeedByteCacheServer.resolvePreloadBudget('480');
      expect(b480.standbyInitialBytes, FeedByteCacheServer.fastPreloadBytes);
      expect(b480.aheadBytes, FeedByteCacheServer.fastPreloadBytes);
    },
  );
}
