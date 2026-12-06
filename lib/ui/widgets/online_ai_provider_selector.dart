import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/ai/ai_model_registry.dart';
import '../theme/app_theme.dart';

/// Bộ chọn hãng AI Online (**Gemini** hoặc **Groq AI**) và Model ưu tiên
/// dùng chung cho Hồng Quả & Bilibili để chạy thẳng provider đã chọn mà không
/// phải chờ fallback qua Gemini khi server Gemini chập chờn.
class OnlineAiProviderSelectorCard extends StatelessWidget {
  final String provider; // 'gemini' | 'groq'
  final String selectedGeminiModel;
  final String selectedGroqModel;
  final int geminiKeyCount;
  final int groqKeyCount;
  final ValueChanged<String> onProviderChanged;
  final ValueChanged<String> onGeminiModelChanged;
  final ValueChanged<String> onGroqModelChanged;
  final Color? accentColor;

  const OnlineAiProviderSelectorCard({
    super.key,
    required this.provider,
    required this.selectedGeminiModel,
    required this.selectedGroqModel,
    required this.geminiKeyCount,
    required this.groqKeyCount,
    required this.onProviderChanged,
    required this.onGeminiModelChanged,
    required this.onGroqModelChanged,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final isGroq = provider.trim().toLowerCase() == 'groq';
    final geminiColor = accentColor ?? const Color(0xFF4285F4);
    final groqAmber = palette.isDark ? Colors.amber : const Color(0xFFD97706);
    final activeAccent = isGroq ? groqAmber : geminiColor;

    final models = isGroq
        ? AiModelRegistry.allGroqModels
        : AiModelRegistry.allGeminiModels;
    final rawModel = AiModelRegistry.normalizeModelId(
      isGroq ? selectedGroqModel : selectedGeminiModel,
    );
    final safeModel = models.any((m) => m.id == rawModel)
        ? rawModel
        : models.first.id;

    final activeKeyCount = isGroq ? groqKeyCount : geminiKeyCount;
    final altKeyCount = isGroq ? geminiKeyCount : groqKeyCount;
    final altName = isGroq ? 'Gemini' : 'Groq AI';

    return ValueListenableBuilder<int>(
      valueListenable: AiModelRegistry.customModelsRevision,
      builder: (context, _, _) {
        final refreshedModels = isGroq
            ? AiModelRegistry.allGroqModels
            : AiModelRegistry.allGeminiModels;
        final validModel = refreshedModels.any((m) => m.id == safeModel)
            ? safeModel
            : refreshedModels.first.id;

        return Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: palette.surfaceAlt,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: activeAccent.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'AI DỊCH ƯU TIÊN (CHẠY THẲNG TỪ ĐẦU):',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              Row(
                children: [
                  _buildProviderPill(
                    palette: palette,
                    pillKey: const Key('online_ai_provider_gemini_btn'),
                    label: 'Gemini',
                    keyBadge: '$geminiKeyCount key',
                    icon: Icons.auto_awesome_rounded,
                    color: geminiColor,
                    isSelected: !isGroq,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      onProviderChanged('gemini');
                    },
                  ),
                  const SizedBox(width: 6),
                  _buildProviderPill(
                    palette: palette,
                    pillKey: const Key('online_ai_provider_groq_btn'),
                    label: 'Groq AI',
                    keyBadge: '$groqKeyCount key',
                    icon: Icons.electric_bolt_rounded,
                    color: groqAmber,
                    isSelected: isGroq,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      onProviderChanged('groq');
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                decoration: BoxDecoration(
                  color: palette.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: palette.border),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    key: const Key('online_ai_model_dropdown'),
                    value: validModel,
                    isExpanded: true,
                    dropdownColor: palette.surface,
                    icon: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: activeAccent,
                    ),
                    style: TextStyle(
                      color: palette.textPrimary,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                    items: refreshedModels.map((m) {
                      final icon = AiModelRegistry.isGemmaModel(m.id)
                          ? '💎'
                          : (isGroq ? '⚡' : '🤖');
                      final rec = m.isRecommended ? ' ★' : '';
                      return DropdownMenuItem<String>(
                        value: m.id,
                        child: Text(
                          '$icon ${m.displayName}$rec',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    }).toList(growable: false),
                    onChanged: (val) {
                      if (val == null) return;
                      if (isGroq) {
                        onGroqModelChanged(val);
                      } else {
                        onGeminiModelChanged(val);
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                activeKeyCount > 0
                    ? '✅ Gọi thẳng ${isGroq ? 'Groq AI' : 'Gemini'} trước ($activeKeyCount key); chỉ fallback sang $altName khi lỗi/429.'
                    : (altKeyCount > 0
                          ? '⚠️ Chưa có key ${isGroq ? 'Groq' : 'Gemini'} — tạm tự chuyển sang $altName ($altKeyCount key).'
                          : '⚠️ Chưa có API Key — hãy thêm key trong Cài đặt hệ thống (hoặc app sẽ tạm dùng CapCut Free).'),
                style: TextStyle(
                  color: activeKeyCount > 0
                      ? palette.textSecondary
                      : const Color(0xFFD97706),
                  fontSize: 11,
                  height: 1.3,
                  fontWeight: activeKeyCount > 0
                      ? FontWeight.w500
                      : FontWeight.w600,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildProviderPill({
    required AppThemePalette palette,
    required Key pillKey,
    required String label,
    required String keyBadge,
    required IconData icon,
    required Color color,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final readable = palette.readableAccent(color);
    return Expanded(
      child: GestureDetector(
        key: pillKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          decoration: BoxDecoration(
            color: isSelected
                ? color.withValues(alpha: 0.16)
                : palette.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected ? color : palette.border,
              width: isSelected ? 1.4 : 1.0,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 14,
                color: isSelected ? readable : palette.textMuted,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isSelected
                        ? palette.textPrimary
                        : palette.textSecondary,
                    fontSize: 12,
                    fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  keyBadge,
                  style: TextStyle(
                    color: readable,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
