import 'package:flutter/material.dart';

import '../../domain/ai/offline_mlkit_translator.dart';

/// Hiển thị tiêu đề / mô tả đã dịch qua ML Kit nội bộ mà KHÔNG tạo Future mới
/// trong `build()`, đọc cache đồng bộ 0ms và tự động thử lại khi model sẵn sàng.
class MlKitTranslatedText extends StatefulWidget {
  final String text;
  final bool enabled;
  final bool isIntro;
  final String prefix;
  final String suffix;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;
  final bool? softWrap;
  final Widget Function(BuildContext context, String displayText)? builder;

  const MlKitTranslatedText({
    super.key,
    required this.text,
    this.enabled = true,
    this.isIntro = false,
    this.prefix = '',
    this.suffix = '',
    this.style,
    this.maxLines,
    this.overflow,
    this.textAlign,
    this.softWrap,
    this.builder,
  });

  @override
  State<MlKitTranslatedText> createState() => _MlKitTranslatedTextState();
}

class _MlKitTranslatedTextState extends State<MlKitTranslatedText> {
  String? _translated;
  bool _isTranslating = false;
  bool _attemptedFailed = false;
  bool _failedWhileModelReady = false;
  int _requestSeq = 0;

  @override
  void initState() {
    super.initState();
    OfflineMlKitTranslator.translationRevision.addListener(
      _onTranslationRevision,
    );
    _syncCacheAndRequestIfNeeded();
  }

  @override
  void didUpdateWidget(covariant MlKitTranslatedText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.isIntro != widget.isIntro ||
        oldWidget.enabled != widget.enabled) {
      _requestSeq++;
      _isTranslating = false;
      _attemptedFailed = false;
      _failedWhileModelReady = false;
      _translated = null;
      _syncCacheAndRequestIfNeeded();
    }
  }

  @override
  void dispose() {
    _requestSeq++;
    OfflineMlKitTranslator.translationRevision.removeListener(
      _onTranslationRevision,
    );
    super.dispose();
  }

  String? _lookupCache(String clean) {
    return widget.isIntro
        ? OfflineMlKitTranslator.getCachedIntro(clean)
        : OfflineMlKitTranslator.getCachedTitle(clean);
  }

  void _syncCacheAndRequestIfNeeded() {
    if (!widget.enabled) {
      _translated = null;
      return;
    }
    final clean = widget.text.trim();
    if (clean.isEmpty) {
      _translated = null;
      return;
    }
    final cached = _lookupCache(clean);
    if (cached != null && cached.isNotEmpty && cached != clean) {
      _translated = cached;
      _attemptedFailed = false;
      return;
    }
    if (!OfflineMlKitTranslator.containsChinese(clean)) {
      _translated = null;
      return;
    }
    _startTranslation(clean);
  }

  void _startTranslation(String clean) {
    final seq = ++_requestSeq;
    _isTranslating = true;
    final future = widget.isIntro
        ? OfflineMlKitTranslator.translateHongguoIntro(clean)
        : OfflineMlKitTranslator.translateHongguoTitle(clean);
    future.then((result) {
      if (!mounted || seq != _requestSeq || !widget.enabled) return;
      _isTranslating = false;
      final trimmed = result.trim();
      if (trimmed.isNotEmpty && trimmed != clean) {
        _attemptedFailed = false;
        _failedWhileModelReady = false;
        if (_translated != trimmed) {
          setState(() {
            _translated = trimmed;
          });
        }
      } else {
        _attemptedFailed = true;
        _failedWhileModelReady = OfflineMlKitTranslator.isZhToViReady;
      }
    }).catchError((_) {
      if (!mounted || seq != _requestSeq) return;
      _isTranslating = false;
      _attemptedFailed = true;
      _failedWhileModelReady = OfflineMlKitTranslator.isZhToViReady;
    });
  }

  void _onTranslationRevision() {
    if (!mounted || !widget.enabled) return;
    final clean = widget.text.trim();
    if (clean.isEmpty) return;

    final cached = _lookupCache(clean);
    if (cached != null && cached.isNotEmpty && cached != clean) {
      _attemptedFailed = false;
      _failedWhileModelReady = false;
      if (_translated != cached) {
        setState(() {
          _translated = cached;
        });
      }
      return;
    }

    if (_attemptedFailed &&
        !_failedWhileModelReady &&
        !_isTranslating &&
        OfflineMlKitTranslator.isZhToViReady &&
        OfflineMlKitTranslator.containsChinese(clean)) {
      _attemptedFailed = false;
      _startTranslation(clean);
    }
  }

  @override
  Widget build(BuildContext context) {
    final clean = widget.text.trim();
    var coreText = widget.text;
    if (widget.enabled && clean.isNotEmpty) {
      final cached = _lookupCache(clean);
      if (cached != null && cached.isNotEmpty) {
        coreText = cached;
      } else if (_translated != null && _translated!.isNotEmpty) {
        coreText = _translated!;
      }
    }
    final displayText = '${widget.prefix}$coreText${widget.suffix}';
    if (widget.builder != null) {
      return widget.builder!(context, displayText);
    }
    return Text(
      displayText,
      style: widget.style,
      maxLines: widget.maxLines,
      overflow: widget.overflow,
      textAlign: widget.textAlign,
      softWrap: widget.softWrap,
    );
  }
}
