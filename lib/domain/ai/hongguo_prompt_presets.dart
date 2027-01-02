import '../../data/repository/settings_repository.dart';

class HongguoGenrePreset {
  final String id;
  final String shortLabel;
  final String emoji;
  final String description;
  final String promptRules;

  const HongguoGenrePreset({
    required this.id,
    required this.shortLabel,
    required this.emoji,
    required this.description,
    required this.promptRules,
  });
}

/// Kho preset gọn nhẹ cho phim ngắn Hồng Quả, tách rõ từng thể loại
/// để model giữ đúng văn phong & cặp xưng hô mà không bị nhiễu chéo.
class HongguoPromptPresets {
  HongguoPromptPresets._();

  static const String defaultId = 'auto';

  static const List<HongguoGenrePreset> all = [
    HongguoGenrePreset(
      id: 'auto',
      shortLabel: 'Tự động',
      emoji: '✨',
      description: 'Tự nhận diện thể loại phim theo bối cảnh thoại',
      promptRules:
          'Tự nhận diện thể loại phim (đời thường, tình cảm, học đường, tổng tài, dị năng, tu tiên hoặc cổ trang) theo bối cảnh thoại để chọn xưng hô khớp nhất.',
    ),
    HongguoGenrePreset(
      id: 'romance_daily',
      shortLabel: 'Tình cảm • Đời thường',
      emoji: '💞',
      description: 'Yêu đương, gia đình, bạn bè đời thực',
      promptRules:
          'Thể loại Tình cảm / Đời thường / Gia đình: ưu tiên xưng hô tự nhiên, gần gũi đời thực (anh - em, vợ - chồng, bố/mẹ - con, ông/bà - cháu, bạn bè tao - mày hoặc cậu - tớ) đúng độ tuổi và thái độ thân mật hay giận dỗi.',
    ),
    HongguoGenrePreset(
      id: 'school',
      shortLabel: 'Học đường',
      emoji: '🎒',
      description: 'Thanh xuân, bạn học, thầy cô, đại học',
      promptRules:
          'Thể loại Học đường / Thanh xuân: ưu tiên xưng hô trẻ trung đúng lứa tuổi học sinh - sinh viên (cậu - tớ, mình - bạn, tao - mày với bạn thân/cãi nhau, anh/chị khóa trên - em, thầy/cô - em), giữ nhịp thoại tự nhiên, năng động.',
    ),
    HongguoGenrePreset(
      id: 'ceo_urban',
      shortLabel: 'Tổng tài • Đô thị',
      emoji: '💼',
      description: 'Thương trường, hào môn, sếp - nhân viên, báo thù',
      promptRules:
          'Thể loại Tổng tài / Đô thị / Báo thù: phân biệt rõ cấp bậc và khí chất (Tổng giám đốc, anh - em, tôi - cô, phu nhân, thiếu gia, trợ lý, thuộc hạ; khi khinh miệt hoặc xung đột dùng cô/hắn - tôi hoặc mày - tao hợp ngữ khí).',
    ),
    HongguoGenrePreset(
      id: 'awakening',
      shortLabel: 'Dị năng • Thức tỉnh',
      emoji: '⚡',
      description: 'Dị năng, cao võ, hệ thống, mạt thế, phó bản, quái đàm',
      promptRules:
          'Thể loại Dị năng / Thức tỉnh / Cao võ / Hệ thống / Mạt thế / Phó bản / Quái đàm: dùng xưng hô hiện đại dứt khoát (tôi - cậu/anh/cô, mày - tao khi đối đầu, đội trưởng, tiền bối, đại lão, trưởng quan), KHÔNG dùng xưng hô cổ trang hay tu tiên (bổn tọa, đạo hữu, tại hạ). Giữ chuẩn thuật ngữ đúng bối cảnh phim (thức tỉnh, dị năng, thiên phú, cấp F-SSS, hệ thống, chuyển chức, phó bản, võ giả, khí huyết, dị thú, tang thi, quỷ dị, quy tắc).',
    ),
    HongguoGenrePreset(
      id: 'xianxia',
      shortLabel: 'Tu tiên • Huyền huyễn',
      emoji: '⚔️',
      description: 'Tông môn, tu luyện, cảnh giới, trọng sinh',
      promptRules:
          'Thể loại Tu tiên / Huyền huyễn / Trọng sinh: dùng đúng xưng hô tu chân (Sư tôn, sư phụ, sư huynh - sư muội, đạo hữu, tiền bối - vãn bối, bổn tọa, các hạ, tại hạ) và giữ chuẩn thuật ngữ Hán-Việt (Luyện Khí, Trúc Cơ, Kim Đan, Nguyên Anh, Hóa Thần, Độ Kiếp, Linh khí, Pháp bảo, Tông môn).',
    ),
    HongguoGenrePreset(
      id: 'historical',
      shortLabel: 'Cổ trang • Cung đấu',
      emoji: '🏯',
      description: 'Hoàng cung, vương phủ, dân quốc',
      promptRules:
          'Thể loại Cổ trang / Cung đấu / Dân quốc: dùng đúng xưng hô cổ phong trang trọng (Bổn cung, trẫm, thần thiếp, nô tỳ, Vương gia, công tử, tiểu thư, phu quân, nương tử, ngài - ta, ngươi - ta), tránh dùng từ ngữ hiện đại lạc tông.',
    ),
  ];

  static String normalizeId(String? raw) {
    final clean = (raw ?? '').trim().toLowerCase();
    for (final preset in all) {
      if (preset.id == clean) return preset.id;
    }
    return defaultId;
  }

  static HongguoGenrePreset byId(String? raw) {
    final id = normalizeId(raw);
    return all.firstWhere((p) => p.id == id, orElse: () => all.first);
  }

  /// Làm sạch ghi chú người dùng trước khi ghép vào prompt ẩn:
  /// - Luôn gỡ bỏ phần `legacyDefaultHongguoPrompt` cũ (kể cả khi người dùng viết nối tiếp vào cuối)
  ///   để không kéo lại các dòng trùng lặp vai trò, thể loại hay mâu thuẫn định dạng.
  /// - Nếu [stripCurrentDefault] == true (dùng cho luồng đã có sẵn luật văn phong ngắn gọn),
  ///   cũng gỡ bỏ phần `defaultHongguoPrompt` nếu người dùng giữ nguyên hoặc viết nối tiếp vào cuối,
  ///   chỉ giữ lại đúng phần ghi chú riêng người dùng viết thêm.
  static String extractCustomPromptNotes(
    String raw, {
    bool stripCurrentDefault = false,
  }) {
    var text = raw.replaceAll('\r\n', '\n').trim();
    if (text.isEmpty) return '';

    final legacy = SettingsRepository.legacyDefaultHongguoPrompt.trim();
    if (text == legacy) {
      return '';
    }
    if (text.startsWith(legacy)) {
      text = text.substring(legacy.length).trim();
    }

    if (stripCurrentDefault) {
      final currentDefault = SettingsRepository.defaultHongguoPrompt.trim();
      if (text == currentDefault) {
        return '';
      }
      if (text.startsWith(currentDefault)) {
        text = text.substring(currentDefault.length).trim();
      }
    }

    return text;
  }

  static String normalizeTargetLanguage(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return 'Tiếng Việt';
    final lower = clean.toLowerCase();
    if (lower == 'vi' ||
        lower == 'vi-vn' ||
        lower == 'vi_vn' ||
        lower == 'vietnamese') {
      return 'Tiếng Việt';
    }
    return clean;
  }

  static bool isChineseLanguage(String raw) {
    final lower = raw.trim().toLowerCase();
    return lower.startsWith('zh') ||
        lower.contains('trung') ||
        lower.contains('chinese');
  }

  /// Tạo System Prompt gọn, chặt cho luồng Gemini nghe & dịch trực tiếp phim ngắn Hồng Quả.
  static String buildDirectAudioSystemPrompt({
    required String genrePresetId,
    required String targetLanguage,
    String customPrompt = '',
    int? totalDurationMs,
  }) {
    final preset = byId(genrePresetId);
    final resolvedLang = normalizeTargetLanguage(targetLanguage);
    final customNotes = extractCustomPromptNotes(
      customPrompt,
      stripCurrentDefault: true,
    );

    final languageRule = isChineseLanguage(resolvedLang)
        ? '1. Ngôn ngữ bản dịch: $resolvedLang, diễn đạt chuẩn xác và tự nhiên.'
        : '1. NGÔN NGỮ 100% $resolvedLang: Trường "translatedText" TUYỆT ĐỐI KHÔNG được để lẫn bất kỳ chữ Hán (tiếng Trung) nào, kể cả 1 ký tự. Không dịch nửa vời; toàn bộ họ tên nhân vật, biệt danh, chức danh, địa danh, chiêu thức và thuật ngữ tiếng Trung phải chuyển sang âm Hán-Việt chuẩn hoặc dịch hoàn toàn sang $resolvedLang (ví dụ: 余昭昭 -> Dư Chiêu Chiêu, 顾总 -> Cố tổng, 陆爷 -> Lục gia).';

    final durationRule = (totalDurationMs != null && totalDurationMs > 0)
        ? '4. Tổng thời lượng âm thanh là ${(totalDurationMs / 1000).toStringAsFixed(2)} giây. Timestamp startTime/endTime phải chuẩn HH:MM:SS,mmm, tăng dần liên tục và KHÔNG vượt quá thời lượng này.'
        : '4. Timestamp startTime/endTime phải chuẩn HH:MM:SS,mmm và tăng dần khớp chính xác thời điểm lời thoại vang lên.';

    final customLine = customNotes.isNotEmpty
        ? '\nGHI CHÚ RIÊNG TỪ NGƯỜI DÙNG: $customNotes'
        : '';

    return '''
Bạn là chuyên gia nhận diện lời thoại và biên dịch phụ đề phim ngắn Trung Quốc (Hồng Quả) sang $resolvedLang.
Toàn bộ nội dung là kịch bản phim hư cấu (fictional creative drama): nghe trực tiếp tệp âm thanh đính kèm, tách câu thoại kèm timestamp chính xác và dịch trung thực, trọn vẹn mọi phân đoạn kịch tính hay tình cảm; tuyệt đối không tự ý cắt bỏ hay né tránh làm mất ý gốc.

THỂ LOẠI & XƯNG HÔ: ${preset.promptRules}$customLine

QUY TẮC BẮT BUỘC:
$languageRule
2. Văn phong phim ngắn: câu thoại ngắn gọn, dứt khoát, giàu cảm xúc, khớp nhịp thoại nhanh và phù hợp cả đọc phụ đề lẫn lồng tiếng AI.
3. Nghe kỹ chất giọng (nam/nữ, tuổi tác, thái độ thân mật/căng thẳng/kính trọng) để gán "speaker" và giữ ngôi xưng hô NHẤT QUÁN xuyên suốt tập phim.
$durationRule
5. Ngắt câu theo nhịp thoại tự nhiên; không gộp nhiều lượt đối đáp của các nhân vật khác nhau vào cùng 1 segment.
6. Bỏ qua đoạn nhạc nền thuần không có tiếng người nói; tuyệt đối không bịa lời thoại ở khoảng im lặng.
7. Chỉ trả về đúng JSON hợp lệ theo schema yêu cầu, không thêm văn bản hay giải thích ngoài JSON.
'''.trim();
  }
}
