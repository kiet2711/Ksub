import 'dart:convert';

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

  static HongguoGenrePreset? tryFromJson(Map<String, dynamic> json) {
    final id = (json['id'] ?? '').toString().trim().toLowerCase();
    final shortLabel = (json['shortLabel'] ?? '').toString().trim();
    final emoji = (json['emoji'] ?? '').toString().trim();
    final description = (json['description'] ?? '').toString().trim();
    final promptRules = (json['promptRules'] ?? '').toString().trim();
    if (id.isEmpty || shortLabel.isEmpty || promptRules.isEmpty) {
      return null;
    }
    return HongguoGenrePreset(
      id: id,
      shortLabel: shortLabel,
      emoji: emoji.isEmpty ? '✨' : emoji,
      description: description,
      promptRules: promptRules,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'shortLabel': shortLabel,
    'emoji': emoji,
    'description': description,
    'promptRules': promptRules,
  };
}

class HongguoAudioPromptTemplates {
  final String systemTemplate;
  final String languageRuleNonChinese;
  final String languageRuleChinese;
  final String userTemplate;
  final String originalTextDesc;
  final String translatedTextDesc;

  const HongguoAudioPromptTemplates({
    required this.systemTemplate,
    required this.languageRuleNonChinese,
    required this.languageRuleChinese,
    required this.userTemplate,
    required this.originalTextDesc,
    required this.translatedTextDesc,
  });

  factory HongguoAudioPromptTemplates.fromJson(
    Map<String, dynamic>? json, {
    required HongguoAudioPromptTemplates fallback,
  }) {
    if (json == null) return fallback;
    String pick(String key, String fallbackValue) {
      final raw = json[key]?.toString().trim() ?? '';
      return raw.isEmpty ? fallbackValue : raw;
    }

    return HongguoAudioPromptTemplates(
      systemTemplate: pick('systemTemplate', fallback.systemTemplate),
      languageRuleNonChinese: pick(
        'languageRuleNonChinese',
        fallback.languageRuleNonChinese,
      ),
      languageRuleChinese: pick(
        'languageRuleChinese',
        fallback.languageRuleChinese,
      ),
      userTemplate: pick('userTemplate', fallback.userTemplate),
      originalTextDesc: pick('originalTextDesc', fallback.originalTextDesc),
      translatedTextDesc: pick(
        'translatedTextDesc',
        fallback.translatedTextDesc,
      ),
    );
  }

  Map<String, dynamic> toJson() => {
    'systemTemplate': systemTemplate,
    'languageRuleNonChinese': languageRuleNonChinese,
    'languageRuleChinese': languageRuleChinese,
    'userTemplate': userTemplate,
    'originalTextDesc': originalTextDesc,
    'translatedTextDesc': translatedTextDesc,
  };
}

class HongguoTextSrtPromptTemplates {
  final String systemSrtTemplate;
  final String systemPlainTemplate;
  final String languageRuleSrtNonChinese;
  final String languageRulePlainNonChinese;
  final String languageRuleChinese;
  final String userNonChineseTemplate;
  final String userChineseTemplate;
  final String translationDesc;

  const HongguoTextSrtPromptTemplates({
    required this.systemSrtTemplate,
    required this.systemPlainTemplate,
    required this.languageRuleSrtNonChinese,
    required this.languageRulePlainNonChinese,
    required this.languageRuleChinese,
    required this.userNonChineseTemplate,
    required this.userChineseTemplate,
    required this.translationDesc,
  });

  factory HongguoTextSrtPromptTemplates.fromJson(
    Map<String, dynamic>? json, {
    required HongguoTextSrtPromptTemplates fallback,
  }) {
    if (json == null) return fallback;
    String pick(String key, String fallbackValue) {
      final raw = json[key]?.toString().trim() ?? '';
      return raw.isEmpty ? fallbackValue : raw;
    }

    return HongguoTextSrtPromptTemplates(
      systemSrtTemplate: pick('systemSrtTemplate', fallback.systemSrtTemplate),
      systemPlainTemplate: pick(
        'systemPlainTemplate',
        fallback.systemPlainTemplate,
      ),
      languageRuleSrtNonChinese: pick(
        'languageRuleSrtNonChinese',
        fallback.languageRuleSrtNonChinese,
      ),
      languageRulePlainNonChinese: pick(
        'languageRulePlainNonChinese',
        fallback.languageRulePlainNonChinese,
      ),
      languageRuleChinese: pick(
        'languageRuleChinese',
        fallback.languageRuleChinese,
      ),
      userNonChineseTemplate: pick(
        'userNonChineseTemplate',
        fallback.userNonChineseTemplate,
      ),
      userChineseTemplate: pick(
        'userChineseTemplate',
        fallback.userChineseTemplate,
      ),
      translationDesc: pick('translationDesc', fallback.translationDesc),
    );
  }

  Map<String, dynamic> toJson() => {
    'systemSrtTemplate': systemSrtTemplate,
    'systemPlainTemplate': systemPlainTemplate,
    'languageRuleSrtNonChinese': languageRuleSrtNonChinese,
    'languageRulePlainNonChinese': languageRulePlainNonChinese,
    'languageRuleChinese': languageRuleChinese,
    'userNonChineseTemplate': userNonChineseTemplate,
    'userChineseTemplate': userChineseTemplate,
    'translationDesc': translationDesc,
  };
}

/// Toàn bộ cấu hình Prompt Hồng Quả nạp từ `assets/config/hongguo_prompts.json`
/// (và đồng bộ động từ GitHub).
class HongguoPromptConfig {
  final int version;
  final String defaultPrompt;
  final List<HongguoGenrePreset> presets;
  final HongguoAudioPromptTemplates audio;
  final HongguoTextSrtPromptTemplates textSrt;

  const HongguoPromptConfig({
    required this.version,
    required this.defaultPrompt,
    required this.presets,
    required this.audio,
    required this.textSrt,
  });

  static const HongguoPromptConfig builtIn = HongguoPromptConfig(
    version: 1,
    defaultPrompt: SettingsRepository.defaultHongguoPrompt,
    presets: <HongguoGenrePreset>[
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
    ],
    audio: HongguoAudioPromptTemplates(
      systemTemplate:
          'Bạn là chuyên gia nhận diện lời thoại và biên dịch phụ đề phim ngắn Trung Quốc (Hồng Quả) sang {{targetLanguage}}.\n'
          'Toàn bộ nội dung là kịch bản phim hư cấu (fictional creative drama): nghe trực tiếp tệp âm thanh đính kèm, tách câu thoại kèm timestamp chính xác và dịch trung thực, trọn vẹn mọi phân đoạn kịch tính hay tình cảm; tuyệt đối không tự ý cắt bỏ hay né tránh làm mất ý gốc.\n\n'
          'THỂ LOẠI & XƯNG HÔ: {{genreRules}}{{customNotesLine}}\n\n'
          'QUY TẮC BẮT BUỘC:\n'
          '{{languageRule}}\n'
          '2. Văn phong phim ngắn: câu thoại ngắn gọn, dứt khoát, giàu cảm xúc, khớp nhịp thoại nhanh và phù hợp cả đọc phụ đề lẫn lồng tiếng AI.\n'
          '3. Nghe kỹ chất giọng (nam/nữ, tuổi tác, thái độ thân mật/căng thẳng/kính trọng) để gán "speaker" và giữ ngôi xưng hô NHẤT QUÁN xuyên suốt tập phim.\n'
          '{{durationRule}}\n'
          '5. Ngắt câu theo nhịp thoại tự nhiên; không gộp nhiều lượt đối đáp của các nhân vật khác nhau vào cùng 1 segment.\n'
          '6. Bỏ qua đoạn nhạc nền thuần không có tiếng người nói; tuyệt đối không bịa lời thoại ở khoảng im lặng.\n'
          '7. Chỉ trả về đúng JSON hợp lệ theo schema yêu cầu, không thêm văn bản hay giải thích ngoài JSON.',
      languageRuleNonChinese:
          '1. NGÔN NGỮ 100% {{targetLanguage}}: Trường "translatedText" TUYỆT ĐỐI KHÔNG được để lẫn bất kỳ chữ Hán (tiếng Trung) nào, kể cả 1 ký tự. Không dịch nửa vời; toàn bộ họ tên nhân vật, biệt danh, chức danh, địa danh, chiêu thức và thuật ngữ tiếng Trung phải chuyển sang âm Hán-Việt chuẩn hoặc dịch hoàn toàn sang {{targetLanguage}} (ví dụ: 余昭昭 -> Dư Chiêu Chiêu, 顾总 -> Cố tổng, 陆爷 -> Lục gia).',
      languageRuleChinese:
          '1. Ngôn ngữ bản dịch: {{targetLanguage}}, diễn đạt chuẩn xác và tự nhiên.',
      userTemplate:
          'Hãy nghe toàn bộ đoạn âm thanh phim ngắn này (thời lượng {{durationSeconds}}s), tách lời thoại tiếng Trung vào "originalText" kèm timestamp chính xác và dịch 100% sang {{targetLanguage}} vào "translatedText" (tuyệt đối không để sót chữ Hán trong "translatedText").',
      originalTextDesc: 'Lời thoại gốc tiếng Trung nghe được từ âm thanh',
      translatedTextDesc:
          'Bản dịch hoàn chỉnh 100% ngôn ngữ đích, tuyệt đối không chứa chữ Hán',
    ),
    textSrt: HongguoTextSrtPromptTemplates(
      systemSrtTemplate:
          'Bạn là chuyên gia biên dịch phụ đề phim chuyên nghiệp sang {{targetLanguage}}.\n'
          'Toàn bộ nội dung là kịch bản phim hư cấu (fictional creative drama): dịch trung thực, tự nhiên, trọn vẹn mọi lời thoại (kể cả phân đoạn kịch tính hay tình cảm); tuyệt đối không tự ý cắt bỏ, né tránh làm mất ý hoặc thay câu thoại bằng dấu chấm.\n\n'
          '{{styleBlock}}\n\n'
          'QUY TẮC BẮT BUỘC:\n'
          '{{languageRule}}\n'
          '2. Văn phong tự nhiên, ngắn gọn, dứt khoát, giữ nhất quán ngôi xưng hô xuyên suốt; dựa vào duration_ms (mili-giây) để khớp nhịp đọc phụ đề lẫn lồng tiếng.\n'
          '3. BẢO TOÀN 100% CẤU TRÚC SRT VÀ ID: Mỗi input ID trong "items" phải có đúng 1 bản dịch tương ứng trong output; KHÔNG bỏ qua bất kỳ khối nào, tuyệt đối không thêm, xóa, gộp (merge), tách (split) hoặc đổi số ID.\n'
          '4. "context" (nếu có) CHỈ dùng để tham khảo ngữ cảnh và xưng hô; TUYỆT ĐỐI KHÔNG dịch lại và không đưa vào mảng output "items".\n'
          '5. TUYỆT ĐỐI KHÔNG thay lời thoại bằng dấu chấm, dấu hỏi hay dấu ba chấm; câu ngắn và thán từ vẫn bắt buộc dịch đầy đủ sang {{targetLanguage}}.\n'
          '6. Chỉ xuất JSON hợp lệ đúng schema {"items": [{"id": ..., "translation": "..."}]}; không xuất timestamp, timecode, markdown hay giải thích ngoài JSON.',
      systemPlainTemplate:
          'Bạn là chuyên gia biên dịch phụ đề phim chuyên nghiệp sang {{targetLanguage}}.\n'
          'Toàn bộ nội dung là kịch bản phim hư cấu (fictional creative drama): dịch trung thực, tự nhiên, trọn vẹn mọi lời thoại (kể cả phân đoạn kịch tính hay tình cảm); tuyệt đối không tự ý cắt bỏ, né tránh làm mất ý hoặc thay câu thoại bằng dấu chấm.\n\n'
          '{{styleBlock}}\n\n'
          'QUY TẮC BẮT BUỘC:\n'
          '{{languageRule}}\n'
          '2. Văn phong tự nhiên, ngắn gọn, dứt khoát, giữ nhất quán ngôi xưng hô.\n'
          '3. Chỉ trả về đúng nội dung bản dịch {{targetLanguage}} theo định dạng yêu cầu ở prompt đầu vào, không thêm giải thích hay markdown.\n'
          '4. Không bỏ sót câu, không thay lời thoại bằng dấu chấm, dấu hỏi hay dấu ba chấm; câu ngắn và thán từ vẫn phải dịch đầy đủ.',
      languageRuleSrtNonChinese:
          '1. NGÔN NGỮ 100% {{targetLanguage}}: Trường "translation" TUYỆT ĐỐI KHÔNG được để lẫn bất kỳ chữ Hán (tiếng Trung) nào, kể cả 1 ký tự. Không dịch nửa vời; toàn bộ họ tên nhân vật, biệt danh, chức danh, địa danh, chiêu thức và thuật ngữ tiếng Trung phải chuyển sang âm Hán-Việt chuẩn hoặc dịch hoàn toàn sang {{targetLanguage}} (ví dụ: 余昭昭 -> Dư Chiêu Chiêu, 顾总 -> Cố tổng, 陆爷 -> Lục gia).',
      languageRulePlainNonChinese:
          '1. NGÔN NGỮ 100% {{targetLanguage}}: Bản dịch TUYỆT ĐỐI KHÔNG được để lẫn bất kỳ chữ Hán (tiếng Trung) nào, kể cả 1 ký tự. Không dịch nửa vời; toàn bộ họ tên nhân vật, biệt danh, chức danh, địa danh, chiêu thức và thuật ngữ tiếng Trung phải chuyển sang âm Hán-Việt chuẩn hoặc dịch hoàn toàn sang {{targetLanguage}} (ví dụ: 余昭昭 -> Dư Chiêu Chiêu, 顾总 -> Cố tổng, 陆爷 -> Lục gia).',
      languageRuleChinese:
          '1. Ngôn ngữ bản dịch: {{targetLanguage}}, diễn đạt chuẩn xác và tự nhiên.',
      userNonChineseTemplate:
          'Dịch toàn bộ các mục trong "items" sang 100% {{targetLanguage}} theo đúng JSON schema (tuyệt đối không để sót chữ Hán trong "translation"):\n\n{{payloadJson}}',
      userChineseTemplate:
          'Dịch toàn bộ các mục trong "items" sang {{targetLanguage}} theo đúng JSON schema:\n\n{{payloadJson}}',
      translationDesc:
          'Bản dịch hoàn chỉnh 100% ngôn ngữ đích, tuyệt đối không lẫn chữ Hán',
    ),
  );

  static HongguoPromptConfig? tryParseJson(String raw) {
    try {
      final decoded = jsonDecode(raw.replaceFirst('\uFEFF', '').trim());
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);

      final rawVersion = map['version'];
      final version = rawVersion is int
          ? rawVersion
          : int.tryParse(rawVersion?.toString() ?? '') ?? 1;
      if (version < 1) return null;

      final defaultPrompt = (map['defaultPrompt']?.toString().trim() ?? '');

      final parsedPresets = <HongguoGenrePreset>[];
      final seenIds = <String>{};
      final rawPresets = map['presets'];
      if (rawPresets is List) {
        for (final entry in rawPresets) {
          if (entry is! Map) continue;
          final preset = HongguoGenrePreset.tryFromJson(
            Map<String, dynamic>.from(entry),
          );
          if (preset != null && seenIds.add(preset.id)) {
            parsedPresets.add(preset);
          }
        }
      }
      if (parsedPresets.isEmpty) {
        parsedPresets.addAll(builtIn.presets);
      } else if (!seenIds.contains(HongguoPromptPresets.defaultId)) {
        parsedPresets.insert(0, builtIn.presets.first);
      }

      final audioMap = map['audio'] is Map
          ? Map<String, dynamic>.from(map['audio'] as Map)
          : null;
      final textSrtMap = map['textSrt'] is Map
          ? Map<String, dynamic>.from(map['textSrt'] as Map)
          : null;

      final audio = HongguoAudioPromptTemplates.fromJson(
        audioMap,
        fallback: builtIn.audio,
      );
      final textSrt = HongguoTextSrtPromptTemplates.fromJson(
        textSrtMap,
        fallback: builtIn.textSrt,
      );

      // Bảo vệ cấu trúc tối thiểu để JSON sửa nhầm không làm mất nội dung payload
      if (!textSrt.userNonChineseTemplate.contains('{{payloadJson}}') ||
          !textSrt.userChineseTemplate.contains('{{payloadJson}}')) {
        return null;
      }

      return HongguoPromptConfig(
        version: version,
        defaultPrompt: defaultPrompt.isNotEmpty
            ? defaultPrompt
            : builtIn.defaultPrompt,
        presets: List<HongguoGenrePreset>.unmodifiable(parsedPresets),
        audio: audio,
        textSrt: textSrt,
      );
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> toJson() => {
    'version': version,
    'defaultPrompt': defaultPrompt,
    'presets': presets.map((p) => p.toJson()).toList(growable: false),
    'audio': audio.toJson(),
    'textSrt': textSrt.toJson(),
  };
}

/// Kho preset & trình ghép prompt tập trung cho phim ngắn Hồng Quả.
/// Tất cả luồng (Gemini Audio, OCR/TinyASR, UI chọn thể loại) đều đọc từ [activeConfig]
/// để có thể cập nhật động qua 1 file JSON duy nhất trên GitHub.
class HongguoPromptPresets {
  HongguoPromptPresets._();

  static const String defaultId = 'auto';

  static HongguoPromptConfig _activeConfig = HongguoPromptConfig.builtIn;

  static HongguoPromptConfig get activeConfig => _activeConfig;
  static List<HongguoGenrePreset> get all => _activeConfig.presets;
  static String get defaultPrompt => _activeConfig.defaultPrompt;

  static void applyConfig(HongguoPromptConfig config) {
    _activeConfig = config;
  }

  static void resetToBuiltIn() {
    _activeConfig = HongguoPromptConfig.builtIn;
  }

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
  ///   cũng gỡ bỏ phần prompt mặc định (cả bản built-in lẫn bản remote hiện tại) nếu người dùng giữ nguyên
  ///   hoặc viết nối tiếp vào cuối, chỉ giữ lại đúng phần ghi chú riêng người dùng viết thêm.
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
      final defaultsToStrip = <String>{
        SettingsRepository.defaultHongguoPrompt.replaceAll('\r\n', '\n').trim(),
        defaultPrompt.replaceAll('\r\n', '\n').trim(),
      };
      for (final def in defaultsToStrip) {
        if (def.isEmpty) continue;
        if (text == def) {
          return '';
        }
        if (text.startsWith(def)) {
          text = text.substring(def.length).trim();
        }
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

  static String _renderTemplate(
    String template,
    Map<String, String> variables,
  ) {
    var result = template;
    variables.forEach((key, value) {
      result = result.replaceAll('{{$key}}', value);
    });
    return result.trim();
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
    final templates = _activeConfig.audio;

    final languageRule = _renderTemplate(
      isChineseLanguage(resolvedLang)
          ? templates.languageRuleChinese
          : templates.languageRuleNonChinese,
      {'targetLanguage': resolvedLang},
    );

    final durationRule = (totalDurationMs != null && totalDurationMs > 0)
        ? '4. Tổng thời lượng âm thanh là ${(totalDurationMs / 1000).toStringAsFixed(2)} giây. Timestamp startTime/endTime phải chuẩn HH:MM:SS,mmm, tăng dần liên tục và KHÔNG vượt quá thời lượng này.'
        : '4. Timestamp startTime/endTime phải chuẩn HH:MM:SS,mmm và tăng dần khớp chính xác thời điểm lời thoại vang lên.';

    final customNotesLine = customNotes.isNotEmpty
        ? '\nGHI CHÚ RIÊNG TỪ NGƯỜI DÙNG: $customNotes'
        : '';

    return _renderTemplate(templates.systemTemplate, {
      'targetLanguage': resolvedLang,
      'genreRules': preset.promptRules,
      'customNotesLine': customNotesLine,
      'languageRule': languageRule,
      'durationRule': durationRule,
    });
  }

  /// Tạo User Prompt đi kèm file âm thanh cho luồng Gemini Audio.
  static String buildDirectAudioUserPrompt({
    required int totalDurationMs,
    required String targetLanguage,
  }) {
    final resolvedLang = normalizeTargetLanguage(targetLanguage);
    return _renderTemplate(_activeConfig.audio.userTemplate, {
      'durationSeconds': (totalDurationMs / 1000).toStringAsFixed(2),
      'targetLanguage': resolvedLang,
    });
  }

  /// Tạo System Prompt cho luồng dịch text/SRT (OCR / TinyASR / dịch phụ đề bằng Gemini).
  static String buildTextSrtSystemPrompt({
    required String targetLanguage,
    String customPrompt = '',
    bool isSrt = true,
    String? genrePresetId,
  }) {
    final resolvedLang = normalizeTargetLanguage(targetLanguage);
    final normalizedGenre =
        (genrePresetId != null && genrePresetId.trim().isNotEmpty)
        ? byId(genrePresetId)
        : null;
    final cleanedCustom = extractCustomPromptNotes(
      customPrompt,
      stripCurrentDefault: normalizedGenre != null,
    );

    final styleLines = <String>[
      if (normalizedGenre != null)
        'THỂ LOẠI & XƯNG HÔ: ${normalizedGenre.promptRules}'
      else if (cleanedCustom.isEmpty)
        'PHONG CÁCH: Tự nhận diện thể loại để dịch tự nhiên, sát ngữ cảnh và khớp nhịp thoại.',
      if (cleanedCustom.isNotEmpty)
        'GHI CHÚ RIÊNG TỪ NGƯỜI DÙNG: $cleanedCustom',
    ];

    final templates = _activeConfig.textSrt;
    final rawLanguageRule = isChineseLanguage(resolvedLang)
        ? templates.languageRuleChinese
        : (isSrt
              ? templates.languageRuleSrtNonChinese
              : templates.languageRulePlainNonChinese);
    final languageRule = _renderTemplate(rawLanguageRule, {
      'targetLanguage': resolvedLang,
    });

    return _renderTemplate(
      isSrt ? templates.systemSrtTemplate : templates.systemPlainTemplate,
      {
        'targetLanguage': resolvedLang,
        'styleBlock': styleLines.join('\n'),
        'languageRule': languageRule,
      },
    );
  }

  /// Tạo User Prompt cho batch JSON `items` ở luồng OCR / TinyASR.
  static String buildTextSrtUserPrompt({
    required String targetLanguage,
    required String payloadJson,
  }) {
    final resolvedLang = normalizeTargetLanguage(targetLanguage);
    final templates = _activeConfig.textSrt;
    return _renderTemplate(
      isChineseLanguage(resolvedLang)
          ? templates.userChineseTemplate
          : templates.userNonChineseTemplate,
      {
        'targetLanguage': resolvedLang,
        'payloadJson': payloadJson,
      },
    );
  }
}
