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

/// 自由文本 / 文件名里**单独一个词**就能当语言认的三字母码与俗写。
///
/// 新增条目前先想它是不是常见英文词：下面 [_kDeclaredOnlyLanguageAliases] 里的 `cat` /
/// `may` / `ice` / `dan` 就是因此不能放进来的。
const Map<String, String> _kFreeTextLanguageAliases = <String, String>{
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
  'hin': 'hi',
};

/// 只在**声明过的语言标签**（mkv 轨 tag、provider 报的语言、用户填的偏好条目）里认的
/// ISO 639-2 码。它们大多撞英文常用词（`cat` / `may` / `mar` / `ice` / `mac` / `dan` /
/// `per` / `sin`…），片名里出现不是语言证据，见 [_labelWordLanguageCode]。
const Map<String, String> _kDeclaredOnlyLanguageAliases = <String, String>{
  'per': 'fa',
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

/// ISO 639-2/T、639-2/B 与常见俗写 → ISO 639-1 两字母主语言码（全仓唯一表）。
const Map<String, String> kSubtitleLanguageAliases = <String, String>{
  ..._kFreeTextLanguageAliases,
  ..._kDeclaredOnlyLanguageAliases,
};

/// 文件名里（点分段 / 括号标记）凭**代码**就认的语言。别的语言在文件名里要写全名
/// （`Show.Swedish.srt`）：`no` / `is` / `my` / `be` / `ms` / `bs` 这些两字母码在片名里
/// 是英文词或台标（`No.Game.No.srt`、`[BS]`），认了就把语言标错。
const Set<String> kFilenameLanguageCodes = <String>{
  'ja', 'zh', 'en', 'ko', 'es', 'pt', 'fr', 'de', 'it', 'ru', //
  'ar', 'th', 'vi', 'id', 'tr', 'pl', 'uk', 'bg', 'sr', 'fa', 'hi',
};

/// 已知的字幕 ISO 639-1 两字母语言码全集（只用来判断一个**声明过的**标签，以及 `.hi`
/// 前面那一段是不是别的语言）：区分真语言段（`en` / `nl` / `sv` / `ms`）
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
  '日語': 'ja',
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
  '韩语': 'ko',
  '韓語': 'ko',
  '韩文': 'ko',
  '韓文': 'ko',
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
  'malayalam': 'ml', // 必须排在 'malay' 前：子串查找先到先得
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
  '簡體': 'zh',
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
  '简体': 'zh',
  '簡体': 'zh',
  '繁體': 'zh',
  '繁体': 'zh',
  '中文': 'zh',
  '英語': 'en',
  '英语': 'en',
  '한국어': 'ko',
  '日文': 'ja',
  'हिन्दी': 'hi',
  'हिंदी': 'hi',
  '印地语': 'hi',
};

/// 与字幕修饰缩写同形的语言码（`hi` = Hindi，也是 Hearing Impaired）。裸写时不是语言
/// 证据，要靠位置或合法的 script / region 子标签才能定；其余语言码没有这个问题。
const Set<String> _kAnnotationHomographCodes = <String>{'hi'};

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

/// 用 `-` / `_` 连着的一整段（`CHS_JPN` / `zh-TW` / `hi-IN` / `Show_01_Japanese`）。
final RegExp _kSubtitleLabelCompound = RegExp(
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

/// 剥掉尾部方括号修饰（Netflix 抽轨的 `ja[cc]` / `en[sdh]`）。方括号里若是语言
/// （`It [JPN]`）就不是修饰，原样留下，交给括号标记那一步认。
String _stripTrailingBracketModifier(String rawToken) {
  final String trimmed = rawToken.trim();
  final Match? suffix = _kTrailingBracketSuffix.firstMatch(trimmed);
  if (suffix == null) return trimmed;
  final String inner = trimmed
      .substring(suffix.start + 1, trimmed.length - 1)
      .trim()
      .toLowerCase();
  final String head = inner.split(RegExp('[-_]')).first;
  final String? code = _labelWordLanguageCode(head);
  if (code != null &&
      kFilenameLanguageCodes.contains(code) &&
      !_kAnnotationHomographCodes.contains(head)) {
    return trimmed;
  }
  return trimmed.substring(0, suffix.start).trim();
}

/// 自由文本（轨标题 / 文件名）里的一个词 → 语言码；不是语言写法返回 null。
///
/// 与 [trackPreferenceLanguageCode] 的差别只有一条：[_kDeclaredOnlyLanguageAliases]
/// 不算，`The Cat` 不是加泰罗尼亚语。
String? _labelWordLanguageCode(String word) =>
    _kDeclaredOnlyLanguageAliases.containsKey(word.toLowerCase())
    ? null
    : trackPreferenceLanguageCode(word);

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

/// 把文件名里的一段（点分段 / 括号内容）解析为 `(code, tag)`，保留合法 BCP-47 子标签的
/// 写法（`zh-Hans` / `hi-IN`）；不是语言返回 null。
///
/// 代码写法只认 [kFilenameLanguageCodes]，全名（`English` / `Swedish`）都认；复合段
/// （`CHS-JPN` / `English-SDH`）按打头那一段定。[anyDeclaredCode] 时代码放宽到
/// [kKnownSubtitleLanguageCodes]，只给「这段是不是夹在 `.hi` 前面的语言」用。
SubtitleFilenameLanguage? parseSubtitleLanguageToken(
  String? rawToken, {
  bool anyDeclaredCode = false,
}) {
  final String stripped = _stripTrailingBracketModifier(rawToken ?? '');
  if (stripped.isEmpty) return null;
  final List<String> parts = stripped.split(RegExp(r'[-_]'));
  // 全名打头的复合段（`English-SDH` / `sc-jp`）后面只能是修饰或别的语言，否则是普通词
  // 组（`English-Patient`）。
  final String? named =
      kSubtitleLanguageNameMap[stripped.toLowerCase()] ??
      (parts.skip(1).any(_isLanguageSubtag)
          ? null
          : kSubtitleLanguageNameMap[parts.first.toLowerCase()]);
  if (named != null) {
    return SubtitleFilenameLanguage(code: named, tag: named);
  }
  if (!_kBcp47LikeToken.hasMatch(stripped)) return null;
  if (!anyDeclaredCode && _labelWordLanguageCode(parts.first) == null) {
    return null;
  }
  final String? code = trackPreferenceLanguageCode(stripped);
  final Set<String> accepted = anyDeclaredCode
      ? kKnownSubtitleLanguageCodes
      : kFilenameLanguageCodes;
  if (code == null || !accepted.contains(code)) return null;
  return SubtitleFilenameLanguage(
    code: code,
    tag: <String>[
      code,
      ...parts.skip(1).takeWhile(_isLanguageSubtag),
    ].join('-'),
  );
}

/// 复合段里跟在语言后面的 [part] 是它的子标签（`Hans` / `BR`），不是第二种语言
/// （`CHS-JPN` 的 `JPN`）或字幕修饰（`en-sdh` 的 `sdh`）。
bool _isLanguageSubtag(String part) {
  final String lower = part.toLowerCase();
  // 粤语 / 官话是 zh 的合法 extlang（`zh-yue`）。
  if (lower == 'yue' || lower == 'cmn') return true;
  return !kSubtitleLanguageNameMap.containsKey(lower) &&
      !_kFreeTextLanguageAliases.containsKey(lower) &&
      !_kSubtitleFilenameModifiers.contains(lower);
}

/// 字幕轨标签 / 文件名里的词（保留原大小写；`\p{M}` 算词内，天城文元音符不截断词）。
///
/// 每个词都单独给出，`CHS_JPN` / `JP_SC` / `English-SDH` / `Show_01_Japanese` 里的语言
/// 才都认得到；用 `-` / `_` 连着的整段另外先给一次，`zh-TW` / `hi-IN` 这类要靠子标签
/// 才能定的由它定。
Iterable<String> subtitleLabelTokens(String label) sync* {
  for (final RegExpMatch m in _kSubtitleLabelCompound.allMatches(label)) {
    final String compound = m.group(0)!;
    final List<String> words = compound.split(RegExp('[-_]+'));
    if (words.length > 1) yield compound;
    yield* words;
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
///
/// [only] 非空时只有这些语言算数：别的语言码当普通词跳过、继续往下找（调用方只分得清
/// 几种语言时用，`(It) [JPN].srt` 才不会停在意大利语上）。
SubtitleFilenameLanguage? detectSubtitleFilenameLanguage(
  String fileName, {
  Set<String>? only,
}) {
  final SubtitleFilenameLanguage? found = _detectFilenameLanguage(
    fileName,
    (String code) => only == null || only.contains(code),
  );
  return found == null || only == null || only.contains(found.code)
      ? found
      : null;
}

SubtitleFilenameLanguage? _detectFilenameLanguage(
  String fileName,
  bool Function(String code) accepts,
) {
  final String name = p.basename(fileName.trim());
  if (name.isEmpty) return null;

  // ① 倒数第二段点分段（`name.<lang>.<ext>`）。
  final List<String> parts = name.split('.');
  if (parts.length >= 3 && !parts.last.contains(' ')) {
    final String rawPenultimate = parts[parts.length - 2].trim();
    final SubtitleFilenameLanguage? byTag = parseSubtitleLanguageToken(
      rawPenultimate,
    );
    if (byTag != null && accepts(byTag.code)) {
      // 裸 `.hi` / `.HI`（不含 `[cc]` 等 Netflix 修饰、不含 `-IN`/`-Deva`、不是 `hin`/`hindi`）
      // 需要按上下文消歧：听障（Hearing Impaired）还是印地语。
      if (_isAnnotationHomograph(rawPenultimate)) {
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
  return _bracketLanguageMarker(name, accepts: accepts);
}

bool _isAnnotationHomograph(String token) =>
    _kAnnotationHomographCodes.contains(token.trim().toLowerCase());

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
  required bool Function(String code) accepts,
  bool anyDeclaredCode = false,
}) {
  for (final RegExpMatch m in _kBracketLanguagePattern.allMatches(text)) {
    final String raw = m.group(1)!;
    // 括号里的裸 `[HI]` / `(HI)` 在外语字幕里常指 Hearing Impaired，不按印地语判。
    if (_isAnnotationHomograph(raw)) continue;
    final SubtitleFilenameLanguage? parsed = parseSubtitleLanguageToken(
      raw,
      anyDeclaredCode: anyDeclaredCode,
    );
    if (parsed != null && accepts(parsed.code)) return parsed;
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
      anyDeclaredCode: true,
    );
    if (lang != null && lang.code != 'hi') return lang;
    break;
  }
  // 2. 前缀中的括号标记（如 `Show [en].hi.srt`、`Show (English).hi.srt`、`Show [zh-Hans].hi.srt`）
  //    或显式母语标记。
  final String prefix = parts.sublist(0, parts.length - 2).join('.');
  final SubtitleFilenameLanguage? byBracket = _bracketLanguageMarker(
    prefix,
    accepts: (String code) => code != 'hi',
    anyDeclaredCode: true,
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

bool _isUnambiguousHindiToken(String token) =>
    !_isAnnotationHomograph(token) &&
    trackPreferenceLanguageCode(token) == 'hi';

bool _marksHindi(String token) =>
    _isUnambiguousHindiToken(token) ||
    _gluedLanguageCodes(token).contains('hi');

/// [_labelWordLanguageCode] 里确实是已知语言的那些（`tv` / `dl` / `01` 不算）。
String? _knownLabelWordCode(String token) {
  final String? code = _labelWordLanguageCode(token);
  return code != null && kKnownSubtitleLanguageCodes.contains(code)
      ? code
      : null;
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
      return subtitleLabelTokens(trimmed).any(_marksHindi);
    }
    if (subtitleLabelLanguageCodes(trimmed).contains(want)) return true;
    return subtitleLabelTokens(
      trimmed,
    ).any((String t) => _labelWordLanguageCode(t) == want);
  }

  if (want == 'hi') {
    if (_explicitNativeMarker(trimmed)?.code == 'hi') return true;
    if (subtitleLabelTokens(trimmed).any(_marksHindi)) return true;
    if (hasKnownOtherSourceLang) return false;
    return trimmed == 'hi' || _kEmbeddedHiLanguageSlot.hasMatch(trimmed);
  }

  if (subtitleLabelLanguageCodes(trimmed).contains(want)) return true;
  return subtitleLabelTokens(
    trimmed,
  ).any((String t) => _labelWordLanguageCode(t) == want);
}

/// 字幕组把几种语言连写成一个词时用的单字简称（`简日双语` / `中英字幕` / `繁日`）。
const Map<String, String> _kLanguageInitials = <String, String>{
  '日': 'ja', '中': 'zh', '简': 'zh', '簡': 'zh', '繁': 'zh', '英': 'en', //
  '韩': 'ko', '韓': 'ko',
};

/// 整个词就是「两个以上语言简称 + 可选的字幕说明字」。要求整词匹配、至少两个简称：
/// 单个「日」「中」太常见（日期、「中字」以外的词），不能当语言认。
final RegExp _kLanguageInitialsWord = RegExp(
  r'^([日中简簡繁英韩韓]{2,})(?:双语|雙語|双字|雙字|字幕|对照|對照|内嵌|內嵌|内封|內封|特效|字)*$',
);

final RegExp _kNonAscii = RegExp(r'[^\x00-\x7f]');

/// 连写标记（`CHSJPN` / `JapaneseSubs` / `JPNBD`）里跟在语言旁边的非语言词。
const Set<String> _kGluedCaptionWords = <String>{
  'sub', 'subs', 'subtitle', 'subtitles', 'caption', 'captions', //
  'dual', 'simplified', 'traditional', 'brazilian', 'latin',
  'bd', 'tv', 'cc', 'ass', 'srt', 'ssa', 'vtt',
};

/// 连写标记里的短语言写法（`JPNSC` / `CHSBIG5` / `CHSJP`）。太短，不能自己当证据：同一个词里
/// 得另有三字母以上的语言标记（[_gluedLanguageCodes]）。
const Map<String, String> _kGluedShortLanguages = <String, String>{
  'sc': 'zh', 'tc': 'zh', 'gb': 'zh', 'big5': 'zh', 'cn': 'zh', //
  'jp': 'ja',
};

/// 连写标记末尾的序号 / 版本（`JPN1` / `EngSub01` / `CHSv2`）。
final RegExp _kGluedTrailingIndex = RegExp(r'v?\d+$');

/// 没有分隔符、把几个标记连写成一个词的（`CHSJPN` / `ENGSDH` / `JapaneseSubs` / `JPN1`）里的
/// 语言，按先后。整个词去掉末尾序号后必须**恰好**由语言标记与字幕说明词拼成、且至少有一个
/// 三字母以上的语言标记才算；片名里的词（`Nothing` / `Digital` / `Thailand`）拼不出来，不会
/// 因为含着 `hin` / `ita` 就认成语言。
List<String> _gluedLanguageCodes(String token) {
  final String lower = token.toLowerCase();
  String? longCodeOf(String piece) => piece.length < 3
      ? null
      : _kFreeTextLanguageAliases[piece] ?? kSubtitleLanguageFullNames[piece];
  bool isWord(String piece) =>
      _kGluedCaptionWords.contains(piece) ||
      (piece.length >= 3 &&
          (_kSubtitleFilenameModifiers.contains(piece) ||
              _kSubtitleReleaseTokens.contains(piece)));
  List<String>? split(String word, int from) {
    if (from == word.length) return const <String>[];
    for (int end = word.length; end >= from + 2; end--) {
      final String piece = word.substring(from, end);
      if (longCodeOf(piece) == null &&
          !_kGluedShortLanguages.containsKey(piece) &&
          !isWord(piece)) {
        continue;
      }
      final List<String>? rest = split(word, end);
      if (rest != null) return <String>[piece, ...rest];
    }
    return null;
  }

  final List<String> pieces =
      split(lower, 0) ??
      split(lower.replaceFirst(_kGluedTrailingIndex, ''), 0) ??
      const <String>[];
  if (!pieces.any((String piece) => longCodeOf(piece) != null)) {
    return const <String>[];
  }
  return <String>[
    for (final String piece in pieces)
      ?(longCodeOf(piece) ?? _kGluedShortLanguages[piece]),
  ];
}

/// 轨标题 / 文件名里的一个词表明的语言，按出现先后；认不出是空。
Iterable<String> _labelTokenLanguageCodes(
  String token,
  String? Function(String token)? extraTokenCode,
) {
  final String? whole =
      _knownLabelWordCode(token) ?? extraTokenCode?.call(token);
  if (whole != null) return <String>[whole];
  final String? initials = _kLanguageInitialsWord.firstMatch(token)?.group(1);
  if (initials != null) {
    return <String>[
      for (final int rune in initials.runes)
        _kLanguageInitials[String.fromCharCode(rune)]!,
    ];
  }
  final List<String> glued = _gluedLanguageCodes(token);
  if (glued.isNotEmpty) return glued;
  // 中日韩文字不用空格分词：`日语字幕` 是一个词，按语言名包含认，先后按出现位置。
  final String lower = token.toLowerCase();
  final List<({int at, String code})> named = <({int at, String code})>[
    for (final MapEntry<String, String> name
        in kSubtitleLanguageNameMap.entries)
      if (_kNonAscii.hasMatch(name.key) && lower.contains(name.key))
        (at: lower.indexOf(name.key), code: name.value),
  ]..sort((a, b) => a.at.compareTo(b.at));
  return <String>[for (final n in named) n.code];
}

/// 轨标题 / 文件名里出现的**全部**语言（两字母码），主语言在最前；认不出是空集。
///
/// 双语字幕的标题会写两种语言（`简日双语`、`CHS&JPN`、`日语字幕（繁体）`），只取第一种
/// 会把另一种读者能用的字幕判成「别的语言」。文件名的主语言由
/// [detectSubtitleFilenameLanguage] 定，其余按出现先后。
///
/// 裸 `HI` 同时是听障标记：`[HI] English` / `Subtitles (HI)` /
/// `Movie.2024.1080p.WEB-DL.HI.srt` / `ep01.hi-sdh.srt` 都不算印地语，只有别的语言一个
/// 都没有、且是独立小写 `hi` 或内封语言槽时才算。[extraTokenCode] 补认表外写法。
Set<String> subtitleLabelLanguageCodes(
  String? label, {
  String? Function(String token)? extraTokenCode,
}) {
  final String trimmed = (label ?? '').trim();
  if (trimmed.isEmpty) return const <String>{};
  final bool isFilename = _kSubtitleFilenameExtension.hasMatch(trimmed);
  final Set<String> codes = <String>{
    if (isFilename) ?detectSubtitleFilenameLanguage(trimmed)?.code,
    for (final String token in subtitleLabelTokens(trimmed))
      if (!_isAnnotationHomograph(token))
        ..._labelTokenLanguageCodes(token, extraTokenCode),
  };
  if (codes.isEmpty &&
      !isFilename &&
      (trimmed == 'hi' || _kEmbeddedHiLanguageSlot.hasMatch(trimmed))) {
    codes.add('hi');
  }
  return codes;
}
