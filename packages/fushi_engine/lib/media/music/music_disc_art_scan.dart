/// 专辑的盘面扫描图识别（纯 Dart，app 与无头服务端同一份规则）：哪些目录要找、文件名怎么认、
/// 文件名认不出时按图片内容判是不是一张平放的光盘，以及标签不一致拆开的版本共用一张。
///
/// 解码由调用方给（[MusicDiscFaceSampler]）：app 用引擎的图片解码，无头服务端用
/// [sampleMusicDiscFaceNative]。
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart' show foldWidthCodePoint;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// 一个图片文件的身份：大小 + 修改时间（毫秒）。两者都没变视作同一份内容。
typedef MusicDiscArtFileStamp = ({int size, int modifiedMs});

/// 读 [path] 的文件身份；不存在 / 读不了为 null。同步版，在后台 isolate 里用。
MusicDiscArtFileStamp? musicDiscArtFileStampSync(String path) {
  try {
    final FileStat st = File(path).statSync();
    if (st.type != FileSystemEntityType.file) return null;
    return (size: st.size, modifiedMs: st.modified.millisecondsSinceEpoch);
  } on Object {
    return null;
  }
}

/// 读 [path] 的文件身份；不存在 / 读不了为 null。
Future<MusicDiscArtFileStamp?> musicDiscArtFileStamp(String path) async {
  try {
    final FileStat st = await File(path).stat();
    if (st.type != FileSystemEntityType.file) return null;
    return (size: st.size, modifiedMs: st.modified.millisecondsSinceEpoch);
  } on Object {
    return null;
  }
}

/// 认作盘面图的图片扩展名（小写，带点）。
const Set<String> kMusicDiscArtImageExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.webp',
  '.bmp',
};

/// 文件名 / 子目录名里表示「盘面」的词（按词比较，`cdcover` 这类连写不算）。
const Set<String> _discWords = <String>{
  'disc',
  'discs',
  'disk',
  'cd',
  'cds',
  'cdart',
  'discart',
  'label',
};

/// 盘面图之外的扫图部位：出现这些词的图不是盘面（`cd_back.jpg`、`disc tray.jpg`）。
const Set<String> _otherPartWords = <String>{
  'cover',
  'covers',
  'front',
  'back',
  'bk',
  'booklet',
  'book',
  'obi',
  'inlay',
  'tray',
  'case',
  'spine',
  'inside',
  'inner',
  'sleeve',
  'jacket',
  'box',
  'poster',
  'sticker',
  'folder',
  'thumb',
  'thumbnail',
  'logo',
  'artist',
  'lyrics',
};

/// 扫图收纳目录名里的词（只往这类子目录里找盘面图）。
const Set<String> _scanDirWords = <String>{
  'scan',
  'scans',
  'artwork',
  'artworks',
  'art',
  'covers',
  'images',
  'image',
  'pics',
  'pictures',
  'photos',
};

/// 中日文的盘面写法（子串匹配）。
const List<String> _discCjk = <String>['盘面', '盤面', '碟面', 'ディスク', 'レーベル'];

/// 中日文名整段就是「盘」的写法。
const Set<String> _discCjkWhole = <String>{'盘', '盤', '碟', '光盘', '光碟'};

/// 中日文的其它扫图部位（子串匹配）。
const List<String> _otherPartCjk = <String>[
  '封面',
  '封底',
  '背面',
  '歌词',
  '歌詞',
  'ブックレット',
  'ジャケット',
  '帯',
];

/// 中日文的扫图收纳目录名（子串匹配）。
const List<String> _scanDirCjk = <String>['扫图', '掃圖', '扫描', 'スキャン'];

final RegExp _wordPattern = RegExp(r'[a-z]+|[0-9]+');

List<String> _words(String text) => <String>[
  for (final RegExpMatch m in _wordPattern.allMatches(text.toLowerCase()))
    m[0]!,
];

/// 整个目录名就是这些时也算扫图收纳目录（EAC 抓轨常见的 `BK` = booklet 扫图；
/// `bk` 作为文件名里的词仍是「背面」部位，见 [_otherPartWords]）。
const Set<String> _scanDirWhole = <String>{'bk'};

/// [name] 是不是扫图收纳目录（`Scans` / `Artwork` / `BK` / `扫图` …）。
bool isMusicScanDirectoryName(String name) =>
    _scanDirWhole.contains(name.trim().toLowerCase()) ||
    _words(name).any(_scanDirWords.contains) ||
    _scanDirCjk.any(name.contains);

bool _mentionsDisc(String name) {
  if (_words(name).any(_discWords.contains)) return true;
  final String trimmed = name.trim();
  return _discCjkWhole.contains(trimmed) || _discCjk.any(trimmed.contains);
}

bool _mentionsOtherPart(String name) =>
    _words(name).any(_otherPartWords.contains) ||
    _otherPartCjk.any(name.contains);

/// 文件名主干里的碟号（`disc2` / `CD 02` → 2）；没有数字为 null。
int? _discNumberOf(String stem) {
  final List<String> words = _words(stem);
  for (int i = 0; i < words.length; i++) {
    final int? n = int.tryParse(words[i]);
    if (n != null) return n;
  }
  return null;
}

/// 相对专辑目录的 [relativePath]（`/` 或 `\` 分隔）作为盘面图的得分；不是盘面图
/// 为 null。分越高越像「这张专辑的第一张盘面」。纯函数。
///
/// 认的形状：
/// - 专辑目录根下的图，文件名里有盘面词（`disc` / `cd` / `cdart` / `label` / `盘面`
///   / `ディスク` …，按词比较），且没有其它扫图部位词（`cover` / `back` / `obi` /
///   `tray` / `booklet` …）；
/// - 扫图收纳目录（`Scans` / `Artwork` / `Covers` / `扫图` …）里同样规则的图；
///   收纳目录下一层的子目录名也算（`Scans/Disc/01.jpg`），最多一层；
/// - 其它子目录（分碟目录 `Disc 1/` 等）里的图不认——那是音频目录，自己另作根。
int? musicDiscArtScore(String relativePath) {
  final List<String> segments = relativePath
      .split(RegExp(r'[\\/]'))
      .where((String s) => s.isNotEmpty)
      .toList(growable: false);
  if (segments.isEmpty) return null;
  final String file = segments.last;
  final String ext = p.extension(file).toLowerCase();
  if (!kMusicDiscArtImageExtensions.contains(ext)) return null;
  final String stem = p.basenameWithoutExtension(file);
  final List<String> dirs = segments.sublist(0, segments.length - 1);
  if (dirs.length > 2) return null;
  if (dirs.isNotEmpty && !isMusicScanDirectoryName(dirs.first)) return null;
  // 收纳目录本身（`Covers`）不参与部位判定；它下面那一层子目录参与。
  final List<String> named = <String>[...dirs.skip(1), stem];
  if (named.any(_mentionsOtherPart)) return null;
  if (!named.any(_mentionsDisc)) return null;
  int score = 100;
  if (dirs.isEmpty) score += 20;
  final List<String> stemWords = _words(stem);
  if (stemWords.contains('cdart') || stemWords.contains('discart')) {
    score += 15;
  }
  if (stemWords.contains('label') && !stemWords.any(_isPlainDiscWord)) {
    score -= 3;
  }
  final int? number = _discNumberOf(stem);
  if (number == null || number <= 1) score += 10;
  if (ext == '.png') score += 2;
  return score;
}

bool _isPlainDiscWord(String w) =>
    w == 'disc' || w == 'disk' || w == 'cd' || w == 'cdart' || w == 'discart';

/// [relativePaths] 里最像盘面图的一个；都不是为 null。同分时路径短的优先，再按
/// 字典序（结果稳定）。纯函数。
String? pickMusicDiscArt(Iterable<String> relativePaths) {
  String? best;
  int bestScore = -1;
  for (final String path in relativePaths) {
    final int? score = musicDiscArtScore(path);
    if (score == null) continue;
    final String? current = best;
    if (current == null ||
        score > bestScore ||
        (score == bestScore &&
            (path.length < current.length ||
                (path.length == current.length &&
                    path.compareTo(current) < 0)))) {
      best = path;
      bestScore = score;
    }
  }
  return best;
}

final RegExp _discSubdirPattern = RegExp(
  r'^(disc|disk|cd)\s*[-_.#]?\s*\d+\b',
  caseSensitive: false,
);
final RegExp _discSubdirCjkPattern = RegExp(r'^第?\s*\d+\s*(枚目|盘|盤|碟)');

/// 分碟目录名（`Disc 1` / `CD2` / `DISC-01 xxx` / `第2盘` / `2枚目`）。纯函数。
bool isMusicDiscSubdirectoryName(String name) {
  final String trimmed = name.trim();
  return _discSubdirPattern.hasMatch(trimmed) ||
      _discSubdirCjkPattern.hasMatch(trimmed);
}

/// 本地曲目路径（不是 `scheme://` 地址、是绝对路径）。纯函数。
bool isLocalMusicTrackPath(String path) =>
    !path.contains('://') && p.isAbsolute(path);

/// 一首曲目所属「版本目录」：曲目所在目录；分碟目录（[isMusicDiscSubdirectoryName]）
/// 取它的上一级。同一张专辑的不同目录（不同格式 / 不同版本）各是一个版本目录。纯函数。
String musicTrackVersionDirectory(String trackPath) {
  final String dir = p.dirname(trackPath);
  if (isMusicDiscSubdirectoryName(p.basename(dir))) return p.dirname(dir);
  return dir;
}

/// 一张专辑找盘面图的根目录：各版本目录在前（盘面图通常在专辑根），其后是各曲目
/// 所在目录（分碟目录里各自的 `disc.jpg`）。只收本地绝对路径，去重保序。纯函数。
List<String> musicAlbumDiscArtRoots(Iterable<String> trackPaths) {
  final List<String> versions = <String>[];
  final List<String> trackDirs = <String>[];
  for (final String path in trackPaths) {
    if (!isLocalMusicTrackPath(path)) continue;
    final String version = musicTrackVersionDirectory(path);
    if (!versions.contains(version)) versions.add(version);
    final String dir = p.dirname(path);
    if (!trackDirs.contains(dir)) trackDirs.add(dir);
  }
  return <String>[
    ...versions,
    for (final String d in trackDirs)
      if (!versions.contains(d)) d,
  ];
}

/// 专辑名的比较键：全角 ASCII（`＊` / `！` / `Ａ`）折成半角、全角空格折成空格、
/// 连续空白并一个、去首尾、小写。纯函数。
String musicAlbumTitleKey(String title) {
  final StringBuffer out = StringBuffer();
  for (final int rune in title.runes) {
    out.writeCharCode(foldWidthCodePoint(rune));
  }
  return out.toString().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 盘面图在同一张专辑的各版本间共享（BUG-5058）。
///
/// 同一张专辑的两份目录（`(flac+webp)` 带扫图、`[24bit_96kHz] (flac)` 不带）专辑艺人
/// 标签一致时扫描器合成一个专辑 uid，[MusicDiscArtIndex.resolve] 按全部版本目录找图，
/// 本来就共享；标签不一致（一份有专辑艺人一份没有、`＊` 与 `*`、艺人笔误）时被拆成
/// 两张专辑，没扫图的那份就没有盘面。这里把「专辑名比较键（[musicAlbumTitleKey]）
/// 相同、且有版本目录（[musicTrackVersionDirectory]）在同一个父目录下」的专辑视为
/// 同一张的不同版本：没有盘面图的借用有图的那份。只看同一父目录，不跨目录按同名
/// 匹配（不同作品的同名专辑不串图）。
///
/// [found]：已认出的盘面图（专辑 uid → 图路径）；[albums]：专辑 uid →（专辑名，
/// 曲目路径）。返回补全后的映射；同一组里有多份图时取专辑 uid 字典序最小的那份
/// （结果稳定）。纯函数。
Map<String, String> shareMusicDiscArtAcrossVersions({
  required Map<String, String> found,
  required Map<String, ({String title, List<String> trackPaths})> albums,
}) {
  Set<String> keysOf(({String title, List<String> trackPaths}) a) {
    final String title = musicAlbumTitleKey(a.title);
    if (title.isEmpty) return const <String>{};
    return <String>{
      for (final String path in a.trackPaths)
        if (isLocalMusicTrackPath(path))
          '$title\u0000${p.dirname(musicTrackVersionDirectory(path))}',
    };
  }

  final Map<String, String> discByKey = <String, String>{};
  final List<String> withDisc = <String>[
    for (final String uid in albums.keys)
      if (found.containsKey(uid)) uid,
  ]..sort();
  for (final String uid in withDisc) {
    for (final String key in keysOf(albums[uid]!)) {
      discByKey.putIfAbsent(key, () => found[uid]!);
    }
  }
  if (discByKey.isEmpty) return found;
  final Map<String, String> out = Map<String, String>.of(found);
  for (final MapEntry<String, ({String title, List<String> trackPaths})> e
      in albums.entries) {
    if (out.containsKey(e.key)) continue;
    for (final String key in keysOf(e.value)) {
      final String? disc = discByKey[key];
      if (disc != null) {
        out[e.key] = disc;
        break;
      }
    }
  }
  return out;
}

/// 一个根目录里认出的最佳盘面图（绝对路径 + 得分）。
typedef MusicDiscArtHit = ({String path, int score});

/// 按内容认出的盘面图得分：低于任何按文件名认出的（≥ 97），同一专辑两种都有时
/// 文件名优先。
const int kMusicDiscFaceScore = 90;

/// 一个根目录最多按内容判几张扫图（编号扫图目录一般十几张，Hi-Res 大目录二十来张）。
const int kMusicDiscFaceMaxCandidates = 48;

/// 按内容判盘面时的降采样边长。
const int kMusicDiscFaceSampleSize = 96;

/// 一张图按内容判盘面的输入：原图宽高 + 降采样成 [size]×[size] 的 RGBA。
class MusicDiscFaceSample {
  const MusicDiscFaceSample({
    required this.sourceWidth,
    required this.sourceHeight,
    required this.size,
    required this.rgba,
  });

  final int sourceWidth;
  final int sourceHeight;
  final int size;

  /// `size * size * 4` 字节，行优先 RGBA。
  final Uint8List rgba;
}

/// 读一张图的 [MusicDiscFaceSample]；不是近似正方形（[isMusicDiscFaceAspect]）或
/// 解不了时为 null。
typedef MusicDiscFaceSampler =
    Future<MusicDiscFaceSample?> Function(String path);

/// 宽高比是否像平放扫描的一张光盘（近似正方形）。纯函数。
bool isMusicDiscFaceAspect(int width, int height) {
  if (width <= 0 || height <= 0) return false;
  final double ratio = width / height;
  return ratio >= 0.95 && ratio <= 1 / 0.95;
}

/// [sample] 是不是一张平放扫描的光盘。纯函数。
///
/// 以内切圆为盘（半径归一化成 1）：
/// - 四角（r > 1.1）是均匀背景：到背景色（四角各通道中位数）的平均距离 < 15；
/// - 中心孔（r < 0.06）透出背景：孔的平均色到背景色 < 45；
/// - 圆周有边：盘缘内侧（0.92–0.97）比外侧（1.03–1.1）离背景色远 18 以上。
///
/// 阈值在真实扫图上标定（VCB-Studio / EAC 扫图 19 个目录，盘面全中；圆形 INDEX
/// 内页、特典卡、托盘照、跨页均不中）。
bool isMusicDiscFace(MusicDiscFaceSample sample) {
  if (!isMusicDiscFaceAspect(sample.sourceWidth, sample.sourceHeight)) {
    return false;
  }
  final int n = sample.size;
  final Uint8List px = sample.rgba;
  if (n < 32 || px.length < n * n * 4) return false;
  final double c = (n - 1) / 2;
  final double half = n / 2;
  double radius(int x, int y) =>
      math.sqrt((x - c) * (x - c) + (y - c) * (y - c)) / half;

  final List<int> rs = <int>[];
  final List<int> gs = <int>[];
  final List<int> bs = <int>[];
  for (int y = 0; y < n; y++) {
    for (int x = 0; x < n; x++) {
      if (radius(x, y) <= 1.1) continue;
      final int i = (y * n + x) * 4;
      rs.add(px[i]);
      gs.add(px[i + 1]);
      bs.add(px[i + 2]);
    }
  }
  if (rs.isEmpty) return false;
  int median(List<int> v) => (v..sort())[v.length ~/ 2];
  final int br = median(rs);
  final int bg = median(gs);
  final int bb = median(bs);
  double dist(double r, double g, double b) => math.sqrt(
    (r - br) * (r - br) + (g - bg) * (g - bg) + (b - bb) * (b - bb),
  );

  double cornerSum = 0;
  int cornerN = 0;
  double holeR = 0, holeG = 0, holeB = 0;
  int holeN = 0;
  double rimInSum = 0;
  int rimInN = 0;
  double rimOutSum = 0;
  int rimOutN = 0;
  for (int y = 0; y < n; y++) {
    for (int x = 0; x < n; x++) {
      final double r = radius(x, y);
      final int i = (y * n + x) * 4;
      final double pr = px[i].toDouble();
      final double pg = px[i + 1].toDouble();
      final double pb = px[i + 2].toDouble();
      if (r > 1.1) {
        cornerSum += dist(pr, pg, pb);
        cornerN++;
      } else if (r < 0.06) {
        holeR += pr;
        holeG += pg;
        holeB += pb;
        holeN++;
      } else if (r > 0.92 && r < 0.97) {
        rimInSum += dist(pr, pg, pb);
        rimInN++;
      } else if (r > 1.03) {
        rimOutSum += dist(pr, pg, pb);
        rimOutN++;
      }
    }
  }
  if (cornerN == 0 || holeN == 0 || rimInN == 0 || rimOutN == 0) return false;
  final double corner = cornerSum / cornerN;
  final double hole = dist(holeR / holeN, holeG / holeN, holeB / holeN);
  final double rimIn = rimInSum / rimInN;
  final double rimOut = rimOutSum / rimOutN;
  return corner < 15 && hole < 45 && rimIn - rimOut > 18;
}

/// [a] / [b] 按「数字段按数值」比较（`Scan 119` < `Scan 120`，`2` < `10`）。纯函数。
int compareMusicNatural(String a, String b) {
  final RegExp chunk = RegExp(r'\d+|\D+');
  final List<String> ca = <String>[
    for (final RegExpMatch m in chunk.allMatches(a.toLowerCase())) m[0]!,
  ];
  final List<String> cb = <String>[
    for (final RegExpMatch m in chunk.allMatches(b.toLowerCase())) m[0]!,
  ];
  for (int i = 0; i < ca.length && i < cb.length; i++) {
    final int? na = int.tryParse(ca[i]);
    final int? nb = int.tryParse(cb[i]);
    final int cmp = na != null && nb != null
        ? na.compareTo(nb)
        : ca[i].compareTo(cb[i]);
    if (cmp != 0) return cmp;
  }
  final int byLength = ca.length.compareTo(cb.length);
  return byLength != 0 ? byLength : a.compareTo(b);
}

/// 扫图收纳目录里、文件名认不出部位的图（相对路径）：按内容判盘面的候选，按自然序
/// 排（第一张盘通常编号在前）。文件名写明是别的部位（`cover` / `back` / `obi` …）的
/// 不进候选。纯函数。
List<String> musicDiscFaceCandidates(Iterable<String> relativePaths) {
  final List<String> out = <String>[];
  for (final String path in relativePaths) {
    final List<String> segments = path
        .split(RegExp(r'[\\/]'))
        .where((String s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.length < 2 || segments.length > 3) continue;
    final String file = segments.last;
    if (!kMusicDiscArtImageExtensions.contains(
      p.extension(file).toLowerCase(),
    )) {
      continue;
    }
    if (!isMusicScanDirectoryName(segments.first)) continue;
    final List<String> named = <String>[
      ...segments.sublist(1, segments.length - 1),
      p.basenameWithoutExtension(file),
    ];
    if (named.any(_mentionsOtherPart)) continue;
    out.add(path);
  }
  out.sort(compareMusicNatural);
  return out;
}

/// 一张图片文件：绝对路径 + 文件身份（落盘缓存按它判「文件变没变」）。
typedef MusicDiscFaceFile = ({String path, MusicDiscArtFileStamp stamp});

/// 一个根目录的列目录结果：按文件名认出的最佳盘面图，以及（认不出时）按内容判的
/// 候选（自然序）。
typedef MusicDiscRootScan = ({
  MusicDiscArtHit? hit,
  List<MusicDiscFaceFile> faceCandidates,
});

const MusicDiscRootScan _emptyRootScan = (
  hit: null,
  faceCandidates: <MusicDiscFaceFile>[],
);

/// 列 [root] 根下的文件与扫图收纳目录（下探两层），挑出按文件名认的最佳盘面图；
/// 认不出时给出按内容判的候选。目录不存在或读不了（权限 / 已拔出的移动盘）时
/// 没有盘面图。在后台 isolate 里跑。
MusicDiscRootScan _scanRoot(String root) {
  final Directory dir = Directory(root);
  if (!dir.existsSync()) return _emptyRootScan;
  final Map<String, String> byRelative = <String, String>{};
  try {
    for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
      final String name = p.basename(e.path);
      if (e is File) {
        byRelative[name] = e.path;
      } else if (e is Directory && isMusicScanDirectoryName(name)) {
        for (final FileSystemEntity f in listTreeSync(e.path)) {
          if (f is! File) continue;
          final String rel = p.relative(f.path, from: root);
          if (p.split(rel).length > 3) continue;
          byRelative[rel] = f.path;
        }
      }
    }
  } on FileSystemException {
    return _emptyRootScan;
  }
  final String? best = pickMusicDiscArt(byRelative.keys);
  if (best != null) {
    return (
      hit: (path: byRelative[best]!, score: musicDiscArtScore(best)!),
      faceCandidates: const <MusicDiscFaceFile>[],
    );
  }
  final List<MusicDiscFaceFile> candidates = <MusicDiscFaceFile>[];
  for (final String rel in musicDiscFaceCandidates(
    byRelative.keys,
  ).take(kMusicDiscFaceMaxCandidates)) {
    final String path = byRelative[rel]!;
    final MusicDiscArtFileStamp? stamp = musicDiscArtFileStampSync(path);
    if (stamp != null) candidates.add((path: path, stamp: stamp));
  }
  return (hit: null, faceCandidates: candidates);
}

Map<String, MusicDiscRootScan> _scanRoots(List<String> roots) =>
    <String, MusicDiscRootScan>{for (final String r in roots) r: _scanRoot(r)};

/// 在后台 isolate 里列 [roots] 各目录下的盘面图与要按内容判的候选。
Future<Map<String, MusicDiscRootScan>> scanMusicDiscArtRoots(
  List<String> roots,
) => runIsolateWithRoots(() => _scanRoots(roots));

/// 按内容判盘面的结论缓存（按文件身份认，换了图就重判）。
abstract interface class MusicDiscFaceVerdicts {
  Future<void> ensureLoaded();

  /// 没判过 / 文件变了为 null。
  bool? faceVerdict(String path, MusicDiscArtFileStamp stamp);
  void putFaceVerdict(String path, MusicDiscArtFileStamp stamp, bool isFace);
  void removeFaceVerdictsWhere(bool Function(String path) stale);
}

/// 只在进程里的结论缓存（无头服务端）。
class MemoryMusicDiscFaceVerdicts implements MusicDiscFaceVerdicts {
  final Map<String, ({MusicDiscArtFileStamp stamp, bool isFace})> _faces =
      <String, ({MusicDiscArtFileStamp stamp, bool isFace})>{};

  @override
  Future<void> ensureLoaded() async {}

  @override
  bool? faceVerdict(String path, MusicDiscArtFileStamp stamp) {
    final ({MusicDiscArtFileStamp stamp, bool isFace})? hit = _faces[path];
    return hit != null && hit.stamp == stamp ? hit.isFace : null;
  }

  @override
  void putFaceVerdict(String path, MusicDiscArtFileStamp stamp, bool isFace) =>
      _faces[path] = (stamp: stamp, isFace: isFace);

  @override
  void removeFaceVerdictsWhere(bool Function(String path) stale) =>
      _faces.removeWhere((String path, _) => stale(path));
}

/// [candidates] 里第一张按内容判是盘面的；逐张串行，不并发解大图。
Future<MusicDiscArtHit?> judgeMusicDiscFaces(
  List<MusicDiscFaceFile> candidates, {
  required MusicDiscFaceVerdicts verdicts,
  required MusicDiscFaceSampler sampler,
}) async {
  for (final MusicDiscFaceFile file in candidates) {
    bool? isFace = verdicts.faceVerdict(file.path, file.stamp);
    if (isFace == null) {
      final MusicDiscFaceSample? sample = await sampler(file.path);
      isFace = sample != null && isMusicDiscFace(sample);
      verdicts.putFaceVerdict(file.path, file.stamp, isFace);
    }
    if (isFace) return (path: file.path, score: kMusicDiscFaceScore);
  }
  return null;
}

/// 每张专辑取它各个根目录里得分最高的那张（同分取靠前的根）。
Map<String, String> bestMusicDiscArtByAlbum(
  Map<String, List<String>> rootsByAlbum,
  MusicDiscArtHit? Function(String root) hitOf,
) {
  final Map<String, String> out = <String, String>{};
  for (final MapEntry<String, List<String>> e in rootsByAlbum.entries) {
    MusicDiscArtHit? best;
    for (final String root in e.value) {
      final MusicDiscArtHit? hit = hitOf(root);
      if (hit != null && (best == null || hit.score > best.score)) best = hit;
    }
    if (best != null) out[e.key] = best.path;
  }
  return out;
}

/// 用原生图片内核缩出判定用的采样（无头服务端）；读不了 / 不是近似正方形的图为 null。
Future<MusicDiscFaceSample?> sampleMusicDiscFaceNative(String path) =>
    runIsolateWithRoots(() => _sampleNative(path));

MusicDiscFaceSample? _sampleNative(String path) {
  final Uint8List bytes;
  try {
    bytes = File(path).readAsBytesSync();
  } on FileSystemException {
    return null;
  }
  final ({int width, int height, Object format})? info = probeImageNative(
    bytes,
  );
  if (info == null || !isMusicDiscFaceAspect(info.width, info.height)) {
    return null;
  }
  final ({Uint8List pixels, int width, int height})? decoded =
      decodeImageToRgba8(bytes);
  if (decoded == null) return null;
  final img.Image small = resizeImageExact(
    img.Image.fromBytes(
      width: decoded.width,
      height: decoded.height,
      bytes: decoded.pixels.buffer,
      bytesOffset: decoded.pixels.offsetInBytes,
      numChannels: 4,
    ),
    width: kMusicDiscFaceSampleSize,
    height: kMusicDiscFaceSampleSize,
    interpolation: img.Interpolation.average,
  );
  return MusicDiscFaceSample(
    sourceWidth: decoded.width,
    sourceHeight: decoded.height,
    size: kMusicDiscFaceSampleSize,
    rgba: small.toUint8List(),
  );
}
