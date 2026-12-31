/// 字幕文件名 / 轨标签的语言码规范化与 `.hi` / `hi-*` / `[HI]` 消歧的唯一真相源（纯 Dart）。
///
/// 全仓多处都要从文件名或轨标签判断字幕语言（`jimaku_client.dart`、
/// `generated_book_language.dart`、`subtitle_language_preference.dart`、
/// `subtitle_language_target.dart`）。过去三处各维护一套 ISO-639 表和 `.hi`
/// 规则，容易互相打架，也会把听障标记（Hearing Impaired：`English (HI)`、
/// `Show.S01E01.en.hi.srt`、`Movie.2024.1080p.WEB-DL.HI.srt`、`ep01.hi-sdh.srt`、
/// `Show [HI-EN].srt`）或英文词（`Hi Score Girl`、`Hi-Fi`、`Hi-Def`）误判成印地语。
///
/// 本文件只做纯函数字符串分析，不依赖 Flutter / UI / IO。
library;

import 'package:path/path.dart' as p;

/// 从文件名解析出的字幕语言结果。
final class SubtitleFilenameLanguage {
  const SubtitleFilenameLanguage({required this.code, required this.tag});

  /// 归一化后的两字母主语言码（如 `ja`、`zh`、`en`、`hi`、`nl`、`sv`、`ms`）。
  final String code;

  /// 保留合法 BCP-47 子标签的写法（如 `zh-Hans`、`hi-Deva`、`hi-IN`、`en`）。
  final String tag;

  @override
  bool operator ==(Object other) =>
      other is SubtitleFilenameLanguage &&
      other.code == code &&
      other.tag == tag;

  @override
  int get hashCode => Object.hash(code, tag);

  @override
  String toString() => 'SubtitleFilenameLanguage(code: $code, tag: $tag)';
}

/// ISO 639-2/T、639-2/B 与常见俗写 → ISO 639-1 两字母主语言码（全仓唯一表）。
const Map<String, String> kSubtitleLanguageAliases = <String, String>{
  'jpn': 'ja',
  'jp': 'ja',
  'kor': 'ko',
  'zho': 'zh',
  'chi': 'zh',
  'cmn': 'zh',
  'yue': 'zh',
  'chs': 'zh',
  'cht': 'zh',
  'eng': 'en',
  'spa': 'es',
  'fra': 'fr',
  'fre': 'fr',
  'deu': 'de',
  'ger': 'de',
  'por': 'pt',
  'rus': 'ru',
  'ita': 'it',
  'nld': 'nl',
  'dut': 'nl',
  'tha': 'th',
  'vie': 'vi',
  'ind': 'id',
  'ara': 'ar',
  'tur': 'tr',
  'pol': 'pl',
  'ukr': 'uk',
  'bul': 'bg',
  'srp': 'sr',
  'fas': 'fa',
  'per': 'fa',
  'hin': 'hi',
  'swe': 'sv',
  'dan': 'da',
  'nor': 'no',
  'nob': 'no',
  'nno': 'no',
  'fin': 'fi',
  'ces': 'cs',
  'cze': 'cs',
  'ell': 'el',
  'gre': 'el',
  'heb': 'he',
  'hun': 'hu',
  'ron': 'ro',
  'rum': 'ro',
  'msa': 'ms',
  'may': 'ms',
  'hrv': 'hr',
  'slk': 'sk',
  'slo': 'sk',
  'slv': 'sl',
  'cat': 'ca',
  'est': 'et',
  'lit': 'lt',
  'lav': 'lv',
  'mar': 'mr',
  'nep': 'ne',
  'san': 'sa',
  'urd': 'ur',
  'ben': 'bn',
  'tam': 'ta',
  'tel': 'te',
  'kan': 'kn',
  'mal': 'ml',
  'pan': 'pa',
  'guj': 'gu',
  'bel': 'be',
  'mkd': 'mk',
  'mac': 'mk',
  'bos': 'bs',
  'isl': 'is',
  'ice': 'is',
  'sqi': 'sq',
  'alb': 'sq',
  'fil': 'tl',
  'tgl': 'tl',
  'kat': 'ka',
  'geo': 'ka',
  'hye': 'hy',
  'arm': 'hy',
  'kaz': 'kk',
  'uzb': 'uz',
  'mon': 'mn',
  'sin': 'si',
  'mya': 'my',
  'bur': 'my',
  'khm': 'km',
  'lao': 'lo',
  'swa': 'sw',
  'afr': 'af',
  'eus': 'eu',
  'baq': 'eu',
  'glg': 'gl',
  'cym': 'cy',
  'wel': 'cy',
  'gle': 'ga',
  'mlt': 'mt',
  'aze': 'az',
};

/// 已知的字幕 ISO 639-1 两字母语言码全集：区分真语言段（`en` / `nl` / `sv` / `ms`）
/// 与非语言缩写（`tv` / `hd` / `bd` / `cd` / `cc` / `ep`）。
const Set<String> kKnownSubtitleLanguageCodes = <String>{
  'ja',
  'en',
  'zh',
  'ko',
  'es',
  'pt',
  'fr',
  'de',
  'it',
  'ru',
  'ar',
  'hi',
  'th',
  'vi',
  'id',
  'nl',
  'tr',
  'pl',
  'uk',
  'bg',
  'sr',
  'fa',
  'cs',
  'da',
  'el',
  'fi',
  'he',
  'hu',
  'no',
  'ro',
  'sv',
  'ms',
  'hr',
  'sk',
  'sl',
  'ca',
  'et',
  'lt',
  'lv',
  'mr',
  'ne',
  'sa',
  'ur',
  'bn',
  'ta',
  'te',
  'kn',
  'ml',
  'pa',
  'gu',
  'be',
  'mk',
  'bs',
  'is',
  'sq',
  'tl',
  'ka',
  'hy',
  'kk',
  'uz',
  'mn',
  'si',
  'my',
  'km',
  'lo',
  'sw',
  'af',
  'eu',
  'gl',
  'cy',
  'ga',
  'mt',
  'az',
};

/// 完整语言名（英文 / 本族语 / 中文）→ 两字母语言码。不含 2 字母缩写，可用于
/// 自由文本子串查找（`languageTagFromName`）和精确词查找。
const Map<String, String> kSubtitleLanguageFullNames = <String, String>{
  'japanese': 'ja',
  '日本語': 'ja',
  '日语': 'ja',
  '日文': 'ja',
  'english': 'en',
  '英语': 'en',
  '英文': 'en',
  '英語': 'en',
  'chinese': 'zh',
  'mandarin': 'zh',
  '中文': 'zh',
  '汉语': 'zh',
  '漢語': 'zh',
  'korean': 'ko',
  '한국어': 'ko',
  'spanish': 'es',
  'español': 'es',
  'portuguese': 'pt',
  'português': 'pt',
  'french': 'fr',
  'français': 'fr',
  'german': 'de',
  'deutsch': 'de',
  'italian': 'it',
  'italiano': 'it',
  'russian': 'ru',
  'русский': 'ru',
  'arabic': 'ar',
  'العربية': 'ar',
  'thai': 'th',
  'ไทย': 'th',
  'vietnamese': 'vi',
  'tiếng việt': 'vi',
  'indonesian': 'id',
  'bahasa indonesia': 'id',
  'malay': 'ms',
  'bahasa melayu': 'ms',
  'dutch': 'nl',
  'nederlands': 'nl',
  'turkish': 'tr',
  'türkçe': 'tr',
  'polish': 'pl',
  'polski': 'pl',
  'ukrainian': 'uk',
  'українська': 'uk',
  'bulgarian': 'bg',
  'български': 'bg',
  'serbian': 'sr',
  'српски': 'sr',
  'persian': 'fa',
  'فارسی': 'fa',
  'swedish': 'sv',
  'svenska': 'sv',
  'danish': 'da',
  'dansk': 'da',
  'norwegian': 'no',
  'norsk': 'no',
  'finnish': 'fi',
  'suomi': 'fi',
  'czech': 'cs',
  'čeština': 'cs',
  'greek': 'el',
  'ελληνικά': 'el',
  'hebrew': 'he',
  'עברית': 'he',
  'hungarian': 'hu',
  'magyar': 'hu',
  'romanian': 'ro',
  'română': 'ro',
  'croatian': 'hr',
  'hrvatski': 'hr',
  'slovak': 'sk',
  'slovenčina': 'sk',
  'slovenian': 'sl',
  'slovenščina': 'sl',
  'catalan': 'ca',
  'català': 'ca',
  'estonian': 'et',
  'eesti': 'et',
  'lithuanian': 'lt',
  'lietuvių': 'lt',
  'latvian': 'lv',
  'latviešu': 'lv',
  'hindi': 'hi',
  'हिन्दी': 'hi',
  'हिंदी': 'hi',
  '印地语': 'hi',
  'marathi': 'mr',
  'मराठी': 'mr',
  'nepali': 'ne',
  'नेपाली': 'ne',
  'sanskrit': 'sa',
  'संस्कृतम्': 'sa',
  'urdu': 'ur',
  'اردو': 'ur',
};

/// 字幕轨标签 / 文件名里精确词匹配用的语言名与字幕组俗写（全名 + 简繁俗写）。
const Map<String, String> kSubtitleLanguageNameMap = <String, String>{
  ...kSubtitleLanguageFullNames,
  '简体': 'zh',
  '簡体': 'zh',
  '繁體': 'zh',
  '繁体': 'zh',
  '简中': 'zh',
  '繁中': 'zh',
  'sc': 'zh',
  'tc': 'zh',
};

/// 文件名 / 标签里的显式母语 / 中文标记（保守：只在整串里出现即可认定语言）。
const Map<String, String> _kExplicitNativeMarkers = <String, String>{
  '日本語': 'ja',
  '日语': 'ja',
  '日文': 'ja',
  '简体': 'zh',
  '簡体': 'zh',
  '繁體': 'zh',
  '繁体': 'zh',
  '中文': 'zh',
  '英語': 'en',
  '英语': 'en',
  '한국어': 'ko',
  'हिन्दी': 'hi',
  'हिंदी': 'hi',
  '印地语': 'hi',
};

/// 合法的印地语 BCP-47 script 子标签白名单。
const Set<String> _kValidHindiScriptSubtags = <String>{'deva', 'latn'};

/// 合法的印地语 BCP-47 region 子标签白名单（排除会与 `en` / `fi` / `cc` / `de` /
/// `us` / `sr` 等语言或听障缩写冲突的码）。
const Set<String> _kValidHindiRegionSubtags = <String>{
  'in',
  'fj',
  'np',
  'mu',
  'gy',
  'tt',
  'za',
  'sg',
  'ae',
};

/// 常见字幕文件名修饰段（`forced` / `sdh` / `cc` 等）：不是语言标签，用于跳过夹在
/// 语言段与 `.hi`（Hearing Impaired）之间的修饰段（如 `ep01.en.forced.hi.srt`）。
const Set<String> _kSubtitleFilenameModifiers = <String>{
  'forced',
  'sdh',
  'cc',
  'default',
  'dub',
  'full',
  'signs',
  'songs',
  'orig',
  'original',
  'retail',
  'non-hi',
  'nonhi',
  'normal',
  'complete',
  'extended',
  'uncut',
  'unrated',
  'remastered',
  'proper',
  'repack',
  'internal',
  'sync',
  'resync',
  'fixed',
};

/// 常见视频 / 字幕发布源与编码段：用于跳过 `en.1080p.HI.srt` 里的发行段，以及识别
/// `Movie.2024.1080p.WEB-DL.HI.srt` 这种跟在发行段后的大写 `.HI.` 听障标记。
const Set<String> _kSubtitleReleaseTokens = <String>{
  'web-dl',
  'webdl',
  'webrip',
  'web-rip',
  'web',
  'bluray',
  'blu-ray',
  'bdrip',
  'bd-rip',
  'brrip',
  'br-rip',
  'hdtv',
  'dvdrip',
  'dvd',
  'remux',
  'x264',
  'x265',
  'h264',
  'h265',
  'h-264',
  'h-265',
  'avc',
  'hevc',
  'av1',
  'xvid',
  'divx',
  'aac',
  'ac3',
  'eac3',
  'ddp',
  'dd5',
  'dts',
  'dts-hd',
  'truehd',
  'atmos',
  'flac',
  'hdr',
  'hdr10',
  'dv',
  '10bit',
  '8bit',
  'nf',
  'amzn',
  'dsnp',
  'hmax',
  'atvp',
  'hulu',
  'cr',
};

final RegExp _kResolutionToken = RegExp(
  r'^(?:\d{3,4}[pi]|[248]k)$',
  caseSensitive: false,
);

/// 1–3 位数字序号（如 `Show.S01E01.en.2.hi.srt` 里的轨号 `2`）或版本 `v2`；
/// 刻意不匹配 4 位年份（如 `It.2017.hi.srt` 里的 `2017`），免得越过年份把电影片名当语言。
final RegExp _kSmallTrackIndexToken = RegExp(
  r'^(?:\d{1,3}|v\d+)$',
  caseSensitive: false,
);

final RegExp _kBracketLanguagePattern = RegExp(
  r'[\[\(]\s*([A-Za-z][A-Za-z0-9\-_]{1,15})\s*[\]\)]',
);

final RegExp _kTrailingBracketSuffix = RegExp(r'\[[^\]]*\]$');

final RegExp _kBcp47LikeToken = RegExp(
  r'^[A-Za-z]{2,3}(?:[-_][A-Za-z0-9]{2,8})*$',
);

final RegExp _kSubtitleFilenameExtension = RegExp(
  r'\.(?:srt|ass|ssa|vtt|sub|sup|txt)$',
  caseSensitive: false,
);

/// `embeddedSubtitleTrackLabel` 的结构化语言槽（`内封 2: hi / subrip`）。
final RegExp _kEmbeddedHiLanguageSlot = RegExp(r'^内封\s+\d+:\s*hi\s*/');

final RegExp _kSubtitleLabelSeparator = RegExp(
  r'[^\p{L}\p{N}\p{M}]+',
  unicode: true,
);

/// 保留连字符 / 下划线复合标签的词切分（`ep01.hi-sdh.srt` 保持 `hi-sdh` 整体，
/// 不会拆成裸 `hi` + `sdh`；`HI - English` 两侧有空格照常分成 `HI` 和 `English`）。
final RegExp _kSubtitleLabelToken = RegExp(
  r'[\p{L}\p{N}\p{M}]+(?:[-_][\p{L}\p{N}\p{M}]+)*',
  unicode: true,
);

/// [token] 是否是字幕文件名里的常见修饰段（大小写不敏感）。
bool isSubtitleFilenameModifierToken(String token) =>
    _kSubtitleFilenameModifiers.contains(token.trim().toLowerCase());

bool _isReleaseOrModifierToken(String token) {
  final String lower = token.trim().toLowerCase();
  return _kSubtitleFilenameModifiers.contains(lower) ||
      _kSubtitleReleaseTokens.contains(lower) ||
      _kResolutionToken.hasMatch(lower);
}

bool _isSkippableBeforeHiToken(String token) {
  final String lower = token.trim().toLowerCase();
  return _isReleaseOrModifierToken(lower) ||
      _kSmallTrackIndexToken.hasMatch(lower);
}

/// 校验 `hi-<subtag>` 的子标签列表是否符合印地语 BCP-47 白名单（只放行合法
/// script / region 及其组合如 `hi-Deva`、`hi-Latn`、`hi-IN`、`hi-FJ`、`hi-Deva-IN`；
/// 显式拒绝 `hi-sdh`、`hi-cc`、`hi-forced`、`hi-en`、`hi-eng`、`hi-fi`、`hi-def`、`hi-res` 等）。
bool isValidHindiBcp47Subtags(Iterable<String> subtags) {
  final List<String> list = <String>[
    for (final String s in subtags) s.trim().toLowerCase(),
  ];
  if (list.isEmpty) return true;
  if (list.length == 1) {
    final String sub = list.first;
    return _kValidHindiScriptSubtags.contains(sub) ||
        _kValidHindiRegionSubtags.contains(sub);
  }
  if (list.length == 2) {
    return _kValidHindiScriptSubtags.contains(list[0]) &&
        _kValidHindiRegionSubtags.contains(list[1]);
  }
  return false;
}

String _stripTrailingBracketModifier(String rawToken) =>
    rawToken.trim().replaceAll(_kTrailingBracketSuffix, '').trim();

/// BCP-47 / ISO 639 语言标签 → 字幕域比较用的基础语言码（小写两字母为主）。
///
/// 认不出返回 null。`hi-*` 形式必须通过 [isValidHindiBcp47Subtags] 白名单校验，
/// 否则返回 null（挡住 `hi-sdh` / `hi-cc` / `hi-forced` / `hi-en` / `hi-fi`）。
String? normalizeSubtitleLanguageCode(String? tag) {
  final String stripped = _stripTrailingBracketModifier(tag ?? '');
  final String normalized = stripped.toLowerCase().replaceAll('_', '-');
  if (normalized.isEmpty) return null;
  final List<String> parts = normalized.split('-');
  // 只取主标签开头的字母：provider 偶尔报 `ja[cc]` 这类带修饰的标签，整段当码
  // 就永远对不上 `ja`。
  final String base = RegExp('^[a-z]+').firstMatch(parts.first)?.group(0) ?? '';
  // `und` 是 ISO 639-2 的「未确定」（sidecar 落盘兜底也写它），即认不出。
  if (base.isEmpty || base == 'und') return null;
  if (base == 'hi' &&
      parts.length > 1 &&
      !isValidHindiBcp47Subtags(parts.skip(1))) {
    return null;
  }
  final String? alias = kSubtitleLanguageAliases[base];
  if (alias != null) return alias;
  // 两字母主标签直接用；三字母且不在别名表里也原样返回（比丢弃信息强）。
  return base;
}

/// 偏好条目 / 轨语言 / 标签词 → 两字母语言码；不是语言写法返回 null。
///
/// 只把 2–3 个字母的代码交给 [normalizeSubtitleLanguageCode]（它对任意单词都会原样
/// 返回主标签，`forced` / `full` 这类词不能被当成语言），并对 `hi-*` 强制校验
/// BCP-47 白名单（拒绝 `hi-sdh` / `hi-cc` / `hi-forced` / `hi-en` / `hi-eng` /
/// `hi-fi` / `hi-def` / `hi-res` 等非 script/region 子标签）。
String? trackPreferenceLanguageCode(String? token) {
  final String stripped = _stripTrailingBracketModifier(token ?? '');
  final String key = stripped.toLowerCase();
  if (key.isEmpty) return null;
  final String? named = kSubtitleLanguageNameMap[key];
  if (named != null) return named;
  if (!_kBcp47LikeToken.hasMatch(stripped)) return null;
  final List<String> parts = key.split(RegExp(r'[-_]'));
  final String head = parts.first;
  if (head == 'hi' &&
      parts.length > 1 &&
      !isValidHindiBcp47Subtags(parts.skip(1))) {
    return null;
  }
  final String? code = normalizeSubtitleLanguageCode(stripped);
  return code != null && code.length == 2 ? code : null;
}

/// 仅对已知语言名或已知 ISO 639-1/2 码返回规范两字母语言码；未知 2–3 字母缩写
/// （`cc` / `tv` / `hd` / `bd` 等）返回 null。
String? knownSubtitleLanguageCode(String? token) {
  final String? code = trackPreferenceLanguageCode(token);
  if (code == null || !kKnownSubtitleLanguageCodes.contains(code)) return null;
  return code;
}

/// 把单个文件名 / 标签 token 解析为 `(code, tag)`（保留合法 BCP-47 子标签大小写，如
/// `zh-Hans` / `hi-Deva` / `hi-IN`）。[knownOnly] 为 true 时只认已知语言。
SubtitleFilenameLanguage? parseSubtitleLanguageToken(
  String? rawToken, {
  bool knownOnly = false,
}) {
  final String stripped = _stripTrailingBracketModifier(rawToken ?? '');
  if (stripped.isEmpty) return null;
  final String lower = stripped.toLowerCase();
  final String? named = kSubtitleLanguageNameMap[lower];
  if (named != null) {
    return SubtitleFilenameLanguage(code: named, tag: named);
  }
  if (!_kBcp47LikeToken.hasMatch(stripped)) return null;
  final List<String> parts = stripped.split(RegExp(r'[-_]'));
  final String primaryLower = parts.first.toLowerCase();
  if (primaryLower == 'hi' &&
      parts.length > 1 &&
      !isValidHindiBcp47Subtags(parts.skip(1))) {
    return null;
  }
  final String? code = normalizeSubtitleLanguageCode(stripped);
  if (code == null || code.length != 2) return null;
  if (knownOnly && !kKnownSubtitleLanguageCodes.contains(code)) return null;
  final String tag = parts.length == 1
      ? code
      : <String>[code, ...parts.skip(1)].join('-');
  return SubtitleFilenameLanguage(code: code, tag: tag);
}

/// 字幕轨标签 / 文件名按词切分（保留 `\p{M}` 组合记号，天城文等元音符号不截断词）。
Iterable<String> subtitleLabelWords(String label) => label
    .toLowerCase()
    .split(_kSubtitleLabelSeparator)
    .where((String w) => w.isNotEmpty);

/// 保留原大小写与复合连字符标签的词切分（供消歧器与目标语言判定共用）。
Iterable<String> subtitleLabelTokens(String label) sync* {
  for (final RegExpMatch m in _kSubtitleLabelToken.allMatches(label)) {
    yield m.group(0)!;
  }
}

/// 从字幕 / 文本文件名解析语言（全仓唯一 `.hi` / `hi-*` / `[HI]` 消歧实现）。
///
/// 识别顺序：
/// 1. 倒数第二段点分段（`<stem>.<lang>.<ext>`），含 Netflix 风格的 `ja[cc]` / `hi[cc]`；
///    当该段是裸 `.hi` / `.HI` 时：
///    - 向前扫描点分段（跳过修饰词、`1080p`/`WEB-DL`/`x264` 等发行段与 1–3 位轨号，
///      但在普通片名词与 4 位年份处停下，且不把 `parts[0]` 当语言段，保证
///      `No.Game.No.Life.hi.srt` 和 `It.2017.hi.srt` 仍是印地语）寻找非印地语语言；
///    - 检查前缀里的方/圆括号标记（如 `Show [en].hi.srt`、`Show (English).hi.srt`、
///      `Show [zh-Hans].hi.srt`）和母语标记；
///    - 若仍无前置语言，但该段是大写 `HI` 且紧跟发行/编码/修饰段（如
///      `Movie.2024.1080p.WEB-DL.HI.srt`），按听障标记判 `null`。
/// 2. 显式母语 / 中文标记（`日本語` / `简体` / `繁體` / `中文` / `हिन्दी` / `हिंदी` / `印地语` 等）。
/// 3. 方括号 / 圆括号语言标记（`[CHS]` / `[JP]` / `(English)` / `[zh-Hans]` / `[hi-Deva]`），
///    跳过裸 `[HI]` / `(HI)` 与不合法的 `hi-*`（`[HI-EN]` / `[Hi-Fi]` / `[HI-CC]`）。
SubtitleFilenameLanguage? detectSubtitleFilenameLanguage(String fileName) {
  final String name = p.basename(fileName.trim());
  if (name.isEmpty) return null;

  // ① 倒数第二段点分段（`name.<lang>.<ext>`）。
  final List<String> parts = name.split('.');
  if (parts.length >= 3 && !parts.last.contains(' ')) {
    final String rawPenultimate = parts[parts.length - 2].trim();
    final SubtitleFilenameLanguage? byTag = parseSubtitleLanguageToken(
      rawPenultimate,
      knownOnly: true,
    );
    if (byTag != null) {
      // 裸 `.hi` / `.HI`（不含 `[cc]` 等 Netflix 修饰、不含 `-IN`/`-Deva`、不是 `hin`/`hindi`）
      // 需要按上下文消歧：听障（Hearing Impaired）还是印地语。
      if (byTag.code == 'hi' && rawPenultimate.toLowerCase() == 'hi') {
        final SubtitleFilenameLanguage? preceding = _precedingNonHindiLanguage(
          parts,
        );
        if (preceding != null) return preceding;
        if (rawPenultimate == 'HI' && _precededByReleaseOrModifier(parts)) {
          return null;
        }
      }
      return byTag;
    }
  }

  // ② 显式母语 / 中文标记。
  final SubtitleFilenameLanguage? byNative = _explicitNativeMarker(name);
  if (byNative != null) return byNative;

  // ③ 方括号 / 圆括号语言标记（如 [JP] / [CHS] / (English) / [zh-Hans] / [hi-Deva]）。
  return _bracketLanguageMarker(name);
}

SubtitleFilenameLanguage? _explicitNativeMarker(String text) {
  for (final MapEntry<String, String> entry
      in _kExplicitNativeMarkers.entries) {
    if (text.contains(entry.key)) {
      return SubtitleFilenameLanguage(code: entry.value, tag: entry.value);
    }
  }
  return null;
}

SubtitleFilenameLanguage? _bracketLanguageMarker(
  String text, {
  bool excludeHindi = false,
}) {
  for (final RegExpMatch m in _kBracketLanguagePattern.allMatches(text)) {
    final String raw = m.group(1)!;
    // 括号里的裸 `[HI]` / `(HI)` 在外语字幕里常指 Hearing Impaired，不按印地语判。
    if (raw.toLowerCase() == 'hi') continue;
    final SubtitleFilenameLanguage? parsed = parseSubtitleLanguageToken(
      raw,
      knownOnly: true,
    );
    if (parsed == null) continue;
    if (excludeHindi && parsed.code == 'hi') continue;
    return parsed;
  }
  return null;
}

/// 当倒数第二段是裸 `.hi` / `.HI` 时，向前回溯查找其它已知语言。
SubtitleFilenameLanguage? _precedingNonHindiLanguage(List<String> parts) {
  // 1. 向前扫点分段（idx >= 1：不把首位片名段 `parts[0]` 当语言段，如 `It.2017.hi.srt`）。
  for (int idx = parts.length - 3; idx >= 1; idx--) {
    final String seg = parts[idx].trim();
    if (seg.isEmpty) continue;
    if (_isSkippableBeforeHiToken(seg)) continue;
    final SubtitleFilenameLanguage? lang = parseSubtitleLanguageToken(
      seg,
      knownOnly: true,
    );
    if (lang != null && lang.code != 'hi') return lang;
    break;
  }
  // 2. 前缀中的括号标记（如 `Show [en].hi.srt`、`Show (English).hi.srt`、`Show [zh-Hans].hi.srt`）
  //    或显式母语标记。
  final String prefix = parts.sublist(0, parts.length - 2).join('.');
  final SubtitleFilenameLanguage? byBracket = _bracketLanguageMarker(
    prefix,
    excludeHindi: true,
  );
  if (byBracket != null) return byBracket;
  final SubtitleFilenameLanguage? byNative = _explicitNativeMarker(prefix);
  if (byNative != null && byNative.code != 'hi') return byNative;
  return null;
}

/// 裸大写 `.HI.` 之前（可跳过 1–3 位数字序号）是否紧跟着发行 / 编码 / 分辨率 / 修饰段
/// （如 `Movie.2024.1080p.WEB-DL.HI.srt`）。
bool _precededByReleaseOrModifier(List<String> parts) {
  for (int idx = parts.length - 3; idx >= 1; idx--) {
    final String seg = parts[idx].trim();
    if (seg.isEmpty) continue;
    if (_kSmallTrackIndexToken.hasMatch(seg)) continue;
    return _isReleaseOrModifierToken(seg);
  }
  return false;
}

bool _isUnambiguousHindiToken(String token) {
  final String lower = token.trim().toLowerCase();
  if (lower == 'hi') return false;
  return trackPreferenceLanguageCode(token) == 'hi';
}

/// 判断轨标签 / 文件名 [label] 是否命中语言码 [want]（[sourceLanguage] 为轨元数据语言）。
///
/// 对 `want == 'hi'` 做严格消歧：
/// - 若 [sourceLanguage] 已解析为其它已知语言（如 `eng` → `en`），绝不允许标签里的裸
///   `HI` 劫持印地语偏好（如 `English (HI)`）；
/// - 若 [label] 是字幕文件名，裸 `.hi` 的判定完全复用 [detectSubtitleFilenameLanguage]；
/// - 若 [label] 是内封轨标题等自由文本，裸 `HI`（`(HI)` / `[HI]` / `HI - English` /
///   `Subtitles (HI)`）不当印地语，只认明确印地语标记（`hin` / `hindi` / `हिन्दी` /
///   `हिंदी` / `hi-IN` 等）或结构化语言槽（`内封 N: hi / ...`、独立小写 `hi`）。
bool subtitleLabelMatchesLanguage(
  String label,
  String want, {
  String? sourceLanguage,
}) {
  final String? sourceLang = trackPreferenceLanguageCode(sourceLanguage);
  if (sourceLang == want) return true;
  final bool hasKnownOtherSourceLang =
      sourceLang != null &&
      knownSubtitleLanguageCode(sourceLang) != null &&
      sourceLang != want;

  final String trimmed = label.trim();
  if (trimmed.isEmpty) return false;
  final bool looksLikeFilename = _kSubtitleFilenameExtension.hasMatch(trimmed);

  if (looksLikeFilename) {
    final SubtitleFilenameLanguage? fileLang = detectSubtitleFilenameLanguage(
      trimmed,
    );
    if (fileLang != null && fileLang.code == want) return true;
    if (want == 'hi') {
      if (hasKnownOtherSourceLang) return false;
      if (_explicitNativeMarker(trimmed)?.code == 'hi') return true;
      return subtitleLabelTokens(trimmed).any(_isUnambiguousHindiToken);
    }
    if (_explicitNativeMarker(trimmed)?.code == want) return true;
    return subtitleLabelTokens(
      trimmed,
    ).any((String t) => trackPreferenceLanguageCode(t) == want);
  }

  if (want == 'hi') {
    if (_explicitNativeMarker(trimmed)?.code == 'hi') return true;
    if (subtitleLabelTokens(trimmed).any(_isUnambiguousHindiToken)) return true;
    if (hasKnownOtherSourceLang) return false;
    return trimmed == 'hi' || _kEmbeddedHiLanguageSlot.hasMatch(trimmed);
  }

  if (_explicitNativeMarker(trimmed)?.code == want) return true;
  return subtitleLabelTokens(
    trimmed,
  ).any((String t) => trackPreferenceLanguageCode(t) == want);
}

/// 从轨标签 / 文件名解析单一语言码（供 `subtitle_language_target.dart` 的
/// `_labelLanguageCode` 使用）。
///
/// 当标签同时含裸 `HI` 与其它明确语言（如 `[HI] English`、`HI - English`）时优先返回
/// 明确语言（`en`）；绝不把 `Subtitles (HI)`、`Movie.2024.1080p.WEB-DL.HI.srt`、
/// `ep01.hi-sdh.srt` 判成印地语。
String? resolveSubtitleLabelLanguageCode(
  String? label, {
  String? Function(String token)? extraTokenCode,
}) {
  final String trimmed = (label ?? '').trim();
  if (trimmed.isEmpty) return null;

  if (_kSubtitleFilenameExtension.hasMatch(trimmed)) {
    final SubtitleFilenameLanguage? fileLang = detectSubtitleFilenameLanguage(
      trimmed,
    );
    if (fileLang != null) return fileLang.code;
    for (final String token in subtitleLabelTokens(trimmed)) {
      if (token.toLowerCase() == 'hi') continue;
      final String? code =
          knownSubtitleLanguageCode(token) ?? extraTokenCode?.call(token);
      if (code != null) return code;
    }
    return _explicitNativeMarker(trimmed)?.code;
  }

  for (final String token in subtitleLabelTokens(trimmed)) {
    if (token.toLowerCase() == 'hi') continue;
    final String? code =
        knownSubtitleLanguageCode(token) ?? extraTokenCode?.call(token);
    if (code != null) return code;
  }
  final String? native = _explicitNativeMarker(trimmed)?.code;
  if (native != null) return native;
  if (trimmed == 'hi' || _kEmbeddedHiLanguageSlot.hasMatch(trimmed)) {
    return 'hi';
  }
  return null;
}
