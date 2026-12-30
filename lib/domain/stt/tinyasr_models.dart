/// Danh mục model & kiểu dữ liệu cho bộ máy STT offline TinyASR (Telegram Zipformer INT4).
class TinyAsrModelPack {
  /// Định danh gói trùng với tên file không kèm `.tzf.gz` (vd: `'zh'`, `'vi'`, `'en-ru-uk'`).
  final String id;

  /// Tên hiển thị tiếng Việt ngắn gọn.
  final String displayName;

  /// Mô tả ngôn ngữ hỗ trợ trong gói.
  final String subtitle;

  /// Tên file nén trên HuggingFace / GitHub (vd: `'zh.tzf.gz'`).
  final String gzFileName;

  /// Tên file sau khi giải nén lưu cục bộ (vd: `'zh.tzf'`).
  final String localFileName;

  /// Các mã ngôn ngữ hợp lệ mà `tinyasr_file_new` chấp nhận cho model này.
  final List<String> tinyAsrLangCodes;

  /// Kích thước file `.gz` ước tính (bytes).
  final int compressedBytes;

  /// Đánh dấu các gói phổ biến nhất với người dùng Ksub.
  final bool isFeatured;

  const TinyAsrModelPack({
    required this.id,
    required this.displayName,
    required this.subtitle,
    required this.gzFileName,
    required this.localFileName,
    required this.tinyAsrLangCodes,
    required this.compressedBytes,
    this.isFeatured = false,
  });

  String get formattedSize {
    final mb = compressedBytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }
}

/// Một từ / ký tự / âm tiết được TinyASR trả về kèm mốc thời gian (giây).
class TinyAsrWord {
  final String text;
  final double startSec;
  final double endSec;

  /// `true` khi ghép liền với đơn vị đứng trước không chèn khoảng trắng (tiếng Trung, Khmer...).
  final bool join;

  const TinyAsrWord({
    required this.text,
    required this.startSec,
    required this.endSec,
    this.join = false,
  });

  factory TinyAsrWord.fromMap(Map<dynamic, dynamic> map) {
    final rawText = (map['text'] ?? '').toString();
    final start = (map['start'] as num?)?.toDouble() ?? 0.0;
    final end = (map['end'] as num?)?.toDouble() ?? start;
    final join = map['join'] == true;
    return TinyAsrWord(
      text: rawText,
      startSec: start < 0 ? 0.0 : start,
      endSec: end < start ? start : end,
      join: join,
    );
  }
}

class TinyAsrProgress {
  final String stage;
  final double progress;
  final double positionSec;
  final double durationSec;
  final int wordCount;
  final String language;

  const TinyAsrProgress({
    required this.stage,
    required this.progress,
    required this.positionSec,
    required this.durationSec,
    required this.wordCount,
    required this.language,
  });

  factory TinyAsrProgress.fromMap(Map<dynamic, dynamic> map) {
    return TinyAsrProgress(
      stage: (map['stage'] ?? 'transcribing').toString(),
      progress: ((map['progress'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
      positionSec: (map['positionSec'] as num?)?.toDouble() ?? 0.0,
      durationSec: (map['durationSec'] as num?)?.toDouble() ?? 0.0,
      wordCount: (map['wordCount'] as num?)?.toInt() ?? 0,
      language: (map['language'] ?? '').toString(),
    );
  }
}

class TinyAsrTranscriptionResult {
  final List<TinyAsrWord> words;
  final String language;
  final double durationSec;
  final int elapsedMs;
  final int perfCores;

  const TinyAsrTranscriptionResult({
    required this.words,
    required this.language,
    required this.durationSec,
    required this.elapsedMs,
    this.perfCores = 0,
  });
}

class TinyAsrLanguageDetectionResult {
  final bool detected;
  final String language;
  final double confidence;

  const TinyAsrLanguageDetectionResult({
    required this.detected,
    required this.language,
    required this.confidence,
  });
}

class TinyAsrCatalog {
  TinyAsrCatalog._();

  static const String vadGzFileName = 'silero_vad.onnx.gz';
  static const String vadLocalFileName = 'silero_vad.onnx';
  static const String vadAssetPath = 'assets/models/silero_vad.onnx.gz';
  static const int vadCompressedBytes = 1936861;

  static const String lidGzFileName = 'tinylid.bin.gz';
  static const String lidLocalFileName = 'tinylid.bin';
  static const String lidAssetPath = 'assets/models/tinylid.bin.gz';
  static const int lidCompressedBytes = 3877996;

  /// Các nguồn tải model (Apache-2.0):
  /// 1. Mirror riêng trên HuggingFace Bucket của chủ repo (`kietno1/TinyASR-bucket`, cố định đúng bản TZF7)
  /// 2. HuggingFace CDN chính thức của Telegram
  /// 3. GitHub raw pin đúng commit tương thích (`c2e03f26`) để tránh lệch format về sau
  static const String primaryMirrorBaseUrl =
      'https://huggingface.co/buckets/kietno1/TinyASR-bucket/resolve';
  static const String pinnedGithubCommit =
      'c2e03f26442ab2e4b9e14c3919a85eede2f86d84';

  static List<String> downloadUrlsFor(String gzFileName) => <String>[
    '$primaryMirrorBaseUrl/$gzFileName',
    'https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/$gzFileName',
    'https://raw.githubusercontent.com/dkaraush/tinyasr/$pinnedGithubCommit/models/$gzFileName',
  ];

  static const List<TinyAsrModelPack> packs = <TinyAsrModelPack>[
    TinyAsrModelPack(
      id: 'zh',
      displayName: 'Tiếng Trung (Phổ thông)',
      subtitle: 'Giản thể (zh-Hans) & Phồn thể (zh-Hant)',
      gzFileName: 'zh.tzf.gz',
      localFileName: 'zh.tzf',
      tinyAsrLangCodes: ['zh-Hans', 'zh-Hant'],
      compressedBytes: 37248441,
      isFeatured: true,
    ),
    TinyAsrModelPack(
      id: 'vi',
      displayName: 'Tiếng Việt',
      subtitle: 'Tiếng Việt chuẩn dấu + từ tiếng Anh xen kẽ',
      gzFileName: 'vi.tzf.gz',
      localFileName: 'vi.tzf',
      tinyAsrLangCodes: ['vi'],
      compressedBytes: 36794081,
      isFeatured: true,
    ),
    TinyAsrModelPack(
      id: 'en-ru-uk',
      displayName: 'Tiếng Anh · Nga · Ukraina',
      subtitle: 'English (en), Russian (ru), Ukrainian (uk)',
      gzFileName: 'en-ru-uk.tzf.gz',
      localFileName: 'en-ru-uk.tzf',
      tinyAsrLangCodes: ['en', 'ru', 'uk'],
      compressedBytes: 33400935,
      isFeatured: true,
    ),
    TinyAsrModelPack(
      id: 'ja',
      displayName: 'Tiếng Nhật',
      subtitle: 'Kanji + Kana (ja), Hiragana, Katakana',
      gzFileName: 'ja.tzf.gz',
      localFileName: 'ja.tzf',
      tinyAsrLangCodes: ['ja', 'ja-Hira', 'ja-Kana'],
      compressedBytes: 38764152,
      isFeatured: true,
    ),
    TinyAsrModelPack(
      id: 'ko',
      displayName: 'Tiếng Hàn',
      subtitle: 'Hangul (ko) + từ tiếng Anh xen kẽ',
      gzFileName: 'ko.tzf.gz',
      localFileName: 'ko.tzf',
      tinyAsrLangCodes: ['ko'],
      compressedBytes: 37771646,
      isFeatured: true,
    ),
    TinyAsrModelPack(
      id: 'yue',
      displayName: 'Tiếng Quảng Đông',
      subtitle: 'Cantonese Hồng Kông (yue)',
      gzFileName: 'yue.tzf.gz',
      localFileName: 'yue.tzf',
      tinyAsrLangCodes: ['yue'],
      compressedBytes: 39728127,
      isFeatured: true,
    ),
    TinyAsrModelPack(
      id: 'th-lo',
      displayName: 'Tiếng Thái · Lào',
      subtitle: 'Thai (th), Lao (lo)',
      gzFileName: 'th-lo.tzf.gz',
      localFileName: 'th-lo.tzf',
      tinyAsrLangCodes: ['th', 'lo'],
      compressedBytes: 36804890,
      isFeatured: true,
    ),
    TinyAsrModelPack(
      id: 'fr-de',
      displayName: 'Tiếng Pháp · Đức',
      subtitle: 'French (fr), German (de)',
      gzFileName: 'fr-de.tzf.gz',
      localFileName: 'fr-de.tzf',
      tinyAsrLangCodes: ['fr', 'de'],
      compressedBytes: 32274593,
      isFeatured: true,
    ),
    TinyAsrModelPack(
      id: 'en-es-it-pt',
      displayName: 'Tây Ban Nha · Ý · Bồ Đào Nha',
      subtitle: 'Spanish (es), Italian (it), Portuguese (pt)',
      gzFileName: 'en-es-it-pt.tzf.gz',
      localFileName: 'en-es-it-pt.tzf',
      tinyAsrLangCodes: ['es', 'it', 'pt'],
      compressedBytes: 32201841,
    ),
    TinyAsrModelPack(
      id: 'id-ms',
      displayName: 'Indonesia · Malaysia',
      subtitle: 'Indonesian (id), Malay (ms)',
      gzFileName: 'id-ms.tzf.gz',
      localFileName: 'id-ms.tzf',
      tinyAsrLangCodes: ['id', 'ms'],
      compressedBytes: 31307751,
    ),
    TinyAsrModelPack(
      id: 'ar',
      displayName: 'Tiếng Ả Rập',
      subtitle: 'Arabic chuẩn & phương ngữ (ar)',
      gzFileName: 'ar.tzf.gz',
      localFileName: 'ar.tzf',
      tinyAsrLangCodes: ['ar'],
      compressedBytes: 31288207,
    ),
    TinyAsrModelPack(
      id: 'hi-mr-ur',
      displayName: 'Hindi · Marathi · Urdu',
      subtitle: 'Hindi (hi), Marathi (mr), Urdu (ur)',
      gzFileName: 'hi-mr-ur.tzf.gz',
      localFileName: 'hi-mr-ur.tzf',
      tinyAsrLangCodes: ['hi', 'mr', 'ur'],
      compressedBytes: 31845599,
    ),
    TinyAsrModelPack(
      id: 'tr-az',
      displayName: 'Thổ Nhĩ Kỳ · Azerbaijan',
      subtitle: 'Turkish (tr), Azerbaijani (az)',
      gzFileName: 'tr-az.tzf.gz',
      localFileName: 'tr-az.tzf',
      tinyAsrLangCodes: ['tr', 'az'],
      compressedBytes: 31313514,
    ),
    TinyAsrModelPack(
      id: 'pl-cs-sk',
      displayName: 'Ba Lan · Séc · Slovakia',
      subtitle: 'Polish (pl), Czech (cs), Slovak (sk)',
      gzFileName: 'pl-cs-sk.tzf.gz',
      localFileName: 'pl-cs-sk.tzf',
      tinyAsrLangCodes: ['pl', 'cs', 'sk'],
      compressedBytes: 31813790,
    ),
    TinyAsrModelPack(
      id: 'nl-sv-no-da-is-af',
      displayName: 'Bắc Âu · Hà Lan',
      subtitle: 'Dutch, Swedish, Norwegian, Danish, Icelandic, Afrikaans',
      gzFileName: 'nl-sv-no-da-is-af.tzf.gz',
      localFileName: 'nl-sv-no-da-is-af.tzf',
      tinyAsrLangCodes: ['nl', 'sv', 'no-Bokmål', 'no-Nynorsk', 'da', 'is', 'af'],
      compressedBytes: 38278216,
    ),
    TinyAsrModelPack(
      id: 'en-km',
      displayName: 'Tiếng Khmer',
      subtitle: 'Khmer Campuchia (km)',
      gzFileName: 'en-km.tzf.gz',
      localFileName: 'en-km.tzf',
      tinyAsrLangCodes: ['km'],
      compressedBytes: 30127841,
    ),
    TinyAsrModelPack(
      id: 'my',
      displayName: 'Tiếng Myanmar',
      subtitle: 'Burmese (my)',
      gzFileName: 'my.tzf.gz',
      localFileName: 'my.tzf',
      tinyAsrLangCodes: ['my'],
      compressedBytes: 35838550,
    ),
    TinyAsrModelPack(
      id: 'fa',
      displayName: 'Tiếng Ba Tư (Persian)',
      subtitle: 'Persian / Farsi (fa)',
      gzFileName: 'fa.tzf.gz',
      localFileName: 'fa.tzf',
      tinyAsrLangCodes: ['fa'],
      compressedBytes: 35815700,
    ),
    TinyAsrModelPack(
      id: 'bg-sr-hr-bs-sl-mk',
      displayName: 'Nam Slavic (Balkan)',
      subtitle: 'Bulgarian, Serbian, Croatian, Bosnian, Slovenian, Macedonian',
      gzFileName: 'bg-sr-hr-bs-sl-mk.tzf.gz',
      localFileName: 'bg-sr-hr-bs-sl-mk.tzf',
      tinyAsrLangCodes: ['bg', 'sr', 'sr_latn', 'hr', 'bs', 'sl', 'mk'],
      compressedBytes: 36792926,
    ),
    TinyAsrModelPack(
      id: 'hu-fi-et',
      displayName: 'Hungary · Phần Lan · Estonia',
      subtitle: 'Hungarian (hu), Finnish (fi), Estonian (et)',
      gzFileName: 'hu-fi-et.tzf.gz',
      localFileName: 'hu-fi-et.tzf',
      tinyAsrLangCodes: ['hu', 'fi', 'et'],
      compressedBytes: 37774766,
    ),
    TinyAsrModelPack(
      id: 'el',
      displayName: 'Tiếng Hy Lạp',
      subtitle: 'Greek (el)',
      gzFileName: 'el.tzf.gz',
      localFileName: 'el.tzf',
      tinyAsrLangCodes: ['el'],
      compressedBytes: 35845004,
    ),
    TinyAsrModelPack(
      id: 'he',
      displayName: 'Tiếng Do Thái (Hebrew)',
      subtitle: 'Hebrew (he)',
      gzFileName: 'he.tzf.gz',
      localFileName: 'he.tzf',
      tinyAsrLangCodes: ['he'],
      compressedBytes: 37799563,
    ),
    TinyAsrModelPack(
      id: 'ro-sq',
      displayName: 'Romania · Albania',
      subtitle: 'Romanian (ro), Albanian (sq)',
      gzFileName: 'ro-sq.tzf.gz',
      localFileName: 'ro-sq.tzf',
      tinyAsrLangCodes: ['ro', 'sq'],
      compressedBytes: 36809390,
    ),
    TinyAsrModelPack(
      id: 'uz',
      displayName: 'Tiếng Uzbekistan',
      subtitle: 'Uzbek Latin & Cyrillic (uz)',
      gzFileName: 'uz.tzf.gz',
      localFileName: 'uz.tzf',
      tinyAsrLangCodes: ['uz-Latn', 'uz-Cyrl'],
      compressedBytes: 34192850,
    ),
    TinyAsrModelPack(
      id: 'kk-ky',
      displayName: 'Kazakh · Kyrgyz',
      subtitle: 'Kazakh (kk), Kyrgyz (ky)',
      gzFileName: 'kk-ky.tzf.gz',
      localFileName: 'kk-ky.tzf',
      tinyAsrLangCodes: ['kk', 'ky'],
      compressedBytes: 37766871,
    ),
    TinyAsrModelPack(
      id: 'gu-bn-pa-si-or-as',
      displayName: 'Bengali · Punjabi · Gujarati · Sinhala',
      subtitle: 'Gujarati, Bengali, Punjabi, Sinhala, Odia, Assamese',
      gzFileName: 'gu-bn-pa-si-or-as.tzf.gz',
      localFileName: 'gu-bn-pa-si-or-as.tzf',
      tinyAsrLangCodes: ['gu', 'bn', 'pa', 'si', 'or', 'as'],
      compressedBytes: 38290793,
    ),
    TinyAsrModelPack(
      id: 'ta-te-kn-ml',
      displayName: 'Tamil · Telugu · Kannada · Malayalam',
      subtitle: 'Nam Ấn Độ (ta, te, kn, ml)',
      gzFileName: 'ta-te-kn-ml.tzf.gz',
      localFileName: 'ta-te-kn-ml.tzf',
      tinyAsrLangCodes: ['ta', 'te', 'kn', 'ml'],
      compressedBytes: 38749394,
    ),
  ];

  static TinyAsrModelPack? findPackById(String id) {
    final clean = id.trim().toLowerCase();
    for (final p in packs) {
      if (p.id == clean) return p;
    }
    return null;
  }

  /// Danh sách tất cả mã ngôn ngữ base để đưa cho `tinylid_detect` khi người dùng chọn `auto`.
  static String buildLidCandidatesCsv({Iterable<String>? onlyPackIds}) {
    final selected = onlyPackIds != null
        ? packs.where((p) => onlyPackIds.contains(p.id))
        : packs;
    final seen = <String>{};
    final out = <String>[];
    for (final pack in selected) {
      for (final code in pack.tinyAsrLangCodes) {
        final base = code.split(RegExp(r'[-_]')).first.toLowerCase();
        if (seen.add(base)) {
          out.add(base);
        }
      }
    }
    return out.join(',');
  }

  /// Ánh xạ mã ngôn ngữ Ksub (`zh-CN`, `zh-TW`, `vi-VN`, `en-US`, `ja-JP`, `ko-KR`...)
  /// sang đúng gói model `.tzf` và mã ngôn ngữ TinyASR (`zh-Hans`, `zh-Hant`, `vi`, `en`...).
  static ({TinyAsrModelPack pack, String langCode}) resolveForLanguage(
    String rawLang,
  ) {
    final clean = rawLang.trim();
    final lower = clean.toLowerCase().replaceAll('_', '-');

    if (lower == 'zh-tw' ||
        lower == 'zh-hk' ||
        lower == 'zh-mo' ||
        lower == 'zh-hant' ||
        lower == 'zh-traditional') {
      return (pack: packs.firstWhere((p) => p.id == 'zh'), langCode: 'zh-Hant');
    }
    if (lower == 'yue' || lower == 'zh-yue' || lower == 'cantonese') {
      return (pack: packs.firstWhere((p) => p.id == 'yue'), langCode: 'yue');
    }
    if (lower.isEmpty ||
        lower == 'auto' ||
        lower == 'zh' ||
        lower == 'zh-cn' ||
        lower == 'zh-sg' ||
        lower == 'zh-hans' ||
        lower == 'cmn') {
      return (pack: packs.firstWhere((p) => p.id == 'zh'), langCode: 'zh-Hans');
    }

    // 1. Khớp chính xác mã có trong pack
    for (final pack in packs) {
      for (final code in pack.tinyAsrLangCodes) {
        if (code.toLowerCase().replaceAll('_', '-') == lower) {
          return (pack: pack, langCode: code);
        }
      }
    }

    // 2. Khớp theo mã ngôn ngữ gốc trước dấu '-' (vd: en-US -> en, ja-JP -> ja, vi-VN -> vi)
    final base = lower.split('-').first;
    for (final pack in packs) {
      for (final code in pack.tinyAsrLangCodes) {
        final codeBase = code.toLowerCase().split(RegExp(r'[-_]')).first;
        if (codeBase == base) {
          return (pack: pack, langCode: code);
        }
      }
    }

    // 3. Fallback an toàn về English
    return (pack: packs.firstWhere((p) => p.id == 'en-ru-uk'), langCode: 'en');
  }

  /// Kiểm tra ngôn ngữ có dùng chữ tượng hình/không cách từ (CJK, Thái, Lào, Khmer, Myanmar).
  static bool isCompactScriptLanguage(String langCode) {
    final base = langCode.trim().toLowerCase().split(RegExp(r'[-_]')).first;
    return const {'zh', 'yue', 'ja', 'th', 'lo', 'km', 'my'}.contains(base);
  }
}
