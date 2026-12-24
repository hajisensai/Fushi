import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:fushi_engine/media/video/scraper/title_normalizer.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_archive.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_language_preference.dart';
import 'package:fushi_engine/media/video/video_filename_parser.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/foundation/engine_log.dart';

/// Jimaku 条目标记位。
///
/// API 层把服务端内部的 u32 bitfield 展开成 JSON 对象再返回（服务端 `models.rs` 注释
/// 原文：*At the API level, we expand the flags to a dict*），故此处按对象解析；字段缺失
/// 一律按 `false`（与服务端 `#[serde(default)]` 同语义）。
class JimakuEntryFlags {
  const JimakuEntryFlags({
    this.anime = false,
    this.unverified = false,
    this.external = false,
    this.movie = false,
    this.adult = false,
  });

  /// 该条目属于动画。
  final bool anime;

  /// 尚未经编辑审核。
  final bool unverified;

  /// 条目来自外部来源（如 kitsunekko/jpsubbers 镜像）。
  final bool external;

  /// 该条目是电影（而非剧集）。
  final bool movie;

  /// 面向成人受众。
  final bool adult;

  /// 是否为真人条目：`anime` 位取反。UI 用它给条目打「真人」标。
  bool get isLiveAction => !anime;
}

/// 解析 Jimaku entry 的 `flags` 字段；非对象（或缺失）返回全 false 的默认值。
///
/// 只认对象形态：API 只会返回对象，站点页面里内嵌的 u32 bitfield 不是本客户端的输入，
/// 不为不存在的情况写解析分支。
JimakuEntryFlags parseJimakuEntryFlags(Object? raw) {
  if (raw is! Map) return const JimakuEntryFlags();
  bool read(String key) => raw[key] == true;
  return JimakuEntryFlags(
    anime: read('anime'),
    unverified: read('unverified'),
    external: read('external'),
    movie: read('movie'),
    adult: read('adult'),
  );
}

/// 按 Jimaku 的 TMDB ID 编码拼串：`tv:<id>` / `movie:<id>`。
///
/// 编码来自服务端 schema 的 `pattern = (tv|movie):(\d+)`；Fushi 侧的 TMDB 元数据
/// （`TmdbVideoMetadataProvider`）只给出裸数字 id + 媒体种类，需经此函数转换。
/// TMDB 的电影与剧集是两个独立号段，种类必须一起编码，否则会张冠李戴。
String jimakuTmdbId({required bool movie, required int tmdbId}) =>
    '${movie ? 'movie' : 'tv'}:$tmdbId';

/// 一次字幕搜索最多对几个 Jimaku 条目列文件。
///
/// Jimaku 的 API 配额是每个 key **25 次请求**一个窗口（响应头 `x-ratelimit-limit: 25`，
/// 2026-10-23 实测）。泛化的回退词（系列名「Doraemon」）一次能搜出 62 个条目，每条再
/// 列 1~2 次文件，第一个 429 就让整次搜索作废、什么都拿不到。真正对的条目只会是与作品
/// 标题最像的那几个，所以先按标题排序再截断，而不是每条都问一遍。
const int kJimakuMaxEntriesPerSearch = 3;

/// 剧场版标题常带的发行前缀（TMDB 日文标题「映画ドラえもん …」）。Jimaku 的条目名
/// 不带它，服务端模糊搜索带着前缀就零命中。
const List<String> _jimakuTitlePrefixes = <String>['劇場版', '映画'];

/// 把一组检索词展开成「原词 + 去掉剧场版前缀的变体」，保持原顺序、去重。纯函数。
///
/// 变体紧跟在原词后面：原词命中时一次请求都不多打。
List<String> jimakuQueryVariants(Iterable<String> titles) {
  final Set<String> out = <String>{};
  for (final String raw in titles) {
    final String title = raw.trim();
    if (title.isEmpty) continue;
    out.add(title);
    for (final String prefix in _jimakuTitlePrefixes) {
      if (!title.startsWith(prefix)) continue;
      final String stripped = title
          .substring(prefix.length)
          .replaceFirst(RegExp(r'^[\s:：・\-]+'), '')
          .trim();
      if (stripped.isNotEmpty) out.add(stripped);
    }
  }
  return out.toList();
}

/// 从搜索结果里挑出与 [titles] 最像的至多 [limit] 个条目（见
/// [kJimakuMaxEntriesPerSearch]）。条目数不超过 [limit] 时原样返回，不改顺序。
///
/// 分数 = 条目各名字（name / japanese_name / english_name）与各检索词相似度的最大值，
/// 同分保持服务端顺序。只用一次 FFI 矩阵调用打完全部分数。
List<JimakuEntry> pickJimakuEntriesForTitles(
  List<JimakuEntry> entries,
  Iterable<String> titles, {
  int limit = kJimakuMaxEntriesPerSearch,
}) {
  if (entries.length <= limit) return entries;
  final List<String> queries = TitleNormalizer.normalizeAll(<String>[
    for (final String title in titles)
      if (title.trim().isNotEmpty) title,
  ]).where((String q) => q.isNotEmpty).toList();
  if (queries.isEmpty) return entries.take(limit).toList();
  final List<int> owner = <int>[];
  final List<String> names = <String>[];
  for (int i = 0; i < entries.length; i++) {
    final JimakuEntry entry = entries[i];
    for (final String? name in <String?>[
      entry.name,
      entry.japaneseName,
      entry.englishName,
    ]) {
      if (name == null || name.trim().isEmpty) continue;
      owner.add(i);
      names.add(name);
    }
  }
  final List<String> normalizedNames = TitleNormalizer.normalizeAll(names);
  final Float64List matrix = TitleNormalizer.similarityNormalizedMatrix(
    queries,
    normalizedNames,
  );
  final List<double> best = List<double>.filled(entries.length, 0);
  for (int q = 0; q < queries.length; q++) {
    for (int c = 0; c < normalizedNames.length; c++) {
      final double score = matrix[q * normalizedNames.length + c];
      if (score > best[owner[c]]) best[owner[c]] = score;
    }
  }
  final List<int> order = List<int>.generate(entries.length, (int i) => i)
    ..sort((int a, int b) {
      final int byScore = best[b].compareTo(best[a]);
      return byScore != 0 ? byScore : a.compareTo(b);
    });
  return <JimakuEntry>[for (final int i in order.take(limit)) entries[i]];
}

/// Jimaku（jimaku.cc）字幕条目：一个番剧/作品。
class JimakuEntry {
  const JimakuEntry({
    required this.id,
    required this.name,
    this.anilistId,
    this.tmdbId,
    this.japaneseName,
    this.englishName,
    this.flags = const JimakuEntryFlags(),
  });

  final int id;
  final String name;
  final int? anilistId;

  /// `tv:<id>` / `movie:<id>` 形态的 TMDB ID；动画条目通常为 null（BUG-1849）。
  final String? tmdbId;

  /// 日文（含汉字假名）名。真人剧的用户输入常是日文原名，服务端模糊搜索也会匹配此字段。
  final String? japaneseName;

  /// 英文名（`english_name`）。只用于本地给条目按标题相关度排序。
  final String? englishName;

  final JimakuEntryFlags flags;
}

/// Jimaku 条目下的一个字幕文件。
class JimakuFile {
  const JimakuFile({
    required this.name,
    required this.url,
    this.size,
    this.lastModifiedMs,
  });

  final String name;
  final String url;
  final int? size;

  /// API `last_modified`（ISO-8601）解析成的 epoch 毫秒；缺失/不可解析为
  /// null。版本选择器的「N 天前」与最新文件判定用。
  final int? lastModifiedMs;

  /// 文件扩展名（小写，不含点）；用于选解析器（srt/ass/vtt）。
  String get extension {
    final int dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  }

  /// 是否可解析成 cue 的文本字幕（srt/ass/ssa/vtt）。
  bool get isTextSubtitle =>
      const <String>{'srt', 'ass', 'ssa', 'vtt'}.contains(extension);

  /// 整季压缩包（zip / rar / 7z）的格式；不是压缩包为 null。Jimaku 上大量老番只有
  /// 整季包，过去被 [isTextSubtitle] 一刀滤掉，搜索结果就是「找不到字幕」。
  SubtitleArchiveFormat? get archiveFormat =>
      subtitleArchiveFormatForName(name);

  /// 从文件名启发式解析出的集号（`第01話`/`E01`/`- 12`/`S01E02` 等）；认不出为 null。
  /// 用于把「集数乱序」的候选按集号升序排列（见 [sortJimakuFilesByEpisode]）。
  int? get episode => parseSubtitleEpisode(name);
}

/// 一个 Jimaku 条目下可供 UI 预览的文本字幕清单。
///
/// 合集批量下载弹窗在用户真正点「下载全部」前先列一次条目文件，用这份清单回答两个
/// 关键问题：这个来源到底有什么字幕、合集里的哪几集能精确匹配。只统计 Fushi 能解析
/// 的文本字幕；压缩包/图片字幕不会被误报成「可用」。
class JimakuFileInventory {
  JimakuFileInventory._(this.files)
    : episodes = <int>{
        for (final JimakuFile file in files)
          if (file.episode != null) file.episode!,
      },
      languages = <String>{
        for (final JimakuFile file in files)
          if (detectSubtitleLanguage(file.name) != null)
            detectSubtitleLanguage(file.name)!,
      },
      unlabeledCount = files
          .where((JimakuFile file) => file.episode == null)
          .length;

  factory JimakuFileInventory.fromFiles(Iterable<JimakuFile> files) {
    return JimakuFileInventory._(
      files
          .where((JimakuFile file) => file.isTextSubtitle)
          .toList(growable: false),
    );
  }

  final List<JimakuFile> files;
  final Set<int> episodes;
  final Set<String> languages;
  final int unlabeledCount;

  List<JimakuFile> filesForEpisode(int episode) => files
      .where((JimakuFile file) => file.episode == episode)
      .toList(growable: false);
}

/// 从字幕文件名启发式解析集号。复用 [parseVideoFilename] 的集号识别规则（`SxxEyy` /
/// CJK `第N話` / `EP/E` / `- N` / 结尾裸数字），但先剥掉字幕扩展名（srt/ass/ssa/vtt）
/// 与可选的语言子标签（`.ja` / `.zh-cn` 等），使 `Show - 12.ja.srt` 这类文件名也能
/// 命中结尾集号（否则 `.srt` 后缀会让「结尾裸数字」规则失配）。纯函数，便于单测。
int? parseSubtitleEpisode(String fileName) {
  String stem = fileName;
  // ① 剥字幕扩展名。
  final int dot = stem.lastIndexOf('.');
  if (dot > 0) {
    final String ext = stem.substring(dot + 1).toLowerCase();
    if (const <String>{'srt', 'ass', 'ssa', 'vtt'}.contains(ext)) {
      stem = stem.substring(0, dot);
    }
  }
  // ② 剥可选的语言子标签（如 `name.ja` / `name.zh-cn`），否则它会被当成系列名尾巴。
  final int dot2 = stem.lastIndexOf('.');
  if (dot2 > 0) {
    final String tail = stem.substring(dot2 + 1);
    if (_languageFromToken(tail) != null) {
      stem = stem.substring(0, dot2);
    }
  }
  return parseVideoFilename(stem).episode;
}

/// 一个 entry 对象 → [JimakuEntry]；没有整数 id 为 null。列表响应与单条目响应
/// （[parseJimakuEntry]）共用这一份字段口径。
JimakuEntry? _jimakuEntryFromJson(Map<dynamic, dynamic> e) {
  final dynamic id = e['id'];
  if (id is! int) return null;
  final String primaryName = (e['name'] as String?)?.trim() ?? '';
  final String englishName = (e['english_name'] as String?)?.trim() ?? '';
  final String japaneseName = (e['japanese_name'] as String?)?.trim() ?? '';
  final String tmdbId = (e['tmdb_id'] as String?)?.trim() ?? '';
  return JimakuEntry(
    id: id,
    name: primaryName.isNotEmpty
        ? primaryName
        : englishName.isNotEmpty
        ? englishName
        : japaneseName.isNotEmpty
        ? japaneseName
        : '#$id',
    anilistId: e['anilist_id'] as int?,
    tmdbId: tmdbId.isEmpty ? null : tmdbId,
    japaneseName: japaneseName.isEmpty ? null : japaneseName,
    englishName: englishName.isEmpty ? null : englishName,
    flags: parseJimakuEntryFlags(e['flags']),
  );
}

/// 解析 `/entries/<id>` 的单条目响应（JSON 对象）。形态不对抛
/// [JimakuRequestException]（只给 [JimakuClient.getEntry] 的严格路径用）。
JimakuEntry parseJimakuEntry(String body) {
  final Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    throw const JimakuRequestException('invalid entry response');
  }
  final JimakuEntry? entry = json is Map ? _jimakuEntryFromJson(json) : null;
  if (entry == null) {
    throw const JimakuRequestException('invalid entry response');
  }
  return entry;
}

/// 解析 Jimaku entries 响应（JSON 数组）为 [JimakuEntry] 列表。
/// 默认保留历史 fail-open 语义；provider 聚合层用 [strict] 区分「合法空数组」
/// 与损坏响应。
List<JimakuEntry> parseJimakuEntries(String body, {bool strict = false}) {
  try {
    final dynamic json = jsonDecode(body);
    if (json is! List) {
      throw const FormatException('Jimaku entries response is not an array');
    }
    final List<JimakuEntry> out = <JimakuEntry>[];
    for (int index = 0; index < json.length; index++) {
      final dynamic e = json[index];
      if (e is! Map) {
        if (strict) {
          throw FormatException(
            'Jimaku entry at index $index is not an object',
          );
        }
        continue;
      }
      final JimakuEntry? entry = _jimakuEntryFromJson(e);
      if (entry == null) {
        if (strict) {
          throw FormatException(
            'Jimaku entry at index $index has no integer id',
          );
        }
        continue;
      }
      out.add(entry);
    }
    return out;
  } catch (e, stack) {
    // fail-open：解析失败返回空列表（同旧行为），补 diagnostic 便于排障。
    engineLog.logDiagnostic('JimakuClient.parseJimakuEntries', e);
    if (strict) {
      Error.throwWithStackTrace(
        const JimakuRequestException('invalid search response'),
        stack,
      );
    }
    return const <JimakuEntry>[];
  }
}

/// 从字幕文件名识别语言代码（客户端启发式，Jimaku 无服务端语言过滤）。纯函数。
///
/// 识别两类信号，认不出一律返回 `null`（= 未知语言，绝不猜错、绝不藏候选）：
/// 1. `*.<lang>.<ext>` 倒数第二段的语言后缀（asbplayer 同款），如 `ep01.ja.srt`；
/// 2. 文件名里明确的语言标记，如 `[CHS]` / `简体` / `日本語` / `[JP]`。
///
/// 归一到大类语言代码：`ja` / `zh` / `en` / `ko` / `hi`。其它/认不出 → `null`。
String? detectSubtitleLanguage(String fileName) {
  final String lower = fileName.toLowerCase();

  // ① 倒数第二段后缀（`name.<lang>.<ext>`）。
  final List<String> parts = fileName.split('.');
  if (parts.length >= 3) {
    final String penultimate = parts[parts.length - 2];
    final String? byTag = _languageFromToken(penultimate);
    if (byTag != null) {
      // `*.en.hi.srt` / `*.fr.hi.srt` / `*.en.forced.hi.srt` / `Show [en].hi.srt` 里的 `.hi`
      // 是 Hearing Impaired（听障）修饰，不是印地语：若前面（点分段跳过修饰词，或方/圆括号）
      // 已经标了别的语言，以前面的语言为准（Jimaku 白名单外返回 null）。
      if (byTag == 'hi' && _stripBracketSuffix(penultimate) == 'hi') {
        final String? preceding = _precedingNonHindiLanguage(parts);
        if (preceding != null) {
          return _languageFromToken(preceding);
        }
      }
      return byTag;
    }
  }

  // ② 文件名里的显式语言标记（保守：只认明确标记）。
  const Map<String, String> markers = <String, String>{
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
    'हिन्दी': 'hi',
    'हिंदी': 'hi',
    '印地语': 'hi',
  };
  for (final MapEntry<String, String> e in markers.entries) {
    if (fileName.contains(e.key)) return e.value;
  }
  // 方括号 / 圆括号语言标记，如 [JP] / [CHS] / (ENG) / [Hindi] / [HIN]。
  // 括号里的裸 `[HI]` / `(HI)` 与 `[HI-CC]` 在外语字幕里常指 Hearing Impaired，不按印地语判。
  for (final RegExpMatch m in RegExp(
    r'[\[\(]([a-z\-]{2,5})[\]\)]',
  ).allMatches(lower)) {
    final String group = m.group(1)!;
    if (group == 'hi') continue;
    final String? byBracket = _languageFromToken(group);
    if (byBracket != null) return byBracket;
  }
  return null;
}

/// 当倒数第二段是裸 `.hi` 时，检查它前面的点分段（跳过 `forced`/`sdh`/`cc` 等修饰段）
/// 或括号标记是否已声明其它语言（如 `Show.fr.hi.srt`、`Show.en.forced.hi.srt`、`Show [en].hi.srt`）。
/// 只查倒数第二段之前的片段，避免把 `hi[cc]` 自身括号或 `TV`/`BD` 等非语言缩写当成前置语言。
/// 返回声明的非印地语代码（可能不在 Jimaku 粗码表里，如 `'fr'`）；未发现返回 null。
String? _precedingNonHindiLanguage(List<String> parts) {
  for (int idx = parts.length - 3; idx >= 0; idx--) {
    final String seg = _stripBracketSuffix(parts[idx]);
    if (seg.isEmpty) continue;
    if (isSubtitleFilenameModifierToken(seg)) continue;
    final String? lang =
        _languageFromToken(seg) ?? knownSubtitleLanguageCode(seg);
    if (lang != null && lang != 'hi') return lang;
    break;
  }
  final String prefixLower = parts
      .sublist(0, parts.length - 2)
      .join('.')
      .toLowerCase();
  for (final RegExpMatch m in RegExp(
    r'[\[\(]([a-z\-]{2,5})[\]\)]',
  ).allMatches(prefixLower)) {
    final String group = m.group(1)!;
    if (group == 'hi') continue;
    final String? lang =
        _languageFromToken(group) ?? knownSubtitleLanguageCode(group);
    if (lang != null && lang != 'hi') return lang;
  }
  return null;
}

/// 可选的 Jimaku 字幕语言代码（UI 选择器与设置项共用的单一真相源，顺序即展示顺序）。
const List<String> kJimakuLanguageCodes = <String>['ja', 'zh', 'en', 'ko'];

/// 语言代码 → 显示名（chip / 设置项文案）。白名单外回退原代码大写。纯函数。
///
/// 各语言用其母语写法（`日本語` / `中文` / `English` / `한국어`），与 app 界面语言无关，
/// 故不走 i18n；放在数据层供 UI 层（字幕对话框 / 下载对话框 / 设置页）共用。
String jimakuLanguageLabel(String code) {
  switch (code) {
    case 'ja':
      return '日本語';
    case 'zh':
      return '中文';
    case 'en':
      return 'English';
    case 'ko':
      return '한국어';
    default:
      // Jimaku 本身只有这四种，但同一个标签也用在 OpenSubtitles 的结果与偏好上。
      return subtitleLanguageNativeName(code);
  }
}

/// 语言排序权重：优先语言（[preferred]，用户按系列记忆的语言）→ ja → zh → en → ko →
/// 其它/认不出。数字越小越靠前。纯函数（供对话框排序与合集批量挑最佳字幕共用）。
int jimakuLanguageRank(String? language, {String? preferred}) {
  if (preferred != null && language == preferred) return -1;
  switch (language) {
    case 'ja':
      return 0;
    case 'zh':
      return 1;
    case 'en':
      return 2;
    case 'ko':
      return 3;
    default:
      return 4; // 其它语言 / 认不出
  }
}

String _stripBracketSuffix(String rawToken) =>
    rawToken.trim().toLowerCase().replaceAll(RegExp(r'\[[^\]]*\]$'), '').trim();

/// 把单个语言 token（如 `ja`/`chs`/`zh-cn`/`ja[cc]`/`hi`/`hin`/`hindi`）归一到大类代码；
/// 认不出返回 `null`。
String? _languageFromToken(String rawToken) {
  // 尾部方括号修饰（Netflix 抽轨常见的 `ja[cc]` / `en[sdh]`）不是语言的一部分，
  // 剥掉再查表——否则整批 Netflix CC 日语字幕会被判成「语言未知」，既排不进
  // ja 优先，也筛不到「日本語」。
  final String token = _stripBracketSuffix(rawToken);
  if (token.isEmpty) return null;
  const Map<String, String> table = <String, String>{
    'ja': 'ja',
    'jpn': 'ja',
    'jp': 'ja',
    'zh': 'zh',
    'zho': 'zh',
    'chi': 'zh',
    'chs': 'zh',
    'cht': 'zh',
    'sc': 'zh',
    'tc': 'zh',
    'en': 'en',
    'eng': 'en',
    'ko': 'ko',
    'kor': 'ko',
    'hi': 'hi',
    'hin': 'hi',
    'hindi': 'hi',
  };
  // 先整 token 命中（保留 chs/cht 这种连体码），再退到连字符前的主标签
  // （zh-cn → zh，hi-in → hi）；但 `hi-cc` / `hi-sdh` / `hi-forced` 是听障修饰组合，
  // 不当印地语。
  final String? whole = table[token];
  if (whole != null) return whole;
  final List<String> subtags = token.split('-');
  if (subtags.first == 'hi' &&
      subtags.length >= 2 &&
      isSubtitleFilenameModifierToken(subtags[1])) {
    return null;
  }
  return table[subtags.first];
}

/// 解析 Jimaku files 响应（JSON 数组）为 [JimakuFile] 列表。
///
/// 默认沿用历史 fail-open 语义；库存预检查传 [strict] 时，非法 JSON、非数组顶层或
/// 缺少必需 name/url 的元素都属于响应结构失败，必须抛出
/// [JimakuRequestException]，不能与合法空数组混成同一个「零字幕」状态。
List<JimakuFile> parseJimakuFiles(String body, {bool strict = false}) {
  try {
    final dynamic json = jsonDecode(body);
    if (json is! List) {
      throw const FormatException('Jimaku files response is not a JSON array');
    }
    final List<JimakuFile> out = <JimakuFile>[];
    for (int index = 0; index < json.length; index++) {
      final dynamic f = json[index];
      if (f is! Map) {
        if (strict) {
          throw FormatException('Jimaku file at index $index is not an object');
        }
        continue;
      }
      final dynamic name = f['name'];
      final dynamic url = f['url'];
      if (name is! String || url is! String) {
        if (strict) {
          throw FormatException(
            'Jimaku file at index $index is missing name or url',
          );
        }
        continue;
      }
      out.add(
        JimakuFile(
          name: name,
          url: url,
          size: f['size'] is int ? f['size'] as int : null,
          lastModifiedMs: parseJimakuTimestampMs(f['last_modified']),
        ),
      );
    }
    return out;
  } catch (e, stack) {
    // fail-open：解析失败返回空列表（同旧行为），补 diagnostic 便于排障。
    engineLog.logDiagnostic('JimakuClient.parseJimakuFiles', e);
    if (strict) {
      Error.throwWithStackTrace(
        const JimakuRequestException('invalid list files response'),
        stack,
      );
    }
    return const <JimakuFile>[];
  }
}

/// 解析 Jimaku 的 `last_modified`（ISO-8601 字符串）为 epoch 毫秒。
/// 非字符串/不可解析 → null（时间只是增强信息，绝不让它挡住文件本身）。
int? parseJimakuTimestampMs(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) return null;
  return DateTime.tryParse(raw.trim())?.toUtc().millisecondsSinceEpoch;
}

/// Jimaku 请求失败。默认客户端路径仍可 fail-open；需要向用户区分「零结果」与「请求
/// 失败」的界面可通过 `throwOnError: true` 保留这个异常。
class JimakuRequestException implements Exception {
  const JimakuRequestException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() {
    final int? status = statusCode;
    return status == null
        ? 'JimakuRequestException: $message'
        : 'JimakuRequestException($status): $message';
  }
}

/// 构造 `/api/entries/<id>/files` 请求 URI。纯函数，便于单测断言 episode 拼参。
///
/// [episode] 非空时附 `episode=<n>`，否则 URI 不带任何 query（= 旧行为）。
Uri buildListFilesUri(String base, int entryId, {int? episode}) {
  final Uri uri = Uri.parse('$base/entries/$entryId/files');
  if (episode == null) return uri;
  return uri.replace(queryParameters: <String, String>{'episode': '$episode'});
}

/// `/entries/search` 的 `anime` 过滤三态。
///
/// Jimaku 服务端把 `anime` 当**硬相等过滤**（不是排序权重），且**缺省 `true`**。
/// 此前本客户端从不拼这个参数，等于每次都在 `anime=true` 的子集里搜——Jimaku 上
/// 数千条真人日剧/电影条目**在任何入口都搜不到**（BUG-1694）。这不是「匹配不准」，
/// 是整类内容的功能缺失，所以修法是把过滤面变成调用方可表达的值，而不是在某一处
/// 补一个 if。
enum JimakuAnimeFilter {
  /// 只搜动画（= 服务端缺省，与本改动前逐字节同一结果集）。
  anime,

  /// 只搜真人（日剧 / 真人电影）。
  liveAction,

  /// 种类未知：先动画、空结果再真人。
  either,

  /// 大概率真人、但不是确证：先真人、空结果再动画。
  ///
  /// 「电影 / 剧集」分类常常只是「没挂动画专库 id」推出来的——TMDB 同样收录动画
  /// 剧场版（只刮了 TMDB 的哆啦A梦剧场版就是这样），只搜真人档会让整类动画条目
  /// 一条都搜不到。真人先试，真人剧命中时请求数与 [liveAction] 一致。
  liveActionFirst;

  /// 本过滤态展开成的 `anime` 参数值序列（按尝试顺序）。
  ///
  /// 动画排在前面不是随手定的：本 app 的主用例是动画，动画命中就不该为一个同名
  /// 真人条目多打一次请求，且结果顺序直接决定 `searchEntries` 返回的首条。
  List<String> get queryValues => switch (this) {
    JimakuAnimeFilter.anime => const <String>['true'],
    JimakuAnimeFilter.liveAction => const <String>['false'],
    JimakuAnimeFilter.either => const <String>['true', 'false'],
    JimakuAnimeFilter.liveActionFirst => const <String>['false', 'true'],
  };
}

/// Jimaku API 客户端（参照 asbplayer 的 Jimaku 集成）。需用户在设置/对话框填 API key。
///
/// 端点：`/api/entries/search`（按 anilist_id 或 query 搜条目）、`/api/entries/<id>/files`
/// （列文件）、文件 `url` 直接下载。鉴权头 `Authorization: <apiKey>`。
class JimakuClient {
  JimakuClient({
    required this.apiKey,
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 20),
  }) : _client = client ?? createAppHttpIoClient();

  final String apiKey;
  final http.Client _client;

  /// 等响应头、等下一块正文各自的上限（与 SubDL / OpenSubtitles 同值）。整份正文不设
  /// 总时限：整季包在慢网上要下很久。
  final Duration requestTimeout;

  static const String _site = 'https://jimaku.cc/';
  static const String _base = 'https://jimaku.cc/api';

  Map<String, String> get _headers => <String, String>{
    'Authorization': apiKey,
    'Accept': 'application/json',
  };

  /// 组 `/entries/search` 的 query 参数。Jimaku 的 `anime` 是**硬相等过滤且服务端默认
  /// true**：不显式带 `anime=false` 永远搜不到真人剧/日剧条目（jimaku.cc 的 dramas 区）。
  /// [anime] 为 null 时不带该参数（= 旧行为，只搜番剧），true/false 显式透传。
  static Map<String, String> buildEntrySearchParams(
    Map<String, String> base, {
    bool? anime,
  }) {
    if (anime == null) return base;
    return <String, String>{...base, 'anime': anime ? 'true' : 'false'};
  }

  /// 按 AniList id 搜 Jimaku 条目。
  ///
  /// [animeFilter] 见 [JimakuAnimeFilter]；缺省 [JimakuAnimeFilter.either]
  /// （动画搜不到再搜真人）。调用方知道种类时显式传，可省掉那次兜底请求。
  Future<List<JimakuEntry>> searchByAnilistId(
    int anilistId, {
    bool throwOnError = false,
    JimakuAnimeFilter animeFilter = JimakuAnimeFilter.either,
  }) async {
    return _searchWithAnimeFilter(
      <String, String>{'anilist_id': '$anilistId'},
      animeFilter,
      throwOnError: throwOnError,
    );
  }

  /// 按 TMDB ID（`tv:<id>` / `movie:<id>`，见 [jimakuTmdbId]）精确搜条目。
  ///
  /// 真人剧的权威关联键：AniList ID 是动画专属键，真人剧此前只剩「按显示名模糊搜」这一条
  /// 路（BUG-1849）。注意 Jimaku 的 `anime` 硬相等过滤**先于** ID 匹配执行，所以种类未知时
  /// 必须靠 [JimakuAnimeFilter.either] 两档都试，只查一边会漏。
  Future<List<JimakuEntry>> searchByTmdbId(
    String tmdbId, {
    bool throwOnError = false,
    JimakuAnimeFilter animeFilter = JimakuAnimeFilter.either,
  }) async {
    final String trimmed = tmdbId.trim();
    if (trimmed.isEmpty) return const <JimakuEntry>[];
    return _searchWithAnimeFilter(
      <String, String>{'tmdb_id': trimmed},
      animeFilter,
      throwOnError: throwOnError,
    );
  }

  /// 按文本搜 Jimaku 条目（AniList 匹配不到时的回退）。
  Future<List<JimakuEntry>> searchByQuery(
    String query, {
    bool throwOnError = false,
    JimakuAnimeFilter animeFilter = JimakuAnimeFilter.either,
  }) async {
    if (query.trim().isEmpty) return const <JimakuEntry>[];
    return _searchWithAnimeFilter(
      <String, String>{'query': query},
      animeFilter,
      throwOnError: throwOnError,
    );
  }

  /// 按 [filter] 把一次逻辑搜索展开成 1~2 次 `/entries/search`。
  ///
  /// 顺序回退而非并发两发：见 [JimakuAnimeFilter.queryValues]。任一档命中即停，
  /// 所以动画用例的请求数与本改动前完全一致（仍是 1 次）。
  Future<List<JimakuEntry>> _searchWithAnimeFilter(
    Map<String, String> params,
    JimakuAnimeFilter filter, {
    required bool throwOnError,
  }) async {
    for (final String value in filter.queryValues) {
      final List<JimakuEntry> found = await _searchEntries(<String, String>{
        ...params,
        'anime': value,
      }, throwOnError: throwOnError);
      if (found.isNotEmpty) return found;
    }
    return const <JimakuEntry>[];
  }

  /// 「先按 AniList id 搜、搜不到再按文本搜」的收敛入口——Jimaku 条目只有被人工挂上
  /// AniList id 时 [searchByAnilistId] 才命中，冷门/非标准来源（如 YouTube 转录番）常
  /// 只有文本条目，故 [anilistId] 空结果必须回退 [queryFallbacks]（依次尝试，首个命中即
  /// 停）。下载对话框与字幕对话框共用此单一真相源，避免某一处漏写回退分支再退化成
  /// 「其实有字幕却报无字幕」。纯委托，便于用 fake [http.Client] 单测。
  Future<List<JimakuEntry>> searchEntries({
    int? anilistId,
    String? tmdbId,
    List<String> queryFallbacks = const <String>[],
    bool throwOnError = false,
    JimakuAnimeFilter animeFilter = JimakuAnimeFilter.either,
  }) async {
    if (anilistId != null) {
      final List<JimakuEntry> byId = await searchByAnilistId(
        anilistId,
        throwOnError: throwOnError,
        animeFilter: animeFilter,
      );
      if (byId.isNotEmpty) return byId;
    }
    // 权威 ID 键先于模糊标题：TMDB 是真人剧唯一的精确关联键（BUG-1849），AniList 在
    // 真人条目上恒空，两者都空才退到显示名。
    if (tmdbId != null && tmdbId.trim().isNotEmpty) {
      final List<JimakuEntry> byTmdb = await searchByTmdbId(
        tmdbId,
        throwOnError: throwOnError,
        animeFilter: animeFilter,
      );
      if (byTmdb.isNotEmpty) return byTmdb;
    }
    for (final String query in queryFallbacks) {
      if (query.trim().isEmpty) continue;
      final List<JimakuEntry> byQuery = await searchByQuery(
        query,
        throwOnError: throwOnError,
        animeFilter: animeFilter,
      );
      if (byQuery.isNotEmpty) return byQuery;
    }
    return const <JimakuEntry>[];
  }

  Future<List<JimakuEntry>> _searchEntries(
    Map<String, String> params, {
    required bool throwOnError,
  }) async {
    try {
      final Uri uri = Uri.parse(
        '$_base/entries/search',
      ).replace(queryParameters: params);
      final http.Response res = await _get(uri);
      if (res.statusCode != 200) {
        if (throwOnError) {
          throw JimakuRequestException(
            'search entries failed',
            statusCode: res.statusCode,
          );
        }
        return const <JimakuEntry>[];
      }
      return parseJimakuEntries(
        utf8.decode(res.bodyBytes, allowMalformed: true),
        strict: throwOnError,
      );
    } catch (e, stack) {
      // fail-open：预期可失败的网络路径，返回空列表（同旧行为），补 diagnostic。
      engineLog.logDiagnostic('JimakuClient.searchEntries', e);
      if (throwOnError) Error.throwWithStackTrace(e, stack);
      return const <JimakuEntry>[];
    }
  }

  /// 按 id 直取一个条目（`/entries/<id>`）：钉选条目（拍板台 `design-b3-n1-jimaku-pin`）
  /// 不再按作品身份 / 标题搜，直接认这个条目。条目不存在（404）返回 null；其余失败与
  /// 损坏响应抛 [JimakuRequestException]（调用方是要区分「没有」与「没问到」的字幕
  /// 阶段，没有 fail-open 形态）。
  Future<JimakuEntry?> getEntry(int entryId) async {
    final http.Response res = await _get(Uri.parse('$_base/entries/$entryId'));
    if (res.statusCode == 404) return null;
    if (res.statusCode != 200) {
      throw JimakuRequestException(
        'get entry $entryId failed',
        statusCode: res.statusCode,
      );
    }
    return parseJimakuEntry(utf8.decode(res.bodyBytes, allowMalformed: true));
  }

  /// 列某条目下的字幕文件。
  ///
  /// [episode] 非空时附 `episode=<n>` query，由 Jimaku 服务端**按文件名启发式**只返回
  /// 匹配该集的文件（文档原文：best-effort guess based off filename matching）；为空时
  /// 不带该 query，行为 = 旧路径（列全部文件，向后兼容）。
  Future<List<JimakuFile>> listFiles(
    int entryId, {
    int? episode,
    bool throwOnError = false,
  }) async {
    try {
      final Uri uri = buildListFilesUri(_base, entryId, episode: episode);
      final http.Response res = await _get(uri);
      if (res.statusCode != 200) {
        if (throwOnError) {
          throw JimakuRequestException(
            'list files for entry $entryId failed',
            statusCode: res.statusCode,
          );
        }
        return const <JimakuFile>[];
      }
      return parseJimakuFiles(
        utf8.decode(res.bodyBytes, allowMalformed: true),
        strict: throwOnError,
      );
    } catch (e, stack) {
      // fail-open：预期可失败的网络路径，返回空列表（同旧行为），补 diagnostic。
      engineLog.logDiagnostic('JimakuClient.listFiles', e);
      if (throwOnError) Error.throwWithStackTrace(e, stack);
      return const <JimakuFile>[];
    }
  }

  /// 下载 [fileUrl] 的字节；失败返回 null。
  Future<Uint8List?> downloadFile(
    String fileUrl, {
    bool throwOnError = false,
  }) async {
    try {
      final http.Response res = await _get(Uri.parse(fileUrl));
      if (res.statusCode != 200) {
        if (throwOnError) {
          throw JimakuRequestException(
            'subtitle download failed',
            statusCode: res.statusCode,
          );
        }
        return null;
      }
      return res.bodyBytes;
    } catch (e, stack) {
      // fail-open：预期可失败的网络路径，返回 null（同旧行为），补 diagnostic。
      engineLog.logDiagnostic('JimakuClient.downloadFile', e);
      if (throwOnError) Error.throwWithStackTrace(e, stack);
      return null;
    }
  }

  /// 在途的连接预热（[warmUpConnection]）；完成后清空。
  Future<void>? _warming;

  /// 提前建好到 jimaku.cc 的连接：`HEAD` 站点根，不带 key、不经 `/api`，不吃
  /// 25 次/窗口的 API 配额（2026-11-23 实测 `x-ratelimit-remaining` 不变）。
  ///
  /// 冷连接首请求 ~0.9 s 里大半是 TLS 握手，复用连接的请求 ~0.25 s。预热与正式
  /// 请求同属一个 [http.Client] 的连接池（按 host 复用）。失败只留诊断：落空时正式
  /// 请求照常自己建连，与不预热完全一样。
  Future<void> warmUpConnection() {
    final Future<void>? inFlight = _warming;
    if (inFlight != null) return inFlight;
    final Future<void> warming = _headSite();
    _warming = warming;
    // 完成后再清：不能把清空写进 [_headSite] 的 finally——client 若同步抛错，
    // finally 会在 `_warming = warming` 之前跑完，留下一个永不再清的已完成 future，
    // 之后的预热全成空操作。
    unawaited(
      warming.whenComplete(() {
        if (identical(_warming, warming)) _warming = null;
      }),
    );
    return warming;
  }

  Future<void> _headSite() async {
    try {
      await _client.head(Uri.parse(_site)).timeout(requestTimeout);
    } on Object catch (error) {
      engineLog.logDiagnostic('JimakuClient.warmUpConnection', error);
    }
  }

  /// 所有 API / 下载请求的唯一出口。预热还在握手时先等它：否则这次请求看到
  /// 连接池里没有空闲连接，会再开一条、再握一次手，预热就白做了。
  Future<http.Response> _get(Uri uri) async {
    final Future<void>? warming = _warming;
    if (warming != null) await warming;
    final http.StreamedResponse response = await _client
        .send(http.Request('GET', uri)..headers.addAll(_headers))
        .timeout(requestTimeout);
    return http.Response.bytes(
      await _readBody(response.stream),
      response.statusCode,
      request: response.request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  /// 收完整份正文；[requestTimeout] 内没有新数据就抛 [TimeoutException]。
  ///
  /// 不用 `Stream.timeout`：它正常结束时也要等取消返回的 future，那个 future 属于根
  /// zone，widget 测试的假时钟里等不到。
  Future<Uint8List> _readBody(Stream<List<int>> stream) {
    final Completer<Uint8List> done = Completer<Uint8List>();
    final BytesBuilder bytes = BytesBuilder(copy: false);
    late final StreamSubscription<List<int>> subscription;
    Timer startTimer() => Timer(requestTimeout, () {
      subscription.cancel().ignore();
      done.completeError(
        TimeoutException('No stream event', requestTimeout),
        StackTrace.current,
      );
    });
    Timer timer = startTimer();
    subscription = stream.listen(
      (List<int> chunk) {
        timer.cancel();
        timer = startTimer();
        bytes.add(chunk);
      },
      onError: (Object error, StackTrace stack) {
        timer.cancel();
        done.completeError(error, stack);
      },
      onDone: () {
        timer.cancel();
        done.complete(bytes.takeBytes());
      },
      cancelOnError: true,
    );
    return done.future;
  }

  void close() => _client.close();
}
