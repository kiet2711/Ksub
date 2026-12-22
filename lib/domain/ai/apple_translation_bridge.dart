import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Cầu nối gọi Apple Translation Framework (iOS 18+) chạy on-device trên Neural Engine.
/// Trả về `null` trên Android, Web, iOS < 18 hoặc khi gói ngôn ngữ chưa sẵn sàng/bị từ chối
/// để tầng gọi tự động fallback sang Google ML Kit hoặc MyMemory.
class AppleTranslationBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.ksub.app/apple_translation',
  );

  static bool? _available;
  static final Map<String, DateTime> _pairCooldownUntil = <String, DateTime>{};

  static bool get isSupportedPlatform => !kIsWeb && Platform.isIOS;

  @visibleForTesting
  static bool? debugForceAvailable;

  @visibleForTesting
  static Future<String?> Function(
    String text,
    String sourceBcp,
    String targetBcp,
  )? debugTranslateHandler;

  @visibleForTesting
  static Future<List<String>?> Function(
    List<String> texts,
    String sourceBcp,
    String targetBcp,
  )? debugTranslateBatchHandler;

  static bool get hasTestHandler => debugTranslateHandler != null;

  static bool get hasTestBatchHandler => debugTranslateBatchHandler != null;

  static void resetState() {
    _available = null;
    _pairCooldownUntil.clear();
    debugForceAvailable = null;
    debugTranslateHandler = null;
    debugTranslateBatchHandler = null;
  }

  @visibleForTesting
  static void resetForTesting() => resetState();

  static String _pairKey(String source, String target) =>
      '${source.trim().toLowerCase()}->${target.trim().toLowerCase()}';

  static bool _isPairCoolingDown(String key) {
    final until = _pairCooldownUntil[key];
    return until != null && DateTime.now().isBefore(until);
  }

  static void _recordError(String key, PlatformException e) {
    switch (e.code) {
      case 'UNAVAILABLE':
        _available = false;
        break;
      case 'UNSUPPORTED':
        _pairCooldownUntil[key] = DateTime.now().add(
          const Duration(minutes: 10),
        );
        break;
      case 'CANCELLED':
        _pairCooldownUntil[key] = DateTime.now().add(
          const Duration(minutes: 2),
        );
        break;
      default:
        _pairCooldownUntil[key] = DateTime.now().add(
          const Duration(seconds: 20),
        );
        break;
    }
    debugPrint(
      '[AppleTranslation] (${e.code}) ${e.message ?? 'Không thể dịch'} — fallback sang ML Kit',
    );
  }

  static Future<bool> isAvailable() async {
    if (debugForceAvailable != null) return debugForceAvailable!;
    if (debugTranslateHandler != null || debugTranslateBatchHandler != null) {
      return true;
    }
    if (!isSupportedPlatform) return false;
    final cached = _available;
    if (cached != null) return cached;
    try {
      final ok = await _channel.invokeMethod<bool>('isAvailable') ?? false;
      _available = ok;
      return ok;
    } catch (_) {
      _available = false;
      return false;
    }
  }

  static Future<String> checkStatus({
    required String source,
    required String target,
  }) async {
    if (!await isAvailable()) return 'unavailable';
    try {
      return await _channel.invokeMethod<String>('checkStatus', <String, String>{
            'source': source,
            'target': target,
          }) ??
          'unavailable';
    } catch (_) {
      return 'unavailable';
    }
  }

  static Future<String?> translate({
    required String text,
    required String source,
    required String target,
  }) async {
    final clean = text.trim();
    if (clean.isEmpty) return null;

    if (debugTranslateHandler != null) {
      final out = await debugTranslateHandler!(clean, source, target);
      final trimmed = out?.trim();
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    }

    if (!await isAvailable()) return null;
    final key = _pairKey(source, target);
    if (_isPairCoolingDown(key)) return null;

    try {
      final result = await _channel.invokeMethod<String>(
        'translate',
        <String, String>{
          'text': clean,
          'source': source,
          'target': target,
        },
      );
      _pairCooldownUntil.remove(key);
      final trimmed = result?.trim();
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    } on PlatformException catch (e) {
      _recordError(key, e);
      return null;
    } catch (e) {
      _pairCooldownUntil[key] = DateTime.now().add(const Duration(seconds: 20));
      debugPrint('[AppleTranslation] Lỗi không mong đợi: $e');
      return null;
    }
  }

  static Future<List<String>?> translateBatch({
    required List<String> texts,
    required String source,
    required String target,
  }) async {
    if (texts.isEmpty) return const <String>[];

    if (debugTranslateBatchHandler != null) {
      final out = await debugTranslateBatchHandler!(texts, source, target);
      if (out == null || out.length != texts.length) return null;
      return out;
    }

    if (!await isAvailable()) return null;
    final key = _pairKey(source, target);
    if (_isPairCoolingDown(key)) return null;

    try {
      final raw = await _channel.invokeMethod<List<dynamic>>(
        'translateBatch',
        <String, Object>{
          'texts': texts,
          'source': source,
          'target': target,
        },
      );
      if (raw == null || raw.length != texts.length) return null;
      _pairCooldownUntil.remove(key);
      return raw.map((e) => e?.toString() ?? '').toList(growable: false);
    } on PlatformException catch (e) {
      _recordError(key, e);
      return null;
    } catch (e) {
      _pairCooldownUntil[key] = DateTime.now().add(const Duration(seconds: 20));
      debugPrint('[AppleTranslation] Lỗi dịch batch: $e');
      return null;
    }
  }
}
