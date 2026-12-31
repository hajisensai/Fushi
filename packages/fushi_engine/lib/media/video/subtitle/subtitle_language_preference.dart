/// 自动下字幕时「**优先要哪个语言**」的唯一判据。
///
/// 默认取**视频自身的语言**：日语番取日语轨、韩剧取韩语轨。对一个沉浸学习 app，
/// 这几乎总是用户想要的那一条，而此前的默认是「不限」——实际效果是拿到搜索结果
/// 里排最前的那条，语言随缘。
///
/// ## 两条铁律
///
/// **① 不猜。** 语言无法确定时返回 null，调用方保持原样（= 旧行为）。理由与
/// `content_font_chain.dart` 的「语言未知必须返回空链」同构：猜错比不猜更糟，
/// 而这里猜错的代价是给用户装上一条他看不懂的字幕。**尤其不许硬编码日语**——
/// 本 app 没有全局学习语言这回事。
///
/// **② 本函数只管排序。** [rankByPreferredLanguage] 把首选语言的候选排到前面，
/// **不丢弃**其余候选；要不要另加硬过滤由调用方按场景定：用户显式指定的语言由
/// `VideoSubtitleSearchRequest.languages` 在搜索时过滤；刮削后的**无人值守**补字幕
/// （`video_subtitle_backfill.dart`）把解析出的语言当硬条件——没人在场确认，悄悄
/// 装上一条用户没要的语言比不装更糟（BUG-3069）。
///
/// ## 语言从哪来
///
/// 内容那一半**直接复用** `resolveContentLanguage`——全仓内容语言的唯一入口
/// （资源手动指定 > 内容自带元数据 > 全局默认）。这里不另造一条链：字体链和字幕
/// 语言链要是各写一遍「先看这个再看那个」，早晚出现「同一个视频，字体按日文渲染、
/// 字幕却下了中文」。
library;

import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi_engine/models/content_language.dart';

/// BCP-47 / ISO 639 语言标签 → 字幕域比较用的基础语言码（小写两字母为主）。
///
/// 认不出返回 null。输入来自五花八门的上游（TMDB `original_language`、mkv 音轨
/// tag、`VideoBooks.language`、provider 报的字幕语言），不能假设规范化过。
///
/// 与 `detectSubtitleLanguage`（从**文件名**猜）刻意分开：那个的输入是文件名里的
/// 脏 token（`chs` / `简体` / `ja[cc]`），这个的输入是**声明过的语言标签**。两者
/// 产出同一套码，所以结果可以直接比。
String? normalizeSubtitleLanguageCode(String? tag) {
  final String normalized = (tag ?? '').trim().toLowerCase().replaceAll(
    '_',
    '-',
  );
  if (normalized.isEmpty) return null;
  // 只取主标签开头的字母：provider 偶尔报 `ja[cc]` 这类带修饰的标签，整段当码
  // 就永远对不上 `ja`。
  final String base =
      RegExp('^[a-z]+').firstMatch(normalized.split('-').first)?.group(0) ?? '';
  // `und` 是 ISO 639-2 的「未确定」（sidecar 落盘兜底也写它），即认不出。
  if (base.isEmpty || base == 'und') return null;
  // ISO 639-2/T、639-2/B 与常见俗写 → 639-1。只列本 app 真会遇到的，
  // 不搬一整张 ISO 表进来：认不出就返回主标签本身，比错映射安全。
  const Map<String, String> aliases = <String, String>{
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
  };
  final String? alias = aliases[base];
  if (alias != null) return alias;
  // 两字母主标签直接用；三字母且不在别名表里也原样返回（比丢弃信息强）。
  return base;
}

/// 字幕语言码 → 母语写法显示名；表外回退原码大写。
///
/// 母语写法与界面语言无关（找「Español」的人认得这个词），故不走 i18n。先按
/// [normalizeSubtitleLanguageCode] 取主码查表（`jpn` → 日本語），**地区子码原样括注**
/// （`zh-tw` → `中文 (TW)`、`pt-br` → `Português (BR)`）：OpenSubtitles 报的就是带地区
/// 的码，同一集的简体 / 繁体两版要是都叫「中文」，用户就没法挑了。
String subtitleLanguageNativeName(String code) {
  final String trimmed = code.trim().replaceAll('_', '-');
  final String? base = normalizeSubtitleLanguageCode(trimmed);
  final String? name = _kSubtitleLanguageNativeNames[base];
  if (name == null) return trimmed.toUpperCase();
  final int dash = trimmed.indexOf('-');
  final String region = dash < 0 ? '' : trimmed.substring(dash + 1);
  return region.isEmpty ? name : '$name (${region.toUpperCase()})';
}

const Map<String, String> _kSubtitleLanguageNativeNames = <String, String>{
  'ja': '日本語',
  'zh': '中文',
  'en': 'English',
  'ko': '한국어',
  'es': 'Español',
  'pt': 'Português',
  'fr': 'Français',
  'de': 'Deutsch',
  'it': 'Italiano',
  'ru': 'Русский',
  'ar': 'العربية',
  'hi': 'हिन्दी',
  'th': 'ไทย',
  'vi': 'Tiếng Việt',
  'id': 'Bahasa Indonesia',
  'ms': 'Bahasa Melayu',
  'tr': 'Türkçe',
  'nl': 'Nederlands',
  'pl': 'Polski',
  'uk': 'Українська',
  'sv': 'Svenska',
};

/// 解析自动下字幕的**首选语言**；无法确定返回 null（= 不表态，保持旧行为）。
///
/// 优先级（高到低）：
/// 1. [explicitSubtitlePreference]——用户在设置/对话框里**显式**选的字幕语言。
///    他直接就这件事表过态，压过一切推断。
/// 2. 视频的内容语言，走 [resolveContentLanguage]：
///    [videoContentLanguage]（`VideoBooks.language`，用户对本视频手动指定）
///    > [contentMetadataLanguage]（刮削的 `originalLanguage` / 音轨 tag）
///    > [globalDefaultContentLanguage]（设置·外观·排版里的默认内容语言）。
/// 3. 都没有 → null。
String? resolveSubtitleDownloadLanguage({
  String? explicitSubtitlePreference,
  String? videoContentLanguage,
  String? contentMetadataLanguage,
  String? globalDefaultContentLanguage,
}) {
  final String explicit = explicitSubtitlePreference?.trim() ?? '';
  if (explicit.isNotEmpty) return normalizeSubtitleLanguageCode(explicit);
  return normalizeSubtitleLanguageCode(
    resolveContentLanguage(
      explicit: videoContentLanguage,
      metadata: contentMetadataLanguage,
      globalDefault: globalDefaultContentLanguage,
    ),
  );
}

/// 把候选按「[preferred] 语言在前」**稳定**重排；[preferred] 为 null 时原样返回。
///
/// 稳定排序是必需的，不是讲究：候选进来时已经按 provider 优先级 + 下载量排好
/// （`deduplicateVideoSubtitles`），语言只是再加一层**外层**键。不稳定的排序会把
/// 同语言内部那层已有顺序打乱，于是「同一个视频重跑两次自动匹配拿到不同字幕」。
///
/// [languageOf] 返回候选自报的语言（可为空/未知）；内部按
/// [normalizeSubtitleLanguageCode] 归一后比较，所以 `ja-JP` 与 `jpn` 都能对上 `ja`。
List<T> rankByPreferredLanguage<T>(
  List<T> items,
  String? preferred,
  String? Function(T item) languageOf,
) {
  final String? want = normalizeSubtitleLanguageCode(preferred);
  if (want == null || items.length < 2) return items;
  final List<T> matching = <T>[];
  final List<T> others = <T>[];
  for (final T item in items) {
    if (normalizeSubtitleLanguageCode(languageOf(item)) == want) {
      matching.add(item);
    } else {
      others.add(item);
    }
  }
  if (matching.isEmpty) return items;
  return <T>[...matching, ...others];
}

// ───────────── 主 / 副字幕轨的默认语言偏好（反馈 Fz9HXThdSW） ─────────────
//
// 参考 PotPlayer「首选语言 / 次字幕语言」：用户填一串条目（逗号 / 分号 / 空白分隔），
// 按顺序找**第一条能命中的**字幕轨。一个条目可用 `&` 连接多个须同时满足的部分，如
// `forced&english`。每个部分：是语言写法（`en` / `eng` / `english` / `日本語` / `chs`）
// 时与轨语言码或标签里任一词同语言即命中；否则长度 ≥ 3 的部分按不区分大小写子串
// 匹配轨标签（内封轨标签含语言与标题；外挂是文件名）。与上面「下载哪种语言」是两件
// 事：那条管搜索排序，这条管已有轨里挑哪条播。

/// 把用户填的偏好串拆成条目（保持顺序、去空、小写）。
List<String> parseSubtitleLanguagePreferences(String? raw) {
  if (raw == null) return const <String>[];
  return raw
      .split(RegExp(r'[,;，；、\s]+'))
      .map((String s) => s.trim().toLowerCase())
      .where((String s) => s.isNotEmpty)
      .toList(growable: false);
}

/// 偏好条目 / 轨标签里出现的**语言全名与母语写法**（代码形式交给
/// [normalizeSubtitleLanguageCode] 的别名表，不另抄一份）。
const Map<String, String> _trackLanguageNames = <String, String>{
  'japanese': 'ja', '日本語': 'ja', '日语': 'ja', '日文': 'ja', //
  'english': 'en', '英语': 'en', '英文': 'en', '英語': 'en', //
  'chinese': 'zh', '中文': 'zh', '简体': 'zh', '簡体': 'zh', '繁體': 'zh',
  '繁体': 'zh', '简中': 'zh', '繁中': 'zh', 'sc': 'zh', 'tc': 'zh', //
  'korean': 'ko', '한국어': 'ko', '日語': 'ja', '韩语': 'ko', '韓語': 'ko',
  '韩文': 'ko', '韓文': 'ko', '簡體': 'zh', 'french': 'fr', 'german': 'de',
  'spanish': 'es', 'portuguese': 'pt', 'italian': 'it', 'russian': 'ru',
  'arabic': 'ar', 'thai': 'th', 'vietnamese': 'vi', 'indonesian': 'id',
  'dutch': 'nl', 'turkish': 'tr',
};

/// 偏好条目 / 轨语言 / 标签词 → 两字母语言码；不是语言写法返回 null。只把 2–3 个
/// 字母的代码交给 [normalizeSubtitleLanguageCode]（它对任意单词都会原样返回主标签，
/// `forced` / `full` 这类词不能被当成语言）。
String? trackPreferenceLanguageCode(String? token) {
  final String key = (token ?? '').trim().toLowerCase();
  if (key.isEmpty) return null;
  final String? named = _trackLanguageNames[key];
  if (named != null) return named;
  final String head = key.split(RegExp(r'[-_]')).first;
  if (!RegExp(r'^[a-z]{2,3}$').hasMatch(head)) return null;
  final String? code = normalizeSubtitleLanguageCode(head);
  return code != null && code.length == 2 ? code : null;
}

Iterable<String> _labelWords(String label) => label
    .toLowerCase()
    .split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))
    .where((String w) => w.isNotEmpty);

/// 字幕组把几种语言连写成一个词时用的单字简称（`简日双语` / `中英字幕` / `繁日`）。
const Map<String, String> _languageInitials = <String, String>{
  '日': 'ja', '中': 'zh', '简': 'zh', '簡': 'zh', '繁': 'zh', '英': 'en', //
  '韩': 'ko', '韓': 'ko',
};

/// 整个词就是「两个以上语言简称 + 可选的字幕说明字」。要求整词匹配、至少两个简称：
/// 单个「日」「中」太常见（日期、「中字」以外的词），不能当语言认。
final RegExp _languageInitialsWord = RegExp(
  r'^([日中简簡繁英韩韓]{2,})(?:双语|雙語|双字|雙字|字幕|对照|對照|内嵌|內嵌|内封|內封|特效|字)*$',
);

final RegExp _nonAscii = RegExp(r'[^\x00-\x7f]');

/// 轨标题 / 标签里出现的**全部**语言（两字母码，按出现先后）；一个都认不出是空集。
///
/// 双语字幕的标题会写两种语言（`简日双语`、`CHS&JPN`、`日语字幕（繁体）`），只取第一种
/// 会把另一种读者能用的字幕判成「别的语言」。
Set<String> subtitleLabelLanguageCodes(String? label) {
  final Set<String> codes = <String>{};
  for (final String word in _labelWords(label ?? '')) {
    final String? whole = trackPreferenceLanguageCode(word);
    if (whole != null) {
      codes.add(whole);
      continue;
    }
    final String? initials = _languageInitialsWord.firstMatch(word)?.group(1);
    if (initials != null) {
      for (final int rune in initials.runes) {
        codes.add(_languageInitials[String.fromCharCode(rune)]!);
      }
      continue;
    }
    // 中日韩文字不用空格分词：`日语字幕` 是一个词，按语言名包含认，先后按出现位置。
    final List<({int at, String code})> named = <({int at, String code})>[
      for (final MapEntry<String, String> name in _trackLanguageNames.entries)
        if (_nonAscii.hasMatch(name.key) && word.contains(name.key))
          (at: word.indexOf(name.key), code: name.value),
    ]..sort((a, b) => a.at.compareTo(b.at));
    codes.addAll(<String>[for (final n in named) n.code]);
  }
  return codes;
}

bool _partMatches(SubtitleSource source, String part) {
  final String label = source.label.toLowerCase();
  final String? want = trackPreferenceLanguageCode(part);
  if (want != null) {
    if (trackPreferenceLanguageCode(source.language) == want) return true;
    if (subtitleLabelLanguageCodes(label).contains(want)) return true;
  }
  return part.length >= 3 && label.contains(part);
}

/// [source] 是否命中单个偏好条目（`&` 连接的部分须全部命中）。
bool subtitleSourceMatchesPreference(SubtitleSource source, String entry) {
  final List<String> parts = entry
      .split('&')
      .map((String s) => s.trim().toLowerCase())
      .where((String s) => s.isNotEmpty)
      .toList();
  if (parts.isEmpty) return false;
  return parts.every((String part) => _partMatches(source, part));
}

/// 按 [preferences] 顺序挑第一条命中的源：对每个条目依次扫 [sources]（保持原轨序），
/// 首个命中即返回。[accept] 过滤不可用的源（如只要能转文本的内封轨、排除主字幕那条）。
/// 偏好为空或全不命中返回 null，由调用方回退旧的默认选择。
SubtitleSource? pickSubtitleSourceByPreference(
  Iterable<SubtitleSource> sources,
  List<String> preferences, {
  bool Function(SubtitleSource source)? accept,
}) {
  if (preferences.isEmpty) return null;
  final List<SubtitleSource> candidates = <SubtitleSource>[
    for (final SubtitleSource s in sources)
      if (accept == null || accept(s)) s,
  ];
  for (final String entry in preferences) {
    for (final SubtitleSource s in candidates) {
      if (subtitleSourceMatchesPreference(s, entry)) return s;
    }
  }
  return null;
}

/// 能转成文本 cue 的内封轨（图形轨 PGS / VobSub 等排除）。
bool isTextEmbeddedSubtitleSource(SubtitleSource source) =>
    source.isEmbedded && subtitleFormatForCodec(source.codec ?? '') != null;
