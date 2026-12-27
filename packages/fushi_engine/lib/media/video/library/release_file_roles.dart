/// 发布包里**单个文件的角色**判据：是不是特典、哪一部是任务对应的正片。
///
/// 纯函数，只看包内相对路径与体量，不认识下载引擎。下载整理器与视频库侧（刮削身份、字幕补全
/// 认主片）用同一份，各阶段才不会认出不同的「主片」。
library;

import 'package:fushi_engine/media/video/metadata/video_local_extra_classifier.dart';
import 'package:path/path.dart' as p;

/// 种子内相对路径切段（`/` 与 `\` 都认：qBittorrent 返回 `/`，内置引擎在
/// Windows 上返回 `\`）。
List<String> releasePathSegments(String name) => name
    .split(RegExp(r'[\\/]+'))
    .where((String s) => s.trim().isNotEmpty)
    .toList(growable: false);

/// 单根种子的发布目录名（所有 [names] 共享的第一段）；平铺种子返回 null。Extras 镜像时剥掉它，免得
/// 多出一层 `[Group] Title [1080p]` 噪音目录。
String? releaseSharedRoot(Iterable<String> names) {
  String? root;
  for (final String name in names) {
    final List<String> segments = releasePathSegments(name);
    if (segments.length < 2) return null;
    if (root == null) {
      root = segments.first;
    } else if (segments.first != root) {
      return null;
    }
  }
  return root;
}

/// 发布组显式划为「非正片」的目录名（归一化后比较，见 [_normalizedSegment]）。
///
/// 只用来判**目录段**，绝不拿这张宽词表去扫文件名：正片文件名天然带 `S3` `BD Rip`
/// `FLACx3` 这类词，同一张表扫文件名迟早误伤真番剧标题（`Extra Olympia
/// Kyklos`、`Special A`）。目录是发布组自己划的边界，语义确定得多；表里没有
/// 的目录名只会退回旧口径（按集号判），不会把正片错判成特典。
const Set<String> _extraDirectoryNames = <String>{
  'bdscan',
  'bdscans',
  'bonus',
  'cd',
  'cds',
  'cm',
  'extra',
  'extras',
  'interview',
  'interviews',
  'making',
  'menu',
  'menus',
  'misc',
  'nc',
  'nced',
  'ncop',
  'other',
  'others',
  'preview',
  'previews',
  'pv',
  'scan',
  'scans',
  'sp',
  'special',
  'specials',
  'sps',
  'trailer',
  'trailers',
  'webpreview',
  'webpreviews',
  // 中日文命名的特典目录（归一化保留汉字/假名后才谈得上命中，见
  // [_normalizedSegment]）。日语/华语发布组用这几个词比用 `EXTRA` 更常见。
  '映像特典',
  '特典',
  '特典映像',
  'メニュー',
  '予告',
  '菜单',
};

/// 该文件是否躺在发布组标记的特典目录里（共享根与文件名段都不参与判定）。
bool isInReleaseExtraDirectory(String name, {String? sharedRoot}) {
  final List<String> segments = releasePathSegments(name);
  final List<String> inner = sharedRoot != null && segments.length > 1
      ? segments.sublist(1)
      : segments;
  for (final String segment in inner.take(inner.length - 1)) {
    if (_extraDirectoryNames.contains(_normalizedSegment(segment))) {
      return true;
    }
  }
  return false;
}

/// 目录名归一化：转小写并去掉分隔符与标点，`SPs` → `sps`、`[SP]` → `sp`、
/// `Web Previews` → `webpreviews`、`BD Scans` → `bdscans`、`【特典映像】` →
/// `特典映像`。
///
/// 去的是**标点**，不是「非 ASCII」：旧口径写成 `[^a-z0-9]`，等于把中日文目录
/// 名整段删成空串，`特典` / `映像特典` / `メニュー` 在词表里永远不可能命中——
/// 而这恰恰是本仓最常见的发布组命名。`\p{L}` 收字母（含汉字、假名，`ー` 是
/// `Lm` 也在内），`\p{N}` 收数字，其余（空格 / `[]` / `【】` / `・` / `-`）全去。
final RegExp _segmentNoise = RegExp(r'[^\p{L}\p{N}]', unicode: true);

String _normalizedSegment(String value) =>
    value.toLowerCase().replaceAll(_segmentNoise, '');

/// 种子内某个文件是不是整理器会当「特典」处理的附件：躺在发布组划的特典目录
/// （`SPs/` `PV/` `Menu/` `特典/` …）里，或文件名本身是 NCOP / NCED / PV /
/// Trailer 等严格附件名。目录走宽词表，文件名只用严格附件分类器（BUG-1969）。
///
/// [sharedRoot] 应传 `videoDownloadSharedRoot` 对**同一种子全部文件**的结果：
/// 单根种子的第一段是发布目录名，不参与特典目录判定；不传（null）时第一段也
/// 当普通目录判，只在调用方确实拿不到完整文件列表时才这样用。
///
/// 对非视频文件同样适用（特典目录里的扫图 / CD 音轨也是特典）。
bool isVideoDownloadExtraFile(String relativePath, {String? sharedRoot}) {
  if (isInReleaseExtraDirectory(relativePath, sharedRoot: sharedRoot)) {
    return true;
  }
  final List<String> segments = releasePathSegments(relativePath);
  return segments.isNotEmpty && classifyLocalVideoExtra(segments.last) != null;
}

/// 单部正片按文件本身取的作品名（9Fpg5zXriP，见
/// `VideoOrganizationPlan.standaloneFeatureTitle`）。
///
/// 只剥发布组的方括号标签（`[FFF-Kantai]` `[BD][1080p-FLAC]` `【...】`），不走
/// 文件名解析器：`parseVideoFilename` / `FilenameParser` 都把 ` - ` 之后当集标题
/// 丢掉，「Hibike! Euphonium - Chikai no Finale」会被归约成 TV 版的名字。剥完为空
/// （整个名字都在括号里）时退回原文件名。
String standaloneFeatureTitleOf(String relativePath) {
  final String stem = p.basenameWithoutExtension(
    releasePathSegments(relativePath).last,
  );
  final String stripped = stem
      .replaceAll(RegExp(r'\[[^\]]*\]|【[^】]*】'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(RegExp(r'^[\s\-_.]+|[\s\-_.]+$'), '');
  return stripped.isEmpty ? stem : stripped;
}

/// movie 形态任务里，**任务身份对应的那部正片**在 [featurePaths]（种子内相对
/// 路径，与 [sizes] 一一对应）里的下标；列表为空时返回 null。
///
/// 整理器（改名成任务标题）与下游（字幕、入库标题、身份绑定）必须调用同一个
/// 函数，否则各阶段会认出不同的「主片」。
///
/// 多部电影一个种子时，体量最大的不一定是任务那部：`BOCCHI THE ROCK! Re：` 与
/// `Re：Re：` 同包，任务是「Re:Re:」，但 Re： 文件更大，旧口径「取最大」把它改名
/// 成 Re:Re:，库里出现两部 Re:Re:。所以先按任务标题在并列正片里找**唯一**匹配
/// （[_titleMatchedFeature]），找不出才退回最大文件（平手取先出现的）。
int? mainMovieFeatureIndex({
  required String title,
  required List<String> featurePaths,
  required List<int> sizes,
}) {
  if (featurePaths.isEmpty) return null;
  final int? matched = _titleMatchedFeature(title, featurePaths);
  if (matched != null) return matched;
  var largest = 0;
  for (var i = 1; i < sizes.length; i++) {
    if (sizes[i] > sizes[largest]) largest = i;
  }
  return largest;
}

/// 按标题**尾部词元**对齐，在 ≥2 部并列正片里找与 [title] 唯一匹配的一部。
///
/// 同包续作 / 分部的差异几乎总在标题尾部（`Re：` / `Re：Re：`、`Movie 1` /
/// `Movie 2`），任务标题与文件名常是不同语言的前半段（「ぼっち・ざ・ろっく！」
/// vs `BOCCHI THE ROCK!`），所以只比尾部：
/// * 各文件名先剥发布组括号标签（[standaloneFeatureTitleOf]）与 `(2024)` 年份，
///   按非字母数字切词、转小写；
/// * 所有文件共有的词元前缀之后的部分是该文件的「区分段」；
/// * 一部文件算匹配，要求标题与它的尾部连续相同的词元数 **严格大于** 区分段长度
///   ——即对齐必须越过区分段、锚进共有部分。仅「尾部恰好相同」不够：任务是
///   「Re:」时 `Re：Re：` 末尾的 `re` 也能对上，但它的区分段 `re` 前面那个 `re`
///   对不上标题的「ろっく」，不算；
/// * 多部匹配取对齐最长的，最长者不唯一就返回 null（宁可退回旧口径，也不猜）。
int? _titleMatchedFeature(String title, List<String> featurePaths) {
  if (featurePaths.length < 2) return null;
  final List<String> titleTokens = _featureTitleTokens(title);
  if (titleTokens.isEmpty) return null;
  final List<List<String>> features = <List<String>>[
    for (final String path in featurePaths)
      _featureTitleTokens(standaloneFeatureTitleOf(path)),
  ];
  var common = features.first.length;
  for (final List<String> tokens in features.skip(1)) {
    var i = 0;
    while (i < common && i < tokens.length && tokens[i] == features.first[i]) {
      i += 1;
    }
    common = i;
  }
  int? best;
  var bestRun = 0;
  var tied = false;
  for (var index = 0; index < features.length; index++) {
    final List<String> tokens = features[index];
    var run = 0;
    while (run < tokens.length &&
        run < titleTokens.length &&
        tokens[tokens.length - 1 - run] ==
            titleTokens[titleTokens.length - 1 - run]) {
      run += 1;
    }
    if (run <= tokens.length - common) continue;
    if (run > bestRun) {
      best = index;
      bestRun = run;
      tied = false;
    } else if (run == bestRun) {
      tied = true;
    }
  }
  return tied ? null : best;
}

final RegExp _featureYearPattern = RegExp(r'[(（]\s*(?:19|20)\d{2}\s*[)）]');
final RegExp _featureTokenSplit = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

List<String> _featureTitleTokens(String value) => value
    .replaceAll(_featureYearPattern, ' ')
    .toLowerCase()
    .split(_featureTokenSplit)
    .where((String token) => token.isNotEmpty)
    .toList(growable: false);
