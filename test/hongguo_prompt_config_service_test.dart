import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ksub/data/model/voice_model.dart';
import 'package:ksub/data/repository/settings_repository.dart';
import 'package:ksub/domain/ai/hongguo_prompt_config_service.dart';
import 'package:ksub/domain/ai/hongguo_prompt_presets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) onRequest;
  _MockAdapter(this.onRequest);

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => onRequest(options);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureStorageChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  setUp(() async {
    HongguoPromptPresets.resetToBuiltIn();
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
  });

  tearDown(() {
    HongguoPromptPresets.resetToBuiltIn();
  });

  test('assets/config/hongguo_prompts.json parses cleanly and has all 7 genres', () async {
    final raw = await File('assets/config/hongguo_prompts.json').readAsString();
    final parsed = HongguoPromptConfig.tryParseJson(raw);
    expect(parsed, isNotNull);
    expect(parsed!.version, 1);
    expect(parsed.presets.map((p) => p.id), containsAll([
      'auto',
      'romance_daily',
      'school',
      'ceo_urban',
      'awakening',
      'xianxia',
      'historical',
    ]));
  });

  test('VoicePresets.defaultVoice is Cô Gái Hoạt Ngôn (BV074_streaming)', () {
    expect(VoicePresets.defaultVoice.voiceType, 'BV074_streaming');
    expect(VoicePresets.defaultVoice.displayName, 'Cô Gái Hoạt Ngôn');
  });

  test('HongguoPromptConfigService refreshes once per 24h automatically and immediately when forced', () async {
    final settings = await SettingsRepository.getInstance();
    await settings.prefs.clear();

    var remoteVersion = 2;
    var fetchCount = 0;
    final dio = Dio();
    dio.httpClientAdapter = _MockAdapter((options) async {
      fetchCount++;
      final payload = HongguoPromptConfig.builtIn.toJson();
      payload['version'] = remoteVersion;
      payload['defaultPrompt'] = '- Prompt mặc định bản v$remoteVersion';
      final presets = List<Map<String, dynamic>>.from(
        (payload['presets'] as List).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
      presets.add({
        'id': 'detective',
        'shortLabel': 'Trinh thám',
        'emoji': '🕵️',
        'description': 'Phá án, huyền nghi',
        'promptRules': 'Thể loại Trinh thám: giữ văn phong chặt chẽ, suy luận sắc bén.',
      });
      payload['presets'] = presets;
      return ResponseBody.fromString(
        jsonEncode(payload),
        200,
        headers: {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    });

    final service = HongguoPromptConfigService(
      dio: dio,
      urls: const ['https://example.test/hongguo_prompts.json'],
    );

    final day1 = DateTime(2027, 1, 2, 10, 0);
    final first = await service.refreshFromRemote(settings: settings, now: day1);
    expect(first.success, isTrue);
    expect(first.updated, isTrue);
    expect(first.version, 2);
    expect(first.presetCount, 8);
    expect(fetchCount, 1);
    expect(HongguoPromptPresets.byId('detective').shortLabel, 'Trinh thám');
    expect(HongguoPromptPresets.defaultPrompt, '- Prompt mặc định bản v2');

    // Sau 12 giờ (chưa đủ 24h) -> tự động bỏ qua không gọi mạng
    final after12h = await service.refreshFromRemote(
      settings: settings,
      now: day1.add(const Duration(hours: 12)),
    );
    expect(after12h.success, isTrue);
    expect(after12h.skippedByThrottle, isTrue);
    expect(fetchCount, 1);

    // Người dùng tự ấn (force: true) -> gọi mạng ngay dù chưa đủ 24h
    remoteVersion = 3;
    final forced = await service.refreshFromRemote(
      settings: settings,
      force: true,
      now: day1.add(const Duration(hours: 12, minutes: 5)),
    );
    expect(forced.success, isTrue);
    expect(forced.updated, isTrue);
    expect(forced.version, 3);
    expect(fetchCount, 2);

    // Sau đúng 24 giờ kể từ lần cập nhật gần nhất -> tự động kiểm tra lại
    remoteVersion = 4;
    final after24h = await service.refreshFromRemote(
      settings: settings,
      now: day1.add(const Duration(hours: 36, minutes: 6)),
    );
    expect(after24h.success, isTrue);
    expect(after24h.skippedByThrottle, isFalse);
    expect(after24h.version, 4);
    expect(fetchCount, 3);
  });

  test('HongguoPromptConfigService falls back to mirror CDN and ignores broken JSON', () async {
    final settings = await SettingsRepository.getInstance();
    await settings.prefs.clear();

    final requested = <String>[];
    final dio = Dio();
    dio.httpClientAdapter = _MockAdapter((options) async {
      requested.add(options.uri.toString());
      if (options.uri.host == 'primary.test') {
        return ResponseBody.fromString('not valid json {{{', 200);
      }
      final payload = HongguoPromptConfig.builtIn.toJson();
      payload['version'] = 5;
      return ResponseBody.fromString(jsonEncode(payload), 200);
    });

    final service = HongguoPromptConfigService(
      dio: dio,
      urls: const [
        'https://primary.test/hongguo_prompts.json',
        'https://fallback.test/hongguo_prompts.json',
      ],
    );

    final res = await service.refreshFromRemote(settings: settings, force: true);
    expect(res.success, isTrue);
    expect(res.version, 5);
    expect(requested.length, 2);
    expect(requested.first, contains('primary.test'));
    expect(requested.last, contains('fallback.test'));
  });
}
