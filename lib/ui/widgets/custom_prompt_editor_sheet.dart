import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Bottom sheet gọn nhẹ gồm 1 ô nhập Prompt duy nhất, nút Reset mặc định và nút Lưu.
/// Không kèm chip gợi ý và không tự động ép dịch lại phụ đề đã tạo.
class CustomPromptEditorSheet extends StatefulWidget {
  final String title;
  final String subtitle;
  final String initialPrompt;
  final String defaultPromptValue;
  final String defaultButtonLabel;
  final Color accentColor;
  final ValueChanged<String> onSave;

  const CustomPromptEditorSheet({
    super.key,
    required this.title,
    required this.subtitle,
    required this.initialPrompt,
    required this.defaultPromptValue,
    this.defaultButtonLabel = 'Reset mặc định',
    this.accentColor = const Color(0xFFFF6A00),
    required this.onSave,
  });

  static Future<void> show(
    BuildContext context, {
    required String title,
    required String subtitle,
    required String initialPrompt,
    required String defaultPromptValue,
    String defaultButtonLabel = 'Reset mặc định',
    Color accentColor = const Color(0xFFFF6A00),
    required ValueChanged<String> onSave,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) => CustomPromptEditorSheet(
        title: title,
        subtitle: subtitle,
        initialPrompt: initialPrompt,
        defaultPromptValue: defaultPromptValue,
        defaultButtonLabel: defaultButtonLabel,
        accentColor: accentColor,
        onSave: onSave,
      ),
    );
  }

  @override
  State<CustomPromptEditorSheet> createState() =>
      _CustomPromptEditorSheetState();
}

class _CustomPromptEditorSheetState extends State<CustomPromptEditorSheet> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialPrompt);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final bottomPad = MediaQuery.paddingOf(context).bottom;
    final accent = widget.accentColor;

    return Container(
      padding: EdgeInsets.fromLTRB(
        16,
        10,
        16,
        (bottomInset > 0 ? bottomInset : bottomPad) + 16,
      ),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      decoration: const BoxDecoration(
        color: Color(0xFF181A22),
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                Icon(Icons.edit_note_rounded, color: accent, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15.5,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        widget.subtitle,
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(
                    Icons.close_rounded,
                    color: Colors.white54,
                    size: 20,
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              decoration: BoxDecoration(
                color: const Color(0xFF12141B),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white12),
              ),
              child: TextField(
                key: const Key('custom_prompt_editor_field'),
                controller: _controller,
                minLines: 5,
                maxLines: 8,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  height: 1.45,
                ),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  contentPadding: EdgeInsets.all(12),
                  hintText: 'Nhập nội dung prompt dịch thuật...',
                  hintStyle: TextStyle(color: Colors.white38, fontSize: 12),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('custom_prompt_reset_btn'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: accent,
                      side: BorderSide(color: accent.withValues(alpha: 0.55)),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 11,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      setState(() {
                        _controller.text = widget.defaultPromptValue;
                        _controller.selection = TextSelection.collapsed(
                          offset: _controller.text.length,
                        );
                      });
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(
                      widget.defaultButtonLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton(
                    key: const Key('custom_prompt_save_btn'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 11,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () {
                      final val = _controller.text.trim();
                      Navigator.of(context).pop();
                      widget.onSave(val);
                    },
                    child: const Text(
                      'Lưu Prompt',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
