import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/ai/ai_model_registry.dart';
import '../../domain/ai/hongguo_prompt_presets.dart';
import '../../domain/ocr/hongguo_ocr_service.dart';

class SettingsRepository {
  static SettingsRepository? _instance;
  static const FlutterSecureStorage _secureStorage = FlutterSecureStorage();
  final SharedPreferences prefs;
  String _geminiApiKeysRaw;
  String _bilibiliSessData;

  SettingsRepository._(
    this.prefs,
    this._geminiApiKeysRaw,
    this._bilibiliSessData,
  );

  static Future<SettingsRepository> getInstance() async {
    if (_instance == null) {
      final sp = await SharedPreferences.getInstance();
      var apiKeys = await _secureStorage.read(key: 'gemini_api_keys') ?? '';
      var sessData = await _secureStorage.read(key: 'bilibili_sessdata') ?? '';

      final legacyApiKeys = sp.getString('gemini_api_keys') ?? '';
      final legacySessData = sp.getString('bilibili_sessdata') ?? '';
      if (apiKeys.isEmpty && legacyApiKeys.isNotEmpty) {
        apiKeys = legacyApiKeys;
        await _secureStorage.write(key: 'gemini_api_keys', value: apiKeys);
        await sp.remove('gemini_api_keys');
      }
      if (sessData.isEmpty && legacySessData.isNotEmpty) {
        sessData = legacySessData;
        await _secureStorage.write(key: 'bilibili_sessdata', value: sessData);
        await sp.remove('bilibili_sessdata');
      }
      _instance = SettingsRepository._(sp, apiKeys, sessData);
      _instance!._syncCustomModelsToRegistry();
    }
    return _instance!;
  }

  void _syncCustomModelsToRegistry() {
    AiModelRegistry.updateCustomModels(
      geminiModels: customGeminiModels,
    );
  }

  /// Đọc lại API key mới nhất từ Secure Storage (tránh cache cũ nếu màn khác vừa lưu).
  Future<void> reloadSecureKeys() async {
    try {
      final freshGemini = await _secureStorage.read(key: 'gemini_api_keys');
      if (freshGemini != null && freshGemini.trim().isNotEmpty) {
        _geminiApiKeysRaw = freshGemini;
      } else {
        final legacy = prefs.getString('gemini_api_keys');
        if (legacy != null && legacy.trim().isNotEmpty) {
          _geminiApiKeysRaw = legacy;
        }
      }
    } catch (_) {}
  }

  List<String> get geminiApiKeys {
    return _geminiApiKeysRaw
        .split(RegExp(r'[,;\n]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  set geminiApiKeys(List<String> value) {
    _geminiApiKeysRaw = value.join('\n');
    unawaited(
      _secureStorage.write(key: 'gemini_api_keys', value: _geminiApiKeysRaw),
    );
  }

  String get selectedModel {
    final raw = (prefs.getString('selected_model') ?? '').trim();
    if (raw == 'capcut' || raw == 'none') return raw;
    if (AiModelRegistry.isGeminiFamily(raw)) {
      return AiModelRegistry.normalizeModelId(raw);
    }
    final gem = selectedGeminiModel;
    return gem.isNotEmpty ? gem : 'gemini-3.5-flash-lite';
  }

  set selectedModel(String v) => prefs.setString('selected_model', v);

  String get selectedGeminiModel =>
      prefs.getString('selected_gemini_model') ?? 'gemini-3.5-flash-lite';
  set selectedGeminiModel(String v) => prefs.setString(
    'selected_gemini_model',
    AiModelRegistry.normalizeModelId(v),
  );

  List<String> get customGeminiModels =>
      (prefs.getStringList('custom_gemini_models') ?? const <String>[])
          .map(AiModelRegistry.normalizeModelId)
          .where((id) => id.isNotEmpty)
          .toList();

  set customGeminiModels(List<String> value) {
    final cleaned = value
        .map(AiModelRegistry.normalizeModelId)
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList();
    prefs.setStringList('custom_gemini_models', cleaned);
    _syncCustomModelsToRegistry();
  }

  void addCustomGeminiModel(String modelId) {
    final clean = AiModelRegistry.normalizeModelId(modelId);
    if (clean.isEmpty) return;
    final list = List<String>.from(customGeminiModels);
    if (!list.contains(clean)) {
      list.add(clean);
      customGeminiModels = list;
    }
  }

  void removeCustomGeminiModel(String modelId) {
    final clean = AiModelRegistry.normalizeModelId(modelId);
    final list = customGeminiModels.where((id) => id != clean).toList();
    customGeminiModels = list;
    if (selectedGeminiModel == clean) {
      selectedGeminiModel = 'gemini-3.5-flash-lite';
    }
    if (selectedModel == clean) {
      selectedModel = 'gemini-3.5-flash-lite';
    }
  }

  String get selectedStyle {
    final raw = prefs.getString('selected_style')?.trim() ?? '';
    return raw == 'custom' ? 'custom' : 'Auto';
  }

  set selectedStyle(String v) =>
      prefs.setString('selected_style', v == 'custom' ? 'custom' : 'Auto');

  String get defaultSourceLanguage => prefs.getString('source_lang') ?? 'zh-CN';
  set defaultSourceLanguage(String v) => prefs.setString('source_lang', v);

  double get subtitleFontSize =>
      (prefs.getDouble('sub_font_size') ?? 14.0).clamp(5.0, 30.0);
  set subtitleFontSize(double v) =>
      prefs.setDouble('sub_font_size', v.clamp(5.0, 30.0));

  String get selectedFontFamily =>
      prefs.getString('selected_font_family') ?? '';
  set selectedFontFamily(String v) =>
      prefs.setString('selected_font_family', v.trim());

  List<String> get customFonts =>
      prefs.getStringList('custom_fonts') ?? <String>[];
  set customFonts(List<String> v) => prefs.setStringList('custom_fonts', v);

  static const String subtitleBgNone = 'none';
  static const String subtitleBgFrostedBlur = 'frosted_blur';
  static const String subtitleBgBlackBox = 'black_box';
  static const String subtitleBgSoftPill = 'soft_pill';
  static const String subtitleBgBoldOutline = 'bold_outline';

  static const List<String> validSubtitleBackgroundStyles = [
    subtitleBgNone,
    subtitleBgFrostedBlur,
    subtitleBgBlackBox,
    subtitleBgSoftPill,
    subtitleBgBoldOutline,
  ];

  static const List<({String label, String hex})> subtitleColorPresets = [
    (label: 'Trắng', hex: '#FFFFFF'),
    (label: 'Vàng', hex: '#FFE066'),
    (label: 'Xanh ngọc', hex: '#46DA98'),
    (label: 'Xanh dương', hex: '#7DD3FC'),
    (label: 'Hồng', hex: '#FDA4AF'),
    (label: 'Cam', hex: '#FDBA74'),
  ];

  String get subtitleBackgroundStyle {
    final stored = prefs.getString('sub_bg_style');
    if (stored != null && validSubtitleBackgroundStyles.contains(stored)) {
      return stored;
    }
    return isBlackBoxEnabled ? subtitleBgBlackBox : subtitleBgNone;
  }

  set subtitleBackgroundStyle(String v) {
    final normalized =
        validSubtitleBackgroundStyles.contains(v) ? v : subtitleBgNone;
    prefs.setString('sub_bg_style', normalized);
    prefs.setBool(
      'blackbox_enabled',
      normalized != subtitleBgNone && normalized != subtitleBgBoldOutline,
    );
  }

  bool get isBlackBoxEnabled => prefs.getBool('blackbox_enabled') ?? false;
  set isBlackBoxEnabled(bool v) {
    prefs.setBool('blackbox_enabled', v);
    if (!v) {
      prefs.setString('sub_bg_style', subtitleBgNone);
    } else {
      final current = prefs.getString('sub_bg_style');
      if (current == null ||
          current == subtitleBgNone ||
          current == subtitleBgBoldOutline) {
        prefs.setString('sub_bg_style', subtitleBgBlackBox);
      }
    }
  }

  double get blackBoxHeight => prefs.getDouble('blackbox_height') ?? 64.0;
  set blackBoxHeight(double v) => prefs.setDouble('blackbox_height', v);

  double get blackBoxOpacity => prefs.getDouble('blackbox_opacity') ?? 0.92;
  set blackBoxOpacity(double v) => prefs.setDouble('blackbox_opacity', v);

  static const double defaultPortraitSubtitlePosition = 0.24;
  static const double defaultLandscapeSubtitlePosition = 0.06;

  static double defaultSubtitlePosition({required bool isLandscape}) =>
      isLandscape
      ? defaultLandscapeSubtitlePosition
      : defaultPortraitSubtitlePosition;

  double get subtitlePosPortrait =>
      (prefs.getDouble('sub_pos_portrait') ?? defaultPortraitSubtitlePosition)
          .clamp(0.0, 1.0);
  set subtitlePosPortrait(double v) =>
      prefs.setDouble('sub_pos_portrait', v.clamp(0.0, 1.0));

  double get subtitlePosLandscape =>
      (prefs.getDouble('sub_pos_landscape') ?? defaultLandscapeSubtitlePosition)
          .clamp(0.0, 1.0);
  set subtitlePosLandscape(double v) =>
      prefs.setDouble('sub_pos_landscape', v.clamp(0.0, 1.0));

  double getSubtitlePosition({required bool isLandscape}) =>
      isLandscape ? subtitlePosLandscape : subtitlePosPortrait;

  void setSubtitlePosition(double value, {required bool isLandscape}) {
    if (isLandscape) {
      subtitlePosLandscape = value;
    } else {
      subtitlePosPortrait = value;
    }
  }

  double get subtitleOffsetY => prefs.getDouble('sub_offset_y') ?? 90.0;
  set subtitleOffsetY(double v) => prefs.setDouble('sub_offset_y', v);

  String get subtitleColorHex => prefs.getString('sub_color_hex') ?? '#FFFFFF';
  set subtitleColorHex(String v) => prefs.setString('sub_color_hex', v);

  String get subtitleMode => prefs.getString('sub_mode') ?? 'translated';
  set subtitleMode(String v) => prefs.setString('sub_mode', v);

  bool get isTtsPlaybackEnabled =>
      prefs.getBool('tts_playback_enabled') ?? true;
  set isTtsPlaybackEnabled(bool v) => prefs.setBool('tts_playback_enabled', v);

  double get originalVideoVolume =>
      prefs.getDouble('original_video_volume') ?? 0.57;
  set originalVideoVolume(double v) =>
      prefs.setDouble('original_video_volume', v.clamp(0.0, 1.0));

  double get ttsVolume => prefs.getDouble('tts_volume') ?? 0.72;
  set ttsVolume(double v) => prefs.setDouble('tts_volume', v.clamp(0.0, 1.0));

  double get ttsVoicePitch =>
      (prefs.getDouble('tts_voice_pitch') ?? 1.0).clamp(0.75, 1.25);
  set ttsVoicePitch(double v) =>
      prefs.setDouble('tts_voice_pitch', v.clamp(0.75, 1.25));

  double get ttsVoiceWarmth =>
      (prefs.getDouble('tts_voice_warmth') ?? 0.0).clamp(-1.0, 1.0);
  set ttsVoiceWarmth(double v) =>
      prefs.setDouble('tts_voice_warmth', v.clamp(-1.0, 1.0));

  double get ttsVoiceBrightness =>
      (prefs.getDouble('tts_voice_brightness') ?? 0.0).clamp(-1.0, 1.0);
  set ttsVoiceBrightness(double v) =>
      prefs.setDouble('tts_voice_brightness', v.clamp(-1.0, 1.0));

  static const int minTtsSyncOffsetMs = -5000;
  static const int maxTtsSyncOffsetMs = 5000;

  /// Độ lệch đồng bộ giọng lồng tiếng AI so với phụ đề SRT (ms).
  /// Âm = đọc sớm hơn SRT; Dương = đọc muộn hơn SRT.
  int get ttsSyncOffsetMs =>
      (prefs.getInt('tts_sync_offset_ms') ?? 0).clamp(
        minTtsSyncOffsetMs,
        maxTtsSyncOffsetMs,
      );
  set ttsSyncOffsetMs(int v) => prefs.setInt(
    'tts_sync_offset_ms',
    v.clamp(minTtsSyncOffsetMs, maxTtsSyncOffsetMs),
  );

  String get geminiCustomPrompt =>
      prefs.getString('gemini_custom_prompt') ?? '';
  set geminiCustomPrompt(String v) =>
      prefs.setString('gemini_custom_prompt', v);

  String get targetLanguage => prefs.getString('target_lang') ?? 'vi-VN';
  set targetLanguage(String v) => prefs.setString('target_lang', v);

  String get targetLanguageLabel =>
      prefs.getString('target_lang_label') ?? '🇻🇳 Tiếng Việt (Mặc định)';
  set targetLanguageLabel(String v) => prefs.setString('target_lang_label', v);

  int get geminiThreadCount =>
      (prefs.getInt('gemini_thread_count') ?? 7).clamp(1, 20);
  set geminiThreadCount(int v) =>
      prefs.setInt('gemini_thread_count', v.clamp(1, 20));

  int get geminiBatchSize =>
      (prefs.getInt('gemini_batch_size') ?? 100).clamp(10, 200);
  set geminiBatchSize(int v) =>
      prefs.setInt('gemini_batch_size', v.clamp(10, 200));

  bool get enableSmartModelFallback =>
      prefs.getBool('enable_smart_model_fallback') ?? true;
  set enableSmartModelFallback(bool v) =>
      prefs.setBool('enable_smart_model_fallback', v);

  bool get enableDualModelBalancing =>
      prefs.getBool('enable_dual_model_balancing') ?? true;
  set enableDualModelBalancing(bool v) =>
      prefs.setBool('enable_dual_model_balancing', v);

  int get downloadThreadCount =>
      (prefs.getInt('download_thread_count') ?? 16).clamp(8, 32);
  set downloadThreadCount(int v) =>
      prefs.setInt('download_thread_count', v.clamp(8, 32));

  int get capcutSttConcurrency =>
      (prefs.getInt('capcut_stt_concurrency') ?? 10).clamp(1, 20);
  set capcutSttConcurrency(int v) =>
      prefs.setInt('capcut_stt_concurrency', v.clamp(1, 20));

  /// Xác định model Gemini hiệu lực dựa trên danh sách Gemini Key hiện có.
  String resolvePreferredOnlineTranslationModel() {
    final gemModel = selectedGeminiModel.isNotEmpty
        ? selectedGeminiModel
        : 'gemini-3.5-flash-lite';
    if (geminiApiKeys.isNotEmpty) return gemModel;
    return 'capcut';
  }

  String resolvePlatformTranslationEngine({
    required String mode,
  }) {
    if (mode.trim().toLowerCase() == 'capcut') {
      return 'capcut';
    }
    return resolvePreferredOnlineTranslationModel();
  }

  String resolveHongguoTranslationEngine() => resolvePlatformTranslationEngine(
    mode: hongguoTranslationMode,
  );

  String resolveBilibiliTranslationEngine() => resolvePlatformTranslationEngine(
    mode: bilibiliTranslationMode,
  );

  int get audioSliceConcurrency =>
      (prefs.getInt('audio_slice_concurrency') ?? 10).clamp(1, 20);
  set audioSliceConcurrency(int v) =>
      prefs.setInt('audio_slice_concurrency', v.clamp(1, 20));

  int get audioChunkDurationMin =>
      (prefs.getInt('audio_chunk_duration_min') ?? 10).clamp(1, 15);
  set audioChunkDurationMin(int v) =>
      prefs.setInt('audio_chunk_duration_min', v.clamp(1, 15));

  int get audioChunkDurationSec => audioChunkDurationMin * 60;

  int get ttsThreadCount =>
      (prefs.getInt('tts_thread_count') ?? 50).clamp(1, 100);
  set ttsThreadCount(int v) =>
      prefs.setInt('tts_thread_count', v.clamp(1, 100));

  String get selectedTtsVoice =>
      prefs.getString('selected_tts_voice') ?? 'BV074_streaming';
  set selectedTtsVoice(String v) => prefs.setString('selected_tts_voice', v);

  String get bilibiliSessData => _bilibiliSessData;
  set bilibiliSessData(String v) {
    _bilibiliSessData = v.trim();
    unawaited(
      _secureStorage.write(key: 'bilibili_sessdata', value: _bilibiliSessData),
    );
  }

  String get bilibiliBiliJct => prefs.getString('bilibili_bili_jct') ?? '';
  set bilibiliBiliJct(String v) =>
      prefs.setString('bilibili_bili_jct', v.trim());

  Set<int> get bilibiliFollowedMids {
    final list = prefs.getStringList('bilibili_followed_mids') ?? const [];
    return list.map((e) => int.tryParse(e) ?? 0).where((m) => m > 0).toSet();
  }

  void addBilibiliFollowedMid(int mid) {
    if (mid <= 0) return;
    final set = bilibiliFollowedMids;
    set.add(mid);
    prefs.setStringList(
      'bilibili_followed_mids',
      set.map((e) => e.toString()).toList(),
    );
  }

  void removeBilibiliFollowedMid(int mid) {
    if (mid <= 0) return;
    final set = bilibiliFollowedMids;
    set.remove(mid);
    prefs.setStringList(
      'bilibili_followed_mids',
      set.map((e) => e.toString()).toList(),
    );
  }

  bool isBilibiliMidFollowed(int mid) {
    if (mid <= 0) return false;
    return bilibiliFollowedMids.contains(mid);
  }

  String get bilibiliPreferredQuality =>
      prefs.getString('bilibili_preferred_quality') ?? '80';
  set bilibiliPreferredQuality(String v) =>
      prefs.setString('bilibili_preferred_quality', v);

  int get prefetchEpisodeCount =>
      (prefs.getInt('prefetch_episode_count') ?? 2).clamp(1, 5);
  set prefetchEpisodeCount(int v) =>
      prefs.setInt('prefetch_episode_count', v.clamp(1, 5));

  bool get autoPlayNextEpisode =>
      prefs.getBool('auto_play_next_episode') ?? true;
  set autoPlayNextEpisode(bool v) => prefs.setBool('auto_play_next_episode', v);

  // ===== CẤU HÌNH DỊCH ĐỘC LẬP CHO PHIM NGẮN HỒNG QUẢ (ZH -> VI) =====
  /// Bản prompt mặc định cũ (trước khi tách sạch khỏi prompt ẩn) — giữ lại để tự động
  /// nâng cấp hoặc lọc phần trùng lặp nếu người dùng cũ đã lưu/viết nối tiếp.
  static const String legacyDefaultHongguoPrompt =
      'Bạn là chuyên gia biên kịch và dịch thuật phụ đề phim ngắn Trung Quốc (vi đoản kịch, tổng tài, ngôn tình, đô thị, trọng sinh, chiến thần, cung đấu).\n'
      'Nhiệm vụ: Dịch phụ đề từ tiếng Trung (zh-CN) sang tiếng Việt (vi-VN) chuẩn văn phong phim ảnh, mượt mà, cảm xúc và tự nhiên.\n'
      'Yêu cầu:\n'
      '- Xưng hô nhân vật đúng ngữ cảnh, thân phận, vai vế (tổng tài, phu nhân, thiếu gia, thuộc hạ, bạn bè, đối thủ...).\n'
      '- Giữ nguyên tên riêng Hán-Việt phổ biến, chuyển ngữ các câu thoại thành ngữ/tiếng lóng tự nhiên, bắt tai.\n'
      '- Câu từ ngắn gọn, súc tích, khớp nhịp thoại nhanh của phim ngắn.\n'
      '- Giữ nguyên số dòng và định dạng, chỉ trả về nội dung bản dịch tiếng Việt.';

  /// Prompt ngữ cảnh mặc định gọn sạch cho phim ngắn Hồng Quả:
  /// chỉ chứa hướng dẫn văn phong/nhịp thoại, không lặp vai trò, Hán-Việt, thể loại hay định dạng JSON của prompt ẩn.
  static const String defaultHongguoPrompt =
      '- Văn phong phim ngắn: câu thoại ngắn gọn, dứt khoát, tự nhiên như lời nói hằng ngày, khớp nhịp thoại nhanh và hợp cả đọc phụ đề lẫn lồng tiếng.\n'
      '- Giữ nhất quán xưng hô theo vai vế và mức độ thân mật giữa các nhân vật xuyên suốt tập phim.\n'
      '- Chuyển ngữ thành ngữ, khẩu ngữ tự nhiên và dịch trung thực đúng nghĩa gốc của lời thoại.';

  /// Bật/tắt tự động dịch tiêu đề & mô tả Hồng Quả bằng ML Kit
  bool get hongguoTranslateEnabled =>
      prefs.getBool('hongguo_translate_enabled') ?? true;
  set hongguoTranslateEnabled(bool v) =>
      prefs.setBool('hongguo_translate_enabled', v);

  /// Tùy chọn hiện 3 nút phụ ra ngoài cột phải màn hình lướt Hồng Quả
  bool get hongguoFeedShowSaveButton =>
      prefs.getBool('hongguo_feed_show_save_btn') ?? false;
  set hongguoFeedShowSaveButton(bool v) =>
      prefs.setBool('hongguo_feed_show_save_btn', v);

  bool get hongguoFeedShowSimilarButton =>
      prefs.getBool('hongguo_feed_show_similar_btn') ?? false;
  set hongguoFeedShowSimilarButton(bool v) =>
      prefs.setBool('hongguo_feed_show_similar_btn', v);

  bool get hongguoFeedShowHideButton =>
      prefs.getBool('hongguo_feed_show_hide_btn') ?? false;
  set hongguoFeedShowHideButton(bool v) =>
      prefs.setBool('hongguo_feed_show_hide_btn', v);

  /// Chế độ dịch riêng của Hồng Quả: 'capcut' (CapCut Free) hoặc 'api_online' (API Online tự động xoay model & key)
  String get hongguoTranslationMode =>
      prefs.getString('hongguo_translation_mode') ?? 'api_online';
  set hongguoTranslationMode(String v) =>
      prefs.setString('hongguo_translation_mode', v);

  static const List<String> validHongguoSubtitleSourceModes = <String>[
    'ocr',
    'tinyasr_local',
    'gemini_audio',
    'capcut_stt',
  ];

  static const List<String> validSttEngines = <String>[
    'capcut',
    'tinyasr_local',
  ];

  static String normalizeSttEngine(String? raw) {
    final clean = raw?.trim().toLowerCase() ?? '';
    return validSttEngines.contains(clean) ? clean : 'capcut';
  }

  /// Bộ máy bóc tách lời thoại (STT) mặc định cho Studio, Video Player và Bilibili fallback:
  /// `'capcut'` (CapCut Cloud) | `'tinyasr_local'` (TinyASR Offline cục bộ trên iOS).
  String get sttEngine => normalizeSttEngine(prefs.getString('stt_engine'));
  set sttEngine(String v) =>
      prefs.setString('stt_engine', normalizeSttEngine(v));

  /// Beam width cho TinyASR (1 = Nhanh nhất, 4 = Chuẩn xác mặc định).
  int get tinyAsrBeamWidth =>
      (prefs.getInt('tinyasr_beam_width') ?? 4).clamp(1, 4);
  set tinyAsrBeamWidth(int v) =>
      prefs.setInt('tinyasr_beam_width', v.clamp(1, 4));

  /// Độ dài tối đa gợi ý cho mỗi dòng SRT chữ CJK (Trung, Nhật, Thái...) khi gom từ TinyASR.
  int get tinyAsrMaxCharsCjk =>
      (prefs.getInt('tinyasr_max_chars_cjk') ?? 20).clamp(10, 36);
  set tinyAsrMaxCharsCjk(int v) =>
      prefs.setInt('tinyasr_max_chars_cjk', v.clamp(10, 36));

  /// Độ dài tối đa gợi ý cho mỗi dòng SRT chữ Latin / Tiếng Việt khi gom từ TinyASR.
  int get tinyAsrMaxCharsLatin =>
      (prefs.getInt('tinyasr_max_chars_latin') ?? 42).clamp(20, 70);
  set tinyAsrMaxCharsLatin(int v) =>
      prefs.setInt('tinyasr_max_chars_latin', v.clamp(20, 70));

  static const List<String> validHongguoOcrModels = <String>[
    'paddle_v6_tiny',
    'paddle_v4_mobile',
  ];

  static const List<String> validHongguoOcrOnnxEps = <String>[
    'xnnpack',
    'coreml',
    'cpu',
  ];

  static const List<String> validHongguoOcrLanguages = <String>[
    'zh-Hans',
    'zh-Hant',
    'auto',
  ];

  static String normalizeHongguoSubtitleSourceMode(String? raw) {
    final clean = raw?.trim().toLowerCase() ?? '';
    return validHongguoSubtitleSourceModes.contains(clean) ? clean : 'ocr';
  }

  static String normalizeHongguoOcrModel(String? raw) {
    final clean = raw?.trim().toLowerCase() ?? '';
    return validHongguoOcrModels.contains(clean) ? clean : 'paddle_v6_tiny';
  }

  static String normalizeHongguoOcrOnnxEp(String? raw) {
    final clean = raw?.trim().toLowerCase() ?? '';
    return validHongguoOcrOnnxEps.contains(clean) ? clean : 'xnnpack';
  }

  static String normalizeHongguoOcrLanguage(String? raw) {
    final clean = raw?.trim() ?? '';
    return validHongguoOcrLanguages.contains(clean) ? clean : 'zh-Hans';
  }

  /// Nguồn tạo phụ đề gốc cho Hồng Quả: 'ocr' (Mặc định), 'gemini_audio', hoặc 'capcut_stt'.
  String get hongguoSubtitleSourceMode => normalizeHongguoSubtitleSourceMode(
    prefs.getString('hongguo_subtitle_source_mode'),
  );
  set hongguoSubtitleSourceMode(String v) => prefs.setString(
    'hongguo_subtitle_source_mode',
    normalizeHongguoSubtitleSourceMode(v),
  );

  /// Khả năng tương thích ngược: bật luồng Gemini nghe thẳng âm thanh.
  bool get hongguoDirectAudioGemini =>
      hongguoSubtitleSourceMode == 'gemini_audio';
  set hongguoDirectAudioGemini(bool v) =>
      hongguoSubtitleSourceMode = v ? 'gemini_audio' : 'capcut_stt';

  /// Model OCR Hồng Quả: 'paddle_v6_tiny' (Mặc định) | 'paddle_v4_mobile'.
  String get hongguoOcrModel =>
      normalizeHongguoOcrModel(prefs.getString('hongguo_ocr_model'));
  set hongguoOcrModel(String v) =>
      prefs.setString('hongguo_ocr_model', normalizeHongguoOcrModel(v));

  /// ONNX Runtime Execution Provider cho OCR Hồng Quả: 'xnnpack' (Mặc định) | 'coreml' | 'cpu'.
  String get hongguoOcrOnnxEp =>
      normalizeHongguoOcrOnnxEp(prefs.getString('hongguo_ocr_onnx_ep'));
  set hongguoOcrOnnxEp(String v) =>
      prefs.setString('hongguo_ocr_onnx_ep', normalizeHongguoOcrOnnxEp(v));

  /// Tốc độ lấy mẫu OCR (FPS: 1..6, mặc định 3 FPS).
  int get hongguoOcrFps => (prefs.getInt('hongguo_ocr_fps') ?? 3).clamp(1, 6);
  set hongguoOcrFps(int v) =>
      prefs.setInt('hongguo_ocr_fps', v.clamp(1, 6));

  /// Ngôn ngữ OCR Hồng Quả: 'zh-Hans' (Tiếng Trung - mặc định) | 'zh-Hant' | 'auto'.
  String get hongguoOcrLanguage =>
      normalizeHongguoOcrLanguage(prefs.getString('hongguo_ocr_language'));
  set hongguoOcrLanguage(String v) =>
      prefs.setString('hongguo_ocr_language', normalizeHongguoOcrLanguage(v));

  String get hongguoOcrSourceLanguageCode =>
      hongguoOcrLanguage == 'zh-Hant' ? 'zh-TW' : 'zh-CN';

  /// Bỏ qua khung hình gần như giống hệt để tăng tốc OCR (Frame-Diff).
  bool get hongguoOcrEnableFrameDiff =>
      prefs.getBool('hongguo_ocr_enable_frame_diff') ?? true;
  set hongguoOcrEnableFrameDiff(bool v) =>
      prefs.setBool('hongguo_ocr_enable_frame_diff', v);

  /// Vùng quét OCR chuẩn hóa (0..1) trên khung hình Hồng Quả.
  OcrRoiRect get hongguoOcrRoi => OcrRoiRect.clamped(
    prefs.getDouble('hongguo_ocr_roi_x') ?? OcrRoiRect.shortDramaBottom.x,
    prefs.getDouble('hongguo_ocr_roi_y') ?? OcrRoiRect.shortDramaBottom.y,
    prefs.getDouble('hongguo_ocr_roi_w') ?? OcrRoiRect.shortDramaBottom.width,
    prefs.getDouble('hongguo_ocr_roi_h') ?? OcrRoiRect.shortDramaBottom.height,
  );

  set hongguoOcrRoi(OcrRoiRect roi) {
    final safe = OcrRoiRect.clamped(roi.x, roi.y, roi.width, roi.height);
    prefs.setDouble('hongguo_ocr_roi_x', safe.x);
    prefs.setDouble('hongguo_ocr_roi_y', safe.y);
    prefs.setDouble('hongguo_ocr_roi_w', safe.width);
    prefs.setDouble('hongguo_ocr_roi_h', safe.height);
  }

  /// Thể loại phim ngắn Hồng Quả mặc định toàn cục (mặc định luôn là 'auto').
  /// Khi xem từng bộ phim cụ thể, dùng `resolveHongguoGenrePresetForSeries(seriesId)` để lưu độc lập từng phim.
  String get hongguoGenrePreset =>
      HongguoPromptPresets.normalizeId(prefs.getString('hongguo_genre_preset'));
  set hongguoGenrePreset(String v) => prefs.setString(
    'hongguo_genre_preset',
    HongguoPromptPresets.normalizeId(v),
  );

  static const String _hongguoSeriesGenrePresetsKey =
      'hongguo_series_genre_presets_json';
  static const int _maxStoredSeriesGenres = 300;

  /// Map lưu chip thể loại riêng theo từng `seriesId` của phim Hồng Quả.
  Map<String, String> get hongguoSeriesGenrePresets {
    final raw = prefs.getString(_hongguoSeriesGenrePresetsKey);
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final result = <String, String>{};
      decoded.forEach((key, value) {
        final k = key?.toString().trim() ?? '';
        final v = HongguoPromptPresets.normalizeId(value?.toString());
        if (k.isNotEmpty && v != HongguoPromptPresets.defaultId) {
          result[k] = v;
        }
      });
      return result;
    } catch (_) {
      return const {};
    }
  }

  /// Lấy thể loại riêng đã chọn cho bộ phim (`seriesId`), trả về null nếu đang dùng Tự động ('auto').
  String? getHongguoSeriesGenrePreset(String? seriesId) {
    final id = seriesId?.trim() ?? '';
    if (id.isEmpty) return null;
    return hongguoSeriesGenrePresets[id];
  }

  bool hasHongguoSeriesGenrePreset(String? seriesId) =>
      getHongguoSeriesGenrePreset(seriesId) != null;

  /// Lưu chip thể loại chỉ cho riêng bộ phim (`seriesId`), không ảnh hưởng phim khác.
  /// Nếu chọn 'auto' sẽ xóa mục lưu riêng của phim này để quay về Tự động.
  void setHongguoSeriesGenrePreset(String? seriesId, String presetId) {
    final id = seriesId?.trim() ?? '';
    if (id.isEmpty) return;

    final normalized = HongguoPromptPresets.normalizeId(presetId);
    final updated = Map<String, String>.from(hongguoSeriesGenrePresets);
    updated.remove(id);

    if (normalized != HongguoPromptPresets.defaultId) {
      updated[id] = normalized;
      while (updated.length > _maxStoredSeriesGenres) {
        updated.remove(updated.keys.first);
      }
    }

    if (updated.isEmpty) {
      prefs.remove(_hongguoSeriesGenrePresetsKey);
    } else {
      prefs.setString(_hongguoSeriesGenrePresetsKey, jsonEncode(updated));
    }
  }

  /// Trả về chip thể loại hiệu lực cho một bộ phim Hồng Quả:
  /// giữ đúng thể loại đã chọn riêng cho phim đó; mọi phim khác mặc định là 'auto'.
  String resolveHongguoGenrePresetForSeries(String? seriesId) {
    final id = seriesId?.trim() ?? '';
    if (id.isEmpty) return HongguoPromptPresets.defaultId;
    return getHongguoSeriesGenrePreset(id) ?? HongguoPromptPresets.defaultId;
  }

  /// Kiểm tra xem phiên Hồng Quả hiện tại có dùng OCR phụ đề cứng (PP-OCRv6 Tiny / v4 Mobile) không.
  bool shouldUseHongguoOcr(String engine) {
    if (hongguoTranslationMode.trim().toLowerCase() != 'api_online') {
      return false;
    }
    if (hongguoSubtitleSourceMode != 'ocr') return false;
    return AiModelRegistry.isGeminiFamily(engine);
  }

  /// Kiểm tra xem phiên Hồng Quả hiện tại có dùng TinyASR Offline (nhận diện giọng nói cục bộ) không.
  bool shouldUseHongguoTinyAsr(String engine) {
    if (hongguoTranslationMode.trim().toLowerCase() != 'api_online') {
      return false;
    }
    if (hongguoSubtitleSourceMode != 'tinyasr_local') return false;
    return AiModelRegistry.isGeminiFamily(engine);
  }

  /// Kiểm tra xem phiên Hồng Quả hiện tại có dùng luồng Gemini nghe thẳng âm thanh không.
  bool shouldUseHongguoGeminiDirectAudio(String engine) {
    if (hongguoTranslationMode.trim().toLowerCase() != 'api_online') {
      return false;
    }
    if (hongguoSubtitleSourceMode != 'gemini_audio') return false;
    return AiModelRegistry.isGeminiFamily(engine) &&
        !AiModelRegistry.isGemmaModel(engine);
  }

  static const List<String> validHongguoResolverEngines = <String>[
    'local',
    'hf_local',
    'hf',
  ];

  static String normalizeHongguoResolverEngine(String? raw) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    return validHongguoResolverEngines.contains(normalized)
        ? normalized
        : 'local';
  }

  /// Engine lấy và giải mã video Hồng Quả: 'local', 'hf_local' hoặc 'hf'.
  String get hongguoVideoResolverEngine => normalizeHongguoResolverEngine(
    prefs.getString('hongguo_video_resolver_engine'),
  );
  set hongguoVideoResolverEngine(String v) => prefs.setString(
    'hongguo_video_resolver_engine',
    normalizeHongguoResolverEngine(v),
  );

  /// Chất lượng ưu tiên cho video Hongguo: '1080', '720', '480', '360', 'auto'.
  static const List<String> validHongguoQualities = <String>[
    '1080',
    '720',
    '480',
    '360',
    'auto',
  ];

  String get hongguoPreferredQuality =>
      prefs.getString('hongguo_preferred_quality') ?? '1080';
  set hongguoPreferredQuality(String v) {
    final clean = validHongguoQualities.contains(v) ? v : '1080';
    prefs.setString('hongguo_preferred_quality', clean);
  }

  /// Giọng đọc lồng tiếng AI riêng cho phim ngắn Hồng Quả
  String get hongguoSelectedTtsVoice =>
      prefs.getString('hongguo_selected_tts_voice') ?? selectedTtsVoice;
  set hongguoSelectedTtsVoice(String v) =>
      prefs.setString('hongguo_selected_tts_voice', v);

  /// Tự động xóa các tập đã xem trước (giữ lại 3 tập gần nhất) của phim Hồng Quả
  bool get hongguoAutoDeleteWatched =>
      prefs.getBool('hongguo_auto_delete_watched') ?? true;
  set hongguoAutoDeleteWatched(bool v) =>
      prefs.setBool('hongguo_auto_delete_watched', v);

  /// Tốc độ phát video mặc định / ghi nhớ cho phim ngắn Hồng Quả (0.5x -> 2.0x)
  double get hongguoPlaybackSpeed =>
      (prefs.getDouble('hongguo_playback_speed') ?? 1.0).clamp(0.5, 2.0);
  set hongguoPlaybackSpeed(double v) =>
      prefs.setDouble('hongguo_playback_speed', v.clamp(0.5, 2.0));

  /// Tự động chuyển tập cho phim Hồng Quả khi xem hết video
  bool get hongguoAutoNextEpisode =>
      prefs.getBool('hongguo_auto_next_ep') ?? false;
  set hongguoAutoNextEpisode(bool v) =>
      prefs.setBool('hongguo_auto_next_ep', v);

  /// Số tập dịch trước trong nền khi bật tự chuyển tập (1, 2, 3, 5)
  int get hongguoPreTranslateCount =>
      prefs.getInt('hongguo_pre_translate_count') ?? 2;
  set hongguoPreTranslateCount(int v) =>
      prefs.setInt('hongguo_pre_translate_count', v);

  /// Chế độ xử lý trước: 'sub_and_tts' (Cả Vietsub & Lồng tiếng) hoặc 'sub_only' (Chỉ Vietsub)
  String get hongguoPreTranslateMode =>
      prefs.getString('hongguo_pre_translate_mode') ?? 'sub_and_tts';
  set hongguoPreTranslateMode(String v) =>
      prefs.setString('hongguo_pre_translate_mode', v);

  /// Lưu Tab hiện tại của màn hình Lướt Hồng Quả: 'follow', 'comic', 'real', 'discover'
  String get hongguoFeedTab {
    final stored = prefs.getString('hongguo_feed_tab') ?? 'comic';
    if (stored == 'follow' ||
        stored == 'comic' ||
        stored == 'real' ||
        stored == 'discover') {
      return stored;
    }
    return 'comic';
  }

  set hongguoFeedTab(String v) => prefs.setString('hongguo_feed_tab', v);

  /// Lưu Dạng phim / Danh mục đã chọn trong tab Lướt: 'category/real-drama', 'category/comic-drama', 'category/ai-drama'
  String get hongguoFeedCategory =>
      prefs.getString('hongguo_feed_category') ?? 'category/real-drama';
  set hongguoFeedCategory(String v) =>
      prefs.setString('hongguo_feed_category', v);

  /// Lưu slug thể loại (rỗng nghĩa là Tất cả của dạng phim đó)
  String get hongguoFeedGenreSlug =>
      prefs.getString('hongguo_feed_genre_slug') ?? '';
  set hongguoFeedGenreSlug(String v) =>
      prefs.setString('hongguo_feed_genre_slug', v);

  /// Lưu nhãn tiếng Việt của thể loại / dạng phim
  String get hongguoFeedGenreLabel =>
      prefs.getString('hongguo_feed_genre_label') ?? 'Người thật';
  set hongguoFeedGenreLabel(String v) =>
      prefs.setString('hongguo_feed_genre_label', v);

  /// Lưu tag tiếng Trung tương ứng
  String get hongguoFeedZhTag => prefs.getString('hongguo_feed_zh_tag') ?? '全部';
  set hongguoFeedZhTag(String v) => prefs.setString('hongguo_feed_zh_tag', v);

  /// Danh sách các phim Hồng Quả người dùng đã xem gần đây (để ưu tiên hiển thị phim mới)
  List<String> get hongguoSeenSeriesIds =>
      prefs.getStringList('hongguo_seen_series_ids') ?? [];

  void addHongguoSeenSeriesId(String id) {
    if (id.isEmpty) return;
    final list = List<String>.from(
      prefs.getStringList('hongguo_seen_series_ids') ?? [],
    );
    list.remove(id);
    list.insert(0, id);
    if (list.length > 200) {
      list.removeRange(200, list.length);
    }
    prefs.setStringList('hongguo_seen_series_ids', list);
  }

  /// Trang thể loại đã duyệt gần nhất
  int get hongguoFeedGenrePage => prefs.getInt('hongguo_feed_genre_page') ?? 1;
  set hongguoFeedGenrePage(int v) => prefs.setInt('hongguo_feed_genre_page', v);

  /// Trang thịnh hành đã duyệt gần nhất
  int get hongguoFeedTrendingPage =>
      prefs.getInt('hongguo_feed_trending_page') ?? 1;
  set hongguoFeedTrendingPage(int v) =>
      prefs.setInt('hongguo_feed_trending_page', v);

  /// Trạng thái bộ lọc đa chiều (JSON) cho màn hình Lướt Shorts Hồng Quả
  String get hongguoFeedDiscoveryJson =>
      prefs.getString('hongguo_feed_discovery_json') ?? '';
  set hongguoFeedDiscoveryJson(String v) =>
      prefs.setString('hongguo_feed_discovery_json', v);

  /// Trạng thái bộ lọc đa chiều (JSON) cho Kho Phim Hồng Quả
  String get hongguoCatalogDiscoveryJson =>
      prefs.getString('hongguo_catalog_discovery_json') ?? '';
  set hongguoCatalogDiscoveryJson(String v) =>
      prefs.setString('hongguo_catalog_discovery_json', v);

  /// Chế độ dịch riêng của Bilibili: 'capcut' (CapCut Free) hoặc 'api_online' (AI Online)
  String get bilibiliTranslationMode =>
      prefs.getString('bilibili_translation_mode') ?? 'api_online';
  set bilibiliTranslationMode(String v) =>
      prefs.setString('bilibili_translation_mode', v);

  /// Dung lượng bộ nhớ đệm RAM cho trình phát MediaKit (MB): 32, 64, 128 (mặc định), 256
  int get playerBufferSizeMb =>
      (prefs.getInt('player_buffer_size_mb') ?? 128).clamp(32, 256);
  set playerBufferSizeMb(int v) =>
      prefs.setInt('player_buffer_size_mb', v.clamp(32, 256));

  /// Nguồn lấy phụ đề gốc cho video Bilibili:
  /// 'bilibili_first': Ưu tiên phụ đề gốc Bilibili (nếu có, nếu không mới qua STT) - mặc định
  /// 'capcut_always': Bỏ qua phụ đề Bilibili, luôn nhận diện âm thanh trực tiếp qua CapCut STT
  /// 'tinyasr_always': Bỏ qua phụ đề Bilibili, luôn nhận diện âm thanh offline qua TinyASR Local
  String get bilibiliSubtitleSource =>
      prefs.getString('bilibili_subtitle_source') ?? 'bilibili_first';
  set bilibiliSubtitleSource(String v) =>
      prefs.setString('bilibili_subtitle_source', v);

  /// Định dạng luồng phát video Bilibili khi xem trực tuyến:
  /// 'dash': Luồng DASH tách rời video & audio gốc của Bilibili (mặc định hiện tại)
  /// 'muxed': Luồng MP4 gộp sẵn video + audio (tua mượt mà, không bị ngắt hoặc mất tiếng khi tua)
  String get bilibiliStreamMode =>
      prefs.getString('bilibili_stream_mode') ?? 'dash';
  set bilibiliStreamMode(String v) =>
      prefs.setString('bilibili_stream_mode', v);

  /// Máy chủ CDN ưu tiên cho Bilibili: 'auto' (né MCDN), 'akamai', 'ali', 'cos', 'hw', 'origin'
  String get bilibiliCdnService =>
      prefs.getString('bilibili_cdn_service') ?? 'auto';
  set bilibiliCdnService(String v) =>
      prefs.setString('bilibili_cdn_service', v);

  /// Bật giải mã phần cứng GPU cho trình phát video (giảm nóng/giật khi xem Bilibili)
  bool get bilibiliHardwareDecode =>
      prefs.getBool('bilibili_hw_decode') ?? true;
  set bilibiliHardwareDecode(bool v) => prefs.setBool('bilibili_hw_decode', v);

  /// Giọng đọc lồng tiếng AI riêng cho Bilibili
  String get bilibiliSelectedTtsVoice =>
      prefs.getString('bilibili_selected_tts_voice') ?? selectedTtsVoice;
  set bilibiliSelectedTtsVoice(String v) =>
      prefs.setString('bilibili_selected_tts_voice', v);

  /// Tùy chọn tải video Bilibili về máy để phát offline (chống giật lag)
  bool get downloadBilibiliVideo =>
      prefs.getBool('download_bilibili_video') ?? false;
  set downloadBilibiliVideo(bool v) =>
      prefs.setBool('download_bilibili_video', v);

  /// Prompt ngữ cảnh dịch riêng dành riêng cho phim ngắn Hồng Quả
  String get hongguoCustomPrompt {
    final stored = prefs.getString('hongguo_custom_prompt');
    if (stored == null) return HongguoPromptPresets.defaultPrompt;
    final normalized = stored.replaceAll('\r\n', '\n').trim();
    if (normalized == legacyDefaultHongguoPrompt.trim()) {
      return HongguoPromptPresets.defaultPrompt;
    }
    return stored;
  }

  set hongguoCustomPrompt(String v) =>
      prefs.setString('hongguo_custom_prompt', v);

  static const String _hongguoSeriesPromptsKey = 'hongguo_series_prompts_json';
  static const int _maxStoredSeriesPrompts = 300;

  /// Map lưu prompt dịch riêng theo từng `seriesId` của phim Hồng Quả.
  Map<String, String> get hongguoSeriesPrompts {
    final raw = prefs.getString(_hongguoSeriesPromptsKey);
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final result = <String, String>{};
      decoded.forEach((key, value) {
        final k = key?.toString().trim() ?? '';
        final v = value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) {
          result[k] = v;
        }
      });
      return result;
    } catch (_) {
      return const {};
    }
  }

  /// Lấy prompt riêng đã lưu cho một bộ phim (`seriesId`), trả về null nếu dùng mặc định chung.
  String? getHongguoSeriesPrompt(String? seriesId) {
    final id = seriesId?.trim() ?? '';
    if (id.isEmpty) return null;
    final val = hongguoSeriesPrompts[id]?.replaceAll('\r\n', '\n').trim() ?? '';
    if (val.isEmpty || val == legacyDefaultHongguoPrompt.trim()) {
      return null;
    }
    return val;
  }

  bool hasHongguoSeriesPrompt(String? seriesId) =>
      getHongguoSeriesPrompt(seriesId) != null;

  /// Lưu prompt riêng cho một phim (`seriesId`) mà không làm thay đổi prompt mặc định ngoài.
  /// Nếu truyền rỗng hoặc trùng với prompt mặc định ngoài hiện tại thì xóa cấu hình riêng của phim này.
  void setHongguoSeriesPrompt(String? seriesId, String prompt) {
    final id = seriesId?.trim() ?? '';
    if (id.isEmpty) return;

    final clean = prompt.trim();
    final outer = hongguoCustomPrompt.trim();
    final updated = Map<String, String>.from(hongguoSeriesPrompts);
    updated.remove(id);

    if (clean.isNotEmpty && clean != outer) {
      updated[id] = clean;
      while (updated.length > _maxStoredSeriesPrompts) {
        updated.remove(updated.keys.first);
      }
    }

    if (updated.isEmpty) {
      prefs.remove(_hongguoSeriesPromptsKey);
    } else {
      prefs.setString(_hongguoSeriesPromptsKey, jsonEncode(updated));
    }
  }

  void clearHongguoSeriesPrompt(String? seriesId) =>
      setHongguoSeriesPrompt(seriesId, '');

  /// Trả về prompt hiệu lực cho một phim Hồng Quả: ưu tiên prompt riêng của phim, không có thì lấy prompt mặc định ngoài.
  String resolveHongguoPromptForSeries(String? seriesId) =>
      getHongguoSeriesPrompt(seriesId) ?? hongguoCustomPrompt;

  /// Chất lượng video ưu tiên khi phát online hoặc tải về: '80' (1080p - mặc định), '64' (720p), '32' (480p), '16' (360p)
  String get preferredVideoQuality =>
      prefs.getString('preferred_video_quality') ?? '80';
  set preferredVideoQuality(String v) =>
      prefs.setString('preferred_video_quality', v);

  /// Cho phép phát âm thanh & AI lồng tiếng trong nền khi khóa màn hình hoặc chuyển app
  bool get backgroundPlayEnabled =>
      prefs.getBool('background_play_enabled') ?? true;
  set backgroundPlayEnabled(bool v) =>
      prefs.setBool('background_play_enabled', v);

  /// Bật chế độ thu nhỏ kiểu YouTube (Mini-player)
  bool get miniPlayerEnabled => prefs.getBool('mini_player_enabled') ?? true;
  set miniPlayerEnabled(bool v) => prefs.setBool('mini_player_enabled', v);

  /// Công cụ dịch bình luận Bilibili: 'local' (Google ML Kit on-device, 0 token API) hoặc 'api' (Gemini AI)
  String get commentTranslationEngine =>
      prefs.getString('comment_translation_engine') ?? 'local';
  set commentTranslationEngine(String v) =>
      prefs.setString('comment_translation_engine', v);

  // ===== CẤU HÌNH TRỢ LÝ AI HỒNG QUẢ (GEMINI LIVE API) =====
  /// Model Live API mặc định của Trợ lý Hồng Quả
  String get hongguoAssistantModel =>
      prefs.getString('hongguo_assistant_model') ?? 'gemini-3.8-live';
  set hongguoAssistantModel(String v) =>
      prefs.setString('hongguo_assistant_model', v.trim());

  /// Chế độ đầu ra của Trợ lý: false = Chỉ chữ (im lặng), true = Lời nói + chữ
  bool get hongguoAssistantOutputAudio =>
      prefs.getBool('hongguo_assistant_output_audio') ?? false;
  set hongguoAssistantOutputAudio(bool v) =>
      prefs.setBool('hongguo_assistant_output_audio', v);

  /// Số lượng phim gợi ý mặc định của Trợ lý (1..20)
  int get hongguoAssistantDefaultCount =>
      (prefs.getInt('hongguo_assistant_default_count') ?? 5).clamp(1, 20);
  set hongguoAssistantDefaultCount(int v) =>
      prefs.setInt('hongguo_assistant_default_count', v.clamp(1, 20));

  // ===== CẤU HÌNH TRỢ LÝ AI BILIBILI (GEMINI LIVE API) =====
  /// Model Live API mặc định của Trợ lý Bilibili
  String get bilibiliAssistantModel =>
      prefs.getString('bilibili_assistant_model') ?? hongguoAssistantModel;
  set bilibiliAssistantModel(String v) =>
      prefs.setString('bilibili_assistant_model', v.trim());

  /// Chế độ đầu ra của Trợ lý Bilibili: false = Chỉ chữ, true = Lời nói + chữ
  bool get bilibiliAssistantOutputAudio =>
      prefs.getBool('bilibili_assistant_output_audio') ?? false;
  set bilibiliAssistantOutputAudio(bool v) =>
      prefs.setBool('bilibili_assistant_output_audio', v);

  /// Số lượng kết quả gợi ý mặc định của Trợ lý Bilibili (1..20)
  int get bilibiliAssistantDefaultCount =>
      (prefs.getInt('bilibili_assistant_default_count') ?? 5).clamp(1, 20);
  set bilibiliAssistantDefaultCount(int v) =>
      prefs.setInt('bilibili_assistant_default_count', v.clamp(1, 20));

  // ===== CẤU HÌNH GIAO DIỆN & MÀU SẮC TỪNG TAB =====
  String get uiThemeMode => prefs.getString('ui_theme_mode') ?? 'fresh';
  set uiThemeMode(String v) =>
      prefs.setString('ui_theme_mode', v.trim().isEmpty ? 'fresh' : v.trim());

  String get uiNavStyle => prefs.getString('ui_nav_style') ?? 'floating';
  set uiNavStyle(String v) =>
      prefs.setString('ui_nav_style', v == 'docked' ? 'docked' : 'floating');

  int get uiAccentStudio => prefs.getInt('ui_accent_studio') ?? 0xFF5B5CF6;
  set uiAccentStudio(int v) => prefs.setInt('ui_accent_studio', v);

  int get uiAccentHongguo => prefs.getInt('ui_accent_hongguo') ?? 0xFFFF4D2D;
  set uiAccentHongguo(int v) => prefs.setInt('ui_accent_hongguo', v);

  int get uiAccentBilibili => prefs.getInt('ui_accent_bilibili') ?? 0xFFFB7299;
  set uiAccentBilibili(int v) => prefs.setInt('ui_accent_bilibili', v);

  int get uiAccentHistory => prefs.getInt('ui_accent_history') ?? 0xFF7C3AED;
  set uiAccentHistory(int v) => prefs.setInt('ui_accent_history', v);

  // ===== CACHE DANH SÁCH GIỌNG ĐỌC CAPCUT TẢI ĐỘNG =====
  String get cachedCapcutVoicesJson =>
      prefs.getString('cached_capcut_voices_json') ?? '';
  set cachedCapcutVoicesJson(String v) =>
      prefs.setString('cached_capcut_voices_json', v);

  int get cachedCapcutVoicesUpdatedAtMs =>
      prefs.getInt('cached_capcut_voices_updated_at_ms') ?? 0;
  set cachedCapcutVoicesUpdatedAtMs(int v) =>
      prefs.setInt('cached_capcut_voices_updated_at_ms', v);

  // ===== CACHE CẤU HÌNH PROMPT HỒNG QUẢ TẢI ĐỘNG TỪ GITHUB =====
  String get cachedHongguoPromptConfigJson =>
      prefs.getString('cached_hongguo_prompt_config_json') ?? '';
  set cachedHongguoPromptConfigJson(String v) =>
      prefs.setString('cached_hongguo_prompt_config_json', v);

  int get cachedHongguoPromptConfigUpdatedAtMs =>
      prefs.getInt('cached_hongguo_prompt_config_updated_at_ms') ?? 0;
  set cachedHongguoPromptConfigUpdatedAtMs(int v) =>
      prefs.setInt('cached_hongguo_prompt_config_updated_at_ms', v);
}
