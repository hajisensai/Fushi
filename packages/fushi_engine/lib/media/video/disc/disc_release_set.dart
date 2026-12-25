// 同一发布的多张蓝光盘怎么并成一个剧集单元。纯函数，不碰文件系统与数据库。
//
// 一部 TV 动画的蓝光发布是几张盘（`Disc 1` / `Disc 2`，盘内标题 `…上巻` / `…下巻`）。
// 每张盘各建一个合集时，库里是几个互不相干的条目，各自绑到同一部作品、各自从第 1 集
// 数起。这里把「同一上级目录下、去掉卷标后同名」的剧集盘分到一组：一组一个合集，
// 成员按盘序 × 盘内集序排，集号由刮削协调器按这个顺序连续编下去。卷标既有显式的
// （`上巻` `Vol.1` `K_ON_BD_01`），也有原样拷出的盘卷标目录上的裸序号（`K_ON2_1` …
// `K_ON2_9`），后者要同目录兄弟盘作旁证（[releaseSetStem]，BUG-6276）。
//
// 盘根外面可能还包着一层只写介质的目录（`ぼっち・ざ・ろっく！ vol.1/BD/BDMV`）：
// 这层不是「哪张盘」，卷号与作品名都在它的上一层，发布目录要再往上一层
// （[discFolderPath] / [discReleaseDirectory]，BUG-5251）。反过来，卷号目录里面也可能
// 还有一层原样拷出的盘卷标目录（`Vol.1/UMXX_1082/BDMV`）：说明「哪张盘」的是外面的
// 卷号目录，出厂编号不是（BUG-6422）。
//
// 只并「有被切成集的播放列表」的盘（`BlurayTitle.isEpisode`），外加同一发布里只装了
// 一集、因而切不出集的那一卷（[isSingleEpisodeVolume]）。自带逐集播放列表的多卷盘维持
// 一卷一个合集（见 `docs/specs/2026-11-15-bluray-playitem-episodes.md` §7-D3）。

import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:fushi_engine/media/video/bluray/bluray_disc.dart';
import 'package:fushi_engine/media/video/bluray/bluray_episode.dart'
    show blurayPlaylistIsOneEpisode;

// ── 盘序号：唯一实现 ──────────────────────────────────────────────────────────
//
// 盘名 / 盘目录名尾部的「第几张盘」有两类写法，全仓只在这里认（分组、排序、刮削
// 检索词共用，BUG-6276）：
// - 显式卷标：`上巻` `第2巻` `Vol.1` `Disc 2` `BD1` `K_ON_BD_01`——自己就说明了是卷号，
//   见到就剥；
// - 裸序号：`K_ON2_1` `BOCCHI THE ROCK! 6` 尾部用分隔符隔开的 1～3 位数字——光凭名字
//   分不清是卷号还是番名的一部分（`AREA 86`、`Mob Psycho 100`），要有旁证才剥：盘目录
//   名上的显式卷号与它相同（[_stripMetaDiscVolume]），或同一发布目录里有别的盘只差
//   这个序号（[planBlurayReleaseSets] 的兄弟旁证）。
//
// fushi_core 的 `discIdentityName`（`_bareDiscOrdinal`）也认盘序号，但它派生的是持久化
// 的 bookUid，判据冻结、不并进这里。

/// 显式卷标：`上巻` `下巻` `第2巻` `Vol.1` `Disc 2` `BD1`。
/// `前編` / `後編` 不在内——它们是片名的一部分（`最終楽章 前編`）。
final RegExp _discVolumeMarker = RegExp(
  r'[\s　._-]*(?:([上中下])[巻卷]|第?\s*(\d{1,2})\s*[巻卷]|'
  r'(?:Vol(?:ume)?\.?|Disc|Disk|BD|DVD)[\s._-]*(\d{1,2}))$',
  caseSensitive: false,
);

/// 裸序号：词干 + 分隔符 + 1～3 位数字（`K_ON2_1`、`TWO SHOW 2`）。分隔符必须有，
/// `86`、`K_ON2` 这种数字直接贴着文字的不算。
final RegExp _bareDiscOrdinal = RegExp(r'^(.*\S)[\s　._-]+(\d{1,3})$');

/// 名字尾部的盘序号：剥掉后的词干 + 序号 + 是不是显式卷标。
class DiscOrdinalSuffix {
  const DiscOrdinalSuffix({
    required this.stem,
    required this.number,
    required this.explicit,
  });

  /// 去掉盘序号（及它前面的分隔符）后的词干，非空。
  final String stem;

  /// 序号：`上/中/下` = 1/2/3，其余取数字。
  final int number;

  /// 显式卷标（见文件头）；false 是要旁证才能剥的裸序号。
  final bool explicit;
}

/// 显式卷标匹配 [marker] 说的卷号：`上/中/下` = 1/2/3，其余取数字。
int? _markerNumber(Match marker) {
  final String? kanji = marker.group(1);
  if (kanji != null) return const <String, int>{'上': 1, '中': 2, '下': 3}[kanji];
  return int.tryParse(marker.group(2) ?? marker.group(3) ?? '');
}

/// [name] 尾部的盘序号。显式卷标优先于裸序号；整个名字就是显式卷标（`Disc 1`、
/// `上巻`，剥掉后什么都不剩）或没有盘序号时返回 null。
DiscOrdinalSuffix? parseDiscOrdinalSuffix(String name) {
  final String trimmed = name.trim();
  final Match? marker = _discVolumeMarker.firstMatch(trimmed);
  if (marker != null) {
    final String stem = trimmed.substring(0, marker.start).trim();
    final int? number = _markerNumber(marker);
    if (stem.isEmpty || number == null) return null;
    return DiscOrdinalSuffix(stem: stem, number: number, explicit: true);
  }
  final Match? bare = _bareDiscOrdinal.firstMatch(trimmed);
  if (bare == null) return null;
  final String stem = bare
      .group(1)!
      .replaceFirst(RegExp(r'[\s　._-]+$'), '')
      .trim();
  if (stem.isEmpty) return null;
  return DiscOrdinalSuffix(
    stem: stem,
    number: int.parse(bare.group(2)!),
    explicit: false,
  );
}

/// 去掉盘名尾部的显式卷标（`魔女の旅々　上巻` → `魔女の旅々`）；整个名字就是卷标时
/// 原样返回，不给出空标题。裸序号不剥（见文件头）。
String stripDiscVolumeMarker(String name) {
  final DiscOrdinalSuffix? suffix = parseDiscOrdinalSuffix(name);
  return suffix != null && suffix.explicit ? suffix.stem : name.trim();
}

/// [name] 尾部显式卷标说的是第几卷（整个名字就是卷标的 `Disc 10` 也算）；没有显式
/// 卷标返回 null。
int? discVolumeNumber(String name) {
  final Match? marker = _discVolumeMarker.firstMatch(name.trim());
  return marker == null ? null : _markerNumber(marker);
}

/// 盘卷标（UDF 卷标识）形状的名字：只有大写字母、数字，用 `_` 连成几段（`K_ON2_1`、
/// `EIGA_K_ON`）。这是压盘时写进盘里的机器标识，原样拷出来的盘根目录常就叫这个；
/// 它不是给人看的片名，拿去搜资料库搜不到，有人起的目录名（套装目录）时排在后面。
bool isDiscVolumeLabel(String name) =>
    RegExp(r'^[A-Z0-9]+(?:_[A-Z0-9]+)+$').hasMatch(name.trim()) &&
    RegExp('[A-Z]').hasMatch(name);

/// 只说明「这是第几张盘 / 什么介质」、不带作品名的目录名：`Disc 1` `BD` `BDROM`
/// `DVD2` `Vol.3` `上巻`。纯数字目录不算（目录 `86` 是番名）。
final RegExp _genericDiscDirectory = RegExp(
  r'^(?:(?:BD(?:MV|ROM)?|DVD|BLU-?RAY|UHD|DISC|DISK|VOL(?:UME)?\.?)'
  r'[\s._-]*\d{0,3}|[上中下][巻卷]|第?\d{1,3}[巻卷])$',
  caseSensitive: false,
);

/// [name] 是不是只有卷标 / 介质名、不带作品名的目录名。
bool isGenericDiscDirectoryName(String name) =>
    _genericDiscDirectory.hasMatch(name.trim());

/// 只说明介质、不带卷号的包装目录：`BD` `BDROM` `DVD` `BLURAY` `UHD` `DISC`。
/// 带数字或上中下的（`Disc 1` `上巻`）是「第几张盘」目录本身，不是包装。
bool isDiscMediumWrapperName(String name) =>
    isGenericDiscDirectoryName(name) && !RegExp(r'[0-9０-９上中下]').hasMatch(name);

// ── 盘根路径上的几层目录：唯一实现 ────────────────────────────────────────────
//
// 盘根（含 `BDMV` / `VIDEO_TS` 的那层）→ 跳过 `BD` 这类介质包装 → 盘目录（「哪张盘」，
// `K_ON2_1`、`ぼっち vol.1`、`Disc 1`）→ 上一层是发布目录（同一发布的几张盘共享，
// 套装目录 `[BDMV][K-ON!!][Vol.1-Vol.9 Fin]`）。入库并组（[discFolderPath] /
// [discReleaseDirectory]）与刮削检索词（[discPathTitleNames]）都按这一个判据走。

/// 盘根各段 [rootSegments]（最后一段是盘根）里盘目录的下标：从盘根往上跳过介质包装
/// 目录；全是包装时取第 0 段。跳完停在一个不带卷号的盘卷标（`UMXX_1082`）、而它的
/// 上一层（同样跳过介质包装）只写着第几卷（`Vol.1`）时，盘目录是写着卷号的那一层。
int discFolderSegmentIndex(List<String> rootSegments) {
  final int index = _skipMediumWrappers(rootSegments, rootSegments.length - 1);
  if (index == 0 ||
      !isDiscVolumeLabel(rootSegments[index]) ||
      discVolumeNumber(rootSegments[index]) != null) {
    return index;
  }
  final int above = _skipMediumWrappers(rootSegments, index - 1);
  return isGenericDiscDirectoryName(rootSegments[above]) &&
          discVolumeNumber(rootSegments[above]) != null
      ? above
      : index;
}

int _skipMediumWrappers(List<String> segments, int from) {
  int index = from;
  while (index > 0 && isDiscMediumWrapperName(segments[index])) {
    index--;
  }
  return index;
}

/// 单盘合集分组键用的两段目录名：（发布目录名，盘目录名）。键已经落库、还跨设备比对，
/// 所以判据冻结在「只跳介质包装」，不跟着 [discFolderSegmentIndex] 走；`Vol.1` 里并排
/// 放着两张盘时也靠盘卷标这一段区分。
({String release, String folder}) discOrganizeKeyNames(String discRootPath) {
  String folder = p.normalize(discRootPath);
  final List<String> segments = p.split(folder);
  final int index = _skipMediumWrappers(segments, segments.length - 1);
  for (int i = segments.length - 1; i > index; i--) {
    folder = p.dirname(folder);
  }
  return (release: p.basename(p.dirname(folder)), folder: p.basename(folder));
}

/// 盘根路径说的「哪个发布的第几卷」：发布目录（小写、`/` 分隔，只用来比较）与盘目录名
/// 上的显式卷号（没有为 null）。纯文本切分，两种分隔符都认，不看本机平台。
({String release, int? volume}) discVolumePosition(String discRootPath) {
  final List<String> segments = discRootPath
      .split(RegExp(r'[\\/]+'))
      .where((String s) => s.isNotEmpty && s != '.')
      .toList(growable: false);
  if (segments.isEmpty) return (release: '', volume: null);
  final int index = discFolderSegmentIndex(segments);
  final String? folder = segments.elementAtOrNull(index);
  return (
    release: segments.take(index).join('/').toLowerCase(),
    volume: folder == null ? null : discVolumeNumber(folder),
  );
}

/// 一张盘的盘目录：从盘根（含 `BDMV` 的那层）往上跳过 `BD` 这类介质包装目录后的
/// 那一层。`…/ぼっち・ざ・ろっく！ vol.1/BD` → `…/ぼっち・ざ・ろっく！ vol.1`；
/// `…/Show/Disc 1` 原样返回；`…/Show/Vol.1/UMXX_1082` → `…/Show/Vol.1`。
String discFolderPath(String discRootPath) {
  String folder = p.normalize(discRootPath);
  final List<String> segments = p.split(folder);
  final int up = segments.length - 1 - discFolderSegmentIndex(segments);
  for (int i = 0; i < up; i++) {
    folder = p.dirname(folder);
  }
  return folder;
}

/// 一张盘所在的发布目录：盘目录（[discFolderPath]）的上一层。同一发布的各卷盘
/// 共享这一层，按它并组、按它认合集归属。
String discReleaseDirectory(String discRootPath) =>
    p.dirname(discFolderPath(discRootPath));

/// 盘根路径上能当片名的两层目录名（纯文本切分，两种分隔符都认，不经平台相关的
/// `package:path`——刮削候选会拿 Windows 路径在 Linux CI 上跑）：
/// - `folder`：盘目录名（镜像去掉 `.iso`）；它只是卷标 / 介质名（`Disc 1`）时为 null；
/// - `release`：发布目录名；`BD` 这类卷标 / 介质目录往上再找（`棘アリ CD+BD/BD/UMXX_1081`
///   → `棘アリ CD+BD`），盘符、取不到时为 null。
({String? folder, String? release}) discPathTitleNames(String discRootPath) {
  final List<String> segments = discRootPath
      .split(RegExp(r'[\\/]+'))
      .where((String s) => s.isNotEmpty && s != '.')
      .toList(growable: false);
  if (segments.isEmpty) return (folder: null, release: null);
  final int folderIndex = discFolderSegmentIndex(segments);
  String? usable(int index) {
    if (index < 0) return null;
    String name = segments[index].trim();
    if (name.toLowerCase().endsWith('.iso')) {
      name = name.substring(0, name.length - 4).trim();
    }
    if (name.isEmpty ||
        RegExp(r'^[A-Za-z]:$').hasMatch(name) ||
        isGenericDiscDirectoryName(name)) {
      return null;
    }
    return name;
  }

  int releaseIndex = folderIndex - 1;
  while (releaseIndex > 0 &&
      isGenericDiscDirectoryName(segments[releaseIndex])) {
    releaseIndex--;
  }
  return (folder: usable(folderIndex), release: usable(releaseIndex));
}

/// 去掉 META 盘名尾部的卷标。显式卷标直接剥；裸序号只在与盘目录名上的显式卷号
/// （`… vol.6`）相同时才剥——光凭盘名分不清 `BOCCHI THE ROCK! 6`（第 6 卷）和
/// `AREA 86`（番名），盘目录名给出了旁证才剥。
String _stripMetaDiscVolume(String name, String discFolder) {
  final DiscOrdinalSuffix? suffix = parseDiscOrdinalSuffix(name);
  if (suffix == null) return name.trim();
  if (suffix.explicit) return suffix.stem;
  final int? folderVolume = discVolumeNumber(p.basename(discFolder));
  return folderVolume == suffix.number ? suffix.stem : name.trim();
}

/// META 标题和实际正片路径用于入库、索引与删除墓碑一致地判定跨盘特典。
/// 没有 META 时目录名可能只是顺序卷标，不能用它推断父子关系。
class DiscFeature {
  const DiscFeature(
    this.root,
    this.name,
    this.path,
    this.duration,
    this.longest,
  );
  final String root;
  final String name;
  final String path;
  final Duration duration;
  final Duration longest;

  static DiscFeature? of(BlurayDisc disc) {
    final int? main = disc.mainTitleIndex;
    if (main == null ||
        disc.name.trim().isEmpty ||
        disc.name == p.basename(p.normalize(disc.rootPath))) {
      return null;
    }
    final BlurayTitle feature = disc.titles[main];
    Duration longest = feature.duration;
    for (final BlurayTitle title in [...disc.titles, ...disc.extras]) {
      if (title.duration > longest) longest = title.duration;
    }
    return DiscFeature(
      disc.rootPath,
      disc.name.trim(),
      feature.playlistPath,
      feature.duration,
      longest,
    );
  }
}

/// 同一发布目录下，盘内名严格延伸唯一正片名、所有标题都比正片短。
/// 多个同名前缀指向不同作品时不猜；多个特典不能彼此挂靠。
Map<String, DiscFeature> bonusDiscParents(Iterable<DiscFeature> features) {
  final Map<String, List<DiscFeature>> releases = {};
  for (final DiscFeature feature in features) {
    (releases[discReleaseDirectory(feature.root)] ??= []).add(feature);
  }
  final Map<String, DiscFeature> result = {};
  for (final List<DiscFeature> discs in releases.values) {
    discs.sort(
      (DiscFeature a, DiscFeature b) => a.name.length.compareTo(b.name.length),
    );
    for (final DiscFeature bonus in discs) {
      final List<DiscFeature> candidates = [
        for (final DiscFeature main in discs)
          if (!result.containsKey(main.root) &&
              bonus.name != main.name &&
              bonus.name.startsWith(main.name) &&
              bonus.longest < main.duration)
            main,
      ];
      if (candidates.length == 1) result[bonus.root] = candidates.single;
    }
  }
  return result;
}

/// 一组要并成一个合集的盘。
class BlurayReleaseSet {
  const BlurayReleaseSet({
    required this.name,
    required this.parentPath,
    required this.discs,
    required this.episodic,
  });

  /// 合集名的首选：剧集组是去卷标的作品名，否则就是盘名。
  final String name;

  /// 这组盘共同的发布目录（[discReleaseDirectory]）。
  final String parentPath;

  /// 组内的盘，按盘序。非剧集组恒为一张。
  final List<BlurayDisc> discs;

  /// 是不是按集展开的剧集组（成员跨盘按集排、对齐按完整路径）。
  final bool episodic;
}

/// 去掉卷标后的作品名：盘名来自盘内 META 时取盘名（去卷标，见
/// [_stripMetaDiscVolume]）；盘名就是目录名时看盘目录（[discFolderPath]）：它只是
/// 卷标（`Disc 1`）就取发布目录名，否则取去卷标后的盘目录名。
String blurayReleaseStem(BlurayDisc disc) {
  final String root = p.normalize(disc.rootPath);
  final String folder = discFolderPath(root);
  if (disc.name != p.basename(root)) {
    return _stripMetaDiscVolume(disc.name, folder);
  }
  final String folderName = p.basename(folder);
  if (isGenericDiscDirectoryName(folderName)) {
    final String parent = p.basename(p.dirname(folder));
    return parent.isEmpty ? folderName : parent;
  }
  return stripDiscVolumeMarker(folderName);
}

/// 没有卷标的盘排在有卷标的之后。
const int kDiscVolumeUnknown = 1 << 20;

/// [disc] 的卷号（先看盘名再看目录名）；都没有卷标返回 [kDiscVolumeUnknown]。
int blurayDiscVolumeOrder(BlurayDisc disc) =>
    discVolumeNumber(disc.name) ?? discDirectoryVolumeOrder(disc.rootPath);

/// 只凭盘目录名（[discFolderPath]）看卷号（盘本轮没读到、拿不到盘内标题时用）。
int discDirectoryVolumeOrder(String discRootPath) =>
    discVolumeNumber(p.basename(discFolderPath(discRootPath))) ??
    kDiscVolumeUnknown;

/// 同一组内的盘序：卷号（先看盘名再看目录名），再按路径自然序。
int compareBlurayDiscOrder(BlurayDisc a, BlurayDisc b) {
  final int byVolume = blurayDiscVolumeOrder(
    a,
  ).compareTo(blurayDiscVolumeOrder(b));
  if (byVolume != 0) return byVolume;
  return naturalCompare(a.rootPath, b.rootPath);
}

/// 并组用的作品名：[stem]（[blurayReleaseStem]）尾部是裸序号（`K_ON2_1`）、且同一发布
/// 目录里还有别的盘只差这个序号（[siblingNames]：`K_ON2_2` …），而这一串序号里有第 1
/// 张时，裸序号是盘序号，剥掉（`K_ON2`）；否则原样。旁证要求见文件头：`AREA 86`、
/// `Gundam 0079` 这类单独出现、或兄弟序号不像一套盘（没有第 1 张）的不剥。
String releaseSetStem(String stem, Iterable<String> siblingNames) {
  final DiscOrdinalSuffix? own = parseDiscOrdinalSuffix(stem);
  if (own == null || own.explicit) return stem;
  final String head = own.stem.toLowerCase();
  final Set<int> numbers = <int>{own.number};
  for (final String sibling in siblingNames) {
    final DiscOrdinalSuffix? other = parseDiscOrdinalSuffix(
      stripDiscVolumeMarker(sibling),
    );
    if (other == null || other.explicit) continue;
    if (other.stem.toLowerCase() == head) numbers.add(other.number);
  }
  return numbers.length >= 2 && numbers.contains(1) ? own.stem : stem;
}

/// [disc] 是不是「只装了一集的一卷」：唯一的标题恰好是一集
/// （[blurayPlaylistIsOneEpisode]），且盘目录写着第几卷。它切不出集，单看自己与一部短片
/// 没有区别；同一发布里有同名的、切出了集的盘时才是剧集的一卷（TV 动画 BD 的第 1 卷
/// 常只有第 1 集，不并进来后面各卷的集号就全差一，BUG-6422）。
bool isSingleEpisodeVolume(BlurayDisc disc) =>
    disc.titles.length == 1 &&
    !disc.titles.single.isEpisode &&
    discVolumePosition(disc.rootPath).volume != null &&
    blurayPlaylistIsOneEpisode(disc.titles.single.playlist);

/// 单集卷 [disc] 的时长与剧集盘 [episodic] 的某一集相近（差不到两成）。
bool _matchesEpisodeLength(BlurayDisc disc, List<BlurayDisc> episodic) {
  final int own = disc.titles.single.playlist.durationTicks;
  return episodic.any(
    (BlurayDisc other) => other.titles.any((BlurayTitle title) {
      final int length = title.playlist.durationTicks;
      return title.isEpisode && own <= length * 1.2 && length <= own * 1.2;
    }),
  );
}

/// 把一批读好的盘分组。剧集盘（有按集展开的标题）按「发布目录 + 作品名」并组，
/// 其余一张一组；组的先后按各组第一张盘在 [discs] 里的位置。
///
/// 作品名见 [releaseSetStem]：裸序号的旁证除了本轮读到的同目录剧集盘，还有
/// [discFolderNamesByRelease]（发布目录 [discReleaseDirectory] → 它下面所有盘目录名，
/// 由入库器从磁盘列出）——本轮只读到一张盘（其余还在拷、读不出）时分组键照样稳定，
/// 不会在 `K_ON2_1` 与 `K_ON2` 之间来回跳。组内盘序：显式卷号，再按路径自然序
/// （裸序号的盘目录名只差尾部数字，自然序就是盘序）。
///
/// 单集卷（[isSingleEpisodeVolume]）跟着同名的剧集组走；[joinedVolumes] 是调用方已经
/// 确知属于剧集组的单集卷盘根（上一轮就并进去了），本轮没读到别的卷也照样归剧集组。
List<BlurayReleaseSet> planBlurayReleaseSets(
  List<BlurayDisc> discs, {
  Map<String, List<String>> discFolderNamesByRelease =
      const <String, List<String>>{},
  Set<String> joinedVolumes = const <String>{},
}) {
  final Map<String, List<String>> evidence = <String, List<String>>{};
  final Map<BlurayDisc, String> stems = <BlurayDisc, String>{};
  for (final BlurayDisc disc in discs) {
    if (!disc.titles.any((BlurayTitle title) => title.isEpisode)) continue;
    final String stem = blurayReleaseStem(disc);
    stems[disc] = stem;
    final String parent = discReleaseDirectory(disc.rootPath);
    (evidence[parent] ??= <String>[
      ...?discFolderNamesByRelease[parent],
    ]).add(stem);
  }
  String keyOf(String parent, String stem) =>
      '$parent\n${releaseSetStem(stem, evidence[parent] ?? const <String>[])}';
  final Map<String, List<BlurayDisc>> split = <String, List<BlurayDisc>>{};
  for (final MapEntry<BlurayDisc, String> entry in stems.entries) {
    final String parent = discReleaseDirectory(entry.key.rootPath);
    (split[keyOf(parent, entry.value)] ??= <BlurayDisc>[]).add(entry.key);
  }
  for (final BlurayDisc disc in discs) {
    if (stems.containsKey(disc) || !isSingleEpisodeVolume(disc)) continue;
    final String stem = blurayReleaseStem(disc);
    final List<BlurayDisc>? siblings =
        split[keyOf(discReleaseDirectory(disc.rootPath), stem)];
    if (joinedVolumes.contains(disc.rootPath) ||
        (siblings != null && _matchesEpisodeLength(disc, siblings))) {
      stems[disc] = stem;
    }
  }
  final Map<String, List<BlurayDisc>> episodic = <String, List<BlurayDisc>>{};
  final Map<String, String> names = <String, String>{};
  final List<Object> order = <Object>[];
  for (final BlurayDisc disc in discs) {
    final String? stem = stems[disc];
    if (stem == null) {
      order.add(disc);
      continue;
    }
    final String parent = discReleaseDirectory(disc.rootPath);
    final String name = releaseSetStem(
      stem,
      evidence[parent] ?? const <String>[],
    );
    final String key = '$parent\n$name';
    final List<BlurayDisc>? group = episodic[key];
    if (group == null) {
      episodic[key] = <BlurayDisc>[disc];
      names[key] = name;
      order.add(key);
    } else {
      group.add(disc);
    }
  }
  return <BlurayReleaseSet>[
    for (final Object entry in order)
      if (entry is BlurayDisc)
        BlurayReleaseSet(
          name: entry.name,
          parentPath: discReleaseDirectory(entry.rootPath),
          discs: <BlurayDisc>[entry],
          episodic: false,
        )
      else
        BlurayReleaseSet(
          name: names[entry]!,
          parentPath: discReleaseDirectory(episodic[entry]!.first.rootPath),
          discs: List<BlurayDisc>.unmodifiable(
            List<BlurayDisc>.of(episodic[entry]!)..sort(compareBlurayDiscOrder),
          ),
          episodic: true,
        ),
  ];
}
