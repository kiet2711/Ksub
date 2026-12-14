import 'package:flutter/material.dart';

import '../../domain/ai/ai_model_registry.dart';
import '../theme/app_theme.dart';

/// Bộ chọn Model **Gemini** (và Gemma 4 / Custom) dùng chung cho Hồng Quả & Bilibili.
class OnlineAiProviderSelectorCard extends StatelessWidget {
  final String selectedGeminiModel;
  final int geminiKeyCount;
  final ValueChanged<String> onGeminiModelChanged;
  final Color? accentColor;

  const OnlineAiProviderSelectorCard({
    super.key,
    required this.selectedGeminiModel,
    required this.geminiKeyCount,
    required this.onGeminiModelChanged,
    this.accentColor,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final activeAccent = accentColor ?? const Color(0xFF4285F4);

    return ValueListenableBuilder<int>(
      valueListenable: AiModelRegistry.customModelsRevision,
      builder: (context, _, _) {
        final models = AiModelRegistry.allGeminiModels;
        final rawModel = AiModelRegistry.normalizeModelId(selectedGeminiModel);
        final validModel = models.any((m) => m.id == rawModel)
            ? rawModel
            : models.first.id;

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
                  Icon(
                    Icons.auto_awesome_rounded,
                    size: 14,
                    color: palette.readableAccent(activeAccent),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'MODEL GEMINI DỊCH PHỤ ĐỀ ($geminiKeyCount KEY):',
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
                    items: models.map((m) {
                      final icon = AiModelRegistry.isGemmaModel(m.id)
                          ? '💎'
                          : '🤖';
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
                      if (val != null) {
                        onGeminiModelChanged(val);
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                geminiKeyCount > 0
                    ? '✅ Tự động xoay $geminiKeyCount Gemini API Key & đảo model dự phòng khi chạm 429.'
                    : '⚠️ Chưa có Gemini API Key — hãy thêm key trong Cài đặt hệ thống (hoặc app sẽ tạm dùng CapCut Free).',
                style: TextStyle(
                  color: geminiKeyCount > 0
                      ? palette.textSecondary
                      : const Color(0xFFD97706),
                  fontSize: 11,
                  height: 1.3,
                  fontWeight:
                      geminiKeyCount > 0 ? FontWeight.w500 : FontWeight.w600,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
