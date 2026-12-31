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

import 'package:fushi_engine/media/video/subtitle/subtitle_filename_language.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi_engine/models/content_language.dart';

export 'package:fushi_engine/media/video/subtitle/subtitle_filename_language.dart'
    show
        SubtitleFilenameLanguage,
        detectSubtitleFilenameLanguage,
        isSubtitleFilenameModifierToken,
        isValidHindiBcp47Subtags,
        kKnownSubtitleLanguageCodes,
        kSubtitleLanguageAliases,
        kSubtitleLanguageFullNames,
        kSubtitleLanguageNameMap,
        knownSubtitleLanguageCode,
        normalizeSubtitleLanguageCode,
        parseSubtitleLanguageToken,
        subtitleLabelLanguageCodes,
        subtitleLabelTokens,
        trackPreferenceLanguageCode;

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

bool _partMatches(SubtitleSource source, String part) {
  final String? want = trackPreferenceLanguageCode(part);
  if (want != null &&
      subtitleLabelMatchesLanguage(
        source.label,
        want,
        sourceLanguage: source.language,
      )) {
    return true;
  }
  return part.length >= 3 &&
      _labelOutsideOtherLanguageNames(source.label, want).contains(part);
}

/// 子串兜底要查的文字（小写）。[want] 是条目表示的语言时先去掉**别的**语言的全名：
/// 连写的标记（`JapaneseSubs` / `CHSJPN`）仍命中，而 `hin` 不会命中 `Chinese`、`ind`
/// 不会命中 `Hindi`。
String _labelOutsideOtherLanguageNames(String label, String? want) {
  String text = label.toLowerCase();
  if (want == null) return text;
  for (final MapEntry<String, String> name
      in kSubtitleLanguageFullNames.entries) {
    if (name.value != want) text = text.replaceAll(name.key, ' ');
  }
  return text;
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
