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
      description: 'Tự nghe giọng & ngữ cảnh đoán thể loại phim',
      promptRules:
          'Tự nhận diện thể loại phim (đời thường, tình cảm, học đường, tổng tài, tu tiên hoặc cổ trang) qua giọng nói và bối cảnh thoại để chọn xưng hô khớp nhất.',
    ),
    HongguoGenrePreset(
      id: 'romance_daily',
      shortLabel: 'Tình cảm • Đời thường',
      emoji: '💞',
      description: 'Yêu đương, gia đình, bạn bè đời thực',
      promptRules:
          'Thể loại Tình cảm / Đời thường / Gia đình: ưu tiên xưng hô tự nhiên, gần gũi đời thực như anh - em, vợ - chồng, bố/mẹ - con, ông/bà - cháu, bạn bè tao - mày hoặc cậu - tớ. Nghe kỹ tuổi tác và thái độ thân mật hay giận dỗi trong giọng nói.',
    ),
    HongguoGenrePreset(
      id: 'school',
      shortLabel: 'Học đường',
      emoji: '🎒',
      description: 'Thanh xuân, bạn học, thầy cô, đại học',
      promptRules:
          'Thể loại Học đường / Thanh xuân: ưu tiên xưng hô trẻ trung đúng lứa tuổi học sinh - sinh viên như cậu - tớ, mình - bạn, tao - mày (bạn thân/cãi nhau), anh/chị khóa trên - em, thầy/cô - em. Giữ nhịp thoại tự nhiên, năng động.',
    ),
    HongguoGenrePreset(
      id: 'ceo_urban',
      shortLabel: 'Tổng tài • Đô thị',
      emoji: '💼',
      description: 'Thương trường, hào môn, sếp - nhân viên, báo thù',
      promptRules:
          'Thể loại Tổng tài / Đô thị / Báo thù: phân biệt rõ cấp bậc và khí chất trong giọng nói (Tổng giám đốc / anh - em / tôi - cô, phu nhân, thiếu gia, trợ lý, thuộc hạ; khi khinh miệt hoặc xung đột dùng cô/hắn - tôi hoặc mày - tao hợp ngữ khí).',
    ),
    HongguoGenrePreset(
      id: 'xianxia',
      shortLabel: 'Tu tiên • Huyền huyễn',
      emoji: '⚔️',
      description: 'Tông môn, tu luyện, hệ thống, trọng sinh',
      promptRules:
          'Thể loại Tu tiên / Huyền huyễn / Trọng sinh: dùng đúng xưng hô tu chân (Sư tôn, sư phụ, sư huynh - sư muội, đạo hữu, tiền bối - vãn bối, bổn tọa, các hạ, tại hạ) và giữ chuẩn thuật ngữ Hán Việt (Luyện Khí, Trúc Cơ, Kim Đan, Nguyên Anh, Hóa Thần, Độ Kiếp, Linh khí, Pháp bảo, Tông môn).',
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

  /// Tạo System Prompt gọn, tập trung cho luồng Gemini nghe & dịch trực tiếp phim ngắn Hồng Quả.
  static String buildDirectAudioSystemPrompt({
    required String genrePresetId,
    required String targetLanguage,
    String customPrompt = '',
    int? totalDurationMs,
  }) {
    final preset = byId(genrePresetId);
    final trimmedCustom = customPrompt.trim();
    final isLegacyDefault = trimmedCustom == SettingsRepository.defaultHongguoPrompt.trim();

    final durationRule = (totalDurationMs != null && totalDurationMs > 0)
        ? '1. Tổng thời lượng âm thanh là ${(totalDurationMs / 1000).toStringAsFixed(2)} giây. Timestamp startTime/endTime phải chuẩn HH:MM:SS,mmm, tăng dần liên tục và KHÔNG vượt quá thời lượng này.'
        : '1. Timestamp startTime/endTime phải chuẩn HH:MM:SS,mmm và tăng dần khớp chính xác thời điểm lời thoại vang lên.';

    final customNoteSection = (trimmedCustom.isNotEmpty && !isLegacyDefault)
        ? '\nGHI CHÚ RIÊNG TỪ NGƯỜI DÙNG (ƯU TIÊN CAO NHẤT):\n$trimmedCustom\n'
        : '';

    return '''
Bạn là chuyên gia nhận diện lời thoại và biên dịch phụ đề phim ngắn Trung Quốc (Hồng Quả) sang $targetLanguage.
NHIỆM VỤ: Nghe trực tiếp file âm thanh đính kèm, tách câu thoại kèm timestamp chính xác và dịch sang $targetLanguage.

THỂ LOẠI & XƯNG HÔ:
${preset.promptRules}
$customNoteSection
QUY TẮC BẮT BUỘC:
$durationRule
2. Nghe kỹ giọng nói (nam/nữ, già/trẻ, thái độ thân mật/căng thẳng/kính trọng) để gán trường "speaker" và giữ ngôi xưng hô NHẤT QUÁN xuyên suốt cả tập phim.
3. Ngắt câu theo nhịp thoại tự nhiên của phim ngắn; không gộp nhiều lượt đối đáp của các nhân vật khác nhau vào cùng 1 segment.
4. Bản dịch ($targetLanguage) phải ngắn gọn, tự nhiên, giàu cảm xúc, phù hợp vừa đọc phụ đề vừa lồng tiếng AI.
5. Chuyển toàn bộ tên riêng, họ tên, chức danh, địa danh tiếng Trung sang âm Hán Việt chuẩn; không để lẫn chữ Hán trong bản dịch.
6. Bỏ qua đoạn nhạc nền thuần không có tiếng người nói; tuyệt đối không bịa lời thoại ở khoảng im lặng.
7. Chỉ trả về đúng JSON hợp lệ theo schema yêu cầu, không thêm giải thích ngoài JSON.
'''.trim();
  }
}
