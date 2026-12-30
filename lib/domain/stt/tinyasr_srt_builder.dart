import '../../data/model/subtitle_document.dart';
import '../../data/model/subtitle_item.dart';
import 'tinyasr_models.dart';

/// Cấu hình thuật toán gom danh sách từ/ký tự của TinyASR thành các câu phụ đề SRT chuẩn.
class TinyAsrSrtConfig {
  /// Khoảng lặng tối thiểu giữa 2 từ (giây) để tự động ngắt sang câu phụ đề mới.
  final double pauseSplitSec;

  /// Số ký tự tối đa gợi ý cho 1 câu phụ đề chữ CJK / không khoảng trắng (Trung, Nhật, Thái...).
  final int maxCharsCjk;

  /// Số ký tự tối đa gợi ý cho 1 câu phụ đề chữ Latin / Tiếng Việt / Hàn.
  final int maxCharsLatin;

  /// Thời lượng tối đa mong muốn của 1 câu phụ đề (giây).
  final double maxCueDurationSec;

  /// Thời lượng hiển thị tối thiểu cho 1 câu ngắn (mili-giây), tự kẹp để không đè câu sau.
  final int minCueDurationMs;

  const TinyAsrSrtConfig({
    this.pauseSplitSec = 0.55,
    this.maxCharsCjk = 20,
    this.maxCharsLatin = 42,
    this.maxCueDurationSec = 4.8,
    this.minCueDurationMs = 450,
  });
}

/// Bộ chuyển đổi đầu ra mức từ/ký tự của TinyASR thành [SubtitleDocument] chuẩn SRT.
class TinyAsrSrtBuilder {
  TinyAsrSrtBuilder._();

  static final RegExp _sentenceEndRegex = RegExp(r'[.?!…。？！។؟।۔]+["»”」』）\)]*$');
  static final RegExp _clauseBreakRegex = RegExp(r'[,;:，、；：—–]+["»”」』）\)]*$');
  static final RegExp _cjkCharRegex = RegExp(
    r'[\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\u0E00-\u0E7F\u1780-\u17FF\u1000-\u109F]',
  );
  static final RegExp _leadingPunctNoSpace = RegExp(
    r'''^[.,?!;:…，。？！、；：”’»」』）\)\]]+''',
  );

  /// Gom danh sách [words] (có `startSec`, `endSec`, `join`) thành [SubtitleDocument].
  static SubtitleDocument buildFromWords(
    List<TinyAsrWord> words, {
    String language = 'zh-Hans',
    TinyAsrSrtConfig config = const TinyAsrSrtConfig(),
    int timeOffsetMs = 0,
  }) {
    if (words.isEmpty) return SubtitleDocument();

    // 1. Tách thô thành các đoạn tự nhiên theo ngắt dòng, khoảng lặng dài, hoặc dấu kết câu
    final naturalSegments = <List<TinyAsrWord>>[];
    var current = <TinyAsrWord>[];

    void flushCurrent() {
      if (current.isNotEmpty) {
        naturalSegments.add(current);
        current = <TinyAsrWord>[];
      }
    }

    for (final raw in words) {
      final text = raw.text;
      if (text.trim().isEmpty) {
        if (text.contains('\n')) {
          flushCurrent();
        }
        continue;
      }

      if (current.isNotEmpty) {
        final prev = current.last;
        final gap = raw.startSec - prev.endSec;
        if (gap >= config.pauseSplitSec) {
          flushCurrent();
        }
      }

      current.add(raw);
      if (_isSentenceEnd(text)) {
        flushCurrent();
      }
    }
    flushCurrent();

    if (naturalSegments.isEmpty) return SubtitleDocument();

    final isCompact = TinyAsrCatalog.isCompactScriptLanguage(language);
    final maxChars = isCompact ? config.maxCharsCjk : config.maxCharsLatin;

    // 2. Chia mềm các đoạn dài (nhân vật nói liền hơi không dừng) tại dấu phẩy hoặc khe nghỉ lớn nhất
    final finalGroups = <List<TinyAsrWord>>[];
    for (final seg in naturalSegments) {
      _splitLongSegment(
        seg,
        maxChars: maxChars,
        maxDurationSec: config.maxCueDurationSec,
        out: finalGroups,
      );
    }

    // 3. Đóng gói thành SubtitleItem với mốc thời gian sạch, không chồng lấn
    final rawItems = <({int startMs, int endMs, String text})>[];
    for (final group in finalGroups) {
      final joined = joinWords(group).trim();
      if (joined.isEmpty) continue;

      final startMs = (group.first.startSec * 1000).round() + timeOffsetMs;
      var endMs = (group.last.endSec * 1000).round() + timeOffsetMs;
      if (endMs <= startMs) {
        endMs = startMs + config.minCueDurationMs;
      }
      rawItems.add((
        startMs: startMs < 0 ? 0 : startMs,
        endMs: endMs < 0 ? config.minCueDurationMs : endMs,
        text: joined,
      ));
    }

    final items = <SubtitleItem>[];
    for (var i = 0; i < rawItems.length; i++) {
      final cur = rawItems[i];
      var startMs = cur.startMs;
      var endMs = cur.endMs;

      if (items.isNotEmpty && startMs < items.last.endMs) {
        startMs = items.last.endMs;
      }
      if (endMs - startMs < config.minCueDurationMs) {
        final desiredEnd = startMs + config.minCueDurationMs;
        if (i + 1 < rawItems.length) {
          final nextStart = rawItems[i + 1].startMs;
          endMs = desiredEnd <= nextStart
              ? desiredEnd
              : (nextStart > startMs ? nextStart : endMs);
        } else {
          endMs = desiredEnd;
        }
      }
      if (endMs <= startMs) {
        endMs = startMs + 200;
      }

      items.add(
        SubtitleItem(
          id: items.length + 1,
          startMs: startMs,
          endMs: endMs,
          originalText: cur.text,
          translatedText: cur.text,
        ),
      );
    }

    final doc = SubtitleDocument(items);
    doc.reindex();
    return doc;
  }

  /// Ghép danh sách [TinyAsrWord] thành chuỗi văn bản tự nhiên đúng quy tắc dấu cách của từng ngôn ngữ.
  static String joinWords(List<TinyAsrWord> words) {
    if (words.isEmpty) return '';
    final sb = StringBuffer();
    for (var i = 0; i < words.length; i++) {
      final w = words[i];
      final piece = w.text.replaceAll('\n', ' ').trim();
      if (piece.isEmpty) continue;
      if (sb.isEmpty) {
        sb.write(piece);
        continue;
      }
      final prevStr = sb.toString();
      final prevLastChar = prevStr.isNotEmpty
          ? prevStr.substring(prevStr.length - 1)
          : '';
      final needNoSpace =
          w.join ||
          _leadingPunctNoSpace.hasMatch(piece) ||
          (_cjkCharRegex.hasMatch(prevLastChar) &&
              _cjkCharRegex.hasMatch(piece.substring(0, 1))) ||
          const {'«', '“', '「', '『', '《', '(', '（', '['}.contains(prevLastChar);
      if (!needNoSpace) {
        sb.write(' ');
      }
      sb.write(piece);
    }
    return sb.toString().trim();
  }

  static bool _isSentenceEnd(String text) =>
      _sentenceEndRegex.hasMatch(text.trim());

  static bool _isClauseBreak(String text) =>
      _clauseBreakRegex.hasMatch(text.trim());

  static void _splitLongSegment(
    List<TinyAsrWord> seg, {
    required int maxChars,
    required double maxDurationSec,
    required List<List<TinyAsrWord>> out,
  }) {
    if (seg.isEmpty) return;

    var startIdx = 0;
    while (startIdx < seg.length) {
      final remain = seg.sublist(startIdx);
      final remainText = joinWords(remain);
      final remainDur = remain.last.endSec - remain.first.startSec;

      if (remain.length <= 1 ||
          (remainText.length <= maxChars && remainDur <= maxDurationSec)) {
        out.add(remain);
        break;
      }

      // Tìm điểm giới hạn tối đa (inclusive) trước khi vượt quá maxChars hoặc maxDurationSec
      var limitRel = 0;
      for (var k = 0; k < remain.length; k++) {
        final slice = remain.sublist(0, k + 1);
        final len = joinWords(slice).length;
        final dur = slice.last.endSec - slice.first.startSec;
        if (k > 0 && (len > maxChars || dur > maxDurationSec)) {
          break;
        }
        limitRel = k;
      }
      if (limitRel == 0) {
        limitRel = 0;
      }

      // Tìm điểm ngắt đẹp nhất trong nửa sau của cửa sổ [minSplit .. limitRel]:
      // 1) Dấu phẩy / ngắt vế (, ; ， 、)
      // 2) Khoảng nghỉ lớn nhất giữa 2 từ (>= 0.10s)
      // 3) Không có thì cắt đúng tại limitRel
      final minSplit = (limitRel * 0.35).floor();
      int? bestClauseIdx;
      for (var k = limitRel; k >= minSplit; k--) {
        if (_isClauseBreak(remain[k].text)) {
          bestClauseIdx = k;
          break;
        }
      }

      int splitAt;
      if (bestClauseIdx != null) {
        splitAt = bestClauseIdx;
      } else {
        int? bestGapIdx;
        var bestGap = 0.09;
        for (var k = minSplit; k <= limitRel && k + 1 < remain.length; k++) {
          final gap = remain[k + 1].startSec - remain[k].endSec;
          if (gap > bestGap) {
            bestGap = gap;
            bestGapIdx = k;
          }
        }
        splitAt = bestGapIdx ?? limitRel;
      }

      // Tránh để lại đuôi quá vụn (1 ký tự/từ cuối cùng) nếu nới thêm 20% vẫn đẹp
      final remainingAfter = remain.length - (splitAt + 1);
      if (remainingAfter == 1 && remain.length >= 3) {
        final fullLen = remainText.length;
        if (fullLen <= (maxChars * 1.25).round() &&
            remainDur <= maxDurationSec * 1.25) {
          out.add(remain);
          break;
        }
      }

      out.add(remain.sublist(0, splitAt + 1));
      startIdx += splitAt + 1;
    }
  }
}
