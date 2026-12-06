import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../domain/ai/ai_model_registry.dart';
import '../theme/app_theme.dart';

/// Widget tái sử dụng để chọn bộ máy nhận diện giọng nói tạo SRT (**CapCut** hoặc **Groq Whisper**)
/// cùng bộ chọn model Whisper (`whisper-large-v3-turbo` / `whisper-large-v3`) & trạng thái xoay Key.
class SttEngineSelectorCard extends StatelessWidget {
  final String sttEngine;
  final String groqSttModel;
  final int groqKeyCount;
  final bool enableModelFallback;
  final bool enableDualModelBalancing;
  final ValueChanged<String> onSttEngineChanged;
  final ValueChanged<String> onGroqSttModelChanged;
  final VoidCallback? onConfigureGroqKey;
  final Color? accentColor;
  final bool compact;

  const SttEngineSelectorCard({
    super.key,
    required this.sttEngine,
    required this.groqSttModel,
    required this.groqKeyCount,
    this.enableModelFallback = true,
    this.enableDualModelBalancing = true,
    required this.onSttEngineChanged,
    required this.onGroqSttModelChanged,
    this.onConfigureGroqKey,
    this.accentColor,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final palette = AppThemePalette.of(context);
    final capcutColor = accentColor ?? palette.accentFor(AppTabId.studio);
    final groqAmber = palette.isDark ? Colors.amber : const Color(0xFFD97706);
    final isGroq = sttEngine.trim().toLowerCase() == 'groq';
    final selectedModel = AiModelRegistry.normalizeGroqSttModelId(groqSttModel);
    final hasKeys = groqKeyCount > 0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: palette.surfaceAlt,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: palette.border),
          ),
          child: Row(
            children: [
              _buildEngineOption(
                context: context,
                palette: palette,
                buttonKey: const Key('stt_engine_capcut_btn'),
                label: 'CapCut STT',
                subtitle: compact ? null : 'Miễn phí • Không cần Key',
                icon: Icons.bolt_rounded,
                activeColor: capcutColor,
                isSelected: !isGroq,
                onTap: () {
                  HapticFeedback.selectionClick();
                  onSttEngineChanged('capcut');
                },
              ),
              const SizedBox(width: 4),
              _buildEngineOption(
                context: context,
                palette: palette,
                buttonKey: const Key('stt_engine_groq_btn'),
                label: 'Groq Whisper',
                subtitle: compact ? null : 'Xuất SRT • Xoay Key & Model',
                icon: Icons.graphic_eq_rounded,
                activeColor: groqAmber,
                isSelected: isGroq,
                onTap: () {
                  HapticFeedback.selectionClick();
                  onSttEngineChanged('groq');
                },
              ),
            ],
          ),
        ),
        if (isGroq) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: palette.surfaceAlt,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: groqAmber.withValues(alpha: 0.45),
              ),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                key: const Key('groq_stt_model_dropdown'),
                value: selectedModel,
                isExpanded: true,
                itemHeight: null,
                dropdownColor: palette.surface,
                icon: Icon(Icons.keyboard_arrow_down_rounded, color: groqAmber),
                selectedItemBuilder: (ctx) {
                  return AiModelRegistry.groqSttModels.map((m) {
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Text(
                          '🎙️ ${m.id} (${m.shortDescription})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    );
                  }).toList(growable: false);
                },
                items: AiModelRegistry.groqSttModels.map((m) {
                  final star = m.isRecommended ? ' ★' : '';
                  return DropdownMenuItem<String>(
                    value: m.id,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${m.id}$star',
                            style: TextStyle(
                              color: palette.textPrimary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            m.shortDescription,
                            style: TextStyle(
                              color: palette.textSecondary,
                              fontSize: 11,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  );
                }).toList(growable: false),
                onChanged: (val) {
                  if (val != null) {
                    onGroqSttModelChanged(val);
                  }
                },
              ),
            ),
          ),
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: hasKeys
                  ? groqAmber.withValues(alpha: 0.10)
                  : Colors.redAccent.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: hasKeys
                    ? groqAmber.withValues(alpha: 0.35)
                    : Colors.redAccent.withValues(alpha: 0.4),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  hasKeys
                      ? Icons.autorenew_rounded
                      : Icons.warning_amber_rounded,
                  size: 15,
                  color: hasKeys ? groqAmber : Colors.redAccent,
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    hasKeys
                        ? _buildStatusLine()
                        : 'Chưa có Groq API Key — cần ít nhất 1 key trong Cài đặt để chạy Whisper STT.',
                    style: TextStyle(
                      color: hasKeys
                          ? palette.textSecondary
                          : Colors.redAccent,
                      fontSize: 11.5,
                      height: 1.3,
                      fontWeight: hasKeys ? FontWeight.w500 : FontWeight.w600,
                    ),
                  ),
                ),
                if (onConfigureGroqKey != null) ...[
                  const SizedBox(width: 6),
                  TextButton(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      foregroundColor: hasKeys ? groqAmber : Colors.redAccent,
                    ),
                    onPressed: onConfigureGroqKey,
                    child: Text(
                      hasKeys ? 'Kiểm tra Key' : 'Nhập Key',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  String _buildStatusLine() {
    final parts = <String>['Sẵn sàng $groqKeyCount Groq Key'];
    if (enableDualModelBalancing) {
      parts.add('Cân bằng tải Turbo + V3 (40 RPM/key)');
    } else if (enableModelFallback) {
      parts.add('Đảo Turbo ⇄ V3 khi 429');
    } else {
      parts.add('Giữ cố định 1 model');
    }
    return parts.join(' • ');
  }

  Widget _buildEngineOption({
    required BuildContext context,
    required AppThemePalette palette,
    required Key buttonKey,
    required String label,
    String? subtitle,
    required IconData icon,
    required Color activeColor,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final readableActive = palette.readableAccent(activeColor);
    return Expanded(
      child: GestureDetector(
        key: buttonKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          padding: EdgeInsets.symmetric(
            horizontal: 8,
            vertical: subtitle == null ? 8 : 9,
          ),
          decoration: BoxDecoration(
            color: isSelected
                ? activeColor.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            border: isSelected
                ? Border.all(
                    color: activeColor.withValues(alpha: 0.72),
                    width: 1.0,
                  )
                : null,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    icon,
                    size: 14,
                    color: isSelected ? readableActive : palette.textMuted,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        style: TextStyle(
                          color: isSelected
                              ? palette.textPrimary
                              : palette.textSecondary,
                          fontSize: 12,
                          fontWeight: isSelected
                              ? FontWeight.w800
                              : FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: isSelected ? readableActive : palette.textMuted,
                    fontSize: 10.5,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
