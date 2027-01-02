import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../data/repository/settings_repository.dart';
import 'hongguo_prompt_presets.dart';

class HongguoPromptRefreshResult {
  final bool success;
  final int version;
  final int presetCount;
  final bool updated;
  final bool skippedByThrottle;
  final String? sourceUrl;
  final String? errorMessage;

  const HongguoPromptRefreshResult({
    required this.success,
    required this.version,
    required this.presetCount,
    required this.updated,
    this.skippedByThrottle = false,
    this.sourceUrl,
    this.errorMessage,
  });
}

/// Quản lý nạp & cập nhật động cấu hình Prompt Hồng Quả từ GitHub (`kiet2711/Ksub`):
/// - Offline-first: ưu tiên bản cache mới nhất hoặc bản nhúng sẵn trong `assets/config/hongguo_prompts.json`.
/// - Tự động kiểm tra cập nhật tối đa 1 lần / 24 giờ (`autoRefreshInterval`), hoặc lập tức khi người dùng tự ấn (`force: true`).
class HongguoPromptConfigService {
  static final HongguoPromptConfigService instance =
      HongguoPromptConfigService();

  static const Duration autoRefreshInterval = Duration(hours: 24);
  static const String bundledAssetPath = 'assets/config/hongguo_prompts.json';

  static const List<String> remoteUrls = <String>[
    'https://raw.githubusercontent.com/kiet2711/Ksub/main/assets/config/hongguo_prompts.json',
    'https://cdn.jsdelivr.net/gh/kiet2711/Ksub@main/assets/config/hongguo_prompts.json',
  ];

  final Dio _dio;
  final List<String> _urls;
  Future<HongguoPromptRefreshResult>? _inFlightRefresh;

  HongguoPromptConfigService({Dio? dio, List<String>? urls})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 8),
              responseType: ResponseType.plain,
            ),
          ),
      _urls = urls ?? remoteUrls;

  /// Nạp cấu hình prompt từ cache local và file JSON nhúng sẵn trong app khi khởi động.
  /// Luôn chọn bản hợp lệ có `version` cao hơn (nếu bằng nhau ưu tiên cache đã cập nhật từ GitHub).
  Future<void> loadCachedOrBundled(SettingsRepository settings) async {
    HongguoPromptConfig? bundledConfig;
    try {
      final rawAsset = await rootBundle.loadString(bundledAssetPath);
      bundledConfig = HongguoPromptConfig.tryParseJson(rawAsset);
    } catch (_) {
      // Môi trường unit test không có asset bundle -> fallback về builtIn
    }

    HongguoPromptConfig? cachedConfig;
    final cachedRaw = settings.cachedHongguoPromptConfigJson;
    if (cachedRaw.trim().isNotEmpty) {
      cachedConfig = HongguoPromptConfig.tryParseJson(cachedRaw);
    }

    final base = bundledConfig ?? HongguoPromptConfig.builtIn;
    if (cachedConfig != null && cachedConfig.version >= base.version) {
      HongguoPromptPresets.applyConfig(cachedConfig);
    } else {
      HongguoPromptPresets.applyConfig(base);
    }
  }

  /// Đồng bộ file `hongguo_prompts.json` từ GitHub (chu kỳ tự động 1 ngày / 1 lần, hoặc tức thì khi `force: true`).
  Future<HongguoPromptRefreshResult> refreshFromRemote({
    SettingsRepository? settings,
    bool force = false,
    DateTime? now,
  }) async {
    if (_inFlightRefresh != null) {
      return _inFlightRefresh!;
    }

    final future = _executeRefresh(
      settings: settings,
      force: force,
      now: now,
    );
    _inFlightRefresh = future;
    try {
      return await future;
    } finally {
      _inFlightRefresh = null;
    }
  }

  Future<HongguoPromptRefreshResult> _executeRefresh({
    SettingsRepository? settings,
    required bool force,
    DateTime? now,
  }) async {
    final repo = settings ?? await SettingsRepository.getInstance();
    final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;

    if (!force) {
      final lastMs = repo.cachedHongguoPromptConfigUpdatedAtMs;
      if (lastMs > 0 && nowMs - lastMs < autoRefreshInterval.inMilliseconds) {
        final active = HongguoPromptPresets.activeConfig;
        return HongguoPromptRefreshResult(
          success: true,
          version: active.version,
          presetCount: active.presets.length,
          updated: false,
          skippedByThrottle: true,
        );
      }
    }

    final previousJson = repo.cachedHongguoPromptConfigJson.trim();
    final previousVersion = HongguoPromptPresets.activeConfig.version;
    Object? lastError;

    for (final baseUrl in _urls) {
      try {
        final requestUrl = force ? '$baseUrl?t=$nowMs' : baseUrl;
        final response = await _dio.get<dynamic>(
          requestUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: const {
              'Accept': 'application/json, text/plain',
              'Cache-Control': 'no-cache',
            },
          ),
        );

        final rawBody = _extractRawBody(response.data);
        if (rawBody.isEmpty) {
          lastError = const FormatException('Phản hồi JSON rỗng.');
          continue;
        }

        final parsed = HongguoPromptConfig.tryParseJson(rawBody);
        if (parsed == null) {
          lastError = const FormatException(
            'File hongguo_prompts.json trên GitHub không đúng cấu trúc.',
          );
          continue;
        }

        final normalizedRaw = jsonEncode(parsed.toJson());
        final changed =
            parsed.version != previousVersion || normalizedRaw != previousJson;

        HongguoPromptPresets.applyConfig(parsed);
        repo.cachedHongguoPromptConfigJson = normalizedRaw;
        repo.cachedHongguoPromptConfigUpdatedAtMs = nowMs;

        return HongguoPromptRefreshResult(
          success: true,
          version: parsed.version,
          presetCount: parsed.presets.length,
          updated: changed,
          sourceUrl: baseUrl,
        );
      } catch (e) {
        lastError = e;
        debugPrint('[HongguoPromptConfig] Lỗi tải từ $baseUrl: $e');
      }
    }

    final active = HongguoPromptPresets.activeConfig;
    return HongguoPromptRefreshResult(
      success: false,
      version: active.version,
      presetCount: active.presets.length,
      updated: false,
      errorMessage: _readableError(lastError),
    );
  }

  static String _extractRawBody(dynamic data) {
    if (data == null) return '';
    if (data is String) return data.trim();
    if (data is Map || data is List) return jsonEncode(data);
    return data.toString().trim();
  }

  static String _readableError(Object? error) {
    if (error == null) return 'Không thể tải cấu hình prompt từ GitHub.';
    if (error is DioException) {
      final status = error.response?.statusCode;
      if (status != null) {
        return 'GitHub trả về HTTP $status.';
      }
      return 'Không thể kết nối GitHub (kiểm tra mạng).';
    }
    return error.toString().replaceFirst(RegExp(r'^(Exception|FormatException):\s*'), '');
  }
}
