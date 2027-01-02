import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/model/voice_model.dart';
import '../../data/repository/settings_repository.dart';
import '../../domain/ai/ai_model_registry.dart';
import '../../domain/ai/hongguo_prompt_config_service.dart';
import '../../domain/ai/hongguo_prompt_presets.dart';
import '../../domain/ocr/hongguo_ocr_service.dart';
import '../theme/app_theme.dart';
import '../tts/voice_selector_sheet.dart';
import '../widgets/interactive_ocr_roi_editor.dart';
import '../widgets/online_ai_provider_selector.dart';
import '../widgets/tinyasr_model_manager_sheet.dart';
import 'hongguo_resolver_mode_selector.dart';

class HongguoSettingsSheet extends StatefulWidget {
  final VoidCallback? onOpenLiveRoiEditor;
  final String? currentSampleVideoPath;
  final int currentSampleTimeMs;
  final String? seriesId;
  final String? seriesTitle;

  const HongguoSettingsSheet({
    super.key,
    this.onOpenLiveRoiEditor,
    this.currentSampleVideoPath,
    this.currentSampleTimeMs = 3000,
    this.seriesId,
    this.seriesTitle,
  });

  static Future<void> show(
    BuildContext context, {
    VoidCallback? onOpenLiveRoiEditor,
    String? currentSampleVideoPath,
    int currentSampleTimeMs = 3000,
    String? seriesId,
    String? seriesTitle,
  }) {
    return showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => HongguoSettingsSheet(
        onOpenLiveRoiEditor: onOpenLiveRoiEditor,
        currentSampleVideoPath: currentSampleVideoPath,
        currentSampleTimeMs: currentSampleTimeMs,
        seriesId: seriesId,
        seriesTitle: seriesTitle,
      ),
    );
  }

  @override
  State<HongguoSettingsSheet> createState() => _HongguoSettingsSheetState();
}

class _HongguoSettingsSheetState extends State<HongguoSettingsSheet> {
  SettingsRepository? _settings;
  late TextEditingController _promptController;

  String _translationMode = 'api_online';
  String _selectedGeminiModel = 'gemini-3.5-flash-lite';
  String _subtitleSourceMode = 'ocr';
  int _tinyAsrBeamWidth = 4;
  int _tinyAsrMaxCharsCjk = 20;
  String _ocrModel = 'paddle_v6_tiny';
  String _ocrOnnxEp = 'xnnpack';
  int _ocrFps = 3;
  String _ocrLanguage = 'zh-Hans';
  bool _ocrFrameDiff = true;
  OcrRoiRect _ocrRoi = OcrRoiRect.shortDramaBottom;
  String _genrePreset = HongguoPromptPresets.defaultId;
  String _videoResolverEngine = 'local';
  VoiceItem _selectedVoice = VoicePresets.defaultVoice;
  bool _autoPlay = true;
  int _prefetchCount = 2;
  bool _autoDeleteWatched = true;
  bool _isLoading = true;
  bool _isRefreshingPrompts = false;

  @override
  void initState() {
    super.initState();
    _promptController = TextEditingController();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final s = await SettingsRepository.getInstance();
    if (!mounted) return;
    setState(() {
      _settings = s;
      _translationMode = s.hongguoTranslationMode;
      _selectedGeminiModel = s.selectedGeminiModel;
      _subtitleSourceMode = s.hongguoSubtitleSourceMode;
      _tinyAsrBeamWidth = s.tinyAsrBeamWidth;
      _tinyAsrMaxCharsCjk = s.tinyAsrMaxCharsCjk;
      _ocrModel = s.hongguoOcrModel;
      _ocrOnnxEp = s.hongguoOcrOnnxEp;
      _ocrFps = s.hongguoOcrFps;
      _ocrLanguage = s.hongguoOcrLanguage;
      _ocrFrameDiff = s.hongguoOcrEnableFrameDiff;
      _ocrRoi = s.hongguoOcrRoi;
      final sid = widget.seriesId?.trim() ?? '';
      _genrePreset = sid.isNotEmpty
          ? s.resolveHongguoGenrePresetForSeries(sid)
          : s.hongguoGenrePreset;
      _videoResolverEngine = s.hongguoVideoResolverEngine;
      _selectedVoice = VoicePresets.vietnameseVoices.firstWhere(
        (v) => v.voiceType == s.hongguoSelectedTtsVoice,
        orElse: () => VoicePresets.defaultVoice,
      );
      _autoPlay = s.autoPlayNextEpisode;
      _prefetchCount = s.prefetchEpisodeCount;
      _autoDeleteWatched = s.hongguoAutoDeleteWatched;
      _promptController.text = s.hongguoCustomPrompt;
      _isLoading = false;
    });
  }

  @override
  void dispose() {
    _persistSettings();
    _promptController.dispose();
    super.dispose();
  }

  void _persistSettings() {
    final s = _settings;
    if (s == null) return;
    s.hongguoTranslationMode = _translationMode;
    s.selectedGeminiModel = _selectedGeminiModel;
    s.hongguoSubtitleSourceMode = _subtitleSourceMode;
    s.tinyAsrBeamWidth = _tinyAsrBeamWidth;
    s.tinyAsrMaxCharsCjk = _tinyAsrMaxCharsCjk;
    s.hongguoOcrModel = _ocrModel;
    s.hongguoOcrOnnxEp = _ocrOnnxEp;
    s.hongguoOcrFps = _ocrFps;
    s.hongguoOcrLanguage = _ocrLanguage;
    s.hongguoOcrEnableFrameDiff = _ocrFrameDiff;
    s.hongguoOcrRoi = _ocrRoi;
    final sid = widget.seriesId?.trim() ?? '';
    if (sid.isNotEmpty) {
      s.setHongguoSeriesGenrePreset(sid, _genrePreset);
    } else {
      s.hongguoGenrePreset = _genrePreset;
    }
    s.hongguoVideoResolverEngine = _videoResolverEngine;
    s.hongguoSelectedTtsVoice = _selectedVoice.voiceType;
    s.autoPlayNextEpisode = _autoPlay;
    s.prefetchEpisodeCount = _prefetchCount;
    s.hongguoAutoDeleteWatched = _autoDeleteWatched;
    s.hongguoCustomPrompt = _promptController.text.trim();
  }

  Future<void> _pickVoice({bool autofocusSearch = false}) async {
    HapticFeedback.selectionClick();
    final accent = AppThemePalette.of(context).accentFor(AppTabId.hongguo);
    final picked = await VoiceSelectorSheet.show(
      context,
      currentVoiceType: _selectedVoice.voiceType,
      accentColor: accent,
      title: 'Chọn Giọng Đọc Hồng Quả',
      autofocusSearch: autofocusSearch,
    );

    if (picked != null && mounted) {
      setState(() {
        _selectedVoice = picked;
      });
      _persistSettings();
    }
  }

  void _resetPromptToDefault() {
    HapticFeedback.selectionClick();
    setState(() {
      _promptController.text = HongguoPromptPresets.defaultPrompt;
    });
    _persistSettings();
  }

  Future<void> _refreshPromptConfig() async {
    if (_isRefreshingPrompts) return;
    HapticFeedback.selectionClick();
    final prevDefault = HongguoPromptPresets.defaultPrompt.trim();
    final wasUsingDefault = _promptController.text.trim() == prevDefault;

    setState(() => _isRefreshingPrompts = true);
    final result = await HongguoPromptConfigService.instance.refreshFromRemote(
      settings: _settings,
      force: true,
    );
    if (!mounted) return;

    setState(() {
      _isRefreshingPrompts = false;
      _genrePreset = HongguoPromptPresets.normalizeId(_genrePreset);
      if (result.success && wasUsingDefault) {
        _promptController.text = HongguoPromptPresets.defaultPrompt;
      }
    });
    if (result.success && wasUsingDefault) {
      _persistSettings();
    }

    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            result.success
                ? (result.updated
                      ? 'Đã cập nhật Prompt mới (v${result.version} • ${result.presetCount} thể loại)'
                      : 'Prompt đã ở bản mới nhất (v${result.version} • ${result.presetCount} thể loại)')
                : 'Cập nhật Prompt thất bại: ${result.errorMessage ?? 'Lỗi mạng'}',
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final accent = palette.accentFor(AppTabId.hongguo);
    final hasGradient = palette.backgroundGradientFor(AppTabId.hongguo) != null;
    final cardBg = hasGradient ? palette.surface : palette.surfaceAlt;
    final cardShadows = hasGradient ? palette.cardShadows : const <BoxShadow>[];
    final readableAccent = palette.readableAccent(accent);

    if (_isLoading) {
      return Container(
        padding: const EdgeInsets.all(32),
        decoration: palette.sheetDecorationFor(AppTabId.hongguo),
        child: Center(child: CircularProgressIndicator(color: accent)),
      );
    }

    final bottomPadding = MediaQuery.of(context).viewInsets.bottom;

    return Container(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + bottomPadding),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.90,
      ),
      decoration: palette.sheetDecorationFor(AppTabId.hongguo),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: palette.textMuted.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),

            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: hasGradient
                        ? palette.surface
                        : accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: accent.withValues(alpha: 0.28)),
                  ),
                  child: Icon(
                    Icons.settings_rounded,
                    color: readableAccent,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Cài Đặt Dịch & Xem Phim Hồng Quả',
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(
                    Icons.close_rounded,
                    color: palette.textPrimary,
                    size: 20,
                  ),
                  onPressed: () => Navigator.pop(context),
                  tooltip: 'Đóng',
                ),
              ],
            ),
            const SizedBox(height: 8),

            Flexible(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'NGUỒN GIẢI MÃ VIDEO:',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: palette.border, width: 1.2),
                        boxShadow: cardShadows,
                      ),
                      child: HongguoResolverModeSelector(
                        value: _videoResolverEngine,
                        title: 'Chế độ lấy link & giải mã',
                        onChanged: (mode) {
                          setState(() {
                            _videoResolverEngine = mode;
                          });
                          _persistSettings();
                        },
                      ),
                    ),
                    const SizedBox(height: 16),

                    // ===== 1. CHỌN CHẾ ĐỘ DỊCH =====
                    Text(
                      'CHẾ ĐỘ DỊCH PHIM (HỒNG QUẢ):',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 10),

                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _buildModeOption(
                              palette: palette,
                              cardBg: cardBg,
                              cardShadows: cardShadows,
                              accent: accent,
                              mode: 'capcut',
                              title: 'CapCut Free',
                              badge: 'MIỄN PHÍ',
                              badgeColor: const Color(0xFFD97706),
                              icon: Icons.bolt_rounded,
                              iconColor: const Color(0xFFD97706),
                              description:
                                  'Không cần API Key\nBóc tách âm & dịch nhanh',
                              isSelected: _translationMode == 'capcut',
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _translationMode = 'capcut');
                                _persistSettings();
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _buildModeOption(
                              palette: palette,
                              cardBg: cardBg,
                              cardShadows: cardShadows,
                              accent: accent,
                              mode: 'api_online',
                              title: 'API Online',
                              badge: 'XOAY KEY',
                              badgeColor: accent,
                              icon: Icons.auto_awesome_rounded,
                              iconColor: accent,
                              description:
                                  'Dịch AI ngữ cảnh\nChuẩn văn phong phim',
                              isSelected: _translationMode == 'api_online',
                              onTap: () {
                                HapticFeedback.selectionClick();
                                setState(() => _translationMode = 'api_online');
                                _persistSettings();
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    if (_translationMode == 'api_online') ...[
                      OnlineAiProviderSelectorCard(
                        selectedGeminiModel: _selectedGeminiModel,
                        geminiKeyCount: _settings?.geminiApiKeys.length ?? 0,
                        accentColor: accent,
                        onGeminiModelChanged: (m) {
                          setState(() => _selectedGeminiModel = m);
                          _persistSettings();
                        },
                      ),
                      const SizedBox(height: 12),
                      _buildHongguoSubtitleSourceCard(
                        palette: palette,
                        cardBg: cardBg,
                        cardShadows: cardShadows,
                        accent: accent,
                        readableAccent: readableAccent,
                      ),
                      if (_subtitleSourceMode == 'ocr') ...[
                        const SizedBox(height: 10),
                        _buildHongguoOcrQuickCard(
                          palette: palette,
                          cardBg: cardBg,
                          cardShadows: cardShadows,
                          accent: accent,
                          readableAccent: readableAccent,
                        ),
                      ],
                      if (_subtitleSourceMode == 'tinyasr_local') ...[
                        const SizedBox(height: 10),
                        _buildHongguoTinyAsrQuickCard(
                          palette: palette,
                          cardBg: cardBg,
                          cardShadows: cardShadows,
                          accent: const Color(0xFF0EA5E9),
                          readableAccent: palette.readableAccent(
                            const Color(0xFF0EA5E9),
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Text(
                        (widget.seriesId?.trim().isNotEmpty ?? false)
                            ? 'THỂ LOẠI PHIM NÀY (RIÊNG TỪNG PHIM • MẶC ĐỊNH TỰ ĐỘNG):'
                            : 'THỂ LOẠI PHIM NGẮN (LƯU RIÊNG TỪNG PHIM • MẶC ĐỊNH TỰ ĐỘNG):',
                        style: TextStyle(
                          color: palette.textPrimary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.4,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: HongguoPromptPresets.all.map((preset) {
                          final selected = _genrePreset == preset.id;
                          return ChoiceChip(
                            key: Key('hongguo_genre_chip_${preset.id}'),
                            label: Text(
                              '${preset.emoji} ${preset.shortLabel}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: selected
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: selected
                                    ? readableAccent
                                    : palette.textPrimary,
                              ),
                            ),
                            selected: selected,
                            selectedColor: accent.withValues(alpha: 0.16),
                            backgroundColor: cardBg,
                            side: BorderSide(
                              color: selected ? accent : palette.border,
                            ),
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) {
                              HapticFeedback.selectionClick();
                              setState(() => _genrePreset = preset.id);
                              _persistSettings();
                            },
                          );
                        }).toList(growable: false),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: palette.border),
                          boxShadow: cardShadows,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.cloud_sync_rounded,
                              size: 16,
                              color: readableAccent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Prompt động v${HongguoPromptPresets.activeConfig.version} • ${HongguoPromptPresets.all.length} thể loại',
                                    style: TextStyle(
                                      color: palette.textPrimary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    'Tự cập nhật từ GitHub 1 ngày/lần hoặc bấm cập nhật ngay',
                                    style: TextStyle(
                                      color: palette.textSecondary,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            TextButton.icon(
                              key: const Key('hongguo_refresh_prompt_btn'),
                              style: TextButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                backgroundColor: accent.withValues(alpha: 0.12),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              icon: _isRefreshingPrompts
                                  ? SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: readableAccent,
                                      ),
                                    )
                                  : Icon(
                                      Icons.sync_rounded,
                                      size: 14,
                                      color: readableAccent,
                                    ),
                              label: Text(
                                _isRefreshingPrompts ? 'Đang tải...' : 'Cập nhật',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: readableAccent,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              onPressed: _isRefreshingPrompts
                                  ? null
                                  : _refreshPromptConfig,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              'PROMPT NGỮ CẢNH DỊCH (ZH ➔ VI):',
                              style: TextStyle(
                                color: palette.textPrimary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                            ),
                            icon: Icon(
                              Icons.refresh_rounded,
                              size: 14,
                              color: readableAccent,
                            ),
                            label: Text(
                              'Khôi phục mặc định',
                              style: TextStyle(
                                fontSize: 12,
                                color: readableAccent,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: _resetPromptToDefault,
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Chỉ ghi văn phong, xưng hô hoặc tên nhân vật riêng (viết nối tiếp hoặc sửa trực tiếp; phần kỹ thuật & tên Hán-Việt đã có sẵn ở prompt ẩn).',
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 12,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 8),

                      Container(
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: palette.border, width: 1.1),
                          boxShadow: cardShadows,
                        ),
                        child: TextField(
                          controller: _promptController,
                          maxLines: 4,
                          minLines: 2,
                          onChanged: (_) => _persistSettings(),
                          style: TextStyle(
                            fontSize: 12.5,
                            color: palette.textPrimary,
                            height: 1.45,
                          ),
                          decoration: InputDecoration(
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.all(12),
                            hintText:
                                'Ví dụ: Nam chính tên Diệp Phàm, xưng anh - em với nữ chính...',
                            hintStyle: TextStyle(
                              color: palette.textMuted,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],

                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'GIỌNG LỒNG TIẾNG AI (HỒNG QUẢ):',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.4,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        InkWell(
                          onTap: () => _pickVoice(autofocusSearch: true),
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: palette.surfaceAlt,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: palette.border),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.search_rounded,
                                  size: 14,
                                  color: readableAccent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'Tìm kiếm',
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 11,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Giọng đọc AI tự động lồng tiếng cho các tập phim ngắn Hồng Quả.',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 8),

                    InkWell(
                      onTap: _pickVoice,
                      borderRadius: BorderRadius.circular(14),
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.45),
                            width: 1.2,
                          ),
                          boxShadow: cardShadows,
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                Icons.record_voice_over_rounded,
                                color: accent,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          _selectedVoice.displayName,
                                          style: TextStyle(
                                            color: palette.textPrimary,
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 6,
                                          vertical: 1,
                                        ),
                                        decoration: BoxDecoration(
                                          color: accent.withValues(alpha: 0.16),
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                        child: Text(
                                          'Đang dùng',
                                          style: TextStyle(
                                            color: readableAccent,
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    _selectedVoice.description.isNotEmpty
                                        ? _selectedVoice.description
                                        : 'Giọng đọc CapCut tự nhiên',
                                    style: TextStyle(
                                      color: palette.textSecondary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.4),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Đổi giọng',
                                    style: TextStyle(
                                      color: readableAccent,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 16,
                                    color: readableAccent,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),

                    Text(
                      'PHÁT PHIM & BỘ NHỚ:',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 8),

                    Container(
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: palette.border, width: 1.1),
                        boxShadow: cardShadows,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Tự động chuyển tập & dịch trước',
                                        style: TextStyle(
                                          color: palette.textPrimary,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13.5,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'Tự phát tiếp và dịch ngầm các tập kế tiếp',
                                        style: TextStyle(
                                          color: palette.textSecondary,
                                          fontSize: 12,
                                          height: 1.3,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Switch(
                                  value: _autoPlay,
                                  activeThumbColor: Colors.white,
                                  activeTrackColor: accent,
                                  inactiveThumbColor: palette.isDark
                                      ? const Color(0xFFCBD5E1)
                                      : Colors.white,
                                  inactiveTrackColor: palette.isDark
                                      ? const Color(0xFF334155)
                                      : const Color(0xFFCBD5E1),
                                  onChanged: (val) {
                                    HapticFeedback.selectionClick();
                                    setState(() => _autoPlay = val);
                                    _persistSettings();
                                  },
                                ),
                              ],
                            ),
                          ),

                          if (_autoPlay) ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Icon(
                                        Icons.auto_mode_rounded,
                                        size: 13,
                                        color: readableAccent,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Số tập dịch sẵn trong nền:',
                                        style: TextStyle(
                                          color: palette.textSecondary,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Row(
                                    children: [
                                      _buildCompactBufferOption(
                                        palette,
                                        accent,
                                        1,
                                        '1 tập',
                                      ),
                                      const SizedBox(width: 6),
                                      _buildCompactBufferOption(
                                        palette,
                                        accent,
                                        2,
                                        '2 tập',
                                      ),
                                      const SizedBox(width: 6),
                                      _buildCompactBufferOption(
                                        palette,
                                        accent,
                                        3,
                                        '3 tập',
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],

                          Divider(
                            height: 1,
                            thickness: 0.8,
                            color: palette.border,
                          ),

                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Tự xóa tập đã xem',
                                        style: TextStyle(
                                          color: palette.textPrimary,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13.5,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'Dọn sạch video, phụ đề & lồng tiếng cách 3 tập',
                                        style: TextStyle(
                                          color: palette.textSecondary,
                                          fontSize: 12,
                                          height: 1.3,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Switch(
                                  value: _autoDeleteWatched,
                                  activeThumbColor: Colors.white,
                                  activeTrackColor: accent,
                                  inactiveThumbColor: palette.isDark
                                      ? const Color(0xFFCBD5E1)
                                      : Colors.white,
                                  inactiveTrackColor: palette.isDark
                                      ? const Color(0xFF334155)
                                      : const Color(0xFFCBD5E1),
                                  onChanged: (val) {
                                    HapticFeedback.selectionClick();
                                    setState(() => _autoDeleteWatched = val);
                                    _persistSettings();
                                  },
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildModeOption({
    required AppThemePalette palette,
    required Color cardBg,
    required List<BoxShadow> cardShadows,
    required Color accent,
    required String mode,
    required String title,
    required String badge,
    required Color badgeColor,
    required IconData icon,
    required Color iconColor,
    required String description,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final readableAccent = palette.readableAccent(accent);
    final readableBadge = palette.readableAccent(badgeColor);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: isSelected
              ? Color.alphaBlend(
                  accent.withValues(alpha: palette.isDark ? 0.18 : 0.11),
                  cardBg,
                )
              : cardBg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? accent : palette.border,
            width: isSelected ? 1.8 : 1.1,
          ),
          boxShadow: cardShadows,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: iconColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, color: iconColor, size: 18),
                ),
                Icon(
                  isSelected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_off_rounded,
                  size: 18,
                  color: isSelected ? accent : palette.textSecondary,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isSelected ? readableAccent : palette.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: badgeColor.withValues(alpha: 0.4),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    badge,
                    style: TextStyle(
                      color: readableBadge,
                      fontSize: 9,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              description,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHongguoSubtitleSourceCard({
    required AppThemePalette palette,
    required Color cardBg,
    required List<BoxShadow> cardShadows,
    required Color accent,
    required Color readableAccent,
  }) {
    final isGemma = AiModelRegistry.isGemmaModel(_selectedGeminiModel);
    final modes = <({String key, String label, String sub, String? badge})>[
      (
        key: 'ocr',
        label: 'OCR Phụ đề cứng',
        sub: 'Quét chữ trên video',
        badge: 'MẶC ĐỊNH',
      ),
      (
        key: 'tinyasr_local',
        label: 'TinyASR Local',
        sub: 'Nghe offline iOS (0 cloud)',
        badge: 'OFFLINE',
      ),
      (
        key: 'gemini_audio',
        label: 'Gemini Audio',
        sub: isGemma ? 'Cần Gemini Flash' : 'Nghe thẳng Audio',
        badge: null,
      ),
      (
        key: 'capcut_stt',
        label: 'CapCut STT',
        sub: 'Bóc tách âm thanh',
        badge: null,
      ),
    ];

    Widget buildSourceTile(({String key, String label, String sub, String? badge}) m) {
      final selected = _subtitleSourceMode == m.key;
      final disabled = m.key == 'gemini_audio' && isGemma;
      final tileAccent = m.key == 'tinyasr_local'
          ? const Color(0xFF0EA5E9)
          : accent;
      final tileReadable = palette.readableAccent(tileAccent);
      return Expanded(
        child: GestureDetector(
          key: Key('hongguo_source_mode_${m.key}'),
          onTap: disabled
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  setState(() => _subtitleSourceMode = m.key);
                  _persistSettings();
                },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
            decoration: BoxDecoration(
              color: selected ? tileAccent.withValues(alpha: 0.14) : cardBg,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: selected ? tileAccent : palette.border,
                width: selected ? 1.5 : 1.0,
              ),
              boxShadow: cardShadows,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (m.badge != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: tileAccent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      m.badge!,
                      style: TextStyle(
                        color: tileReadable,
                        fontSize: 8.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                ],
                Text(
                  m.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: disabled
                        ? palette.textMuted
                        : (selected ? tileReadable : palette.textPrimary),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  m.sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'NGUỒN TẠO PHỤ ĐỀ GỐC (HỒNG QUẢ):',
          style: TextStyle(
            color: palette.textPrimary,
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            buildSourceTile(modes[0]),
            const SizedBox(width: 6),
            buildSourceTile(modes[1]),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            buildSourceTile(modes[2]),
            const SizedBox(width: 6),
            buildSourceTile(modes[3]),
          ],
        ),
      ],
    );
  }

  Widget _buildHongguoTinyAsrQuickCard({
    required AppThemePalette palette,
    required Color cardBg,
    required List<BoxShadow> cardShadows,
    required Color accent,
    required Color readableAccent,
  }) {
    Widget buildBeamTile({
      required String title,
      required String subtitle,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return Expanded(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(11),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: selected
                  ? accent.withValues(alpha: 0.14)
                  : palette.surfaceAlt,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: selected ? accent : palette.border,
                width: selected ? 1.3 : 1.0,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected ? readableAccent : palette.textPrimary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.45)),
        boxShadow: cardShadows,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.memory_rounded, color: readableAccent, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'TinyASR Offline (Tiếng Trung zh)',
                      style: TextStyle(
                        color: palette.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Nghe trực tiếp trên iPhone (tự tải model zh ~37 MB ở lần chạy đầu)',
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 11,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  backgroundColor: accent.withValues(alpha: 0.15),
                  foregroundColor: readableAccent,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  minimumSize: const Size(0, 32),
                ),
                onPressed: () {
                  TinyAsrModelManagerSheet.show(
                    context,
                    accentColor: accent,
                    highlightPackId: 'zh',
                  );
                },
                child: const Text(
                  'Model',
                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'CHẾ ĐỘ GIẢI MÃ (BEAM WIDTH):',
            style: TextStyle(
              color: palette.textPrimary,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              buildBeamTile(
                title: 'Chuẩn xác (Beam 4)',
                subtitle: 'Khuyên dùng • Ít sai chữ',
                selected: _tinyAsrBeamWidth >= 4,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _tinyAsrBeamWidth = 4);
                  _persistSettings();
                },
              ),
              const SizedBox(width: 8),
              buildBeamTile(
                title: 'Siêu nhanh (Beam 1)',
                subtitle: 'Greedy • Tốc độ tối đa',
                selected: _tinyAsrBeamWidth == 1,
                onTap: () {
                  HapticFeedback.selectionClick();
                  setState(() => _tinyAsrBeamWidth = 1);
                  _persistSettings();
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Độ dài tối đa câu SRT (Trung/Nhật):',
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                '$_tinyAsrMaxCharsCjk ký tự',
                style: TextStyle(
                  color: readableAccent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3.5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 15),
            ),
            child: Slider(
              value: _tinyAsrMaxCharsCjk.toDouble().clamp(12.0, 32.0),
              min: 12,
              max: 32,
              divisions: 20,
              activeColor: accent,
              onChanged: (v) {
                setState(() => _tinyAsrMaxCharsCjk = v.round());
                _persistSettings();
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHongguoOcrQuickCard({
    required AppThemePalette palette,
    required Color cardBg,
    required List<BoxShadow> cardShadows,
    required Color accent,
    required Color readableAccent,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: accent.withValues(alpha: 0.45)),
        boxShadow: cardShadows,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.document_scanner_rounded, color: accent, size: 17),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Cấu hình nhanh OCR Hồng Quả (iOS)',
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _buildMiniChoicePill(
                palette: palette,
                accent: accent,
                label: 'PP-OCRv6 Tiny ★',
                selected: _ocrModel == 'paddle_v6_tiny',
                onTap: () {
                  setState(() => _ocrModel = 'paddle_v6_tiny');
                  _persistSettings();
                },
              ),
              const SizedBox(width: 6),
              _buildMiniChoicePill(
                palette: palette,
                accent: accent,
                label: 'PP-OCRv4 Mobile',
                selected: _ocrModel == 'paddle_v4_mobile',
                onTap: () {
                  setState(() => _ocrModel = 'paddle_v4_mobile');
                  _persistSettings();
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _buildMiniChoicePill(
                palette: palette,
                accent: accent,
                label: 'XNNPACK ★',
                selected: _ocrOnnxEp == 'xnnpack',
                onTap: () {
                  setState(() => _ocrOnnxEp = 'xnnpack');
                  _persistSettings();
                },
              ),
              const SizedBox(width: 5),
              _buildMiniChoicePill(
                palette: palette,
                accent: accent,
                label: 'CoreML+Fallback',
                selected: _ocrOnnxEp == 'coreml',
                onTap: () {
                  setState(() => _ocrOnnxEp = 'coreml');
                  _persistSettings();
                },
              ),
              const SizedBox(width: 5),
              _buildMiniChoicePill(
                palette: palette,
                accent: accent,
                label: 'CPU',
                selected: _ocrOnnxEp == 'cpu',
                onTap: () {
                  setState(() => _ocrOnnxEp = 'cpu');
                  _persistSettings();
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Tốc độ quét:',
                style: TextStyle(
                  color: palette.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                '$_ocrFps FPS',
                style: TextStyle(
                  color: readableAccent,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          Slider(
            value: _ocrFps.toDouble(),
            min: 1,
            max: 6,
            divisions: 5,
            activeColor: accent,
            onChanged: (v) {
              setState(() => _ocrFps = v.round());
              _persistSettings();
            },
          ),
          Row(
            children: [
              _buildMiniChoicePill(
                palette: palette,
                accent: accent,
                label: 'Tiếng Trung ★',
                selected: _ocrLanguage == 'zh-Hans',
                onTap: () {
                  setState(() => _ocrLanguage = 'zh-Hans');
                  _persistSettings();
                },
              ),
              const SizedBox(width: 5),
              _buildMiniChoicePill(
                palette: palette,
                accent: accent,
                label: 'Phồn thể',
                selected: _ocrLanguage == 'zh-Hant',
                onTap: () {
                  setState(() => _ocrLanguage = 'zh-Hant');
                  _persistSettings();
                },
              ),
              const SizedBox(width: 5),
              _buildMiniChoicePill(
                palette: palette,
                accent: accent,
                label: 'Trung+Anh',
                selected: _ocrLanguage == 'auto',
                onTap: () {
                  setState(() => _ocrLanguage = 'auto');
                  _persistSettings();
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              key: const Key('hongguo_open_roi_editor_btn'),
              style: OutlinedButton.styleFrom(
                foregroundColor: readableAccent,
                side: BorderSide(color: accent.withValues(alpha: 0.65)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () async {
                if (widget.onOpenLiveRoiEditor != null) {
                  _persistSettings();
                  Navigator.of(context).pop();
                  widget.onOpenLiveRoiEditor!();
                  return;
                }
                final updated = await InteractiveOcrRoiCard.showSheet(
                  context,
                  initialRoi: _ocrRoi,
                  sampleVideoPath: widget.currentSampleVideoPath,
                  sampleTimeMs: widget.currentSampleTimeMs,
                  accentColor: accent,
                );
                if (updated != null && mounted) {
                  setState(() => _ocrRoi = updated);
                  _persistSettings();
                }
              },
              icon: const Icon(Icons.crop_free_rounded, size: 17),
              label: Text(
                'Chỉnh vùng OCR bằng tay (${_ocrRoi.describePercent()})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMiniChoicePill({
    required AppThemePalette palette,
    required Color accent,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: 0.16)
                : palette.surfaceAlt,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected ? accent : palette.border,
              width: selected ? 1.3 : 1.0,
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: selected
                  ? palette.readableAccent(accent)
                  : palette.textSecondary,
              fontSize: 11,
              fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCompactBufferOption(
    AppThemePalette palette,
    Color accent,
    int count,
    String label,
  ) {
    final isSelected = _prefetchCount == count;
    final readableAccent = palette.readableAccent(accent);
    return Expanded(
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          setState(() => _prefetchCount = count);
          _persistSettings();
        },
        borderRadius: BorderRadius.circular(8),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: isSelected
                ? accent.withValues(alpha: 0.14)
                : palette.surfaceAlt,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isSelected ? accent : palette.border,
              width: isSelected ? 1.5 : 1.1,
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: isSelected ? readableAccent : palette.textPrimary,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.w600,
              fontSize: 12,
            ),
          ),
        ),
      ),
    );
  }
}
