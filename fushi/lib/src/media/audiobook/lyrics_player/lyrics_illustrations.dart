import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show FileImage, ImageProvider;
import 'package:fushi_engine/epub/epub_book.dart'
    show EpubImageRef, kEpubCoverChapterIndex;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/audiobook_controller.dart'
    show AudiobookPlayerController;
import 'package:fushi/src/media/audiobook/audiobook_image_pause.dart'
    show kAudiobookImagePauseOnSec;
import 'package:fushi/src/reader/illustration_aspect_probe.dart';

// 歌词模式里的书中插图（2026-10-07 用户需求）。
//
// 横屏：播放进度走到书里一张插图的位置时，左栏封面以动画换成这张插图并停住，
// 等用户处理——关掉回封面，或在已听到的插图之间前后切换，点中间看大图。
// 竖屏：底部控制条里显示封面的小方块换成插图缩略图，点它进插图大图浏览。
//
// 本文件只放纯逻辑：哪些图算插图（[classifyLyricsIllustration]）、播放位置落在
// 哪张插图之后（[lastReachedLyricsIllustration]）、以及换图 / 回封面 / 前后切换的
// 状态机（[LyricsIllustrationController]）。画法在 lyrics_illustration_view.dart。
//
// 「播放到插图」用的是阅读器现成的那把尺：cue 的 `fushi-cue://` 片段 →
// `ChapterTextMap.studySpanOfMatchable` 给出章内学习单位偏移；插图的
// 位置是 `EpubImageRef.charOffset`（同一章、同样跳过 ruby 注音的学习单位计数）。
// 两者在同一坐标系里比较，不另造判据。

// ---------------------------------------------------------------------------
// 小图屏蔽：判据与阈值（集中在这一处）
// ---------------------------------------------------------------------------

/// 短边低于此像素数的不算插图：分隔线、花饰条、章节号小图。正经插图（扫描
/// 彩页 / 黑白插画）短边几乎都在 500px 以上，老书低清插图也有 400 左右；240 给
/// 低清书留了足够余量。
const int kLyricsIllustrationMinShortSide = 240;

/// 面积低于此值（400×400）的不算插图：方形的章首装饰、小图标即使边长过了
/// [kLyricsIllustrationMinShortSide] 也只有几百像素见方，放到左栏整块封面位上
/// 只会是一团模糊。
const int kLyricsIllustrationMinArea = 400 * 400;

/// 长短边比超过此值的不算插图：横幅式的标题条、花边、分隔线。跨页大图约 1.4，
/// 竖长插图约 0.7，正常插图离 3 很远。
const double kLyricsIllustrationMaxAspect = 3.0;

/// 排在文字行内（见 `EpubImageRef.sharesLineWithText`）的图，长边不到此值就当
/// 文字处理：外字（把字做成图片嵌进句子，OCR 也会把它当字认）、标题里的小图标。
/// 是阅读器块级插图门槛（[kInlineImageMaxSide] = 256）的两倍：行内图被高清导出
/// 时常有 300~500px 的外字，而真正放在段落里的插图（图下同段写图注）都远大于此。
const int kLyricsInlineIllustrationMinLongSide = kInlineImageMaxSide * 2;

/// 一张图为什么（不）能当插图。除 [illustration] 外都是被屏蔽的原因。
enum LyricsIllustrationVerdict {
  /// 是插图。
  illustration,

  /// 是封面（或与封面同一张图的另一份文件）——左栏本来就显示封面。
  cover,

  /// 宽高都不超过阅读器块级插图门槛（[kInlineImageMaxSide]）：阅读器正文本来就
  /// 把它排进文字流当字用（外字 / 章节号 / 装饰符号）。
  inlineSized,

  /// 短边 / 面积太小（分隔线、小装饰图）。
  tooSmall,

  /// 长短边比过大（标题条、花边）。
  banner,

  /// 排在文字行内且不够大（外字、标题小图标）。
  inlineGlyph,

  /// 文件头认不出是 Flutter 能解码的位图（PNG / JPEG / GIF / BMP / WebP）：
  /// SVG、残缺或被加扰的文件（BUG-5408：BookWalker 版 EPUB 里加扰过的
  /// `bookwalker.png`）。插图卡与大图浏览都用 `Image(FileImage)` 画，这类文件
  /// 放进来只会显示成坏图。
  undecodable,
}

/// 判一张书中图片能否当歌词模式插图。
///
/// * [size]：图片真实像素尺寸（读文件头得到）；null = 文件头认不出位图格式
///   （SVG、残缺 / 加扰的文件），判 [LyricsIllustrationVerdict.undecodable]——
///   歌词页用 Flutter `Image` 画插图，认不出头的文件画出来就是坏图。
/// * [sharesLineWithText]：图片在排版里是否与文字同处一个块（行内嵌字）。
/// * [isCover]：是 OPF 封面，或与封面是同一张图。
LyricsIllustrationVerdict classifyLyricsIllustration({
  required ImagePixelSize? size,
  required bool sharesLineWithText,
  bool isCover = false,
}) {
  if (isCover) return LyricsIllustrationVerdict.cover;
  if (size == null) return LyricsIllustrationVerdict.undecodable;
  if (isInlineSizedImage(size)) return LyricsIllustrationVerdict.inlineSized;
  final int shortSide = math.min(size.width, size.height);
  final int longSide = math.max(size.width, size.height);
  if (shortSide < kLyricsIllustrationMinShortSide ||
      size.width * size.height < kLyricsIllustrationMinArea) {
    return LyricsIllustrationVerdict.tooSmall;
  }
  if (longSide / shortSide > kLyricsIllustrationMaxAspect) {
    return LyricsIllustrationVerdict.banner;
  }
  if (sharesLineWithText && longSide < kLyricsInlineIllustrationMinLongSide) {
    return LyricsIllustrationVerdict.inlineGlyph;
  }
  return LyricsIllustrationVerdict.illustration;
}

/// 文件头探测结果：像素尺寸 + 字节数（字节数只用来认出「与封面同一张图的另一份
/// 文件」——封面页 xhtml 里常再引用一份同图不同名的封面）。
typedef LyricsIllustrationFileProbe = ({int width, int height, int bytes});

/// `compute()` 入口：批量读图片文件头拿像素尺寸与文件大小。读不出尺寸的文件
/// 不进结果（调用方判 [LyricsIllustrationVerdict.undecodable]）。
Map<String, LyricsIllustrationFileProbe> probeLyricsIllustrationFiles(
  List<String> paths,
) {
  final Map<String, ImagePixelSize> sizes = probeIllustrationSizes(paths);
  final Map<String, LyricsIllustrationFileProbe> result =
      <String, LyricsIllustrationFileProbe>{};
  sizes.forEach((String path, ImagePixelSize size) {
    int bytes = -1;
    try {
      bytes = File(path).lengthSync();
    } on FileSystemException {
      bytes = -1;
    }
    result[path] = (width: size.width, height: size.height, bytes: bytes);
  });
  return result;
}

/// [probe] 是否与封面 [cover] 是同一张图（像素尺寸与字节数都相同）。
bool isSameImageAsCover(
  LyricsIllustrationFileProbe? probe,
  LyricsIllustrationFileProbe? cover,
) {
  if (probe == null || cover == null) return false;
  if (probe.bytes < 0 || cover.bytes < 0) return false;
  return probe.width == cover.width &&
      probe.height == cover.height &&
      probe.bytes == cover.bytes;
}

/// 一本书的插图筛选结果：[items] 是通过的插图（书中顺序），[verdicts] 是每张
/// 正文图片（按 `revealKey`）的判定，供诊断 / 测试看哪些图被屏蔽、为什么。
typedef LyricsIllustrationSelection = ({
  List<LyricsIllustration> items,
  Map<String, LyricsIllustrationVerdict> verdicts,
});

/// 从 `EpubBook.images` 选出歌词模式插图。
///
/// * [pathByKey]：`revealKey` → 磁盘文件路径（解析不到文件的图不进结果）；
/// * [probes]：[probeLyricsIllustrationFiles] 的结果（路径 → 尺寸 / 字节数）；
/// * [coverPath]：歌词页正在显示的封面文件（OPF cover-image 解析出的那份）。
///
/// 封面判据：OPF 封面条目本身、路径与 [coverPath] 相同、或与封面像素尺寸和
/// 字节数都相同（封面页 xhtml 另存的一份同图）。
LyricsIllustrationSelection selectLyricsIllustrations({
  required List<EpubImageRef> refs,
  required Map<String, String> pathByKey,
  required Map<String, LyricsIllustrationFileProbe> probes,
  String? coverPath,
}) {
  String? coverKey;
  for (final EpubImageRef ref in refs) {
    if (ref.chapterIndex == kEpubCoverChapterIndex) coverKey = ref.revealKey;
  }
  final String? coverFile = coverKey == null
      ? coverPath
      : (pathByKey[coverKey] ?? coverPath);
  final LyricsIllustrationFileProbe? coverProbe = coverFile == null
      ? null
      : probes[coverFile];
  final List<LyricsIllustration> items = <LyricsIllustration>[];
  final Map<String, LyricsIllustrationVerdict> verdicts =
      <String, LyricsIllustrationVerdict>{};
  for (final EpubImageRef ref in refs) {
    if (ref.chapterIndex < 0) continue;
    final String? path = pathByKey[ref.revealKey];
    if (path == null) continue;
    final LyricsIllustrationFileProbe? probe = probes[path];
    final bool isCover =
        ref.revealKey == coverKey ||
        (coverFile != null &&
            p.equals(p.normalize(path), p.normalize(coverFile))) ||
        isSameImageAsCover(probe, coverProbe);
    final LyricsIllustrationVerdict verdict = classifyLyricsIllustration(
      size: probe == null ? null : (width: probe.width, height: probe.height),
      sharesLineWithText: ref.sharesLineWithText,
      isCover: isCover,
    );
    verdicts[ref.revealKey] = verdict;
    if (verdict != LyricsIllustrationVerdict.illustration) continue;
    final File file = File(path);
    items.add(
      LyricsIllustration(
        key: ref.revealKey,
        position: LyricsBookPosition(ref.chapterIndex, ref.charOffset),
        image: FileImage(file),
        file: file,
        aspect: probe!.width / probe.height,
      ),
    );
  }
  return (items: items, verdicts: verdicts);
}

// ---------------------------------------------------------------------------
// 位置
// ---------------------------------------------------------------------------

/// 书中位置：spine 章号 + 章内学习单位偏移（与 `EpubImageRef.charOffset`、
/// `ChapterTextMap.studySpanOfMatchable` 同一把尺）。
@immutable
class LyricsBookPosition implements Comparable<LyricsBookPosition> {
  const LyricsBookPosition(this.chapter, this.offset);

  final int chapter;
  final int offset;

  @override
  int compareTo(LyricsBookPosition other) {
    if (chapter != other.chapter) return chapter.compareTo(other.chapter);
    return offset.compareTo(other.offset);
  }

  bool operator <=(LyricsBookPosition other) => compareTo(other) <= 0;

  @override
  bool operator ==(Object other) =>
      other is LyricsBookPosition &&
      other.chapter == chapter &&
      other.offset == offset;

  @override
  int get hashCode => Object.hash(chapter, offset);

  @override
  String toString() => 'LyricsBookPosition($chapter, $offset)';
}

/// 一张通过了 [classifyLyricsIllustration] 的插图。
@immutable
class LyricsIllustration {
  const LyricsIllustration({
    required this.key,
    required this.position,
    required this.image,
    this.file,
    this.aspect,
  });

  /// 稳定身份（`EpubImageRef.revealKey`）。
  final String key;

  /// 插图在书中的位置：播放位置到达（≥）这里就算「听到了这张图」。
  final LyricsBookPosition position;

  /// 画图用的图源（生产是 [FileImage]）。
  final ImageProvider image;

  /// 磁盘文件（看大图 / 分享用）；测试里可为 null。
  final File? file;

  /// 宽 / 高（探测文件头得到）；测试里可为 null。
  final double? aspect;
}

/// [items]（按书中顺序）里最后一张位置不晚于 [position] 的插图下标；一张都没
/// 到为 -1。
int lastReachedLyricsIllustration(
  List<LyricsIllustration> items,
  LyricsBookPosition position,
) {
  int lo = 0;
  int hi = items.length;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    if (items[mid].position <= position) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo - 1;
}

// ---------------------------------------------------------------------------
// 状态机
// ---------------------------------------------------------------------------

/// 歌词模式播放走过插图时怎么提示（偏好 `lyrics_illustration_cue`）。
enum LyricsIllustrationCue {
  /// 弹出插图卡并停留（默认，2026-10-31 用户拍板）：播放顺着走过插图时卡片自动
  /// 弹出，音频按「图片暂停」秒数（`imagePauseSec`）暂停，到点自动收起并继续。
  popup('popup'),

  /// 红点：封面位换成插图缩略图 + 提示点，不弹卡、不暂停（旧行为的轻量版）。
  dot('dot');

  const LyricsIllustrationCue(this.wire);

  /// 持久化值（冻结）。
  final String wire;

  /// 偏好值 → 提示方式；未知值 / 空串回落到默认 [popup]。
  static LyricsIllustrationCue fromWire(String? value) {
    for (final LyricsIllustrationCue cue in values) {
      if (cue.wire == value) return cue;
    }
    return popup;
  }
}

/// 两次观测之间音频前进不超过这么久，才算「顺着播过去」：拖进度条 / 跳章
/// 一下跨过好几张插图不该一张张弹出来，只静默更新「已听到」的范围。
const Duration kLyricsIllustrationNaturalAdvance = Duration(seconds: 90);

/// 插图卡弹出后**没有进入停留**时的展示时长，到点自动收起（插图位留缩略图 +
/// 提示点）。停留只在「图片暂停」> 0、连续播放、阅读器可见时才开始；其余经过插图
/// 的路径（图片暂停 0 秒、±10 秒 / 拖进度跨过插图、窗口不可见）此前没有任何收起
/// 逻辑，卡永久留在角落（反馈 yR5QF92EHO / BUG-4065）。这是展示时长，不是动效时长。
///
/// 时长跟「图片暂停」（插图停留秒数，[imagePauseSec]）走：用户把停留调成 12 秒，
/// 没进停留的卡也展示 12 秒，而不是另一套固定 5 秒。停留关着（0 秒）时用打开停留的
/// 默认秒数（[kAudiobookImagePauseOnSec]）——卡仍要自动收起
/// （BUG-4065），不能是 0 秒一闪而过。
Duration lyricsIllustrationCardDisplayDuration(int imagePauseSec) => Duration(
  seconds: imagePauseSec > 0 ? imagePauseSec : kAudiobookImagePauseOnSec,
);

/// 「弹出停留」的连续播放判据（纯函数）：两次观测之间是否是顺着播过去的。
///
/// 只认控制器登记的显式跳转标记（`AudiobookPlayerController.playbackJumpSerial`）：
/// 两次观测之间序号变了（[previousJumpSerial] != [currentJumpSerial]）就是跳过去的
/// ——拖进度条、±10 秒、上一句 / 下一句 / 点行跳转都在控制器里登记——不停留。
/// 另外须 [playing]，且音频没有往回走（[audioDeltaMs] < 0）。不拿墙钟与音频进度的
/// 差值去猜（调度抖动、倍速、后台节流都会让那种判据误判）。
bool isContinuousLyricsPlayback({
  required bool playing,
  required int previousJumpSerial,
  required int currentJumpSerial,
  required int audioDeltaMs,
}) {
  if (!playing || previousJumpSerial != currentJumpSerial) return false;
  return audioDeltaMs >= 0;
}

/// 歌词模式插图状态。
///
/// * [reached]：已听到的最后一张插图下标（-1 = 一张都没听到）。大图浏览列出
///   **全部**插图（反馈 wV1kvoLjI3，2026-11-24 维护者要求）；[reached] 之后、又没被
///   揭开过的插图是「未解锁」（[isLocked]），大图浏览里盖模糊遮罩、点一下揭开
///   （[reveal]），与阅读器「未读到的插图打码」同一套：揭开状态与阅读器共用
///   （[load] 的 `revealed` 种子 + [onReveal] 回写 `revealed_images`）。
/// * [shown]：插图位（横屏左栏 / 竖屏小方块）当前显示的插图；null = 显示封面。
///   插图位只放**已解锁**的插图（缩略图 / 插图卡不画遮罩，放未解锁的图等于剧透）。
/// * 已看过（[isSeen] / [shownUnseen]）：打开过大图（[markSeen]）或插图卡完整
///   展示过（弹卡后自动收起 / 停留结束 [closeCard]）的插图。缩略图的「新插图」
///   提示点只在插图位换上**没看过**的插图时出现。按插图 [LyricsIllustration.key]
///   记，完整展示后经 onReveal 与图集共享，缩略提示不写。
///
/// 播放顺着走过一张插图的位置时自动换上它并停住；用户 [dismiss] 才回封面。
class LyricsIllustrationController extends ChangeNotifier {
  List<LyricsIllustration> _items = const <LyricsIllustration>[];
  int _reached = -1;
  int? _shown;
  int? _lastAudioMs;
  bool _cardOpen = false;
  bool _rightToLeft = false;

  /// 已看过的插图（[LyricsIllustration.key]）。只增不减，[load] 也不清：同一
  /// 会话里重新装入同一批插图时，看过的仍算看过。
  final Set<String> _seen = <String>{};
  // A seek moves the playhead but does not imply that skipped artwork was displayed.
  bool _blurImages = false;
  final Set<String> _skipped = <String>{};
  final Map<(String, int, int), int> _indexByPosition =
      <(String, int, int), int>{};

  bool? unreadAt(EpubImageRef ref) {
    final int? index =
        _indexByPosition[(ref.revealKey, ref.chapterIndex, ref.charOffset)];
    return index == null ? null : _unread(index);
  }

  bool _unread(int index) =>
      index > _reached || _skipped.contains(_items[index].key);

  void syncReveal(String key, bool visible) {
    if (visible) {
      if (!_revealed.add(key)) return;
      _seen.add(key);
    } else {
      if (!_revealed.remove(key)) return;
      _seen.remove(key);
      final int? current = _shown;
      if (current != null && isLocked(current)) {
        _shown = null;
        _cardOpen = false;
        _cancelCardAutoClose();
      }
    }
    notifyListeners();
  }

  /// 顺着播放走过的插图：「图片模糊」开着时揭开并回写宿主，与正文音频跨过插图时揭开
  /// 遮罩（`__fushiRevealBlurredBetween`）同一语义——模糊防的是**没听到**的剧透，不能
  /// 把刚听到的图也锁住（BUG-6815：开着模糊时插图卡从不弹出）。不记为已看过：缩略图
  /// 的「新插图」提示点照常出现。模糊关着时没有遮罩可揭，不写。
  void _revealPlayedThrough(String key) {
    if (_blurImages && _revealed.add(key)) onReveal?.call(key);
  }

  bool _rememberSeen(int index) {
    if (isLocked(index)) return false;
    final String key = _items[index].key;
    if (!_seen.add(key)) return false;
    if (_revealed.add(key)) onReveal?.call(key);
    return true;
  }

  /// 已揭开的插图（[LyricsIllustration.key] = `EpubImageRef.revealKey`，与阅读器
  /// `revealed_images` 同一把 key）。只增不减。
  final Set<String> _revealed = <String>{};

  /// 用户在大图浏览里揭开一张未解锁插图时回调（参数是 key）：宿主据此写进阅读器的
  /// 揭开状态（内存集 + Drift），正文 / 插图册随之不再遮这张。
  ValueChanged<String>? onReveal;

  /// 卡片自动收起计时（[observe] 弹卡时起；停留接管 / 用户接手 / 收起时作废）。
  Timer? _cardAutoCloseTimer;

  /// 「图片暂停」秒数的读取口（播放器的 [AudiobookPlayerController.imagePauseSec]）。决定
  /// 弹卡后没进停留时多久自动收起（[cardAutoCloseAfter]）；null = 当作关着。弹卡那一刻
  /// 读值，用户中途改设置只影响之后弹出的卡。
  int Function()? imagePauseSec;

  /// 弹卡后没进停留时多久自动收起。
  Duration get cardAutoCloseAfter =>
      lyricsIllustrationCardDisplayDuration(imagePauseSec?.call() ?? 0);

  /// 顺着播放走过插图时是否自动弹出插图卡（[cardVisible]）。true = 「弹出停留」
  /// （偏好 `lyrics_illustration_cue` = popup，默认）；false = 「红点」：插图位只
  /// 换成缩略图 + 提示点，不弹卡。只影响**之后**的自动弹出，不收起已弹出的卡。
  bool autoOpenCard = true;

  /// 书按竖排从右往左读（阅读器 `writing_mode == vertical-rl`）：插图卡的翻页热区 /
  /// 箭头、大图浏览的滑动方向与 ← / → 键整体镜像——点左 = 下一张、点右 = 上一张，
  /// 与阅读器翻页一致（反馈 KhrrCkFteH）。
  bool get rightToLeft => _rightToLeft;
  set rightToLeft(bool value) {
    if (_rightToLeft == value) return;
    _rightToLeft = value;
    notifyListeners();
  }

  /// 插图卡（窄屏 / 新版宽屏缩略图上方的弹出卡）此刻是否显示：插图位有图且卡
  /// 没被收起。
  bool get cardVisible => _shown != null && _cardOpen;

  /// 插图表（按书中顺序）。
  List<LyricsIllustration> get items => _items;

  int get reached => _reached;

  int? get shown => _shown;

  /// 插图位上正在显示的插图；null = 封面。
  LyricsIllustration? get shownIllustration {
    final int? index = _shown;
    return index == null ? null : _items[index];
  }

  /// 第 [index] 张插图是否已看过（打开过大图或插图卡完整展示过）。
  bool isSeen(int index) =>
      index >= 0 && index < _items.length && _seen.contains(_items[index].key);

  /// 插图位上是一张还没看过的插图：缩略图据此画「新插图」提示点。
  bool get shownUnseen {
    final int? index = _shown;
    return index != null && !isSeen(index);
  }

  /// 把第 [index] 张记为已看过（大图浏览打开 / 翻到这一页时调用）。
  void markSeen(int index) {
    if (index < 0 || index >= _items.length) return;
    if (_rememberSeen(index)) notifyListeners();
  }

  /// 是否至少听到了一张插图（插图位的「最近一张」常态据此出现）。
  bool get hasReached => _reached >= 0;

  /// 第 [index] 张是否未解锁：还没听到（在 [reached] 之后）且没被揭开过。越界视为
  /// 未解锁（不给画）。
  bool isLocked(int index) {
    if (index < 0 || index >= _items.length) return true;
    return (_blurImages || _unread(index)) &&
        !_revealed.contains(_items[index].key);
  }

  /// 揭开第 [index] 张（大图浏览里点遮罩）：此后不再遮，并经 [onReveal] 回写宿主。
  void reveal(int index) {
    if (index < 0 || index >= _items.length) return;
    final String key = _items[index].key;
    if (!_revealed.add(key)) return;
    onReveal?.call(key);
    notifyListeners();
  }

  /// [from] 之前（[step] = -1）/ 之后（[step] = 1）最近的一张已解锁插图；没有为 null。
  int? _neighbourUnlocked(int from, int step) {
    for (int i = from + step; i >= 0 && i < _items.length; i += step) {
      if (!isLocked(i)) return i;
    }
    return null;
  }

  bool get canShowPrevious {
    final int? index = _shown;
    return index != null && _neighbourUnlocked(index, -1) != null;
  }

  bool get canShowNext {
    final int? index = _shown;
    return index != null && _neighbourUnlocked(index, 1) != null;
  }

  /// 装入插图表，并把 [position] 之前的插图记为已听到（**不**弹出——进歌词
  /// 模式时已经过去的插图不该一进来就盖住封面）。[position] 为 null 时下一次
  /// [observe] 只建立基线、不弹出。
  ///
  /// [revealed]：宿主已揭开的插图 key（阅读器 `revealed_images`），这些图即使没听到
  /// 也不遮。
  void load(
    List<LyricsIllustration> items, {
    LyricsBookPosition? position,
    Duration? audioPosition,
    Iterable<String> revealed = const <String>[],
    bool blurImages = false,
  }) {
    _items = List<LyricsIllustration>.unmodifiable(items);
    _blurImages = blurImages;
    _revealed.addAll(revealed);
    _seen.addAll(revealed);
    _indexByPosition.clear();
    for (int i = 0; i < _items.length; i++) {
      final LyricsIllustration item = _items[i];
      _indexByPosition[(
            item.key,
            item.position.chapter,
            item.position.offset,
          )] =
          i;
    }
    _reached = position == null
        ? -1
        : lastReachedLyricsIllustration(_items, position);
    _shown = null;
    _cardOpen = false;
    _cancelCardAutoClose();
    // 没有基线位置（进歌词模式时当前 cue 还解析不出来）时，第一次观测只当基线、
    // 不弹出：否则第一次 observe 会把书里第一张插图当成「刚走过」盖住封面。
    _lastAudioMs = position == null ? null : audioPosition?.inMilliseconds;
    notifyListeners();
  }

  /// 播放位置推进（cue 变化 / seek 时调用）。
  ///
  /// 顺着播（音频前进且不超过 [kLyricsIllustrationNaturalAdvance]）新走过插图时，
  /// 插图位换成新走过的**第一张**（连续几张彩页一起走过时从第一张看起，后面的
  /// 用「下一张」翻）；「图片模糊」开着时走过的这几张同时揭开（[_revealPlayedThrough]）。跳跃式的 seek 只更新已听到范围；往回 seek 把超出范围的
  /// 插图收回封面。
  ///
  /// 返回 true = 这一次是「顺着播新走过插图」并换上了它（[autoOpenCard] 时卡已
  /// 弹出）——调用方据此决定要不要停留。同一张插图一次经过只返回一次 true。
  bool observe(LyricsBookPosition position, {required Duration audioPosition}) {
    final int audioMs = audioPosition.inMilliseconds;
    final int? lastMs = _lastAudioMs;
    _lastAudioMs = audioMs;
    if (_items.isEmpty) return false;
    final int next = lastReachedLyricsIllustration(_items, position);
    if (next == _reached) return false;
    final bool natural =
        lastMs != null &&
        audioMs >= lastMs &&
        audioMs - lastMs <= kLyricsIllustrationNaturalAdvance.inMilliseconds;
    final int previous = _reached;
    _reached = next;
    bool revealed = false;
    if (next > previous) {
      for (int i = previous + 1; i <= next; i++) {
        if (natural) {
          _skipped.remove(_items[i].key);
          _revealPlayedThrough(_items[i].key);
        } else if (lastMs != null && !_seen.contains(_items[i].key)) {
          _skipped.add(_items[i].key);
        }
      }
      if (natural) {
        _shown = previous + 1;
        _cardOpen = autoOpenCard;
        revealed = true;
        // 弹卡与收起成对：先按展示时长计时，调用方真的开始停留时用
        // [holdCardOpen] 接管（停留结束再 [closeCard]）。
        _cancelCardAutoClose();
        if (_cardOpen) {
          _cardAutoCloseTimer = Timer(cardAutoCloseAfter, closeCard);
        }
      }
    } else {
      final int? shown = _shown;
      // 往回 seek 后插图位上的图又成了「未解锁」：收回封面（揭开过的不收）。
      if (shown != null && isLocked(shown)) {
        _shown = null;
        _cardOpen = false;
        _cancelCardAutoClose();
      }
    }
    notifyListeners();
    return revealed;
  }

  /// 回到封面（插图卡一起收起）。
  void dismiss() {
    _cancelCardAutoClose();
    if (_shown == null && !_cardOpen) return;
    _shown = null;
    _cardOpen = false;
    notifyListeners();
  }

  /// 只收起插图卡，插图位仍是这张插图的缩略图（点它还能看大图）。「弹出停留」
  /// 到点 / 展示时长到点自动收起走这里：卡已完整展示过，这张记为已看过，缩略图
  /// 不再带「新插图」提示点。
  void closeCard() {
    _cancelCardAutoClose();
    if (!_cardOpen) return;
    _cardOpen = false;
    final int? shown = _shown;
    if (shown != null) _rememberSeen(shown);
    notifyListeners();
  }

  /// 插图位显示第 [index] 张（夹到插图表范围内）；未解锁的不放上插图位（不动）。
  void showAt(int index) {
    if (_items.isEmpty) return;
    final int target = index.clamp(0, _items.length - 1);
    if (target == _shown || isLocked(target)) return;
    // 用户在翻看插图：不再自动收起，卡留到用户自己关。
    _cancelCardAutoClose();
    _shown = target;
    notifyListeners();
  }

  /// 打开插图大图浏览时从哪张看起：正在显示的那张，否则最近听到的那张，一张都
  /// 没听到时从第一张（遮着）看起；这本书没有插图为 null。
  int? get browseStart {
    if (_items.isEmpty) return null;
    return _shown ?? (_reached >= 0 ? _reached : 0);
  }

  void showPrevious() {
    final int? index = _shown;
    if (index == null) return;
    final int? target = _neighbourUnlocked(index, -1);
    if (target != null) showAt(target);
  }

  void showNext() {
    final int? index = _shown;
    if (index == null) return;
    final int? target = _neighbourUnlocked(index, 1);
    if (target != null) showAt(target);
  }

  /// 调用方开始了「停留」（播放器按图片暂停秒数停住）：卡的收起改由停留结束负责，
  /// 作废展示时长计时。
  void holdCardOpen() => _cancelCardAutoClose();

  /// 自动收起计时是否在走（测试用）。
  @visibleForTesting
  bool get debugCardAutoClosePending => _cardAutoCloseTimer != null;

  void _cancelCardAutoClose() {
    _cardAutoCloseTimer?.cancel();
    _cardAutoCloseTimer = null;
  }

  @override
  void dispose() {
    _cancelCardAutoClose();
    super.dispose();
  }
}
