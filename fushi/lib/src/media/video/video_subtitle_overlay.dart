export 'package:fushi/src/media/video/subtitle_font_names.dart'
    show assFontWeightFromSuffix;

import 'dart:async' show unawaited;
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        MatrixUtils,
        PaintingContext,
        PipelineOwner,
        RenderBox,
        RenderBoxContainerDefaultsMixin,
        RenderObject,
        RenderParagraph,
        RenderProxyBox;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:fushi/src/models/content_font_chain.dart';

import 'package:fushi/src/media/video/ass_font_metrics.dart';
import 'package:fushi/src/media/video/subtitle_font_names.dart';
import 'package:fushi/src/media/video/subtitle_pos_mapping.dart';
import 'package:fushi/src/media/video/subtitle_system_font_fallback.dart';
import 'package:fushi/src/media/video/subtitle_touch_lookup.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/media/video/video_subtitle_obscure_mode.dart';
import 'package:fushi/src/media/video/video_subtitle_style.dart';
import 'package:fushi/src/media/video/video_simultaneous_cues.dart'
    show subtitleAuthoredVerticalFraction;
import 'package:fushi/src/pages/implementations/font_preview/system_font_catalog.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi/src/lookup/hover_lookup_modifier.dart';
import 'package:fushi/src/utils/content_text_direction.dart';
import 'package:fushi/src/utils/shaped_lookup_text.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 命中字幕某字符的结果：整条字幕、被点 grapheme 下标、该字符的全局屏幕矩形、
/// **该字符所属的那条 cue**。与 [VideoSubtitleOverlay.onCharTap] 的回调四元组同构。
///
/// BUG-1592：[cue] 是新增的第四元。此前命中只回传文本，页面侧只能拿 `sentence` 反过来
/// 去**主字幕流**里按播放位置猜锚点 cue（[resolveVideoLookupAnchorCue]）——主字幕关掉、
/// 只开副字幕时主流为空，锚点恒 null，制卡区间塌成 `0..0`：句子音频空、封面回退到
/// `atSeconds=0.0` 抽出片头黑帧（用户报「制卡黑屏」）。命中项本来就诞生在「按 cue 渲染」
/// 的循环里，把 cue 一并带出即消灭「猜锚点」这一整类特殊情况：点哪条锚哪条，主 / 副 /
/// 重叠一视同仁（顺带修主副同开时点副字幕却锚到主字幕 cue 的错锚）。
typedef SubtitleCharHit = ({
  String sentence,
  int graphemeIndex,
  Rect charRect,
  AudioCue cue,
});

/// 给上层（查词浮层的 dismiss barrier）按全局坐标反查「点到的是哪个字幕字符」用的
/// 句柄。[VideoSubtitleOverlay] 在 build 时把自己的命中实现绑进来；上层持有同一个
/// 句柄对象、调 [hitTest]。常驻句柄、最近一次 build 的 overlay 覆盖绑定（全屏复用
/// 同一字幕 overlay 组件，故全屏路由会重新绑定其命中实现）。
///
/// 存在动机：查词浮层打开时，根 Overlay 的全屏 dismiss barrier 盖在字幕之上、会吞掉
/// 点击 → 点同句第二个词只会关栈+恢复播放，查不了第二个词。让 barrier 先用本句柄反查
/// 是否点到了字幕字符，是则切换查词（保持暂停），否则才 dismiss。
class VideoSubtitleHitTester {
  SubtitleCharHit? Function(Offset globalPos, {bool exactOnly})? _impl;

  void bindHitTest(
    SubtitleCharHit? Function(Offset globalPos, {bool exactOnly}) impl,
  ) => _impl = impl;

  /// [exactOnly]（BUG-910）：为 true 时只在点落在字形矩形内才命中，跳过手指友好的裙边
  /// 容差——查词浮层 dismiss barrier 用它区分「点空白想关闭」与「点字上想切词」。
  SubtitleCharHit? hitTest(Offset globalPos, {bool exactOnly = false}) =>
      _impl?.call(globalPos, exactOnly: exactOnly);

  // ── 字级选词光标视图（手柄查词，videoEnterCaret）────────────────────────
  //
  // 与 [bindHitTest] 同范式：overlay 每帧 build 把「按登记表下标读几何/命中」的实现
  // 绑进来，页面持同一句柄驱动选词光标（进入锚点、方向移动、A 确认查词）。光标本身
  // 只是页面持有的一个 entry 下标，几何真相源始终在 overlay 的字符登记表。

  int Function()? _entryCountImpl;
  SubtitleCharHit? Function(int entryIndex)? _entryHitImpl;
  List<Rect> Function()? _entryRectsImpl;
  int Function()? _caretAnchorImpl;

  void bindCaretView({
    required int Function() entryCount,
    required SubtitleCharHit? Function(int entryIndex) hitAt,
    required List<Rect> Function() entryRects,
    required int Function() anchorEntry,
  }) {
    _entryCountImpl = entryCount;
    _entryHitImpl = hitAt;
    _entryRectsImpl = entryRects;
    _caretAnchorImpl = anchorEntry;
  }

  /// 当前帧登记的字幕字符总数（主 + 副字幕活动集）。overlay 未绑定 / 无字幕时为 0。
  int caretEntryCount() => _entryCountImpl?.call() ?? 0;

  /// 按登记表下标取 (整句, grapheme 下标, 字符全局矩形)——选词光标 A 确认查词用，
  /// 复用点击查词的同一命中内核（[_charHitByEntryIndex]）。越界 / 模糊返回 null。
  SubtitleCharHit? caretHitAt(int entryIndex) =>
      _entryHitImpl?.call(entryIndex);

  /// 全部登记字符的全局矩形（模糊字符为 [Rect.zero]），供 [moveSubtitleCaretEntry]
  /// 做方向移动。
  List<Rect> caretEntryRects() => _entryRectsImpl?.call() ?? const <Rect>[];

  /// 进入选词模式的锚点下标：主字幕层第一个可见（非模糊）字符；主层全模糊/为空时
  /// 回退任意层第一个可见字符；无可选字符返回 -1（页面据此拒绝进入并提示）。
  int caretAnchorEntry() => _caretAnchorImpl?.call() ?? -1;
}

/// 让页面从字幕盒**之外**驱动主字幕「点击显形」的句柄（沉浸锁定态点画面任意处显示
/// 当前句，设计案 `docs/specs/2026-10-25-video-immersive-one-hand.md` §3.1）。与
/// [VideoSubtitleHitTester] 同范式：overlay 每帧 build 把实现绑进来，页面持同一对象调用。
///
/// 走的就是遮蔽热区那一条点击显形状态（随活动集换轮自动遮回），不另立显形态；
/// 是否该调由页面判（`videoImmersiveTapRevealsSubtitle`），这里只在主字幕确实开着
/// 遮蔽且允许临时显形时生效。
class VideoSubtitleRevealHandle {
  bool Function()? _toggleImpl;

  void bindToggle(bool Function() impl) => _toggleImpl = impl;

  /// 翻转主字幕的点击显形：遮着 → 显示当前句，已显示 → 遮回。返回是否真的翻转了
  /// （overlay 未绑定 / 主字幕没开遮蔽 / 关了临时显形时为 false）。
  bool toggleMainReveal() => _toggleImpl?.call() ?? false;
}

/// 选词光标的一次方向移动（手柄 D-pad / 键盘方向键，物理方向）。
enum SubtitleCaretMove { left, right, up, down }

/// 视频字幕上「正在查的词」的高亮范围（BUG-2091）——与阅读器正文查词后高亮被查词
/// 同语义。锚在 cue 身份（[sentence] + [cueStartMs]）加该 cue 内的 grapheme 区间
/// `[graphemeStart, graphemeStart + graphemeCount)`。用文本+起点而非对象同一性匹配：
/// 主/副字幕流、字幕列表侧栏与 overlay 各自持有的 cue 实例可能不同，但文本+起点唯一。
/// 纯值对象，页面按「弹窗栈是否可见」派生传入（栈空即 null），不另存布尔镜像。
@immutable
class SubtitleLookupHighlight {
  const SubtitleLookupHighlight({
    required this.sentence,
    required this.cueStartMs,
    required this.graphemeStart,
    required this.graphemeCount,
  });

  final String sentence;
  final int cueStartMs;
  final int graphemeStart;
  final int graphemeCount;

  /// 该 cue 的第 [graphemeIndex] 个字位是否落在高亮区间内。
  bool covers({
    required String sentence,
    required int cueStartMs,
    required int graphemeIndex,
  }) =>
      graphemeCount > 0 &&
      cueStartMs == this.cueStartMs &&
      sentence == this.sentence &&
      graphemeIndex >= graphemeStart &&
      graphemeIndex < graphemeStart + graphemeCount;

  bool isFirst(int graphemeIndex) => graphemeIndex == graphemeStart;

  bool isLast(int graphemeIndex) =>
      graphemeIndex == graphemeStart + graphemeCount - 1;

  @override
  bool operator ==(Object other) =>
      other is SubtitleLookupHighlight &&
      other.sentence == sentence &&
      other.cueStartMs == cueStartMs &&
      other.graphemeStart == graphemeStart &&
      other.graphemeCount == graphemeCount;

  @override
  int get hashCode =>
      Object.hash(sentence, cueStartMs, graphemeStart, graphemeCount);
}

/// 一层字幕里**由谁**画查词高亮（BUG-3691）。返回按身份比较的 cue 集合。
///
/// [SubtitleLookupHighlight] 按「句文本 + 起点」认 cue，而特效 ASS 常把同一句拆成多条
/// 同文本、同起点、不同 `Layer` 的事件同位叠画（底层金色描边 + 上层白字、渐变 / 卡拉 OK
/// 用 `\clip` 拼色……）。逐条都认领高亮时，底色在每一层的描边遍各画一次：半透明主题色
/// 叠成近乎不透明，且上层那份画在**下层填充遍之上**——蓝块压住下层字形（用户截图：
/// 「心臓をノックしている」两层字幕上，被查字整块被蓝色盖住）。
///
/// 规则（[cuesInPaintOrder] 须是实际绘制顺序，先画的在下）：
/// * 有不带裁剪的同身份 cue：只由**最先画**的那条认领——它的描边遍是这一组里最底的一层，
///   高亮因此垫在所有层的字形之下，且只画一次。
/// * 全部都带 `\clip`（左右分屏卡拉 OK：两条同文本事件各裁半边拼成一行，BUG-1775）：
///   每个**不同**裁剪窗的最底一条各认领一次。裁剪窗互不重叠，拼起来仍是整段高亮，
///   不会因为只认一条而只剩半边；同一裁剪窗的重复事件仍只画一次。
///
/// [clipKeyOf] 返回 cue 的裁剪指纹（无裁剪 / 不尊重 .ass 样式时为 null）。
@visibleForTesting
Set<AudioCue> resolveLookupHighlightOwners({
  required SubtitleLookupHighlight? highlight,
  required Iterable<AudioCue> cuesInPaintOrder,
  required String? Function(AudioCue cue) clipKeyOf,
}) {
  final Set<AudioCue> owners = HashSet<AudioCue>.identity();
  if (highlight == null || highlight.graphemeCount <= 0) return owners;
  final Set<String> claimedClips = <String>{};
  for (final AudioCue cue in cuesInPaintOrder) {
    if (cue.startMs != highlight.cueStartMs || cue.text != highlight.sentence) {
      continue;
    }
    final String? clipKey = clipKeyOf(cue);
    if (clipKey == null) {
      return HashSet<AudioCue>.identity()..add(cue);
    }
    if (claimedClips.add(clipKey)) owners.add(cue);
  }
  return owners;
}

/// 在一组字符矩形里按物理方向移动选词光标（纯函数，可测）。
///
/// [rects] 是 overlay 当前帧全部登记字符的全局矩形（模糊字符为 [Rect.zero]，恒跳过）；
/// [current] 是当前光标 entry 下标。返回移动后的下标；无处可去（行首再左 / 末字再右 /
/// 已是最上/下一行）或输入非法时返回 [current] 原地不动——光标绝不越界、绝不消失。
///
/// 左/右 = 取**同一行**（垂直中心落在当前字符高度带内）水平方向紧邻的可见字符；
/// 行尽头原地不动（换行交给上/下，语义可预期、不绕圈）。
/// 上/下 = 先取该方向上**最近的行**（按垂直中心距离聚类），行内取水平中心最近者——
/// 与全局焦点遍历的方向语义一致，跨主/副字幕层也成立（几何驱动，不关心层归属）。
int moveSubtitleCaretEntry(
  List<Rect> rects,
  int current,
  SubtitleCaretMove move,
) {
  if (current < 0 || current >= rects.length) return current;
  final Rect cur = rects[current];
  if (cur == Rect.zero) return current;

  bool sameRow(Rect r) =>
      (r.center.dy - cur.center.dy).abs() < (cur.height + r.height) / 4;

  switch (move) {
    case SubtitleCaretMove.left:
    case SubtitleCaretMove.right:
      // 同一行内：取水平方向紧邻的可见字符（按几何位置，不依赖登记序——重叠 cue
      // 的登记序与视觉序可能不同）。
      final bool forward = move == SubtitleCaretMove.right;
      int best = -1;
      double bestDx = double.infinity;
      for (int i = 0; i < rects.length; i++) {
        if (i == current) continue;
        final Rect r = rects[i];
        if (r == Rect.zero || !sameRow(r)) continue;
        final double dx = forward
            ? r.center.dx - cur.center.dx
            : cur.center.dx - r.center.dx;
        if (dx <= 0) continue;
        if (dx < bestDx) {
          bestDx = dx;
          best = i;
        }
      }
      // 行尽头：原地不动（换行交给上/下方向键）。
      return best >= 0 ? best : current;
    case SubtitleCaretMove.up:
    case SubtitleCaretMove.down:
      return _nearestInDirection(
        rects,
        current,
        cur,
        vertical: true,
        positive: move == SubtitleCaretMove.down,
      );
  }
}

/// [moveSubtitleCaretEntry] 的跨行/跨盒兜底：在 [vertical] 轴的 [positive] 方向上找
/// 「主轴最近的一行/一列，行列内副轴中心最近」的可见字符；该方向没有任何字符返回
/// [current]。
int _nearestInDirection(
  List<Rect> rects,
  int current,
  Rect cur, {
  required bool vertical,
  required bool positive,
}) {
  int best = -1;
  double bestMajor = double.infinity;
  double bestMinor = double.infinity;
  for (int i = 0; i < rects.length; i++) {
    if (i == current) continue;
    final Rect r = rects[i];
    if (r == Rect.zero) continue;
    final double major = vertical
        ? (positive ? r.center.dy - cur.center.dy : cur.center.dy - r.center.dy)
        : (positive
              ? r.center.dx - cur.center.dx
              : cur.center.dx - r.center.dx);
    // 主轴必须真的在目标方向上（至少越过半个字符高/宽，排除同行/同列邻居）。
    final double minStep = vertical ? cur.height / 2 : cur.width / 2;
    if (major < minStep) continue;
    final double minor = vertical
        ? (r.center.dx - cur.center.dx).abs()
        : (r.center.dy - cur.center.dy).abs();
    // 先比主轴（最近的行/列），主轴几乎相同（同一行内）再比副轴。
    if (major < bestMajor - 0.5 ||
        ((major - bestMajor).abs() <= 0.5 && minor < bestMinor)) {
      bestMajor = major;
      bestMinor = minor;
      best = i;
    }
  }
  return best >= 0 ? best : current;
}

/// 按全局坐标在一组字符屏幕矩形里反查命中的字符下标（纯函数，可测）。
///
/// TODO-916 症状④：字幕字符之间有 [Wrap] 间隙 + 描边层不计入命中盒，落在字缝/描边
/// 外缘的点用「精确 [Rect.contains]」会全 miss、查不到词。两段判据消除 miss：
/// 1. 先精确包含：命中第一个 `contains(point)` 的字符（旧行为，零容差时等价）。
/// 2. 未命中则取**距点击点最近**的字符，且仅当该点落在该字符的兜底容差区内才采纳。
///
/// 容差**方向感知**（BUG-825）：字缝在**水平**方向（同一行字符间的 [Wrap] 间隙），
/// 描边只是四周薄薄一圈。故容差用椭圆而非各向同性圆——
/// - 水平半轴 [minTolerance]/半字宽取大：跨字缝兜底（TODO-916/971，36px 字半字宽≈18px）；
/// - 垂直半轴 [edgeTolerance] 只放描边级几像素：字身外上下只需覆盖描边外缘。
///
/// 旧实现用各向同性容差 `clamp(半字宽, 10px, ∞)`，把**水平**半字宽（≈18px）原样用到
/// **垂直向下**，会向下溢出盖住紧贴字幕下方的视频进度条（seek bar）——用户 tap 进度条
/// 顶部一条带时被顶层字幕识别器赢走竞技场，暂停视频 + 弹查词、seek 被吞（BUG-825）。
/// 垂直方向本就不该放半字宽的裙边。
///
/// [exactOnly] 为 true 时**只跑精确包含**、跳过第二段兜底容差（BUG-910）：查词/悬停要
/// 手指友好的宽容差（默认 false），但查词浮层的 dismiss barrier 判「关闭 vs 切词」不能用
/// 这套 halo——字幕行周围约 18px 水平裙边被吃成「命中字幕」会把「点空白想关闭」误判成
/// 「切词重查」，暂停冻结字幕下反复重查同一句。barrier 用 [exactOnly]=true 只在点**落在
/// 字形矩形内**才算切词，落 halo 空白照常 dismiss+续播（恢复 BUG-410 备注承诺的「落纯
/// 空白正常」，同时不动查词的宽容差）。
///
/// [Rect.zero]（无 RenderBox 的字符）跳过。无任何有效矩形或全部超容差时返回 -1。
@visibleForTesting
int resolveSubtitleCharHit(
  List<Rect> charRects,
  Offset point, {
  // TODO-971：手指比 6px 宽，旧 6.0 下手机字幕点词常落在字缝/描边外缘 miss。
  // 放宽到 10.0，字缝/描边一字之内更易兜底命中（仍夹半字宽，不跨到隔壁字）。
  double minTolerance = 10.0,
  // BUG-825：垂直兜底半轴。字身外上下只需覆盖描边外缘（默认软阴影半径 3px + 手指余量），
  // 远小于水平半字宽——避免向下溢出到紧贴字幕下方的进度条轨道。
  double edgeTolerance = 6.0,
  // BUG-910：仅精确包含，跳过第二段裙边容差（barrier 关闭判定用）。
  bool exactOnly = false,
}) {
  // 第一段：精确包含。
  for (int i = 0; i < charRects.length; i++) {
    final Rect r = charRects[i];
    if (r == Rect.zero) continue;
    if (r.contains(point)) return i;
  }
  // exactOnly：不跑裙边兜底——点在字形外一律 miss（barrier 据此 dismiss，不误判切词）。
  if (exactOnly) return -1;
  // 第二段：最近字符兜底（在该字符的方向感知椭圆容差区内）。
  int bestIndex = -1;
  double bestDistance = double.infinity;
  for (int i = 0; i < charRects.length; i++) {
    final Rect r = charRects[i];
    if (r == Rect.zero) continue;
    final double dx = (point.dx.clamp(r.left, r.right)) - point.dx;
    final double dy = (point.dy.clamp(r.top, r.bottom)) - point.dy;
    // 用欧氏距离在多个候选里选**最近**的（水平相邻字符的取舍与旧行为一致）。
    final double distance = (dx * dx + dy * dy);
    if (distance >= bestDistance) continue;
    // 椭圆判据：水平半轴放宽跨字缝、垂直半轴收紧只覆盖描边（BUG-825）。
    final double toleranceX = (r.width / 2)
        .clamp(minTolerance, double.infinity)
        .toDouble();
    final double nx = dx / toleranceX;
    final double ny = dy / edgeTolerance;
    if (nx * nx + ny * ny <= 1.0) {
      bestDistance = distance;
      bestIndex = i;
    }
  }
  return bestIndex;
}

/// libass 把 ASS `\blur` 值换算成高斯半径时乘的常数 `2 / sqrt(ln 256)`（≈0.8493）。见
/// libass `ass_render.c`：`blur_radius_scale = 2 / sqrt(log(256))`，最终下发给高斯的半径 =
/// `\blur 值 × (显示/PlayRes 缩放) × blur_radius_scale`。**ASS 的 `\blur` 数值不是直接的高斯
/// sigma**——少了这个因子就比 mpv/libass 明显偏糊（约 1/0.8493 ≈ 1.18×）。
final double kLibassBlurRadiusScale = 2 / math.sqrt(math.log(256));

/// 把 ASS `Outline`/`\bord`（**向外扩的描边半径**，已按 PlayRes 缩放成逻辑像素）换算成
/// Flutter 居中 stroke 的 `strokeWidth`（BUG-897）：libass 用 FreeType stroker 沿字形
/// 轮廓**向外**描 [outlinePx] 半径（`FT_Glyph_StrokeBorder`，可见描边=完整半径）；
/// Flutter `PaintingStyle.stroke` 沿轮廓**居中**描，内半边被上层 fill 盖住，可见只剩
/// `strokeWidth/2`——必须 ×2 才与 mpv/libass 同宽（旧实现直接把半径当 strokeWidth，
/// 描边恒比 mpv 细一半，用户报「描边偏细」）。<=0（含 `Outline:0` 明示无描边）返回 0
/// （不画描边层——旧实现被 `clamp(0.5,…)` 强制成 0.5px 细边，mpv 则完全不画）。
@visibleForTesting
double assOutlineStrokeWidth(double outlinePx) =>
    outlinePx <= 0 ? 0 : outlinePx * 2;

/// 把 ASS `\blur` 值 [blurValue] 换算成 Flutter 高斯模糊 sigma（逻辑像素），对齐 libass/mpv：
/// `sigma = blurValue × [assFontScale]（显示区高 / PlayResY）× [kLibassBlurRadiusScale]`，
/// 再夹到 [0, 24]（防 PlayResY 异常时糊爆）。纯函数，overlay 渲染与单测共享真相源。
///
/// 此前 overlay 漏乘 [kLibassBlurRadiusScale]，把 `\blur` 值当 sigma 直接 × 缩放，导致比
/// mpv 明显偏糊（用户报「一条清晰一条发虚」的发虚那条来自字幕自带 `\blur4`，且比 mpv 更糊）。
@visibleForTesting
double assBlurValueToSigma(double blurValue, double assFontScale) {
  final double sigma = blurValue * assFontScale * kLibassBlurRadiusScale;
  return sigma < 0 ? 0 : (sigma > 24 ? 24 : sigma);
}

/// [SubtitleClip] 的值指纹（BUG-1775）：同值裁剪 → 同串。分组键与 [_clipGroup] 的
/// 「组内同裁剪才真裁」判据共用，使值相等但对象不同的 clip（同一特效拆多条 Dialogue）
/// 不因 identity 差异而整组放弃裁剪。分数坐标截 4 位小数（与 \pos 分组键同精度）。
@visibleForTesting
String clipGroupFingerprint(SubtitleClip clip) {
  final StringBuffer b = StringBuffer(clip.inverse ? 'i' : 'n');
  for (final SubtitleClipSegment s in clip.segments) {
    b
      ..write(';')
      ..write(s.op.index)
      ..write(',')
      ..write(s.x1.toStringAsFixed(4))
      ..write(',')
      ..write(s.y1.toStringAsFixed(4));
    if (s.op == SubtitleClipOp.cubic) {
      b
        ..write(',')
        ..write(s.x2.toStringAsFixed(4))
        ..write(',')
        ..write(s.y2.toStringAsFixed(4))
        ..write(',')
        ..write(s.x3.toStringAsFixed(4))
        ..write(',')
        ..write(s.y3.toStringAsFixed(4));
    }
  }
  return b.toString();
}

/// 无 `\pos`/`\move` 但带静态 `\clip` 的 ASS 事件的**帧空间锚点分数**（BUG-1775）。
///
/// `\clip` 的矩形/路径映射在 fit:contain 视频内容矩形上（[_AssClipClipper]），而无 \pos
/// 的普通 cue 此前按「用户底距 + 控制条避让」定位在**容器**坐标——两套几何脱节，字幕盒
/// 可以滑出作者的裁剪窗：左右分屏卡拉OK（两条同文本事件各 \clip 半边、不同 Layer 同位
/// 叠画拼成一行）被拆成两处错位片段，clip 竖向边带还会把字形拦腰裁半。libass 里排版与
/// 裁剪同在帧空间：无 \pos 事件的锚点由 Alignment + Margin 对帧定位——
/// 水平 左=MarginL / 居中=帧中心+(L-R)/2 / 右=1-MarginR；竖直 顶=MarginV / 中=0.5
/// （MarginV 不参与）/ 底=1-MarginV。Margin 是 PlayRes 像素，缺 PlayRes 或无边距按 0。
/// 返回分数与 `\pos` 同构，直接喂 [mapPosFractionToContainer] 走绝对定位。
@visibleForTesting
SubtitlePos resolveClipCueAnchorFraction(SubtitleMarkup markup) {
  final SubtitleAnchor a =
      markup.anchor ??
      const SubtitleAnchor(SubtitleVAlign.bottom, SubtitleHAlign.center);
  double frac(double? margin, double? playRes) =>
      (margin != null && margin > 0 && playRes != null && playRes > 0)
      ? margin / playRes
      : 0;
  final double ml = frac(markup.cueStyle?.marginL, markup.playResX);
  final double mr = frac(markup.cueStyle?.marginR, markup.playResX);
  final double mv = frac(markup.cueStyle?.marginV, markup.playResY);
  final double xf = switch (a.horizontal) {
    SubtitleHAlign.left => ml,
    SubtitleHAlign.center => 0.5 + (ml - mr) / 2,
    SubtitleHAlign.right => 1 - mr,
  };
  final double yf = switch (a.vertical) {
    SubtitleVAlign.top => mv,
    SubtitleVAlign.middle => 0.5,
    SubtitleVAlign.bottom => 1 - mv,
  };
  return SubtitlePos(xf, yf);
}

/// 视频底部当前句字幕 overlay；监听 [VideoPlayerController.currentCue]。
///
/// 字幕逐字符可点击：点击第 [int] 个 grapheme 时回调
/// `(sentence, graphemeIndex, charRect)`，调用方据此从该位置起取词查词（最长匹配
/// 交给 FushiDicts），并用 [charRect]（被点字符的全局屏幕矩形）把查词浮层定位到
/// 字符附近。非字符区域不拦截指针，让底层 media_kit 控制（点击显隐控制条）正常工作。
///
/// [blurEnabled] 为听力沉浸模式：字幕默认打码（[ImageFiltered] 高斯模糊），桌面悬停
/// （[MouseRegion]）或移动端点击右上角「显形」热区后变清晰，再次移开/点击恢复。
/// 默认关闭，关闭时与历史外观完全一致。
///
/// [subtitleHidden] 是遮蔽的另一种视觉（[Opacity] 为 0：布局照常、不绘制），与
/// [blurEnabled] 共用同一套显形状态机——悬停 / 点击同样能把隐藏的字幕临时唤出来。
/// 两种遮蔽都**不是**「把 cue 从树上摘掉」：摘掉就没有几何可悬停了。
class VideoSubtitleOverlay extends StatefulWidget {
  const VideoSubtitleOverlay({
    required this.controller,
    this.onCharTap,
    this.touchLookup = SubtitleTouchLookup.tapOnly,
    this.onCharHover,
    this.hoverAutoLookupEnabled = false,
    this.hoverLookupModifier = HoverLookupModifier.shift,
    this.onHoverChanged,
    this.hitTester,
    this.revealHandle,
    this.caretEntryIndex,
    this.lookupHighlight,
    this.isCueFavorited,
    this.blurEnabled = false,
    this.subtitleHidden = false,
    this.secondaryBlurEnabled = false,
    this.secondaryHidden = false,
    this.obscureRevealOnInteraction = true,
    this.secondaryObscureRevealOnInteraction = true,
    this.lookupPopupVisible = false,
    this.revealWhileControlsVisible = false,
    this.fontSize = 36,
    this.textColor,
    this.fontWeight = VideoSubtitleStyle.defaultFontWeight,
    this.shadowColor,
    this.shadowThickness = VideoSubtitleStyle.defaultShadowThickness,
    this.outlineColor = kDefaultSubtitleOutlineColor,
    this.outlineThickness = 0,
    this.backgroundColor,
    this.backgroundOpacity = 0,
    this.bottomPadding = 75,
    this.secondaryBottomPadding,
    this.mainAnchor = SubtitleLayerVAnchor.bottom,
    this.secondaryAnchor,
    this.dragAdjustEnabled = false,
    this.onDragAdjustEnd,
    this.controlsVisible,
    this.controlsBottomReserve = kVideoControlsBottomReserve,
    this.controlsTopReserve = kVideoControlsTopReserve,
    this.fontFamily,
    this.contentLanguage,
    this.respectAssStyle = false,
    super.key,
  });

  final VideoPlayerController controller;

  /// 点击字幕第 [graphemeIndex] 个字符时回调，[sentence] 为整条字幕文本，
  /// [charRect] 为被点字符在全局坐标系下的矩形（弹窗定位用），[cue] 为该字符所属的
  /// 那条 cue（BUG-1592：制卡区间/句子音频的锚点，主副字幕同一口径，见 [SubtitleCharHit]）。
  final void Function(
    String sentence,
    int graphemeIndex,
    Rect charRect,
    AudioCue cue,
  )?
  onCharTap;

  /// 触摸指针用哪个手势触发 [onCharTap]，以及落在字上但不查词的单击交给谁
  /// （[SubtitleTouchLookup]）。鼠标恒为单击。
  final SubtitleTouchLookup touchLookup;

  /// 桌面 Shift-鼠标悬停查词（TODO-756a，与阅读器 `onShiftHover` 同语义）。按住 Shift 时鼠标
  /// 在字幕字符上移动即回调 `(sentence, graphemeIndex, charRect)`——与 [onCharTap] **同一条
  /// 查词链路**（页面侧都走 `_handleSubtitleLookupTap` → `_lookupAt`），故点击查词与 Shift-悬停
  /// 查词行为一致、零重写。命中节流（8px 阈值 + 同一字符不重复触发）由本组件内部承载，避免每帧
  /// hover 都查词。非 Shift 悬停 / 模糊态 / 空句不触发（与点击不查词一致）。null（移动端 / 测试 /
  /// 无控制条场景）= 不挂 Shift-悬停通道，外观与历史一致。
  final void Function(
    String sentence,
    int graphemeIndex,
    Rect charRect,
    AudioCue cue,
  )?
  onCharHover;

  /// TODO-756b：是否“鼠标悬停即自动查词”。true 时 [_handleShiftHover] 不再要求按住
  /// Shift，纯悬停划过字幕字符即经 [onCharHover] 查词；false 时退回 756a 的
  /// Shift+悬停门控。由页面侧从 `ReaderFushiSource.instance.hoverAutoLookup` 传入。
  /// 移动端无 OS hover，本标志为何值都不产生 hover 事件、自然不触发。
  final bool hoverAutoLookupEnabled;

  /// 悬停查词按住的键（设置「悬停查词按键」）。
  final HoverLookupModifier hoverLookupModifier;

  /// 鼠标进 / 出**字幕盒本身**（非整片视频区）时回调（BUG-283）。桌面用：字幕盒覆盖在
  /// media_kit 控制条之上，鼠标停字幕上读字 / 查词时，media_kit 控制条 2s 自动隐藏会让
  /// 画面光标被 `hideMouseOnControlsRemoval` 隐藏（用户报「鼠标放字幕上消失」）。页面据
  /// 本回调在 hover 字幕时唤回光标 + 续命控制条。null（测试 / 有声书 / 无控制条）= 不挂。
  final void Function(bool hovering)? onHoverChanged;

  /// 可选的字符命中句柄：build 时把按全局坐标反查字符的实现绑进来，供查词浮层的
  /// dismiss barrier「点同句换词保持暂停」用（见 [VideoSubtitleHitTester]）。
  final VideoSubtitleHitTester? hitTester;

  /// 可选的外部显形句柄：build 时把「翻转主字幕点击显形」绑进来，供页面在沉浸锁定态
  /// 点画面任意处时显示 / 遮回当前句（见 [VideoSubtitleRevealHandle]）。null = 不挂。
  final VideoSubtitleRevealHandle? revealHandle;

  /// 选词光标（手柄查词，videoEnterCaret）当前停在的登记表下标；null = 光标未激活。
  /// 命中该下标的字符外画一圈主题色光标环（与阅读器 fushiCaret 环同语义）。下标由
  /// 页面驱动（进入锚点 / [moveSubtitleCaretEntry] 移动），几何真相源在本 overlay 的
  /// 登记表；越界（cue 已切换等）不画环，页面在下一次输入时重锚。
  final int? caretEntryIndex;

  /// 正在查的词在字幕上的高亮范围（BUG-2091）；null = 不高亮。页面按弹窗栈可见性
  /// 派生：栈空传 null，换词传新范围。命中区间内的非模糊字形由
  /// [ShapedParagraphDecoration] 在字形之下绘底色（不改布局几何）。
  final SubtitleLookupHighlight? lookupHighlight;

  /// 当前字幕句是否已收藏（TODO-301 / BUG-264）。非 null 时，当前句已收藏会在字幕盒
  /// 起始处显示一枚实心星标记（与字幕列表行的收藏标记同语义）。null（测试 / 有声书等
  /// 无收藏数据源场景）= 不显示标记，外观与历史像素级一致。
  final bool Function(AudioCue cue)? isCueFavorited;

  /// 听力沉浸：字幕默认模糊，悬停/点击显形。
  final bool blurEnabled;

  /// 遮蔽模式「隐藏」（TODO-840 Part B）：为 true 时主字幕**布局照常但不绘制**
  /// （[Opacity] 为 0），与 [blurEnabled] 正交且优先级更高（两者来自互斥的
  /// [VideoSubtitleObscureMode]，页面侧映射保证不会同时为 true，但即便同时为 true 也
  /// 以隐藏为准）。默认 false = 不隐藏，外观与历史一致。
  ///
  /// **不是「整条不渲染」**：初版把 cue 从活动集里清空，屏幕上于是没有任何 widget，
  /// 鼠标无处可悬停——用户报「隐藏了鼠标放上去也不显示」。改为保留几何后，隐藏与模糊
  /// 共用同一套显形通道（桌面 [MouseRegion] 悬停 / 移动端点击热区），移开即复原。
  /// 未显形时不登记查词命中（看不见的字不可点选），仍不影响查词浮层 / 字幕列表 /
  /// cue 同步等其它文本通道。
  ///
  /// BUG-2198：与 [blurEnabled] 一样只在**用户没在看**时遮蔽——暂停（含查词自动暂停）
  /// 时字幕照常显示、字符也照常可点选查词，恢复播放即自动遮回去。BUG-2235：查词浮层
  /// 开着（[lookupPopupVisible]）也算「在看」，浮层里「重播本句」起播不再遮回去。
  final bool subtitleHidden;

  /// 副字幕「模糊」（TODO-1382，镜像 [blurEnabled]）：为 true 时**副字幕层**默认高斯模糊，
  /// 悬停/点击显形。与主字幕 [blurEnabled] 相互独立（各有独立 reveal 态）。默认 false。
  final bool secondaryBlurEnabled;

  /// 副字幕「隐藏」（TODO-1382，镜像 [subtitleHidden]）：为 true 时副字幕层布局照常但
  /// 不绘制（[Opacity] 为 0），与 [secondaryBlurEnabled] 正交且优先级更高。默认 false。
  /// 与主字幕同构：悬停 / 点击可临时显形，未显形时不登记查词命中。隐藏只针对副字幕
  /// overlay，不影响查词 / 字幕列表 / cue 同步等其它通道。BUG-2198：同样只在播放中
  /// 遮蔽（暂停 / 查词浮层开着时显示），与 [subtitleHidden] 一条门。
  final bool secondaryHidden;

  /// 遮蔽态是否允许「临时显形」（默认 true = 历史行为）。
  ///
  /// 显形原本是遮蔽的内建行为、用户关不掉：听力沉浸时鼠标恰好停在字幕上、或移动端
  /// 手指扫过盒面，一次误触就把这句的遮蔽废掉。本开关把「遮什么」（模糊 / 隐藏，
  /// [blurEnabled] / [subtitleHidden]）与「能不能临时看一眼」拆成两个正交维度，关掉后
  /// 遮蔽在整句期间恒定生效。
  ///
  /// 门控落在**显形的全部来源**上（BUG-2256）：悬停（[MouseRegion] 的 onEnter/onExit）、
  /// 点击（遮蔽态热区的 onTap），以及自动显形的暂停 / 查词浮层（`userIsReading`，见
  /// [_buildSubtitleLayer]）。只堵前两者会让开关半失效——用户关掉后照旧「一暂停字幕
  /// 就冒出来」。热区本身照常挂——它还负责拦掉落在盒面上的字符点击（隐藏
  /// 态字符仍登记在查词表里，撤掉热区就成了「点不可见的字也能查词」）。本开关只管
  /// **主字幕**层，副字幕层见 [secondaryObscureRevealOnInteraction]。
  final bool obscureRevealOnInteraction;

  /// 副字幕层的「临时显形」开关，语义与门控来源同 [obscureRevealOnInteraction]。
  /// 用户要求主 / 副分开配置（常见用法：主字幕暂停时显形，副字幕（翻译）始终遮住）。
  final bool secondaryObscureRevealOnInteraction;

  /// 查词会话此刻是否还开着：查词浮层栈有可见层（BUG-2235，页面侧 `_hasVisiblePopup`）
  /// 或字级选词光标在字幕上（`_videoCaretActive`）。
  ///
  /// 遮蔽让位的真值是「用户已经停下来在看这句」，[VideoPlayerController.isPlaying]
  /// 只是它的**近似**：查词浮层顶栏的「重播本句」（`_replayLookupCue`）会把播放拉起来，
  /// 于是 BUG-2198 刚让位的字幕在重播那几秒里又被遮回去——用户正对着浮层核对原句，
  /// 字幕却当场消失，同一条门还连带把字符命中登记（`registerHits`）关掉、点都点不到。
  /// 查词会话期间字幕恒定让位，关栈下一帧自动遮回去。
  /// false（有声书 / 测试 / 无查词浮层的宿主）= 只由播放状态决定，行为与历史一致。
  final bool lookupPopupVisible;

  /// 控制条（进度条）显示期间遮蔽也让位（aJqIVUPxnd，移动端）。
  ///
  /// 触屏没有悬停；隐藏态字幕不绘制，点击热区也就无从找起——用户点开进度条想看一眼
  /// 这句，字幕仍然不在。为 true 时 [controlsVisible] 为真即算「用户在看」，与暂停 /
  /// 查词浮层同一条门（[videoSubtitleViewerIsLooking]，同样受该层显形开关管），控制条
  /// 自动收起即遮回去。桌面传 false：鼠标一动控制条就出来，那等于遮蔽失效（桌面另有
  /// 悬停显形）。[controlsVisible] 为 null 时本开关无效。
  final bool revealWhileControlsVisible;

  /// 字幕字号（外观设置）。
  final double fontSize;

  /// 字幕文字颜色（外观设置）。
  final Color? textColor;

  /// 字幕字重（CSS numeric weight 100..900；默认 400 常规，与 mpv `--sub-bold=no` 对齐）。
  final int fontWeight;

  /// 字幕阴影颜色。
  final Color? shadowColor;

  /// 字幕阴影粗细；asbplayer 默认 3px。
  final double shadowThickness;

  /// 统一外观的**真描边**颜色（#xif6-gtSz7）。只在非「尊重 .ass」路径生效。
  final Color outlineColor;

  /// 统一外观的描边粗细（逻辑像素）；0 = 不描边（默认，历史外观）。
  final double outlineThickness;

  /// 字幕背景颜色。
  final Color? backgroundColor;

  /// 字幕背景不透明度 0..1（外观设置；历史值 0.54 = Colors.black54）。
  final double backgroundOpacity;

  /// 字幕距底部的**用户位置**（外观设置）。控制条避让不含在此值里——TODO-129 起由
  /// [controlsVisible] 在控制条可见时对 [controlsBottomReserve] 取下限（max），此处只是
  /// 用户手选的基线位置。
  final double bottomPadding;

  /// 副字幕层的**独立**位置基线（[VideoSubtitleStyle.secondaryBottomPadding]）。
  ///
  /// null = 跟随 [bottomPadding]（历史行为）。非 null 时副字幕层的锚点边距改用本值：
  /// 强制置顶的纯 SRT 副字幕用它当**顶距**，带自带底部锚点的副字幕用它当底距。主字幕层
  /// 恒用 [bottomPadding]，两层不再互相牵动（此前共用一个字段，调主字幕位置会把副字幕
  /// 一起挪走）。控制条 / 顶栏避让照旧对各自基线取下限（max），语义不变。
  final double? secondaryBottomPadding;

  /// 主字幕层的用户垂直锚定（TODO-2838，[VideoSubtitleStyle.mainAnchor]）。
  /// [SubtitleLayerVAnchor.bottom]（默认）= 历史底部基线路径；[SubtitleLayerVAnchor.top]
  /// 时主字幕强制置顶、[bottomPadding] 语义变为离顶距离（镜像副字幕 forceTop 路径）。
  /// 与 ASS 自带位置的优先级见 [resolveLayerForcedAnchor]。
  final SubtitleLayerVAnchor mainAnchor;

  /// 副字幕层的用户垂直锚定（[VideoSubtitleStyle.secondaryAnchor]）。null = 自动取主层
  /// 对侧（主底 → 副顶，历史行为）；非 null = 用户拖拽落点显式指定。
  final SubtitleLayerVAnchor? secondaryAnchor;

  /// 「拖拽调整字幕位置」模式（TODO-2838）。为 true 时：字幕盒显示可拖边框指示、竖直
  /// 拖动实时预览位置（落点在上半屏 = 顶锚 + 离顶距离、下半屏 = 底锚 + 离底距离），
  /// 松手经 [onDragAdjustEnd] 回报；模式内**不再**触发查词点击 / Shift-悬停查词 / 听力
  /// 沉浸显形（指针面整体让给拖拽），退出后全部恢复。默认 false = 外观与交互零变化。
  final bool dragAdjustEnabled;

  /// 拖拽调整松手回调：[isSecondary] 层、落点解析出的 [anchor] 与距锚定边的 [padding]
  /// （已 clamp 0..400）。页面侧据此写回 [VideoSubtitleStyle] 并持久化（主副各自独立）。
  final void Function({
    required bool isSecondary,
    required SubtitleLayerVAnchor anchor,
    required double padding,
  })?
  onDragAdjustEnd;

  /// media_kit 控制条当前是否可见（TODO-129/161）。非 null 时驱动字幕动态避让：可见时
  /// 字幕底部 padding 取 `max([bottomPadding], [controlsBottomReserve])`（字幕底缘骑到
  /// 控制条顶、躲开进度条），隐藏时落回 [bottomPadding] 基线（[AnimatedPadding] 平滑过渡）。
  /// 取下限而非加法：基线 < 控制条高时不会被顶飞、手选高位也不被改写。null（默认、测试、
  /// 有声书等无控制条场景）= 不避让，字幕恒贴 [bottomPadding] 基线（旧行为）。
  final ValueListenable<bool>? controlsVisible;

  /// 控制条可见时字幕底缘对其取下限的避让高度 = 底部控制条**进度条上缘**距视频底边的
  /// 高度。仅在 [controlsVisible] 非 null 时生效；基线 ≥ 本值则避让不抬（取基线）。
  ///
  /// 默认 [kVideoControlsBottomReserve]=56（桌面进度条骑按钮行上沿那一条，约一个按钮行
  /// 高，TODO-171/BUG-228；也是测试 / 无控制条场景的兜底）。视频页**显式传入**按平台真实
  /// 控制条几何加总 + 随界面缩放的值（`videoSubtitleControlsReserve`，BUG-238）：移动端
  /// 进度条被抬到按钮行上方，上缘 ≈140×缩放 > 默认基线 75，故取下限 `max(75,140)` 才真正
  /// 抬升盖过进度条；否则常量 56 < 75 → `max(75,56)=75` 把字幕留在进度条下面被遮。
  final double controlsBottomReserve;

  /// 控制条可见时**顶部锚字幕**顶缘对其取下限的避让高度 = 顶部内嵌 chrome（标题栏 + 右上角
  /// 菜单，替代被删的 AppBar，BUG-102）下缘距视频顶边的高度。与 [controlsBottomReserve]
  /// 对称，仅在 [controlsVisible] 非 null 时生效：可见时顶部锚字幕顶部 padding 取
  /// `max(用户顶距, controlsTopReserve)`，整体下移到顶栏下方、不再被标题栏/菜单遮
  /// （BUG-1069）；隐藏时落回用户基线。基线 ≥ 本值则不下移（取基线）。默认
  /// [kVideoControlsTopReserve]=56（桌面顶栏贴 y=0、约一个按钮行高），视频页显式传入按平台
  /// 真实几何加总 + 随界面缩放的值（`videoSubtitleControlsTopReserve`）。
  final double controlsTopReserve;

  /// 字幕字体。传 null 时走平台默认；视频页传 app-wide reader custom font。
  final String? fontFamily;

  /// 字幕的内容语言（BCP-47）。真值优先级由视频页解析后传入：
  /// 用户对本视频手动指定（VideoBooks.language）> 当前字幕轨的 language。
  ///
  /// 决定 [_subtitleCjkFallback] 用哪条链。null = 语言未知 → 退回通用兜底链
  /// （[kSubtitleCjkFontFallbacks]）。
  final String? contentLanguage;

  /// 是否尊重 .ass 字幕自带样式（TODO-1105）。为 true 时，字体名 / 主色 / 字号 / 描边色 /
  /// 描边宽 / 阴影色 / 阴影深度优先取 markup 里 ASS 解析出的值（行内 {...} 覆盖 > [V4+ Styles]
  /// cue 默认），缺失才回退用户统一样式（[fontFamily] / [textColor] / [fontSize] /
  /// [shadowColor] / [shadowThickness]）。为 false 时（默认）全部走 widget.* 统一样式，与历史
  /// 外观像素级一致（仅行内 \i \b \u \s \c \fs 这些旧就支持的 span 样式照旧生效——那是本开关
  /// 出现前既有行为、不受影响）。
  final bool respectAssStyle;

  /// 听力沉浸「模糊态」的高斯模糊 sigma（逻辑像素）。以前是硬编码 8——一个只对默认字号
  /// 36 勉强够用的绝对值（8/36≈0.22×字宽），用户把字幕字号调大后同样的 8px 相对字形就
  /// 太浅、字还读得清（用户报「模糊度不够」）。字幕遮蔽的本意是**让人读不出**（只在悬停/
  /// 点击时显形），故模糊强度必须随字号同构缩放而非固定绝对像素：sigma = fontSize×0.45，
  /// 并取下限 12 保证小字号也真正糊掉。默认 36 → 16.2（约旧值两倍），60 → 27。纯函数、
  /// 无副作用，供守卫测试直接钉不变式。
  @visibleForTesting
  static double obscureBlurSigma(double fontSize) {
    const double ratio = 0.45;
    const double minSigma = 12;
    final double scaled = fontSize * ratio;
    return scaled < minSigma ? minSigma : scaled;
  }

  @override
  State<VideoSubtitleOverlay> createState() => _VideoSubtitleOverlayState();
}

/// 字幕文字的 CJK 日文字体回退链（TODO-088）。
///
/// 字幕逐字符渲染成独立 [Text]，每个 [Text] 单独做字体选择。当主字体（用户在
/// TODO-049 设的 app 自定义字体，或某平台默认字体）不含某个字形时，缺失这条统一
/// 回退链就会让每个字符各自落到「引擎默认 fallback」——相邻字符可能挑到不同字体，
/// 单字（典型如假名「の」）字形与周围突兀不一致。
///
/// 这里给出覆盖五个出包平台主流系统日文字体的有序列表（五端同一条，Flutter 引擎
/// 按顺序解析、自动跳过当前平台不存在的字体名）：
/// - Windows：`Yu Gothic` / `Yu Gothic UI` / `Meiryo` / `MS Gothic`
/// - macOS / iOS：`Hiragino Sans` / `Hiragino Kaku Gothic ProN`
/// - Android / Linux：`Noto Sans CJK JP` / `Noto Sans JP`
///
/// 只服务「语言未知的外挂 / 非 ASS 字幕、关闭尊重 ASS 样式、用户字体缺字」。
/// **ASS 作者字体缺失**不读这条链：那条路径的字形、字重与字号换算一律取系统给的
/// 回退面（[SubtitleSystemFontFallback]，有 mpv 的三个桌面端照 libass
/// `get_fallback` 向 DirectWrite / CoreText / fontconfig 查），这里只在系统答案未
/// 到货 / 系统也画不了该字时兜底。
///
/// Windows 曾有一条 `Microsoft YaHei UI` 打头的专用链（BUG-929 为让缺字体 ASS 对齐
/// mpv 写死的）；那条路径改走系统回退后它失去依据，只剩副作用——日文汉字以中文
/// 字形渲染——已删（拍板台 design-sub-generic-chain-windows）。
@visibleForTesting
const List<String> kSubtitleCjkFontFallbacks = <String>[
  'Hiragino Sans',
  'Hiragino Kaku Gothic ProN',
  'Noto Sans CJK JP',
  'Noto Sans JP',
  'Yu Gothic',
  'Yu Gothic UI',
  'Meiryo',
  'MS Gothic',
];

/// 字幕逐字 [Text] 的**强制行盒**（反馈 qMZ00M6ESi：「字幕假名和文字没对齐」）。
///
/// 字幕逐 grapheme 渲染成独立 [Text]，再由 Wrap / Row **顶对齐**排成一行。每个
/// [Text] 的行盒高恒为 `fontSize × height`，但基线在盒内的位置取决于**该字实际
/// 落到的字体**的 ascent/descent 比例。主字体缺字时汉字与假名会各自落到不同字体
/// （Android 上 `fontFamilyFallback` 的 `Noto Sans CJK JP` 之类按名字解析不到——
/// 系统 CJK 回退族在 fonts.xml 里没有名字——由引擎按字符各挑一个；OEM 系统字体
/// 只带汉字不带假名时就是两套字体），两套 ascent 比例不同 → 同一行里汉字和假名
/// 的基线错开几个像素（用户截图：假名整体比汉字低 3~4px）。
///
/// [forceStrutHeight] 让每个字的行盒都按**同一个 strut 字体**（本字样式的
/// fontFamily + 回退链首个可解析的字体）定 ascent/descent，字形一律落在 strut 的
/// 基线上：不论字形来自哪个字体，同字号的相邻字共用一条基线（与 libass / 浏览器
/// 整行排版同语义）。行盒尺寸不变（仍是 `fontSize × height`），布局与命中零位移。
@visibleForTesting
StrutStyle subtitleGlyphStrut(TextStyle style) => StrutStyle(
  fontFamily: style.fontFamily,
  fontFamilyFallback: style.fontFamilyFallback,
  fontSize: style.fontSize,
  height: style.height,
  leadingDistribution: style.leadingDistribution,
  fontWeight: style.fontWeight,
  fontStyle: style.fontStyle,
  forceStrutHeight: true,
);

class _VideoSubtitleOverlayState extends State<VideoSubtitleOverlay>
    with
        SingleTickerProviderStateMixin,
        StateResourceScope<VideoSubtitleOverlay> {
  /// 主 / 副字幕层里认领查词高亮的 cue（BUG-3691，按身份比较）。每帧在
  /// [_buildSubtitleLayer] 按绘制顺序重算。
  Set<AudioCue> _lookupHighlightOwnersMain = HashSet<AudioCue>.identity();
  Set<AudioCue> _lookupHighlightOwnersSecondary = HashSet<AudioCue>.identity();

  List<String>? _cjkFallbackChain;
  String? _cjkFallbackLanguage;

  /// 字幕缺字回退链，**按字幕的内容语言解析**。
  ///
  /// 为什么必须按语言：通用链是一条写死的常量、日文字体打头；中文字幕的汉字要以
  /// 中文字形渲染、日文字幕要以日文字形渲染（`練` 的糸旁三点 / 三横那类），只有
  /// 知道语言才能各取所需。
  ///
  /// ASS cell/em 字号换算（[_cellPerEmFor]）与实际渲染（[_styleForGrapheme] 的
  /// fontFamilyFallback）**读的是同一个 getter**，两者永远选到同一套字体，不会
  /// 出现「按 A 度量、用 B 渲染」。ASS 作者字体缺失且系统回退已解析时两者都改读
  /// [SubtitleSystemFontFallback] 的同一个面（[_withSystemFallback]）。
  ///
  /// 语言未知时返回通用链 [kSubtitleCjkFontFallbacks]（五端同一条，日文字形优先）。
  List<String> get _subtitleCjkFallback {
    final String? language = widget.contentLanguage;
    if (_cjkFallbackChain != null && _cjkFallbackLanguage == language) {
      return _cjkFallbackChain!;
    }
    final List<String> byLanguage = contentFontFamilies(
      languageTag: language,
      platform: defaultTargetPlatform,
    );
    _cjkFallbackLanguage = language;
    _cjkFallbackChain = byLanguage.isEmpty
        ? kSubtitleCjkFontFallbacks
        : byLanguage;
    return _cjkFallbackChain!;
  }

  /// 没有点名字体（ASS / 用户字幕字体都没有）、字形全由 [_subtitleCjkFallback] 选时的
  /// 实际字重：日文落到游ゴシック Regular 时常规字重提到 Medium（与卡面、字幕预览同一
  /// 判定 [contentUsesThinYuGothic]）。
  FontWeight _chainWeight(FontWeight requested) => contentTextWeight(
    requested,
    thinYuGothic: contentUsesThinYuGothic(
      languageTag: widget.contentLanguage,
      platform: defaultTargetPlatform,
      systemFamilies: _subtitleCjkFallback,
      coverage: SystemFontCatalog.coverage.value,
      ambientFamily: DefaultTextStyle.of(context).style.fontFamily,
    ),
  );

  /// 主字幕层的**悬停**显形标志：拥有者是 [MouseRegion] 的 onEnter/onExit（外加
  /// BUG-1068 的「本层活动集为空」兜底复位）。
  bool _revealed = false;

  /// 副字幕模糊态的独立显形标志（TODO-1382）：主/副字幕各有自己的 reveal，悬停/点击
  /// 副字幕层只显形副字幕、不误显形主字幕（两层可同时开模糊）。
  bool _secondaryRevealed = false;

  /// 主/副字幕层的**点击**显形标志（与悬停分开记账）。
  ///
  /// 两个来源的复位事件根本不同：悬停有确定的 onExit，点击没有——移动端没有 OS hover，
  /// 而显形热区在显形之后就撤下了（让位给逐字查词：热区盖在盒面上时会吃掉字符 tap）。
  /// 合并成一个 bool 时，点击置起的 true 只能等「本层活动集为空」才复位，于是台词密集、
  /// 没有字幕空档的片段里，**一次误触就把遮蔽废到下一个空档，用户没有任何撤销手段**。
  /// 分开记账后，点击显形按「本层活动集换一轮」自然失效（= 只对当前这句临时豁免），
  /// 悬停显形完全不受影响（同组连续 cue 不会重挂 MouseRegion，一刀切会把还停在字幕上的
  /// 鼠标误复位，正是 BUG-1068 注释里要保住的「真悬停仍显形」）。
  bool _tapRevealed = false;
  bool _secondaryTapRevealed = false;

  /// 上一帧各层的活动集（身份序列）：仅用于判定「本层活动集换过一轮」以失效点击显形。
  List<AudioCue> _lastMainCues = const <AudioCue>[];
  List<AudioCue> _lastSecondaryCues = const <AudioCue>[];

  /// 两个活动集是否逐条同一对象（cue 身份序列相等）。列表极短（在屏 cue 数），逐帧比较
  /// 的代价可忽略。
  static bool _sameCues(List<AudioCue> a, List<AudioCue> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  /// 拖拽调整模式的**逐层实时预览**（TODO-2838）：非 null 时该层的用户锚定/基线以本值
  /// 为准（覆盖 widget 传入的持久化值），拖动中逐帧更新、松手经
  /// [VideoSubtitleOverlay.onDragAdjustEnd] 提交后**保留**（避免「预览清了、新 style 还
  /// 没传回来」的一帧回跳），[didUpdateWidget] 检测到拖拽模式关闭时统一清除。
  ({SubtitleLayerVAnchor anchor, double padding})? _dragPreviewMain;
  ({SubtitleLayerVAnchor anchor, double padding})? _dragPreviewSecondary;

  /// 当前一次拖拽的起始几何（pan start 采样）：被抓字幕盒的全局顶缘 / 盒高 / 指针起始
  /// 全局 y。update 时用「盒顶 + 指针位移」重算盒位置，与手指严格同步（不是把盒中心
  /// 吸到指针上——抓哪儿跟哪儿）。
  double _dragBoxTopGlobal = 0;
  double _dragBoxHeight = 0;
  double _dragStartPointerY = 0;

  /// `\fad`/`\fade` 淡入淡出逐帧刷新驱动（TODO-1373）：活动集里有带 fade 的 cue（且开
  /// respectAssStyle）时启动，每帧比一次字幕时钟（[_animationClockKey]），**变了**才
  /// setState 重读 [VideoPlayerController.effectivePositionMsForCue] 重算各 cue；否则停掉。
  /// 读真实播放位置，故暂停 / 变速 / seek 天然同步。时钟不变（暂停、两次 `time-pos`
  /// 之间的刷新帧）不重建——高刷屏上按屏幕刷新率整层重建是纯浪费（c32 gap-vidmisc-2）。
  Ticker? _fadeTicker;

  /// 上一次重建时的字幕动画时钟签名（见 [_animationClockKey]）；ticker 只在它变了时重建。
  (int?, int, int)? _lastAnimationClockKey;

  /// ASS 动画（`\fad` / `\move` / `\t` / 卡拉 OK）的全部时间输入：字幕时钟与主 / 副两条
  /// 流的生效调轴（[VideoPlayerController.effectivePositionMsForCue] 只读这三样）。
  (int?, int, int) _animationClockKey() {
    final VideoPlayerController c = widget.controller;
    return (c.subtitleClockMs?.sinkMs, c.delayMs, c.effectiveSecondaryDelayMs);
  }

  /// TODO-1312：当前帧渲染的所有字幕字符登记表（每帧 build 重建）。主字幕活动集（重叠
  /// cue 多个字幕盒）+ 副字幕活动集的**每个字符**各登记一条，携带所属整条 cue 文本、在该
  /// cue 内的 grapheme 下标、字符 context（求全局矩形）、及该字符所在层是否模糊。命中反查
  /// （[_hitEntryIndexAt] / [_charHitTest]）扫全表，故点主字幕 / 副字幕 / 重叠某条都能查到
  /// 正确的整句 + grapheme。旧的一维 `_charContexts`（单 cue、下标==grapheme）升级为二维。
  final List<_SubtitleCharEntry> _charEntries = <_SubtitleCharEntry>[];

  /// TODO-1372/BUG-698：跨帧的组内槽位表——「层前缀|分组键」→ 槽位列表（**锚点侧在前**：
  /// 底部锚组 slot0 是贴底那格，顶部/中部锚组 slot0 是贴锚那格）。
  ///
  /// 不变量（libass「Collisions: Normal」碰撞语义的槽位版）：**已在屏的 cue 在其可见期内
  /// 槽位不变**，活动集增减不移动任何在屏字幕：
  /// - 新进 cue 先补最靠锚点的空槽，没有才追加到远端（不挤动已有 cue）；
  /// - cue 离场后，若远端仍有在屏 cue，其槽保留为**隐形占位**（保高度撑住别人的槽位）；
  ///   远端空槽（不撑任何人）立即裁掉；
  /// - 组内全部离场 → 状态清除（[build] 按当前活动集清扫），下一条回到锚点侧基线。
  ///
  /// 旧实现按活动集顺序直接塞 Column：重叠窗口内 cue 进出时贴锚格归属随集合翻转——底部组
  /// 新 cue 抢贴底格把在屏 cue 顶上去、顶部组前一条离场后一条补位上跳，正是「两个字幕同时
  /// 存在就时不时跳一下」的机制。
  final Map<String, List<_GroupSlot>> _groupSlots =
      <String, List<_GroupSlot>>{};

  /// 显式定位 cue（`\pos` / `\move`）的**身份序号**（BUG-4352）：显式定位事件各自成组，
  /// 分组键要能区分同一位置上的不同事件，且跨帧稳定（[KeyedSubtree] 与 [_groupSlots]
  /// 的身份）。按 cue 对象身份发号，cue 被回收即随 [Expando] 一起消失。
  final Expando<int> _explicitCueIds = Expando<int>('explicitCueId');
  int _nextExplicitCueId = 0;

  int _explicitCueIdOf(AudioCue cue) =>
      _explicitCueIds[cue] ??= _nextExplicitCueId++;

  /// 最近一次 build 的字幕显示区高度（本 widget 的 LayoutBuilder 记录），供
  /// [_styleForGrapheme] 把 ASS 绝对字号 / 阴影深度按 显示区高 / PlayResY 缩放
  /// （TODO-1246）。在 LayoutBuilder builder 里赋值，早于 box 内各字符 Builder 回调
  /// 求值（同帧生效）。null=尚未布局，缩放退回 1.0。
  double? _lastLayoutHeight;

  /// 最近一次 build 的字幕显示区宽度（与 [_lastLayoutHeight] 同处记录），供
  /// [_scaledMarginX] 把 ASS `MarginL`/`MarginR` 按 显示区宽 / PlayResX 缩放成水平边距。
  double? _lastLayoutWidth;

  /// 最近一次 build 的 fit:contain **视频内容矩形**高/宽（BUG-820，与 \pos 定位的
  /// [mapPosFractionToContainer] 同一几何）。ASS 字号/描边/阴影/边距的缩放基准优先用
  /// 它（mpv/libass 锚定视频帧显示尺寸）；null（首帧未解出分辨率）回退容器宽高。
  double? _lastVideoContentHeight;
  double? _lastVideoContentWidth;

  /// ASS 字号语义校准缓存：key=(family|weight|italic)，value=k=cell/em（见
  /// [_assFontSizeToEm]）。字体解析结果进程内不变，跨 cue/跨帧复用。
  final Map<String, double> _fontCellFactorCache = <String, double>{};

  /// 单字符布局尺寸缓存（span 级 \fscx 缩放的布局盒用）：key=字符|字号|字体|字重|
  /// 字间距。字幕字符集有限，进程内缓存足够小。
  final Map<String, Size> _charSizeCache = <String, Size>{};

  /// 测量一段文本在 [span] + 行盒 [strut] + [textScaler] 下的布局尺寸（span 级 `\fscx`/`\fscy`
  /// 缩放的布局盒用）。
  Size _measureRunSize(
    InlineSpan span, {
    required StrutStyle? strut,
    required TextDirection textDirection,
    required TextScaler textScaler,
    double maxWidth = double.infinity,
  }) {
    final TextPainter tp = TextPainter(
      text: span,
      strutStyle: strut,
      textAlign: TextAlign.center,
      textDirection: textDirection,
      textScaler: textScaler,
      textWidthBasis: TextWidthBasis.longestLine,
    )..layout(maxWidth: maxWidth);
    final Size size = tp.size;
    tp.dispose();
    return size;
  }

  /// 测量 [char] 在 [style] + 行盒 [strut] + [textScaler] 下的布局尺寸（advance 宽 × 行盒高），带缓存。
  Size _charSize(
    String char,
    TextStyle style,
    StrutStyle strut,
    TextScaler textScaler,
  ) {
    final String key =
        '$char|${style.fontSize}|${style.fontFamily}|'
        '${style.fontWeight?.index}|${style.letterSpacing}|'
        '${strut.fontFamily}|${strut.fontSize}|${strut.fontWeight?.index}|'
        '$textScaler';
    return _charSizeCache.putIfAbsent(key, () {
      final TextPainter tp = TextPainter(
        text: TextSpan(text: char, style: style),
        strutStyle: strut,
        textDirection: contentTextDirection(char),
        textScaler: textScaler,
      )..layout();
      final Size size = tp.size;
      tp.dispose();
      return size;
    });
  }

  /// Shift-悬停查词的移动节流阈值（像素，TODO-756a）。与阅读器 `webview.part.dart` 的
  /// `dx*dx+dy*dy < 64`（8px）同构：鼠标移动距离平方未超 64 时不重新命中查词。
  static const double _kShiftHoverThresholdPx = 8;

  /// Shift-悬停查词节流状态（TODO-756a，与阅读器 8px 阈值同构）：上次触发查词的全局 hover
  /// 位置与命中的**登记表下标**。鼠标移动未超 [_kShiftHoverThresholdPx]、或仍落在同一字符上
  /// 时不重复查词（避免每帧 hover 都查），命中新字符或越过阈值才再次触发。`松开 Shift` /
  /// 离开字幕在 [_handleShiftHover] 里复位为 [Offset.zero] / -1，使下次按 Shift 重新进入即触发。
  Offset _lastShiftHoverPos = Offset.zero;

  /// 已向页面回报过 hover=true（BUG-284 回报只认真实指针移动，见 [_wrapInteractive]）；
  /// onExit 时据此回报 false 并复位。
  bool _hoverReported = false;
  int _lastShiftHoverEntry = -1;

  /// TODO-1312：按全局坐标在**全部**已渲染字幕字符（主字幕活动集含重叠 cue + 副字幕
  /// 活动集）里反查命中的登记表下标；模糊层字符按 [Rect.zero] 跳过（不参与命中，与点击
  /// 行为一致：模糊时不查词）。无命中返回 -1。是 [_charHitTest] / 竞技场门控 / 悬停查词
  /// 的共享命中内核。
  int _hitEntryIndexAt(Offset globalPos, {bool exactOnly = false}) {
    if (_charEntries.isEmpty) return -1;
    final List<Rect> rects = <Rect>[
      for (final _SubtitleCharEntry e in _charEntries)
        e.blurred ? Rect.zero : _globalRectOfEntry(e),
    ];
    return resolveSubtitleCharHit(rects, globalPos, exactOnly: exactOnly);
  }

  /// 按全局坐标反查命中的字幕字符，返回其**所属整条 cue 文本** + 该 cue 内 grapheme 下标
  /// + 字符全局矩形。模糊 / 空 / 无命中返回 null。供 [VideoSubtitleHitTester] 绑定，
  /// 二维登记后点主字幕 / 副字幕 / 重叠某条都能查到正确的整句（TODO-1312）。
  SubtitleCharHit? _charHitTest(Offset globalPos, {bool exactOnly = false}) {
    final int i = _hitEntryIndexAt(globalPos, exactOnly: exactOnly);
    if (i < 0) return null;
    final _SubtitleCharEntry e = _charEntries[i];
    return (
      sentence: e.sentence,
      graphemeIndex: e.graphemeIndex,
      charRect: _globalRectOfEntry(e),
      cue: e.cue,
    );
  }

  /// 查词手势按下时定下是哪个字（句子 + 字 + cue，TODO-916 症状④-A 的 down-snap）：手势
  /// 成立时字幕可能已经换句或消失，登记表下标届时指向的是另一句。那个字还在屏上就用它
  /// 此刻的矩形（按下唤起控制条会把字幕盒推走，BUG-916），不在了用按下时的矩形。
  VoidCallback? _lookupActionAt(Offset globalPos) {
    final void Function(String, int, Rect, AudioCue)? onCharTap =
        widget.onCharTap;
    if (onCharTap == null) return null;
    final SubtitleCharHit? hit = _charHitTest(globalPos);
    if (hit == null) return null;
    return () {
      final int entry = _charEntries.indexWhere(
        (_SubtitleCharEntry e) =>
            identical(e.cue, hit.cue) && e.graphemeIndex == hit.graphemeIndex,
      );
      final Rect charRect =
          _charHitByEntryIndex(entry)?.charRect ?? hit.charRect;
      onCharTap(hit.sentence, hit.graphemeIndex, charRect, hit.cue);
    };
  }

  /// 按已知**登记表下标**取命中三元组（矩形按此刻的布局重算）：选词光标与查词手势用。
  /// 下标越界 / 模糊字符返回 null。
  SubtitleCharHit? _charHitByEntryIndex(int entryIndex) {
    if (entryIndex < 0 || entryIndex >= _charEntries.length) return null;
    final _SubtitleCharEntry e = _charEntries[entryIndex];
    if (e.blurred) return null;
    final Rect r = _globalRectOfEntry(e);
    return (
      sentence: e.sentence,
      graphemeIndex: e.graphemeIndex,
      charRect: r,
      cue: e.cue,
    );
  }

  /// 选词光标视图（手柄查词）：全部登记字符的全局矩形（模糊字符 [Rect.zero]），
  /// 供 [moveSubtitleCaretEntry] 做方向移动。与 [_hitEntryIndexAt] 同一几何口径。
  List<Rect> _caretEntryRects() {
    return <Rect>[
      for (final _SubtitleCharEntry e in _charEntries)
        e.blurred ? Rect.zero : _globalRectOfEntry(e),
    ];
  }

  /// 选词光标进入锚点：主字幕层第一个可见（非模糊、已布局）字符；主层不可用时回退
  /// 任意层第一个可见字符；无可选字符返回 -1（模糊未显形 / 无字幕，页面拒绝进入）。
  int _caretAnchorEntry() {
    int fallback = -1;
    for (int i = 0; i < _charEntries.length; i++) {
      final _SubtitleCharEntry e = _charEntries[i];
      if (e.blurred || _globalRectOfEntry(e) == Rect.zero) continue;
      if (!e.isSecondary) return i;
      if (fallback < 0) fallback = i;
    }
    return fallback;
  }

  /// 桌面 Shift-鼠标悬停查词（TODO-756a）。仅在 [VideoSubtitleOverlay.onCharHover] 注册时由
  /// [MouseRegion.onHover] 调；语义与阅读器 `onShiftHover`（`webview.part.dart`）一致：
  /// 按住 Shift 在字幕字符上移动即对命中字符走查词。移动端无 OS hover、自然不触发。
  ///
  /// 节流（与阅读器 8px 阈值同构，避免每帧 hover 都查词）：
  /// - 未按 Shift：复位节流锚（[Offset.zero] / -1），下次按 Shift 进入即触发，并直接返回；
  /// - 按住 Shift 但移动距离平方 < [_kShiftHoverThresholdPx]² 且仍落在同一字符上：跳过（不重复查词）；
  /// - 越过阈值或命中新字符：刷新锚并经 [VideoSubtitleOverlay.onCharHover] 触发查词（页面侧
  ///   与点击查词同链路 `_handleSubtitleLookupTap` → `_lookupAt`）。
  ///
  /// 命中复用 [_charHitTest]（模糊态 / 空句返回 null → 不查词，与点击一致）。[PointerHoverEvent]
  /// 的 `position` 已是全局坐标，与 [_charHitTest] 的全局命中契约一致。
  void _handleShiftHover(PointerHoverEvent event) {
    final void Function(String, int, Rect, AudioCue)? onCharHover =
        widget.onCharHover;
    if (onCharHover == null) return;
    // TODO-756b：开了“悬停即查词”则纯悬停即触发，无需 Shift；否则退回 756a 的
    // Shift 门控。两路都共用同一节流锚与命中链路（onCharHover），仅门控判据不同。
    if (!widget.hoverAutoLookupEnabled &&
        !widget.hoverLookupModifier.isPressed()) {
      // 未开“悬停即查词”且未按 Shift：复位节流锚，使下次按 Shift 重新进入即触发
      // （不被旧锚误判为同位置）。
      _lastShiftHoverPos = Offset.zero;
      _lastShiftHoverEntry = -1;
      return;
    }
    final int entryIndex = _hitEntryIndexAt(event.position);
    if (entryIndex < 0) return;
    final _SubtitleCharEntry e = _charEntries[entryIndex];
    // 同一字符（同一登记表下标）+ 未越过移动阈值 → 不重复触发（节流）。命中新字符立即放行
    // （即使移动很小，也应换词查词，与阅读器逐字符 hover 一致）。
    final double dx = event.position.dx - _lastShiftHoverPos.dx;
    final double dy = event.position.dy - _lastShiftHoverPos.dy;
    final bool sameEntry = entryIndex == _lastShiftHoverEntry;
    if (sameEntry &&
        dx * dx + dy * dy < _kShiftHoverThresholdPx * _kShiftHoverThresholdPx) {
      return;
    }
    _lastShiftHoverPos = event.position;
    _lastShiftHoverEntry = entryIndex;
    onCharHover(e.sentence, e.graphemeIndex, _globalRectOfEntry(e), e.cue);
  }

  @override
  void initState() {
    super.initState();
    // BUG-897：字体表索引（内嵌字体注册 / 系统扫描完成）更新时，k=cell/em 缓存里可能
    // 还存着索引就绪前的 TextPainter 近似值——清缓存重算并重绘，使字号自动校正到真表值。
    AssFontCellIndex.instance.revision.addListener(_onFontMetricsRevision);
    onTeardown(
      () => AssFontCellIndex.instance.revision.removeListener(
        _onFontMetricsRevision,
      ),
    );
    // 字幕字体名映射（内嵌 / 导入字体注册进引擎）有新名字：重解析 ASS 字体名并重绘。
    SubtitleFontNameIndex.instance.revision.addListener(_onFontMetricsRevision);
    onTeardown(
      () => SubtitleFontNameIndex.instance.revision.removeListener(
        _onFontMetricsRevision,
      ),
    );
    // 系统回退面到货（拍板台 design-ass-missing-font-fallback）：缺字体 ASS 的字形
    // 改用系统答案重绘。实例在 initState 取定，撤销摘同一个。
    _systemFallback = SubtitleSystemFontFallback.instance;
    listenTo(_systemFallback.revision, _onSystemFallbackRevision);
    // 本机字体清单到货：日文是否落到游ゴシック Regular 要重判（[_chainWeight]）。
    listenTo(SystemFontCatalog.coverage, _onFontCoverage);
    unawaited(SystemFontCatalog.ensureCoverage());
    _fadeTicker = createTicker((_) {
      // 时钟变了才重建：build 里按最新播放位置重算各 cue 的动画值（值来自 controller，
      // 不在此保存，故空 setState 足矣）。签名在 build 里记下，任何来源的重建都算数。
      if (!mounted || _animationClockKey() == _lastAnimationClockKey) return;
      setState(() {});
    });
  }

  late final SubtitleSystemFontFallback _systemFallback;

  void _onFontCoverage() {
    if (mounted) setState(() {});
  }

  /// 已交给 [_systemFallback] 预取过的 cue（按身份）：轨道列表每次合并都会换新
  /// 列表对象，只为新出现的 cue 取一次文本。
  final Expando<bool> _fallbackPrefetched = Expando<bool>(
    'subtitleFallbackPrefetched',
  );
  List<AudioCue>? _prefetchedMainTrack;
  List<AudioCue>? _prefetchedSecondaryTrack;

  /// 系统回退面到货：缺字体 ASS 的字形 / 字号 / 行盒都要按新答案重算。
  void _onSystemFallbackRevision() {
    _charSizeCache.clear();
    if (mounted) setState(() {});
  }

  /// 「加载字幕时预取」：把主 / 副轨里带 ASS 样式的 cue 文本按出现顺序交给
  /// [_systemFallback]（原生侧按这个顺序重放 libass 的 face 追加）。只在尊重 ASS
  /// 样式、且本平台能问到系统回退时做；已预取过的 cue 跳过。
  void _prefetchSystemFallback() {
    if (!widget.respectAssStyle || !_systemFallback.isActive) return;
    final List<AudioCue> main = widget.controller.cues;
    final List<AudioCue> secondary = widget.controller.secondaryCues;
    // 每帧都会进 build：轨道列表对象没换就什么都不做。
    if (identical(main, _prefetchedMainTrack) &&
        identical(secondary, _prefetchedSecondaryTrack)) {
      return;
    }
    _prefetchedMainTrack = main;
    _prefetchedSecondaryTrack = secondary;
    for (final List<AudioCue> track in <List<AudioCue>>[main, secondary]) {
      for (final AudioCue cue in track) {
        if (cue.markup == null || _fallbackPrefetched[cue] == true) continue;
        _fallbackPrefetched[cue] = true;
        _systemFallback.prefetchText(cue.text);
      }
    }
  }

  /// 字体表索引代次变化（BUG-897）：清依赖字号的缓存并重绘（见 [initState] 注释）。
  void _onFontMetricsRevision() {
    _fontCellFactorCache.clear();
    _charSizeCache.clear();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    releaseResources();
    // 停并释放 ticker：SingleTickerProviderStateMixin.dispose 会断言 ticker 不再 active，
    // 故必须在 super.dispose 之前 dispose 掉它（dispose 内部会取消在途 tick）。
    _fadeTicker?.dispose();
    super.dispose();
  }

  /// 按当前活动集是否需要淡变动画幂等启停 [_fadeTicker]。build 期间调用安全：start 只是
  /// 排下一帧回调、stop 立即止。
  void _syncFadeTicker(bool needed) {
    final Ticker? ticker = _fadeTicker;
    if (ticker == null) return;
    if (needed && !ticker.isActive) {
      ticker.start();
    } else if (!needed && ticker.isActive) {
      ticker.stop();
    }
  }

  /// 本层重建的触发源：controller（cue / 播放态）+ 需要时并入控制条可见性
  /// （[VideoSubtitleOverlay.revealWhileControlsVisible]）。按输入身份缓存，父级重建
  /// 不换 Listenable 实例（AnimatedBuilder 换实例就会退订重订）。
  Listenable? _rebuildTriggerCache;
  VideoPlayerController? _rebuildTriggerController;
  ValueListenable<bool>? _rebuildTriggerControls;

  Listenable get _rebuildTrigger {
    final ValueListenable<bool>? controls = widget.revealWhileControlsVisible
        ? widget.controlsVisible
        : null;
    final Listenable? cached = _rebuildTriggerCache;
    if (cached != null &&
        identical(_rebuildTriggerController, widget.controller) &&
        identical(_rebuildTriggerControls, controls)) {
      return cached;
    }
    _rebuildTriggerController = widget.controller;
    _rebuildTriggerControls = controls;
    return _rebuildTriggerCache = controls == null
        ? widget.controller
        : Listenable.merge(<Listenable>[widget.controller, controls]);
  }

  /// 触屏控制条此刻是否显示且允许它让位遮蔽（见 [revealWhileControlsVisible]）。
  bool get _touchControlsVisible =>
      widget.revealWhileControlsVisible &&
      (widget.controlsVisible?.value ?? false);

  @override
  void didUpdateWidget(VideoSubtitleOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 关闭**遮蔽**（模糊与隐藏都关）时重置显形态，避免下次开启残留（主/副各自独立）。
    // 判据必须含隐藏：隐藏态也用同一个显形态，只看 blurEnabled 会在「模糊→隐藏」切换
    // 的那一帧把用户刚悬停出来的显形态误清掉。
    if (!widget.blurEnabled && !widget.subtitleHidden) {
      _revealed = false;
      _tapRevealed = false;
    }
    if (!widget.secondaryBlurEnabled && !widget.secondaryHidden) {
      _secondaryRevealed = false;
      _secondaryTapRevealed = false;
    }
    // 用户刚把「交互显形」关掉：立刻收回当前显形态。不收的话，此刻正被悬停 / 刚点开的
    // 那一层要等到活动集换轮才重新遮住——开关看起来「没生效」。
    if (!widget.obscureRevealOnInteraction &&
        oldWidget.obscureRevealOnInteraction) {
      _revealed = false;
      _tapRevealed = false;
    }
    if (!widget.secondaryObscureRevealOnInteraction &&
        oldWidget.secondaryObscureRevealOnInteraction) {
      _secondaryRevealed = false;
      _secondaryTapRevealed = false;
    }
    // 退出拖拽调整模式：清掉逐层预览，位置回归 widget 传入的持久化值（提交过的拖拽
    // 已写进 style，两者一致；未提交的中途退出则丢弃预览=取消语义）。
    if (!widget.dragAdjustEnabled && oldWidget.dragAdjustEnabled) {
      _dragPreviewMain = null;
      _dragPreviewSecondary = null;
    }
  }

  /// 该层当前是否显形：悬停与点击任一成立即显形（两个来源各自独立复位，见 [_tapRevealed]）。
  bool _revealedFor({required bool isSecondary}) => isSecondary
      ? (_secondaryRevealed || _secondaryTapRevealed)
      : (_revealed || _tapRevealed);

  /// 该层是否允许临时显形（主 / 副各自的开关）。
  bool _revealOnInteractionFor({required bool isSecondary}) => isSecondary
      ? widget.secondaryObscureRevealOnInteraction
      : widget.obscureRevealOnInteraction;

  /// [byTap] 区分显形来源：true = 点击热区（移动端唯一通道，随活动集换轮失效），
  /// false = 桌面悬停（由 onExit 复位）。写错来源会让复位路径接不上（显形态锁死）。
  void _setRevealed(bool v, {required bool isSecondary, required bool byTap}) {
    if (isSecondary) {
      if (byTap) {
        if (_secondaryTapRevealed == v) return;
        setState(() => _secondaryTapRevealed = v);
      } else {
        if (_secondaryRevealed == v) return;
        setState(() => _secondaryRevealed = v);
      }
    } else {
      if (byTap) {
        if (_tapRevealed == v) return;
        setState(() => _tapRevealed = v);
      } else {
        if (_revealed == v) return;
        setState(() => _revealed = v);
      }
    }
  }

  /// [VideoSubtitleRevealHandle.toggleMainReveal] 的实现：只动主字幕的**点击**显形态
  /// （与遮蔽热区 onTap 同一个 [_tapRevealed]，随活动集换轮自动遮回）。主字幕没开遮蔽、
  /// 或用户关了临时显形时什么都不做。
  bool _toggleMainTapReveal() {
    if (!mounted) return false;
    if (!widget.blurEnabled && !widget.subtitleHidden) return false;
    if (!_revealOnInteractionFor(isSecondary: false)) return false;
    _setRevealed(!_tapRevealed, isSecondary: false, byTap: true);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // 查词手势整层一份，在随字幕增减的内容之外（[SubtitleLookupGestureLayer]）。
    return SubtitleLookupGestureLayer(
      touch: widget.touchLookup,
      lookupAt: _lookupActionAt,
      child: _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    return AnimatedBuilder(
      animation: _rebuildTrigger,
      builder: (BuildContext context, _) {
        // 每帧重置字符登记表并（重新）绑定命中句柄——空句也要绑定，使浮层打开但当前无字幕
        // 时 hitTest 返回 null（barrier 走 dismiss）。TODO-1312：登记表二维（主 + 副字幕）。
        _charEntries.clear();
        _prefetchSystemFallback();
        widget.hitTester?.bindHitTest(_charHitTest);
        widget.revealHandle?.bindToggle(_toggleMainTapReveal);
        // 选词光标视图与命中句柄同帧绑定（同一登记表真相源）。
        widget.hitTester?.bindCaretView(
          entryCount: () => _charEntries.length,
          hitAt: _charHitByEntryIndex,
          entryRects: _caretEntryRects,
          anchorEntry: _caretAnchorEntry,
        );

        // 主字幕活动集（重叠 cue 全渲染，TODO-1312）。遮蔽模式「隐藏」**不在这里**清空
        // 活动集（TODO-840 Part B 初版如此，导致隐藏态屏幕上没有任何 widget、鼠标无处可
        // 悬停）：隐藏与模糊同为「遮蔽」的两种视觉，都走「照常布局 + 遮蔽视觉 + 共享显形
        // 状态机」一条路径——隐藏的视觉是 Opacity(0)（不绘制），几何仍在，于是悬停 / 点击
        // 显形对隐藏态同样成立（两种遮蔽的视觉都在 [_wrapInteractive] 同一层）。
        // `\p` 绘图事件（渲染专用流，[VideoPlayerController.activeDrawingCues]）并入
        // 同层活动集：与对白同一套分组 / \pos 定位 / Layer z 序叠画（招牌白底遮罩必须
        // 压在被遮的原文之上、又垫在同层后出的手写字之下）。纯字幕模式不画图形。
        final List<AudioCue> mainCues = widget.respectAssStyle
            ? <AudioCue>[
                ...widget.controller.activeCues,
                ...widget.controller.activeDrawingCues,
              ]
            : widget.controller.activeCues;
        // 副字幕活动集（TODO-1312：并入 Flutter overlay 多层渲染、可查词）。遮蔽模式
        // 「隐藏」与主字幕同构（TODO-1382）：不在这里清空，隐藏态经 Opacity(0) 呈现、
        // 悬停 / 点击可显形。
        final List<AudioCue> secondaryCues = widget.respectAssStyle
            ? <AudioCue>[
                ...widget.controller.secondaryActiveCues,
                ...widget.controller.secondaryActiveDrawingCues,
              ]
            : widget.controller.secondaryActiveCues;

        // BUG-1068：显形态（_revealed / _secondaryRevealed）的生命周期必须绑定「该层
        // 当前有字幕盒在屏」。悬停某层显形（onEnter → _setRevealed(true)）后，该层进入
        // 字幕间隙（活动集空）时，承载 hover 的 MouseRegion 随层一起从树上卸载——若此刻
        // 指针仍在其内，onExit 不会触发（Flutter 只对仍挂载的 MouseRegion 派发 exit），
        // 显形态就锁死为 true。结果下一条字幕即便鼠标早已离开也直接清晰显示（用户报
        // 「鼠标挪开了还没变模糊」）。这里不依赖 onExit 做兜底复位：某层活动集为空即复位
        // 该层显形态；若指针确实仍停在下一条字幕出现处，MouseRegion 重新挂载时 MouseTracker
        // 会再次派发 onEnter 显形（Never break userspace：真悬停仍显形）。build 期直接改
        // 字段（不 setState）：值在本帧稍后 [_buildSubtitleLayer] 算 blurred 时即被读到。
        if (mainCues.isEmpty && _revealed) _revealed = false;
        if (secondaryCues.isEmpty && _secondaryRevealed) {
          _secondaryRevealed = false;
        }
        // 点击显形（[_tapRevealed]）另有更紧的失效点：本层活动集只要换过一轮就复位。
        // 触摸端没有 onExit，显形后热区又已撤下（让位给查词），不设这个失效点就等于
        // 「一次误触把遮蔽废到下一个字幕空档、且无法撤销」。悬停显形不吃这条（见上）。
        if (!_sameCues(mainCues, _lastMainCues)) _tapRevealed = false;
        if (!_sameCues(secondaryCues, _lastSecondaryCues)) {
          _secondaryTapRevealed = false;
        }
        _lastMainCues = mainCues;
        _lastSecondaryCues = secondaryCues;

        // TODO-1372/BUG-698：清扫「组内已无任何在屏 cue」的槽位状态——整组离场即重置，
        // 下一条从锚点侧基线重新开始；同一活动集重复 build 幂等。放在空集早退之前，
        // 保证 gap 帧也把状态清干净。
        final Set<AudioCue> allActive = HashSet<AudioCue>.identity()
          ..addAll(mainCues)
          ..addAll(secondaryCues);
        _groupSlots.removeWhere(
          (String key, List<_GroupSlot> slots) =>
              !slots.any((_GroupSlot s) => allActive.contains(s.cue)),
        );

        // 逐帧 ticker：活动集里有随播放位置变化的 ASS 动画（\fad 淡变 TODO-1373 / \move 运动
        // / \t 缩放动画 TODO-1374）且开 respectAssStyle 时启动，让各 cue 每帧按最新位置重算；
        // 否则停掉（省重建）。静态 \frz 旋转 / 静态 \fscx\fscy 缩放不需 ticker（不随时间变）。
        _lastAnimationClockKey = _animationClockKey();
        _syncFadeTicker(
          widget.respectAssStyle &&
              allActive.any((AudioCue c) {
                final SubtitleMarkup? m = c.markup;
                return m?.fade != null ||
                    m?.move != null ||
                    (m?.transitions.isNotEmpty ?? false) ||
                    (m?.spans.any((SubtitleSpan sp) => sp.kMode != null) ??
                        false) ||
                    (m?.scale?.isAnimated ?? false);
              }),
        );

        if (mainCues.isEmpty && secondaryCues.isEmpty) {
          return const SizedBox.shrink();
        }

        // 两层的各位置组摊平进**同一个**碰撞布局容器（[_CueCollisionStack]）：副字幕
        // 锚点组（含被强制置顶 / 置底的）在那里让开定位字幕与主字幕，绘制顺序照旧
        // （副层在下、主层在上，层内按 Layer z 序）。
        return LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Size container = constraints.biggest;
            return _CueCollisionStack(
              children: <Widget>[
                if (secondaryCues.isNotEmpty)
                  ..._buildSubtitleLayer(
                    context,
                    secondaryCues,
                    isSecondary: true,
                    container: container,
                  ),
                if (mainCues.isNotEmpty)
                  ..._buildSubtitleLayer(
                    context,
                    mainCues,
                    isSecondary: false,
                    container: container,
                  ),
              ],
            );
          },
        );
      },
    );
  }

  /// TODO-1312 / TODO-1341：渲染一「层」字幕（主字幕或副字幕）。
  ///
  /// 主字幕层可能同时有多条时间重叠、但**锚点各异**的 cue（如 OP/ED 的顶部 \an8 歌词与
  /// 底部 \an2 对白同时在屏）。旧实现把整层所有活动 cue 塞进**一个** [Column]、再用单一
  /// 「代表」cue（currentCue）的 pos/anchor 定位——两条锚点不同的字幕于是被裹挟到同一处，
  /// 且代表 cue 随播放位置在两条间翻转时整列在顶 / 底来回跳（TODO-1341 根因）。
  ///
  /// 修复：按各自 markup 的 \pos / \an 锚点**分组**——同锚点的 cue 竖排堆叠进一个字幕盒，
  /// 不同锚点的 cue 各自独立定位（[Stack] 叠放），两条字幕**各就各位**、不再来回跳。每条
  /// cue 仍用**自己的** markup 逐字符描边 / 上色（双轨样式独立，各遵自带样式，TODO-1246）。
  ///
  /// [isSecondary]：副字幕层——强制置顶（画面顶部）、不吃自带 pos/anchor、不显收藏角标
  /// （副字幕=纯翻译参考），全部 cue 归一到一个顶部盒；但仍逐字符可查词（登记进同一
  /// [_charEntries]）。单组 / 单 cue 时结构退化为单字幕盒，与历史几何等价。TODO-1382：
  /// 副字幕也可经 [secondaryBlurEnabled]（模糊，独立 reveal）/ [secondaryHidden]（隐藏，
  /// [Opacity] 为 0：布局照常、不绘制）遮蔽，与主字幕对称——两种遮蔽都保留几何，
  /// 悬停 / 点击即可临时显形。
  List<Widget> _buildSubtitleLayer(
    BuildContext context,
    List<AudioCue> cues, {
    required bool isSecondary,
    required Size container,
  }) {
    // 遮蔽只在「用户没在看」时生效（暂停 / 查词时清晰，BUG-199 / BUG-2198 / BUG-2235）：
    // 模糊与隐藏共用**同一条**门——该层开着遮蔽、当前未显形、且用户没在看。历史上隐藏单独绕过
    // isPlaying（「暂停时自己冒出来才是惊吓」），实测这条特例正是用户报的两个症状：
    // ① 查词必先 `controller.pause()`（`lookup_favorite.part.dart`），暂停不解遮蔽
    //    就等于「查词时字幕仍然看不见」，而 registerHits 又按 [hidden] 关掉了字符命中
    //    登记——看不见也点不到，查词页面上无从对照原句；
    // ② 用户主动暂停想读一眼当前句时字幕也不回来。
    // 两症状同一根因，故删掉不对称、不再为隐藏留特例：暂停 = 用户已停下来看，遮蔽
    // （无论哪种视觉）都让位；恢复播放即自动遮回去（下一帧重算，无需复位显形态）。
    final bool obscureBlurEnabled = isSecondary
        ? widget.secondaryBlurEnabled
        : widget.blurEnabled;
    final bool revealed = _revealedFor(isSecondary: isSecondary);
    // 该层此刻是否应遮蔽（与具体视觉无关的共同门）：模糊与隐藏只在这一处分叉成两种
    // 视觉，判据本身不再有第二份。
    // 「用户在看」= 暂停（含查词自动暂停）**或**查词浮层还开着（BUG-2235：浮层里点
    // 「重播本句」会起播，只看 isPlaying 会在重播期间把字幕遮回去）。
    //
    // BUG-2256：这条自动显形与悬停 / 点击显形是**同一种行为**（遮蔽让位给「用户想看
    // 一眼」），因此归该层同一个显形开关管（主 [obscureRevealOnInteraction] / 副
    // [secondaryObscureRevealOnInteraction]）。关掉后该层遮蔽恒定
    // 生效：暂停、查词浮层、悬停、点击都不再揭开——用户关它就是要「遮蔽始终保持」，
    // 只堵住悬停 / 点击而漏掉暂停等于开关半失效（用户报：隐藏了字幕，一暂停就冒出来）。
    //
    // aJqIVUPxnd：移动端点开控制条（进度条）同样算「在看」（[revealWhileControlsVisible]）。
    final bool userIsReading = videoSubtitleViewerIsLooking(
      revealOnInteraction: _revealOnInteractionFor(isSecondary: isSecondary),
      isPlaying: widget.controller.isPlaying,
      lookupPopupVisible: widget.lookupPopupVisible,
      touchControlsVisible: _touchControlsVisible,
    );
    final bool obscureActive = !revealed && !userIsReading;
    final bool blurred = obscureBlurEnabled && obscureActive;
    // 隐藏态（该层开着「隐藏」且该遮蔽）。与 [blurred] 互斥（两者来自互斥的
    // VideoSubtitleObscureMode），但共用同一个显形态：悬停 / 点击即显形。
    final bool hidden =
        (isSecondary ? widget.secondaryHidden : widget.subtitleHidden) &&
        obscureActive;

    // TODO-1246：记录显示区高度，供 _styleForGrapheme 缩放 ASS 绝对字号 / 阴影。
    // 本 builder 早于层内字符 Builder 回调求值，故同帧写入即可被读到。
    _lastLayoutHeight = container.height;
    _lastLayoutWidth = container.width;
    // BUG-820：字号/描边/边距的缩放基准是 fit:contain 后**视频内容矩形**（与 \pos
    // 定位的 [mapPosFractionToContainer] 同一几何），不是容器——窗口比≠视频比
    // （letterbox/pillarbox）时容器高大于视频显示高，按容器缩放整体偏大、与 mpv
    // 不齐。首帧未解出（分辨率未知）为 null，_assFontScale 回退容器（历史行为）。
    final int? videoW = widget.controller.videoWidth;
    final int? videoH = widget.controller.videoHeight;
    final Size? videoContent = (videoW != null && videoH != null)
        ? fitVideoContentSize(videoW, videoH, container)
        : null;
    _lastVideoContentHeight = videoContent?.height;
    _lastVideoContentWidth = videoContent?.width;

    // 按 \pos / \an / MarginV 分组：主、副字幕都按各自位置分组（TODO-1341 后续）——同位置
    // 的 cue 归一堆叠、不同位置各自成组独立定位。副字幕不再被无条件塞进一个顶部盒：带显式
    // 位置（\pos 或 \an，即 ASS 副字幕）的组遵自带位置；纯 SRT 副字幕（anchor / pos 皆空）
    // 无位置信息才在 [_positionCueGroup] 里回退置顶（翻译参考，避让主字幕底部）。
    //
    // respectAssStyle 关 = **纯字幕模式**（asbplayer 语义，BUG-915）：不但样式统一，
    // 位置/层/边距也统一——全部 cue 折进**一个**底部组（副字幕仍置顶），并按文本去重
    // （KFX/多层特效把一句拆成多条同时事件，样式被统一后只剩裸文本拷贝，同位叠印成
    // 乱字——正是「样式不尊重、位置却尊重」的半吊子语义的病根；文本互异的堆叠分行）。
    // z 序（libass）：先按 ASS `Layer` 升序、同层按事件序——后画的盖先画的。招牌
    // （Layer 0 白底遮罩 + 手写字）必须垫在 Layer 1 对白之下，而不是按活跃集发现
    // 顺序谁靠后谁在上。
    final List<(String, List<AudioCue>)> groups = sortCueGroupsForPaint(
      widget.respectAssStyle
          ? _groupMainCuesByPosition(cues, isSecondary: isSecondary)
          : <(String, List<AudioCue>)>[('plain', _uniqueByText(cues))],
    );
    // BUG-3691：同一句被拆成多层同文本事件时，查词高亮只由一层认领（按绘制顺序，
    // 规则见 [resolveLookupHighlightOwners]）。本 builder 早于层内字符 Builder 求值，
    // 同帧写入即被 [_buildCueBox] 的 charWidget 读到。
    final Set<AudioCue> owners = resolveLookupHighlightOwners(
      highlight: widget.lookupHighlight,
      cuesInPaintOrder: <AudioCue>[
        for (final (String _, List<AudioCue> group) in groups) ...group,
      ],
      clipKeyOf: (AudioCue cue) {
        final SubtitleClip? clip = widget.respectAssStyle
            ? cue.markup?.clip
            : null;
        return clip == null ? null : clipGroupFingerprint(clip);
      },
    );
    if (isSecondary) {
      _lookupHighlightOwnersSecondary = owners;
    } else {
      _lookupHighlightOwnersMain = owners;
    }

    final List<(String, Widget)> positioned = <(String, Widget)>[
      for (final (String key, List<AudioCue> group) in groups)
        (
          '${isSecondary ? 's' : 'm'}|$key',
          _clipGroup(
            group,
            videoW,
            videoH,
            _positionCueGroup(
              context,
              // 槽位状态键带主/副层前缀：两层各自分组，同形键不得跨层串槽位状态
              // （TODO-1372）。
              '${isSecondary ? 's' : 'm'}|$key',
              group,
              isSecondary: isSecondary,
              blurred: blurred,
              hidden: hidden,
              container: container,
            ),
          ),
        ),
    ];

    // 各组填满整个 overlay、按各自锚点定位（TODO-1341），由 [_CueCollisionStack]
    // 叠放。按**分组键**挂 key：分组顺序=活跃集发现顺序（cue 文件序号），歌词/
    // 招牌与对白的序号在文件里交错时，每次换句两组在本列表里对调；无 key 时 Flutter
    // 按位置复用 element——底部组的 [AnimatedPadding] 被喂成顶部组的 padding
    // 目标（b:75→0 / t:0→15），把两组的 padding 差值**动画播出来**＝每句对白入场从
    // 底边滑升一次（用户报「字幕跳」，与 BUG-800 同类病但高一层：组间 element 复用）。
    // 键带 `s|` / `m|` 层前缀，两层摊平进同一容器后仍互不相撞。
    return <Widget>[
      for (final (String key, Widget w) in positioned)
        KeyedSubtree(key: ValueKey<String>(key), child: w),
    ];
  }

  /// ASS `\clip`/`\iclip` 真裁剪：组内所有 cue 共享同一裁剪（多层卡拉 OK 每层各自成组
  /// =单 cue 组，天然满足）时，把组的定位盒包进 [ClipPath]。路径坐标是归一化分数
  /// （PlayRes 空间），映射基准=fit:contain 视频内容矩形（与 \pos / 字号缩放同一几何，
  /// BUG-820）；组盒填满层边界（局部坐标==overlay 坐标），故绝对路径直接可用。多 cue
  /// 组裁剪不一致（罕见）不裁（画全部近似，与历史一致）。respectAssStyle 关不裁。
  Widget _clipGroup(
    List<AudioCue> group,
    int? videoW,
    int? videoH,
    Widget child,
  ) {
    if (!widget.respectAssStyle) return child;
    final SubtitleClip? clip = group.first.markup?.clip;
    if (clip == null) return child;
    // 同值即同裁剪（BUG-1775）：identity 相同免算指纹；值相等但对象不同（同一特效拆
    // 多条 Dialogue 各自解析出等值 clip）也不放弃裁剪。
    final String fp = clipGroupFingerprint(clip);
    for (final AudioCue cue in group.skip(1)) {
      final SubtitleClip? other = cue.markup?.clip;
      if (other == null) return child;
      if (!identical(other, clip) && clipGroupFingerprint(other) != fp) {
        return child;
      }
    }
    return ClipPath(
      clipper: _AssClipClipper(clip: clip, videoW: videoW, videoH: videoH),
      child: child,
    );
  }

  /// 纯字幕模式（respectAssStyle 关，BUG-915）：按 `text` 去重、保留发现顺序。KFX/
  /// 多层卡拉 OK 的同句多层拷贝（样式统一后内容全同）只渲染一条；文本互异的保留（由
  /// 单组竖排堆叠、不叠印）。respectAssStyle 开不走本路径（层语义由分组键承载）。
  List<AudioCue> _uniqueByText(List<AudioCue> cues) {
    final Set<String> seen = <String>{};
    return <AudioCue>[
      for (final AudioCue cue in cues)
        if (seen.add(cue.text)) cue,
    ];
  }

  /// TODO-1341：把主字幕活动集按「有效定位」（\pos 分数 + 锚点，或纯锚点）分组，保留发现
  /// 顺序。同组的 cue 共享一个位置、竖排堆叠；不同组各自独立定位，从而顶部歌词与底部对白
  /// 不再被裹挟到同一处。返回每组的 (分组键, cue 列表)（组内顺序即活动集顺序；分组键给
  /// [_syncGroupSlots] 作跨帧槽位状态的身份，TODO-1372）。
  /// [isSecondary]：本次分组属于哪一层——底部基线折叠判据要拿**该层**的用户基线
  /// （[_layerBaseline]）当阈值，否则副字幕的分组会钉在主字幕基线上、与它自己的渲染基线
  /// 脱节。分组键只在层内使用（调用方已加 `m|` / `s|` 前缀），两层同形键不会互串。
  List<(String, List<AudioCue>)> _groupMainCuesByPosition(
    List<AudioCue> cues, {
    required bool isSecondary,
  }) {
    final Map<String, List<AudioCue>> byKey = <String, List<AudioCue>>{};
    final List<(String, List<AudioCue>)> order = <(String, List<AudioCue>)>[];
    for (final AudioCue cue in cues) {
      final String posKey = _positionKey(cue.markup, isSecondary: isSecondary);
      // BUG-4352：显式定位（`\pos` / `\move`）事件**各自成组**，同位也不进同一个 Column。
      // libass 对显式定位事件不做碰撞检测（`detect_collisions = !explicit`）：同一 `\pos`
      // 上的多条事件按 Layer / 事件序原地叠画。卡拉 OK 特效正是靠这个出效果——整行底字一条、
      // 逐音节高亮 / 光晕拷贝若干条，全部钉在同一个 `\pos`。旧实现按位置键把它们塞进一个
      // 竖排堆叠组，结果底字、光晕、单音节「la,」被排成上下好几行（副字幕顶部歌词叠行、
      // 光晕残影）。分组键追加事件身份，组内恒单 cue，绘制顺序仍由 [sortCueGroupsForPaint]
      // 按 Layer + 事件序决定。
      final String key =
          isExplicitlyPositionedCue(
            cue.markup,
            respectAssStyle: widget.respectAssStyle,
          )
          ? '$posKey#${_explicitCueIdOf(cue)}'
          : posKey;
      final List<AudioCue>? existing = byKey[key];
      if (existing != null) {
        existing.add(cue);
      } else {
        final List<AudioCue> group = <AudioCue>[cue];
        byKey[key] = group;
        order.add((key, group));
      }
    }
    // BUG-840：跨组底部碰撞避让。`_positionKey` 把底部基线折叠组（渲染在同一
    // `max(bottomPadding, ...)` 基线）还按 Layer / MarginL/R 拆成多组时，双语对白（日文一
    // 层 + 中文一层、或水平边距各异）会各自成组、又都锚到同一底基线 → 叠印糊字。libass 语义：
    // 同位不同文本的底部事件竖排避让、不叠印。修复：把**文本两两互异**的底部基线折叠组合并进
    // 一个堆叠组（竖排分行）；同文本的多层拷贝（卡拉OK特效层，BUG-833，通常 \pos / 顶部锚点，
    // 不落底部基线桶）不合并，仍各自成组同位叠画出特效。
    final List<(String, List<AudioCue>)> grouped = _mergeBottomBaselineGroups(
      order,
      isSecondary: isSecondary,
    );
    // 组内按 MarginV 升序稳定排序：折进同一基线桶的底部双语（JP MarginV=4 + CH MarginV=30）
    // 竖排堆叠时，MarginV 小的贴锚点（底部锚组 slot0 在底）、大的在上，复现 libass「MarginV
    // 越大离底越远」的相对次序，不再依赖字幕文件里 JP/CH 的书写先后（本 BUG 的次序保证）。
    // 稳定排序对同 MarginV（多行歌词 / 纯 SRT null）零改动，且只预排序 cue 顺序、不移动
    // [_syncGroupSlots] 里按 identity 稳定的在屏槽位（BUG-698 不变量保持）。
    double mvOf(AudioCue c) {
      final double? mv = c.markup?.cueStyle?.marginV;
      return (mv == null || mv <= 0) ? 0 : mv;
    }

    for (final (String, List<AudioCue>) entry in grouped) {
      final List<AudioCue> group = entry.$2;
      if (group.length < 2) continue;
      // 稳定排序（List.sort 非稳定）：以原始下标做 tie-break，保证同 MarginV 保持发现次序。
      final List<AudioCue> byIndex = List<AudioCue>.of(group);
      group.sort((AudioCue a, AudioCue b) {
        final int c = mvOf(a).compareTo(mvOf(b));
        return c != 0 ? c : byIndex.indexOf(a).compareTo(byIndex.indexOf(b));
      });
    }
    return grouped;
  }

  /// BUG-840：把**文本两两互异**的底部基线折叠组合并进一个堆叠组（跨组底部碰撞避让）。
  ///
  /// 「底部基线折叠」= 无 \pos / \move、竖直锚点=底部、且 MarginV 会被 [_paddingFor] 的
  /// `max(bottomPadding, scaledMarginV)` 夹回同一底基线（MarginV 空 / <=0 / <= bottomPadding）。
  /// 这些组全部渲染在同一 y——双语对白（日文层 + 中文层、或 MarginL/R 各异）被
  /// [_positionKey] 按 Layer / 水平边距拆成多组时会叠印糊字。按**水平锚点**分桶（左/中/右对齐
  /// 各成一栏，不横向混排），桶内若全部文本互异（双语 / 多行不同翻译）→ 合并成一个竖排堆叠组，
  /// 键归一为不含 Layer / MarginL/R 的底部基线桶（跨帧稳定，[_syncGroupSlots] 槽位身份不漂移）。
  /// 桶内出现重复文本（同句多层拷贝=卡拉OK特效层，应同位叠画不拆行）则整桶不合并，保持
  /// [_positionKey] 原分组（各层同位叠画，BUG-833 不回归）。非底部 / 带显式位置的组原样保留。
  List<(String, List<AudioCue>)> _mergeBottomBaselineGroups(
    List<(String, List<AudioCue>)> order, {
    required bool isSecondary,
  }) {
    final double userBase = _layerBaseline(isSecondary);
    bool isBottomBaselineFolded(AudioCue cue) {
      final SubtitleMarkup? m = cue.markup;
      if (m == null) return true; // 纯 SRT / 无 markup：底部居中、无 MarginV → 折叠
      if (m.posFraction != null) return false;
      if (widget.respectAssStyle && m.move != null) return false;
      // 带 \clip 的 cue 走帧空间绝对定位（BUG-1775），不属于基线桶。
      if (widget.respectAssStyle && m.clip != null) return false;
      final SubtitleVAlign v = m.anchor?.vertical ?? SubtitleVAlign.bottom;
      if (v != SubtitleVAlign.bottom) return false;
      final double? mv = m.cueStyle?.marginV;
      if (mv == null || mv <= 0) return true;
      return mv <= userBase;
    }

    // 按水平锚点分桶收集底部基线折叠组的 order 下标（组内 cue 同键、同折叠态，取代表判断）。
    final Map<int, List<int>> bucketsByAh = <int, List<int>>{};
    for (int i = 0; i < order.length; i++) {
      final AudioCue rep = order[i].$2.first;
      if (!isBottomBaselineFolded(rep)) continue;
      final int ah =
          (rep.markup?.anchor?.horizontal ?? SubtitleHAlign.center).index;
      (bucketsByAh[ah] ??= <int>[]).add(i);
    }

    // 需合并的桶：>=2 组且桶内文本两两互异。keepInto[drop]=keep（首组），mergedCues[keep]=并集。
    final Map<int, int> dropInto = <int, int>{};
    final Map<int, List<AudioCue>> mergedCues = <int, List<AudioCue>>{};
    final Map<int, int> mergedAh = <int, int>{};
    bucketsByAh.forEach((int ah, List<int> idxs) {
      if (idxs.length < 2) return;
      final Set<String> seen = <String>{};
      bool distinct = true;
      for (final int i in idxs) {
        for (final AudioCue cue in order[i].$2) {
          if (!seen.add(cue.text)) {
            distinct = false;
            break;
          }
        }
        if (!distinct) break;
      }
      if (!distinct) return;
      final int keep = idxs.first;
      final List<AudioCue> union = <AudioCue>[];
      for (final int i in idxs) {
        union.addAll(order[i].$2);
        if (i != keep) dropInto[i] = keep;
      }
      mergedCues[keep] = union;
      mergedAh[keep] = ah;
    });
    if (dropInto.isEmpty) return order;

    // 重建 order：keep 位置换成合并组（键归一），drop 位置跳过，其余原样、保持发现顺序。
    final List<(String, List<AudioCue>)> out = <(String, List<AudioCue>)>[];
    for (int i = 0; i < order.length; i++) {
      if (dropInto.containsKey(i)) continue;
      final List<AudioCue>? union = mergedCues[i];
      if (union != null) {
        final String key =
            'a:${SubtitleVAlign.bottom.index}:${mergedAh[i]}:-1:-1:-1';
        out.add((key, union));
      } else {
        out.add(order[i]);
      }
    }
    return out;
  }

  /// 一条 cue 的「有效定位」分组键（TODO-1341）：有 \pos 时按分数（+ 锚点），否则按锚点
  /// （竖直 + 水平对齐）+ MarginV。同键的 cue 同位置堆叠，不同键各自独立定位。
  ///
  /// TODO-1372/BUG-698 语义归一：渲染路径把「anchor 缺省」当底部居中（[_alignFor] /
  /// [_paddingFor] / forceTop 判据全同构），把「MarginV<=0」当无 MarginV（[_scaledMarginV]
  /// 都回退历史基线）。归一进键后，渲染完全相同的 cue 必然同组堆叠，而不是分成两组叠印
  /// 在同一位置互相压字。
  ///
  /// BUG-（双语底部对白 MarginV 塌陷重叠）：底部锚点的最终基线是
  /// `max(bottomPadding, scaledMarginV)`（[_paddingFor]，单调抬升不越用户基线）。故**两条
  /// 底部 cue 的 MarginV 都 <= 用户 bottomPadding 时会被 max 夹到同一基线**——若仍按原始
  /// MarginV 拆成两组，两组各自定位却落在同一 y、互相压字（如典型双语 Dial_JP MarginV=4 +
  /// Dial_CH MarginV=30，both < 默认 75）。修复：底部锚点先按**渲染后基线是否真的不同**归键
  /// ——MarginV 缩放后 <= bottomPadding（会被 max 夹回基线）的一律折进基线桶（key mv=-1），
  /// 使它们同组、竖排堆叠（libass 的碰撞下推同效果），不再叠印。真正超出基线（标题
  /// MarginV=400 等）才保留各自 authored 高度（TODO-1341 行为不变）。顶部/中部锚点无 max
  /// 夹逻辑（[_paddingFor] 直接用 scaledMarginV），保持按原始 MarginV 分键。
  String _positionKey(SubtitleMarkup? markup, {required bool isSecondary}) {
    final SubtitlePos? pf = markup?.posFraction;
    final SubtitleAnchor? a = markup?.anchor;
    final int av = (a?.vertical ?? SubtitleVAlign.bottom).index;
    final int ah = (a?.horizontal ?? SubtitleHAlign.center).index;
    // ASS Layer 纳入键（libass 语义：碰撞/竖排堆叠**只发生在同层事件之间**，不同层各按
    // 自带位置叠画）。多层卡拉 OK（同句歌词拆光晕层+主文字层+点缀层，Layer 3/4/5）分属
    // 不同组、同锚点同位叠出一行特效，不再被裹挟进一个 Column 竖排成「三个字幕」。
    // Layer 0（srt/vtt/无 Layer 列）不加后缀，既有分组键与槽位状态字面不变。
    final int layer = markup?.layer ?? 0;
    final String lk = layer != 0 ? ':L$layer' : '';
    // 静态 \clip 纳入键（BUG-1775）：不同裁剪窗的事件（左右分屏卡拉OK各 \clip 半边）
    // 绝不能同组进一个 Column——组内裁剪不一致会整组放弃裁剪、竖排还会把片段错位堆行。
    // 各自成组后同位叠画，由各组的 [_clipGroup] 分别真裁。无 clip（srt/vtt/普通 ASS）
    // 后缀为空，既有键字面不变。
    final SubtitleClip? clip = widget.respectAssStyle ? markup?.clip : null;
    final String ck = clip != null ? ':c${clipGroupFingerprint(clip)}' : '';
    if (pf != null) {
      return 'p:${pf.xFraction.toStringAsFixed(4)},'
          '${pf.yFraction.toStringAsFixed(4)}:$av:$ah$lk$ck';
    }
    // \move（TODO-1374）：自带绝对位置（起点）→ 各自成组走绝对定位，不与锚点 cue 同组。
    final SubtitleMove? move = widget.respectAssStyle ? markup?.move : null;
    if (move != null) {
      return 'mv:${move.x1Fraction.toStringAsFixed(4)},'
          '${move.y1Fraction.toStringAsFixed(4)}:$av:$ah$lk$ck';
    }
    // MarginV（同锚点内不同竖直边距）纳入键：消除旧「同锚点不同 MarginV 被裹挟进一个
    // Column 挤在一起」的降级（OP/ED 标题与多行歌词那样各在其 authored 高度）。
    // MarginV 仅 ASS 非空（srt/vtt 的 cueStyle 为 null），故 srt/vtt 分组行为像素级不变。
    final double? mvRaw = markup?.cueStyle?.marginV;
    final SubtitleVAlign vertical = a?.vertical ?? SubtitleVAlign.bottom;
    final int mv;
    if (mvRaw == null || mvRaw <= 0) {
      mv = -1;
    } else if (clip != null) {
      // 带 \clip 的 cue 走帧空间绝对定位（[resolveClipCueAnchorFraction]），MarginV 是
      // 帧位置的一部分——不折基线桶（折叠会抹掉位置差、也会被 [_mergeBottomBaselineGroups]
      // 拽回用户基线，与 clip 几何脱节，正是本 bug 的病根）。
      mv = mvRaw.round();
    } else if (vertical == SubtitleVAlign.bottom) {
      // 底部锚点折叠判据用**原始 MarginV**（PlayRes 像素、显示无关），不用缩放值：缩放值
      // `_scaledMarginV` 随显示区高变化，大屏（显示区高 >> PlayResY）时第二语言对白的
      // MarginV 缩放后会超出固定的 bottomPadding（如 CH MarginV=30 在 2160 高显示区 → 90 >
      // 75），被错判成「独立位置」而脱离基线桶——它与仍折在基线的第一语言各自定位却落在
      // 相邻高度，大字号盒相交、重现 BUG-709 的双语底部塌陷重叠（仅大屏触发）。原始值判据
      // 在任何显示尺寸都一致：MarginV <= 用户基线的底部对白恒折进基线桶竖排堆叠（libass
      // 碰撞下推同效果），只有真正的高位标题（大 MarginV，如 400）才独立占 authored 高度
      // （TODO-1341 不回归）。以原始值入键（而非缩放 round），组身份也不随显示尺寸漂移，
      // 跨帧槽位状态（[_syncGroupSlots]）不因窗口缩放churn。
      // 与 [resolveBottomBaseline] 同源（BUG-1335）：基线桶的判据就是「渲染基线是否等于
      // 用户基线」。两处曾各写各的（这里比原始值、那边 max 缩放值），在高分屏上脱节成
      // 「同组不同 padding」，组代表一切换字幕就跳。改成问同一个函数，脱节在结构上不可能。
      mv =
          isBaselineBucketMarginV(
            userBase: _layerBaseline(isSecondary),
            rawMarginV: mvRaw,
          )
          ? -1
          : mvRaw.round();
    } else {
      mv = mvRaw.round();
    }
    // MarginL/MarginR（水平边距，原始 PlayResX 像素——显示无关，组身份不随窗口缩放漂移）
    // 纳入键：行级横移对白（如 MarginL=900 挪到说话人一侧）与常规居中对白水平盒不同，
    // 不得同组共用一个代表 padding。无边距（null/<=0）归一成 -1（srt/vtt 恒 -1，分组
    // 行为像素级不变）。
    final double mlRaw = markup?.cueStyle?.marginL ?? 0;
    final double mrRaw = markup?.cueStyle?.marginR ?? 0;
    final int ml = mlRaw > 0 ? mlRaw.round() : -1;
    final int mr = mrRaw > 0 ? mrRaw.round() : -1;
    return 'a:$av:$ah:$mv:$ml:$mr$lk$ck';
  }

  /// TODO-1372/BUG-698：把一组的当前活动 cue 对齐进跨帧槽位表（不变量见 [_groupSlots]），
  /// 返回本帧渲染用的槽位列表（锚点侧在前）。同一活动集重复调用幂等（布局重跑安全）。
  List<_GroupSlot> _syncGroupSlots(String slotKey, List<AudioCue> cues) {
    final List<_GroupSlot> slots = _groupSlots.putIfAbsent(
      slotKey,
      () => <_GroupSlot>[],
    );
    // ① 存活标记：槽主仍在活动集 → 在屏；否则离场（远端有人时渲染成隐形占位）。
    final Set<AudioCue> pending = HashSet<AudioCue>.identity()..addAll(cues);
    for (final _GroupSlot slot in slots) {
      slot.alive = pending.remove(slot.cue);
    }
    // ② 新进 cue（按活动集顺序）：先补最靠锚点的空槽，没有才追加远端——都不挤动在屏 cue。
    for (final AudioCue cue in cues) {
      if (!pending.contains(cue)) continue;
      final int free = slots.indexWhere((_GroupSlot s) => !s.alive);
      if (free >= 0) {
        slots[free]
          ..cue = cue
          ..alive = true;
      } else {
        slots.add(_GroupSlot(cue));
      }
    }
    // ③ 远端的空槽不撑任何人，立即裁掉（在屏 cue 位置不受影响）。
    while (slots.isNotEmpty && !slots.last.alive) {
      slots.removeLast();
    }
    return slots;
  }

  /// TODO-1341：把一个位置分组（同锚点的 cue 列表）渲染成**定位好**的字幕盒——按跨帧稳定
  /// 槽位竖排堆叠成 [Column]（TODO-1372，不变量见 [_groupSlots]）、套查词点击 / 模糊 / 悬停
  /// 交互（[_wrapInteractive]），再按该组代表 markup 的 \pos / 锚点定位。无显式位置的副字幕
  /// 组强制顶部。返回填满层边界（[Align] / [Stack]）、可作 [Stack] 直接子的定位盒。
  /// [slotKey] 是带层前缀的分组键，作 [_groupSlots] 里槽位状态的身份。
  Widget _positionCueGroup(
    BuildContext context,
    String slotKey,
    List<AudioCue> cues, {
    required bool isSecondary,
    required bool blurred,
    required bool hidden,
    required Size container,
  }) {
    // 定位代表 markup（分组键已把 \pos / \an / MarginV 语义归一，组内任取一条定位等价，
    // 代表随活动集增减翻转不改变几何）。副字幕若带**显式**位置
    // （\pos 或 \an，即 ASS 副字幕）遵其自带位置（各遵自带位置，消除「副字幕总被拽到顶部」的
    // 降级）；纯 SRT 副字幕（anchor / pos 皆空、无位置信息）才回退强制置顶（翻译参考，避让主
    // 字幕底部，与历史一致）。
    // 纯字幕模式（respectAssStyle 关，BUG-915）：位置语义整体归零——\pos / \an / MarginV /
    // \move 全不参与，主字幕恒底部居中基线、副字幕恒置顶（asbplayer 语义）。ownMarkup 置
    // null 让下游 ownPos / ownAnchor / posMarkup / margins 全走「无位置信息」分支，零特例。
    final SubtitleMarkup? ownMarkup = widget.respectAssStyle
        ? cues.first.markup
        : null;
    // 副字幕默认置顶（翻译参考，避让主字幕底部对白）；但若它自带**非底部**位置——\pos，或
    // \an 顶部 / 中部（作者本就把它放在别处，如顶部歌词 / 招牌 / 中部注释）——则遵其自带位置，
    // 不再硬拽到顶（消除「副字幕总被降级到顶部」）。自带底部 / 无位置的副字幕（纯 SRT、\an2
    // 对白）仍置顶，避免与主字幕底部对白撞在同一处（asbplayer 式双语上下分栏）。
    final SubtitlePos? ownPos = ownMarkup?.posFraction;
    final SubtitleAnchor? ownAnchor = ownMarkup?.anchor;
    final bool ownNonBottom =
        ownPos != null ||
        ownMarkup?.move != null || // \move 自带绝对位置，不被强制锚定（TODO-1374）
        // \clip 走帧空间绝对定位（BUG-1775）：强制置顶会把文本拽离作者裁剪窗。
        ownMarkup?.clip != null ||
        (ownAnchor != null && ownAnchor.vertical != SubtitleVAlign.bottom);
    // TODO-2838：锚定解析收敛成统一函数（[resolveLayerForcedAnchor]）——用户锚定（含
    // 拖拽预览）、副字幕自动对侧、ASS 自带位置的优先级都在那一处，此处不再叠 if。
    // 旧 `forceTop = isSecondary && !ownNonBottom` 是它在「主恒底锚」时代的特例投影。
    final SubtitleLayerVAnchor? forcedAnchor = _layerForcedAnchor(
      isSecondary: isSecondary,
      ownNonBottom: ownNonBottom,
    );
    final bool forceTop = forcedAnchor == SubtitleLayerVAnchor.top;
    final SubtitleMarkup? posMarkup = forcedAnchor != null ? null : ownMarkup;
    // 本组生效的竖直锚：决定堆叠增长方向（槽位远端在哪一侧）。
    final SubtitleVAlign effectiveV = forcedAnchor != null
        ? (forceTop ? SubtitleVAlign.top : SubtitleVAlign.bottom)
        : (ownAnchor?.vertical ?? SubtitleVAlign.bottom);

    // TODO-1372/BUG-698：组内跨帧稳定槽位（锚点侧在前，不变量见 [_groupSlots]）。Column
    // 自顶向下渲染：底部锚组反转（slot0 贴底、新 cue 往上长），顶部/中部锚组顺序（slot0
    // 贴顶、新 cue 往下长；中部锚组增长对称外扩，重叠罕见，接受半高偏移）。
    // 纯字幕模式（BUG-3608）：位置语义归零后整层折进一个堆叠组，入槽次序按作者排版的
    // 竖直次序（\pos y / 锚点+MarginV），否则先写的行恒贴锚点——作者用 \pos 排成「先写
    // 的在上」的同时间戳两行会上下颠倒。尊重样式时位置由分组键承载，不走这里。
    final List<AudioCue> slotOrder = widget.respectAssStyle
        ? cues
        : orderPlainCuesByAuthoredPosition(
            cues,
            anchorBottom: effectiveV == SubtitleVAlign.bottom,
          );
    final Offset? posScreen = _posScreen(posMarkup, container, cue: cues.first);
    final bool isAbsolutePositioned =
        posScreen != null ||
        (posMarkup?.clip != null &&
            _clipFrameAnchorScreen(posMarkup, container) != null);
    // ASS MarginL/MarginR（水平边距）缩放到显示尺寸：横移对白（说话人一侧）/ an7 左上
    // 招牌的左缘偏移各就其位。
    //
    // 这里读 [ownMarkup] 而**不是** [posMarkup]（BUG-1730 续）：posMarkup 在
    // `forcedAnchor != null` 时被整个置 null，那是**竖直**强制锚定，却把水平排版盒
    // 一起丢掉了 —— 于是底锚（默认，forcedAnchor==null）扣掉双侧 MarginL/R（常见
    // 26~80px），顶锚反而一点不扣、换行宽度更大。用户报的「底部锚定才断行、顶部不断」
    // 就是这条不对称。竖直方向（scaledMarginV / rawMarginV）必须继续走 posMarkup，
    // 否则用户选的锚定会被 ASS MarginV 顶回去。
    // respectAssStyle=false 时 ownMarkup 恒 null，纯字幕路径零行为变化。
    final double? scaledMarginL = _scaledMarginX(
      ownMarkup,
      ownMarkup?.cueStyle?.marginL,
    );
    final double? scaledMarginR = _scaledMarginX(
      ownMarkup,
      ownMarkup?.cueStyle?.marginR,
    );
    final double sideBar = _pillarboxSideInset();
    final double? maxTextWidth = isAbsolutePositioned
        ? null
        : math.max(
            1.0,
            container.width -
                (sideBar + (scaledMarginL ?? 0)) -
                (sideBar + (scaledMarginR ?? 0)) -
                kVideoSubtitleBoxPadding.horizontal,
          );
    final List<_GroupSlot> slots = _syncGroupSlots(slotKey, slotOrder);
    final Iterable<_GroupSlot> topToBottom = effectiveV == SubtitleVAlign.bottom
        ? slots.reversed
        : slots;
    Widget content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        // 每个槽位按 **cue 身份**挂 key：组内 cue 数量变化（相邻/重叠对白进出场）时，
        // Flutter 按身份而非 Column 位置复用 element。没有 key 时，底部锚组的 reversed
        // 顺序让新 cue 追加在 Column 头部，在屏 cue 的 element 被按位置复用成**另一条**
        // cue（文本+\fad 不透明度瞬跳 1→0）——双语字幕闪烁的直接根因。槽位数据层的跨帧
        // 稳定（TODO-1372/BUG-698）必须传导到 element 层才有效。
        for (final _GroupSlot slot in topToBottom)
          KeyedSubtree(
            key: ObjectKey(slot.cue),
            child: slot.alive
                // 隐藏且未显形时不登记查词命中（registerHits=false）：盒子虽在树上，
                // 看不见的字就不该能被点中查词 / 被键盘选词光标走到。一条数据判据同时
                // 掐掉字符 tap、glyph 命中吸收与 caret 目标，无需在三处各加分支。
                ? _buildCueBox(
                    context,
                    slot.cue,
                    isSecondary: isSecondary,
                    blurred: blurred,
                    registerHits: !hidden,
                    maxTextWidth: maxTextWidth,
                  )
                // 离场 cue 的隐形占位：保持原盒尺寸撑住远端在屏字幕的槽位（不登记查词
                // 命中、不响应指针、无收藏角标）。libass「事件在屏期间位置不变」语义的
                // 槽位版。
                : IgnorePointer(
                    child: Opacity(
                      opacity: 0,
                      child: _buildCueBox(
                        context,
                        slot.cue,
                        isSecondary: isSecondary,
                        blurred: blurred,
                        registerHits: false,
                        maxTextWidth: maxTextWidth,
                      ),
                    ),
                  ),
          ),
      ],
    );

    content = _wrapInteractive(
      context,
      content,
      isSecondary: isSecondary,
      blurred: blurred,
      hidden: hidden,
    );

    if (posScreen != null) {
      // \pos 绝对定位：把字幕盒的 \an 锚点精确落到映射坐标（\pos 覆盖 MarginV）。
      final SubtitleAnchor anchor =
          posMarkup!.anchor ??
          const SubtitleAnchor(SubtitleVAlign.bottom, SubtitleHAlign.center);
      return _absolutePositioned(posScreen, anchor, content);
    }
    // 无 \pos/\move 但带静态 \clip（BUG-1775）：排版必须与裁剪同一几何——按 libass 语义
    // 用 Alignment + Margin 在帧空间合成锚点，走与 \pos 相同的绝对定位。视频未解码时锚点
    // 解不出（null），回退历史锚点路径（与 \pos 同款降级，首帧仍有字幕）。
    if (posMarkup?.clip != null) {
      final Offset? clipAnchorScreen = _clipFrameAnchorScreen(
        posMarkup,
        container,
      );
      if (clipAnchorScreen != null) {
        final SubtitleAnchor anchor =
            posMarkup!.anchor ??
            const SubtitleAnchor(SubtitleVAlign.bottom, SubtitleHAlign.center);
        return _absolutePositioned(clipAnchorScreen, anchor, content);
      }
    }
    // 无 \pos：纯 SRT 副字幕强制顶部锚点；否则按 markup 锚点（null → 历史底居中）。
    final SubtitleAnchor? anchor = forceTop
        ? const SubtitleAnchor(SubtitleVAlign.top, SubtitleHAlign.center)
        : posMarkup?.anchor;
    // ASS MarginV（同锚点内竖直边距）缩放到显示尺寸，作为该组距锚点边的偏移，使作者用
    // MarginV 放在不同高度的同锚点 cue（标题 + 多行歌词）各就其位（TODO-1341 后续）。
    final double? scaledMarginV = forceTop ? null : _scaledMarginV(posMarkup);
    // 原始 MarginV（PlayRes 像素）：底部基线真相源 [resolveBottomBaseline] 要用它判断
    // 本组是否落在基线桶——与 [_positionKey] 的分组判据同一个量（BUG-1335）。
    final double? rawMarginV = forceTop ? null : posMarkup?.cueStyle?.marginV;
    return Align(
      alignment: _alignFor(anchor),
      child: _anchoredPadded(
        anchor,
        // 探针在 padding 之内：碰撞判定量的是字幕盒本身，不含边距 / 避让 padding。
        _CueCollisionProbe(
          role: isSecondary
              ? _CueCollisionRole.secondaryAnchored
              : _CueCollisionRole.mainAnchored,
          direction: switch (anchor?.vertical ?? SubtitleVAlign.bottom) {
            SubtitleVAlign.top => _CueYieldDirection.down,
            SubtitleVAlign.bottom => _CueYieldDirection.up,
            SubtitleVAlign.middle => _CueYieldDirection.none,
          },
          cues: cues,
          child: content,
        ),
        scaledMarginV,
        scaledMarginL,
        scaledMarginR,
        isSecondary: isSecondary,
        rawMarginV: rawMarginV,
      ),
    );
  }

  /// TODO-1312 / TODO-1341：给一「组」字幕盒套字的命中区（[SubtitleGlyphHitArea]）、
  /// 听力沉浸模糊（仅主层）、桌面 hover（显形 / 光标唤回 / Shift-悬停查词）。定位在
  /// [_positionCueGroup] 里做，本方法只负责交互层包裹（原 _buildSubtitleLayer 中段抽出）。
  ///
  /// 查词手势的识别器不在这里，在整层的 [SubtitleLookupGestureLayer]：只收命中字的指针
  /// （BUG-553 门控），命中反查扫全 [_charEntries]（含各组各层）。
  Widget _wrapInteractive(
    BuildContext context,
    Widget content, {
    required bool isSecondary,
    required bool blurred,
    required bool hidden,
  }) {
    // 拖拽调整模式（TODO-2838）：该层指针面整体让给拖拽——不挂查词点击 / glyph 吸收 /
    // 模糊显形 / hover 通道（模式内字幕保持清晰便于对位），套可拖指示边框 + 竖直拖动。
    // 模式关闭（didUpdateWidget 清预览）后走下方原路径，查词 / 悬停 / 模糊全部恢复。
    if (widget.dragAdjustEnabled) {
      return _wrapDragAdjust(content, isSecondary: isSecondary);
    }
    if (widget.onCharTap != null) {
      // 查词优先（BUG-838）：命中字符 glyph 时**吸收**指针（[hitTest] 返回 true），阻止其
      // 下探到 media_kit 进度条。进度条 seek 走裸 [Listener.onPointerDown/Up]（见 media_kit
      // `MaterialSeekBar`），**不进手势竞技场**——[SubtitleLookupGestureLayer] 赢竞技场也拦不住
      // 它，只能在上层截断命中链。点字缝 / 空白仍返回 false、translucent 穿透 → 进度条 seek、
      // 点画面唤控制条一切照旧（BUG-198/553 non-opaque 穿透纪律不回归）。判据与查词识别器
      // 同一条（[_hitEntryIndexAt] >= 0），保证「查词命中」与「吸收命中」严格一致。
      content = SubtitleGlyphHitArea(
        hitTestChar: (Offset globalPosition) =>
            _hitEntryIndexAt(globalPosition) >= 0,
        child: content,
      );
    }

    if (blurred) {
      // 模糊态：盖一层高斯模糊。强度随字号缩放（见 [VideoSubtitleOverlay.obscureBlurSigma]），
      // 字号越大糊得越狠，保证任何字号下都真读不出（旧的固定 8px 对大字号太浅，用户报
      // 「模糊度不够」）。
      final double sigma = VideoSubtitleOverlay.obscureBlurSigma(
        widget.fontSize,
      );
      content = ImageFiltered(
        imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
        child: content,
      );
    }
    if (hidden) {
      // 隐藏态的视觉：布局照常、不绘制（RenderOpacity 在 alpha==0 直接跳过 paint，无额外
      // 栅格化开销；布局与命中几何不变，MouseRegion / 点击热区才有真实面积可用）。
      // **必须与上面的模糊视觉同一层**：两者都在 `dragAdjustEnabled` 早退之后，于是
      // 「拖拽调整模式内字幕保持清晰便于对位」这条既有契约对两种遮蔽同时成立。放在
      // [_positionCueGroup] 里（早退之外）会让拖拽模式内的隐藏字幕仍然全透明——用户拖一个
      // 看不见的盒子、连可拖指示边框都被 Opacity 吞掉，而松手真会写入新的字幕位置。
      content = Opacity(opacity: 0, child: content);
    }
    if (blurred || hidden) {
      // 遮蔽态共用的「点击显形」热区：盖在遮蔽视觉之上，顺带拦掉落在盒面上的字符点击
      // （避免误触查词）。移动端无 OS hover，这是隐藏 / 模糊态唯一的显形通道；桌面端另有
      // 下面 MouseRegion 的悬停显形。模糊与隐藏共用同一条，隐藏不再是「整条不渲染」的特例。
      content = Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          content,
          Positioned.fill(
            child: GestureDetector(
              key: const Key('video-subtitle-reveal'),
              behavior: HitTestBehavior.translucent,
              // 关掉「交互显形」时热区照挂、只是不显形：它的第二职责（拦掉落在盒面上的
              // 字符点击）与显形无关，撤掉会让隐藏态的不可见字符重新可点查词。
              onTap: () {
                if (!_revealOnInteractionFor(isSecondary: isSecondary)) {
                  return;
                }
                _setRevealed(true, isSecondary: isSecondary, byTap: true);
              },
            ),
          ),
        ],
      );
    }

    // 桌面悬停：①听力沉浸显形/复原（主/副各按自己的模糊开关，TODO-1382）②向页面回报
    // hover（唤回光标 + 续命控制条，BUG-283/284）③Shift-鼠标悬停查词（TODO-756a）。三者
    // 合一个 opaque:false 的 MouseRegion（不阻断 hover 下探 media_kit，BUG-198）。仅确需
    // hover 时挂（外观零变化）。
    // 显形的驱动者是该层的**遮蔽开关**（模糊 or 隐藏），不是当前遮蔽态——hidden/blurred
    // 在已显形时为 false，拿它做判据会让 onExit 复位不回去（显形态锁死）。
    final bool layerObscureEnabled =
        (isSecondary ? widget.secondaryBlurEnabled : widget.blurEnabled) ||
        (isSecondary ? widget.secondaryHidden : widget.subtitleHidden);
    // 该层「交互显形」关掉后，悬停不再显形（②③ 两个用途仍各按自己的条件挂）。
    final bool hoverRevealEnabled =
        layerObscureEnabled &&
        _revealOnInteractionFor(isSecondary: isSecondary);
    final bool needHover =
        hoverRevealEnabled ||
        widget.onHoverChanged != null ||
        widget.onCharHover != null;
    if (!needHover) return content;
    // ② 的回报只认**真实指针移动**（onHover），不在 onEnter 里发：MouseTracker 在
    // 「字幕盒挪到静止指针之下」（\pos 招牌落在鼠标停放点、\move 逐帧插值）或子树重挂
    // 时也会派发 onEnter——鼠标一动没动，页面却当成用户在摸播放器、把控制条唤出来
    // （用户报「.ass 字幕出现在奇怪位置时控制条像鼠标划过一样弹出」）。显形（①）仍
    // 走 onEnter：它是「指针在盒上」的状态语义，本就该跟着几何走。
    return MouseRegion(
      opaque: false,
      onEnter: (_) {
        if (hoverRevealEnabled) {
          _setRevealed(true, isSecondary: isSecondary, byTap: false);
        }
      },
      onHover: (PointerHoverEvent event) {
        if (!_hoverReported) {
          _hoverReported = true;
          widget.onHoverChanged?.call(true);
        }
        _handleShiftHover(event);
      },
      onExit: (_) {
        if (hoverRevealEnabled) {
          _setRevealed(false, isSecondary: isSecondary, byTap: false);
        }
        if (_hoverReported) {
          _hoverReported = false;
          widget.onHoverChanged?.call(false);
        }
        _lastShiftHoverPos = Offset.zero;
        _lastShiftHoverEntry = -1;
      },
      child: content,
    );
  }

  /// 拖拽调整模式下一组字幕盒的交互包装（TODO-2838）：可拖指示边框（foregroundDecoration
  /// 画在字幕之上、不改布局几何）+ 竖直 pan 手势。抓哪儿跟哪儿：pan start 采样被抓盒的
  /// 全局顶缘与指针 y，update 用指针位移平移盒位置，经 [resolveDragAdjustDrop] 解析成
  /// 锚定边 + 距边 padding 写进该层预览（[_dragPreviewMain]/[_dragPreviewSecondary]），
  /// 松手经 [VideoSubtitleOverlay.onDragAdjustEnd] 提交（主副各自独立）。
  /// [HitTestBehavior.opaque]：模式内盒面点击不再下探 media_kit（不误唤控制条显隐）。
  Widget _wrapDragAdjust(Widget content, {required bool isSecondary}) {
    return Builder(
      builder: (BuildContext boxContext) {
        final Color accent = Theme.of(boxContext).colorScheme.primary;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (DragStartDetails d) =>
              _handleDragAdjustStart(d, boxContext, isSecondary: isSecondary),
          onPanUpdate: (DragUpdateDetails d) =>
              _handleDragAdjustUpdate(d, isSecondary: isSecondary),
          onPanEnd: (DragEndDetails d) =>
              _handleDragAdjustEnd(isSecondary: isSecondary),
          onPanCancel: () => _handleDragAdjustEnd(isSecondary: isSecondary),
          child: Container(
            foregroundDecoration: BoxDecoration(
              border: Border.all(color: accent, width: 2),
              borderRadius: BorderRadius.circular(6),
            ),
            child: content,
          ),
        );
      },
    );
  }

  /// pan start：采样被抓字幕盒的全局顶缘 / 盒高与指针起始 y（[_wrapDragAdjust] 注释）。
  void _handleDragAdjustStart(
    DragStartDetails d,
    BuildContext boxContext, {
    required bool isSecondary,
  }) {
    final RenderObject? ro = boxContext.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) return;
    _dragBoxTopGlobal = ro.localToGlobal(Offset.zero).dy;
    _dragBoxHeight = ro.size.height;
    _dragStartPointerY = d.globalPosition.dy;
  }

  /// pan update：盒顶 = 起始盒顶 + 指针位移，折成 overlay 局部坐标后经
  /// [resolveDragAdjustDrop] 解析锚定边 + padding，写该层预览实时跟手。
  void _handleDragAdjustUpdate(
    DragUpdateDetails d, {
    required bool isSecondary,
  }) {
    if (_dragBoxHeight <= 0) return; // start 未采样成功（无 RenderBox）
    final RenderObject? overlayRo = context.findRenderObject();
    if (overlayRo is! RenderBox || !overlayRo.hasSize) return;
    final double overlayTop = overlayRo.localToGlobal(Offset.zero).dy;
    final double boxTop =
        _dragBoxTopGlobal +
        (d.globalPosition.dy - _dragStartPointerY) -
        overlayTop;
    final ({SubtitleLayerVAnchor anchor, double padding}) preview =
        resolveDragAdjustDrop(
          boxTop: boxTop,
          boxHeight: _dragBoxHeight,
          containerHeight: overlayRo.size.height,
        );
    setState(() {
      if (isSecondary) {
        _dragPreviewSecondary = preview;
      } else {
        _dragPreviewMain = preview;
      }
    });
  }

  /// pan end / cancel：把该层预览经 [VideoSubtitleOverlay.onDragAdjustEnd] 提交给页面
  /// 写回 style 偏好。预览**保留**（与提交值一致，避免 style 回传前的一帧回跳），退出
  /// 模式时由 [didUpdateWidget] 统一清除。
  void _handleDragAdjustEnd({required bool isSecondary}) {
    final ({SubtitleLayerVAnchor anchor, double padding})? preview =
        _dragPreviewFor(isSecondary);
    if (preview == null) return;
    widget.onDragAdjustEnd?.call(
      isSecondary: isSecondary,
      anchor: preview.anchor,
      padding: preview.padding,
    );
  }

  /// TODO-1312 / BUG-6504：渲染一条 cue 的字幕盒（背景盒 + 整行塑形 `Text.rich` +
  /// 查词底色高亮 + 选词光标环 + 主层收藏角标）。
  ///
  /// 整行交给 `Text.rich` 一次塑形（不再逐字拆成独立 `Text(char)` 放进 `Wrap`/`Row`），
  /// HarfBuzz 得以对波斯语 / 阿拉伯语 / 乌尔都语 / 叙利亚语等连写文字做上下文连字塑形、
  /// 成对标点镜像与 UAX#9 换行后双向重排，同时保留每字素簇的真实盒命中登记
  /// （经 [RenderParagraph.getBoxesForSelection] 反查）、整行两遍描边/填充与 ASS 样式。
  /// [registerHits] 为 false（隐形占位，TODO-1372）时跳过字符登记与收藏角标——离场 cue
  /// 只保几何、不可交互。
  Widget _buildCueBox(
    BuildContext context,
    AudioCue cue, {
    required bool isSecondary,
    required bool blurred,
    bool registerHits = true,
    double? maxTextWidth,
  }) {
    final String text = cue.text;
    final SubtitleMarkup? markup = cue.markup;
    // `\p` 矢量绘图事件（无正文）：走图形盒，与文字盒共用其后的变换 / 淡变 / 定位。
    final SubtitleDrawing? shape = markup?.drawing;
    if (text.isEmpty && shape != null && widget.respectAssStyle) {
      Widget box = RepaintBoundary(
        child: _buildDrawingBox(cue, markup!, shape),
      );
      box = _applyAssTransform(box, cue, markup);
      final SubtitleFade? fade = markup.fade;
      if (fade == null) return box;
      return Opacity(opacity: _fadeOpacityFor(fade, cue), child: box);
    }
    if (text.isEmpty) return const SizedBox.shrink();
    final List<String> chars = text.characters.toList(growable: false);

    final Color backgroundColor = widget.backgroundOpacity <= 0
        ? Colors.transparent
        : (widget.backgroundColor ?? kDefaultSubtitleBackgroundColor)
              .withValues(alpha: widget.backgroundOpacity);

    // \N 硬换行（markup.lineBreakGraphemes）：按作者排好的断点切成多行，复现 libass
    // 布局（plainText 里断点处是空格、查词/制卡不变，仅渲染分行；断点空格本身不渲染
    // ——libass 的 \N 同样被消费不显示）。
    final List<int> breakList = markup?.lineBreakGraphemes ?? const <int>[];
    final Set<int> breakSet = breakList.isEmpty
        ? const <int>{}
        : breakList.toSet();
    final List<List<int>> rowIndices = <List<int>>[<int>[]];
    for (int i = 0; i < chars.length; i++) {
      if (breakSet.contains(i)) {
        rowIndices.add(<int>[]);
        continue;
      }
      rowIndices.last.add(i);
    }

    // 预登记本 cue 全部渲染字位（按严格逻辑序）：两遍绘制 / WidgetSpan 构建顺序都不影响
    // `_charEntries` 的登记序，光标锚点与 `caretEntryIndex` 帧内立即可用。
    final Map<int, _SubtitleCharEntry> entriesByGrapheme =
        <int, _SubtitleCharEntry>{};
    final Map<int, int> entryIndexByGrapheme = <int, int>{};
    if (registerHits) {
      for (final List<int> row in rowIndices) {
        for (final int i in row) {
          final int entryIdx = _charEntries.length;
          final _SubtitleCharEntry entry = _SubtitleCharEntry(
            sentence: text,
            graphemeIndex: i,
            blurred: blurred,
            isSecondary: isSecondary,
            cue: cue,
          );
          _charEntries.add(entry);
          entriesByGrapheme[i] = entry;
          entryIndexByGrapheme[i] = entryIdx;
        }
      }
    }

    final int? posMs = widget.controller.effectivePositionMsForCue(cue)?.sinkMs;
    final int elapsedMs = (posMs ?? cue.startMs) - cue.startMs;
    final int durMs = cue.endMs - cue.startMs;
    final bool respect = widget.respectAssStyle && markup != null;
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final List<Shadow> softShadows = !respect
        ? buildSubtitleSoftShadow(
            widget.shadowColor ?? colorScheme.shadow,
            widget.shadowThickness,
          )
        : const <Shadow>[];
    final Map<(int, double), Paint> strokePaintCache = <(int, double), Paint>{};
    Paint? cachedStrokePaint(Color color, double width) {
      if (width <= 0 || color.a <= 0) return null;
      return strokePaintCache.putIfAbsent((
        color.toARGB32(),
        width,
      ), () => buildSubtitleStrokePaint(color, width)!);
    }

    final Paint zeroStrokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0
      ..color = const Color(0x00000000);

    _ResolvedSubtitleGlyph resolveGlyph(int i) {
      final String ch = chars[i];
      final ({TextStyle style, StrutStyle? strut}) styled = _styleForGrapheme(
        ch,
        i,
        markup,
        lineText: text,
        elapsedMs: elapsedMs,
        durMs: durMs,
      );
      TextStyle fillStyle = styled.style;
      final StrutStyle strut = styled.strut ?? subtitleGlyphStrut(fillStyle);
      final double sigma = _blurSigmaFor(
        i,
        markup,
        elapsedMs: elapsedMs,
        durMs: durMs,
      );
      final (double sx, double sy) = respect
          ? _spanStaticScale(i, markup)
          : (1.0, 1.0);
      final SubtitleSpan? span = _spanAt(i, markup);
      final String? spanFont = span?.fontName;
      final String? assFontName = (spanFont != null && spanFont.isNotEmpty)
          ? spanFont
          : markup?.cueStyle?.fontName;
      final bool isVertical = respect && isAssVerticalFontName(assFontName);

      TextStyle? strokeStyle;
      TextStyle fillTopStyle;
      bool hasStroke = false;
      double bleedX = 0;
      double bleedY = 0;

      if (!respect && widget.outlineThickness <= 0) {
        fillTopStyle = softShadows.isEmpty
            ? fillStyle
            : fillStyle.copyWith(shadows: softShadows);
      } else {
        final (Color strokeColor, double strokeWidth) = respect
            ? _resolveStroke(i, markup, elapsedMs: elapsedMs, durMs: durMs)
            : (
                widget.outlineColor,
                subtitleOutlineStrokeWidth(widget.outlineThickness),
              );
        if (!respect && softShadows.isNotEmpty) {
          fillStyle = fillStyle.copyWith(shadows: softShadows);
        }
        final Paint? strokePaint = cachedStrokePaint(strokeColor, strokeWidth);
        if (strokePaint == null) {
          strokeStyle = fillStyle.copyWith(
            color: null,
            foreground: zeroStrokePaint,
            shadows: const <Shadow>[],
            decoration: TextDecoration.none,
          );
          fillTopStyle = fillStyle;
        } else {
          hasStroke = true;
          strokeStyle = fillStyle.copyWith(
            color: null,
            foreground: strokePaint,
            decoration: TextDecoration.none,
          );
          final bool hasShadows =
              fillStyle.shadows != null && fillStyle.shadows!.isNotEmpty;
          fillTopStyle = hasShadows
              ? fillStyle.copyWith(shadows: const <Shadow>[])
              : fillStyle;
          if (respect) {
            bleedX = strokeWidth / 2 * sx;
            bleedY = strokeWidth / 2 * sy;
          }
        }
      }

      return _ResolvedSubtitleGlyph(
        graphemeIndex: i,
        char: ch,
        fillStyle: fillStyle,
        strokeStyle: strokeStyle,
        fillTopStyle: fillTopStyle,
        hasStroke: hasStroke,
        strut: strut,
        blurSigma: sigma,
        scaleX: sx,
        scaleY: sy,
        isVertical: isVertical,
        bleedX: bleedX,
        bleedY: bleedY,
      );
    }

    final List<List<_ResolvedSubtitleGlyph>> resolvedRows =
        <List<_ResolvedSubtitleGlyph>>[
          for (final List<int> row in rowIndices)
            <_ResolvedSubtitleGlyph>[for (final int i in row) resolveGlyph(i)],
        ];

    // 尊重 .ass 时描边与填充分成**整行两遍**：描边遍（含 \shad 阴影 / \blur 辉光）整行
    // 垫底，填充遍整行压顶——libass 先合成整行描边位图再叠整行填充位图。只有确有描边可画
    // 的 cue 才两遍（`\bord0` 全行 / 无描边基线仍单遍，与历史零差异）。静态没有描边、由
    // `\t(\bord)` 动画出描边的行看**当前帧**解析结果：[resolveGlyph] 已按时间把阴影挪到
    // 描边样式上，这里不跟着开两遍，描边和阴影就都画不出来。
    // 统一外观（非尊重 .ass）开了用户描边时同样两遍。
    final bool twoPass = respect
        ? _cueHasVisibleOutline(chars.length, markup) ||
              resolvedRows.any(
                (List<_ResolvedSubtitleGlyph> row) =>
                    row.any((_ResolvedSubtitleGlyph g) => g.hasStroke),
              )
        : widget.outlineThickness > 0;

    final SubtitleLookupHighlight? highlight = widget.lookupHighlight;
    final bool cueOwnsHighlight =
        registerHits &&
        !blurred &&
        highlight != null &&
        (isSecondary
                ? _lookupHighlightOwnersSecondary
                : _lookupHighlightOwnersMain)
            .contains(cue);
    final Color highlightColor = colorScheme.primary.withValues(alpha: 0.45);
    final Color caretColor = colorScheme.primary;
    final TextScaler textScaler = MediaQuery.textScalerOf(context);
    final int? caretEntryIndex = registerHits && !blurred
        ? widget.caretEntryIndex
        : null;

    TextStyle styleForPass(_ResolvedSubtitleGlyph g, _GlyphPass pass) =>
        switch (pass) {
          _GlyphPass.strokeOnly => g.strokeStyle ?? g.fillStyle,
          _GlyphPass.fillOnly => g.fillTopStyle,
          _GlyphPass.composite => g.fillTopStyle,
        };

    /// 分段与快路径判定用的模糊键：**与绘制遍无关**，描边遍与填充遍才会切出同一组
    /// `WidgetSpan`、在同一处断行。[effectiveBlurFor] 只决定某一遍真正施加的模糊值。
    (double, bool) blurKeyOf(_ResolvedSubtitleGlyph g) =>
        (g.blurSigma, g.blurSigma > 0 && g.hasStroke);

    double effectiveBlurFor(_ResolvedSubtitleGlyph g, _GlyphPass pass) {
      if (g.blurSigma <= 0) return 0;
      return switch (pass) {
        _GlyphPass.strokeOnly => g.hasStroke ? g.blurSigma : 0,
        _GlyphPass.fillOnly => g.hasStroke ? 0 : g.blurSigma,
        _GlyphPass.composite => g.blurSigma,
      };
    }

    StrutStyle? rowStrutOf(List<_ResolvedSubtitleGlyph> glyphs) {
      if (glyphs.isEmpty) return null;
      final StrutStyle first = glyphs.first.strut;
      final bool uniform = glyphs.every(
        (_ResolvedSubtitleGlyph g) => _sameStrut(g.strut, first),
      );
      if (uniform) return first;
      // 混排多字号（如 `{\fs60}大{\fs20}小`）时放开 forceStrutHeight，避免小字号行盒
      // 压扁大字号 span；仍由统一基线对齐。
      return StrutStyle(
        fontFamily: first.fontFamily,
        fontFamilyFallback: first.fontFamilyFallback,
        fontSize: first.fontSize,
        height: first.height,
        leadingDistribution: first.leadingDistribution,
        fontWeight: first.fontWeight,
        fontStyle: first.fontStyle,
        forceStrutHeight: false,
      );
    }

    /// 把一组样式纯文本（无旋转 / 同缩放 / 同模糊）合成单段 `Text.rich`，合并连续
    /// 同样式字素簇，使 HarfBuzz 整段塑形（阿拉伯 / 波斯连写、连字、字距、UAX#9）。
    Widget buildPlainShapedRun(
      List<_ResolvedSubtitleGlyph> runGlyphs,
      _GlyphPass pass, {
      required TextDirection textDirection,
      required TextScaler scaler,
      required StrutStyle? strut,
      required bool attachHits,
      required bool allowHighlight,
      required bool allowCaret,
      double blurSigma = 0,
      double scaleX = 1.0,
      double scaleY = 1.0,
      double? runMaxWidth,
    }) {
      final List<InlineSpan> spans = <InlineSpan>[];
      final List<({_SubtitleCharEntry entry, int start, int end})> hitBindings =
          <({_SubtitleCharEntry entry, int start, int end})>[];
      int utf16 = 0;
      int? hlStart;
      int? hlEnd;
      bool hlStartsHere = false;
      bool hlEndsHere = false;
      double hlBleedX = 0;
      double hlBleedY = 0;
      int? caretStart;
      int? caretEnd;

      int k = 0;
      while (k < runGlyphs.length) {
        final TextStyle spanStyle = styleForPass(runGlyphs[k], pass);
        final StringBuffer buf = StringBuffer();
        while (k < runGlyphs.length &&
            _samePassStyle(styleForPass(runGlyphs[k], pass), spanStyle)) {
          final _ResolvedSubtitleGlyph g = runGlyphs[k];
          final int uStart = utf16;
          final int uEnd = utf16 + g.char.length;
          buf.write(g.char);
          if (attachHits) {
            final _SubtitleCharEntry? entry =
                entriesByGrapheme[g.graphemeIndex];
            if (entry != null) {
              hitBindings.add((entry: entry, start: uStart, end: uEnd));
            }
          }
          if (allowHighlight &&
              cueOwnsHighlight &&
              highlight.covers(
                sentence: text,
                cueStartMs: cue.startMs,
                graphemeIndex: g.graphemeIndex,
              )) {
            hlStart ??= uStart;
            hlEnd = uEnd;
            if (highlight.isFirst(g.graphemeIndex)) hlStartsHere = true;
            if (highlight.isLast(g.graphemeIndex)) hlEndsHere = true;
            if (g.bleedX > hlBleedX) hlBleedX = g.bleedX;
            if (g.bleedY > hlBleedY) hlBleedY = g.bleedY;
          }
          if (allowCaret &&
              caretEntryIndex != null &&
              entryIndexByGrapheme[g.graphemeIndex] == caretEntryIndex) {
            caretStart = uStart;
            caretEnd = uEnd;
          }
          utf16 = uEnd;
          k++;
        }
        spans.add(TextSpan(text: buf.toString(), style: spanStyle));
      }

      Widget textWidget = spans.length == 1
          ? Text(
              (spans.single as TextSpan).text!,
              style: (spans.single as TextSpan).style,
              strutStyle: strut,
              textAlign: TextAlign.center,
              textDirection: textDirection,
              textScaler: scaler,
              textWidthBasis: TextWidthBasis.longestLine,
            )
          : Text.rich(
              TextSpan(children: spans),
              strutStyle: strut,
              textAlign: TextAlign.center,
              textDirection: textDirection,
              textScaler: scaler,
              textWidthBasis: TextWidthBasis.longestLine,
            );

      if (attachHits && hitBindings.isNotEmpty) {
        final Widget rawText = textWidget;
        textWidget = Builder(
          builder: (BuildContext paragraphContext) {
            for (final ({_SubtitleCharEntry entry, int start, int end}) b
                in hitBindings) {
              b.entry.attachParagraph(paragraphContext, b.start, b.end);
            }
            return rawText;
          },
        );
      }

      if (blurSigma > 0) {
        textWidget = ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: blurSigma,
            sigmaY: blurSigma,
          ),
          child: textWidget,
        );
      }

      if (scaleX != 1.0 || scaleY != 1.0) {
        final InlineSpan measureSpan = spans.length == 1
            ? spans.single
            : TextSpan(children: spans);
        final double measureLimit =
            (runMaxWidth != null && runMaxWidth.isFinite && runMaxWidth > 0)
            ? runMaxWidth / scaleX
            : double.infinity;
        final Size unscaled = _measureRunSize(
          measureSpan,
          strut: strut,
          textDirection: textDirection,
          textScaler: scaler,
          maxWidth: measureLimit,
        );
        textWidget = _wrapSpanScale(textWidget, unscaled, scaleX, scaleY);
      }

      final ShapedParagraphHighlightSpec? hlSpec =
          (hlStart != null && hlEnd != null)
          ? ShapedParagraphHighlightSpec(
              utf16Start: hlStart,
              utf16End: hlEnd,
              color: highlightColor,
              textDirection: textDirection,
              cornerRadius: 4,
              bleedX: hlBleedX,
              bleedY: hlBleedY,
              roundStart: hlStartsHere,
              roundEnd: hlEndsHere,
            )
          : null;
      final ShapedParagraphCaretSpec? caretSpec =
          (caretStart != null && caretEnd != null)
          ? ShapedParagraphCaretSpec(
              utf16Start: caretStart,
              utf16End: caretEnd,
              color: caretColor,
              borderWidth: 2,
              cornerRadius: 4,
              filled: false,
            )
          : null;

      if (hlSpec != null || caretSpec != null) {
        textWidget = ShapedParagraphDecoration(
          highlight: hlSpec,
          caret: caretSpec,
          child: textWidget,
        );
      }
      return textWidget;
    }

    Widget buildRow(List<_ResolvedSubtitleGlyph> glyphs, _GlyphPass pass) {
      if (glyphs.isEmpty) return const SizedBox.shrink();
      final String rowText = glyphs
          .map((_ResolvedSubtitleGlyph g) => g.char)
          .join();
      final TextDirection rowDirection = contentTextDirection(rowText);
      final bool attachHits = registerHits && pass != _GlyphPass.strokeOnly;
      final bool allowHighlight = pass != _GlyphPass.fillOnly;
      final bool allowCaret = pass != _GlyphPass.strokeOnly;

      final _ResolvedSubtitleGlyph first = glyphs.first;
      final bool uniformRow = glyphs.every(
        (_ResolvedSubtitleGlyph g) =>
            !g.isVertical &&
            g.scaleX == first.scaleX &&
            g.scaleY == first.scaleY &&
            blurKeyOf(g) == blurKeyOf(first),
      );

      // 快路径（涵盖全部 SRT / VTT / 纯字幕与 99%+ ASS 对白）：整行单一 `Text.rich`，
      // 完整连写塑形、连字、字距、成对标点镜像与 UAX#9 换行重排。
      if (uniformRow) {
        return buildPlainShapedRun(
          glyphs,
          pass,
          textDirection: rowDirection,
          scaler: textScaler,
          strut: rowStrutOf(glyphs),
          attachHits: attachHits,
          allowHighlight: allowHighlight,
          allowCaret: allowCaret,
          blurSigma: effectiveBlurFor(first, pass),
          scaleX: first.scaleX,
          scaleY: first.scaleY,
          runMaxWidth: maxTextWidth,
        );
      }

      // 混合特殊 ASS 行（`@` 竖排预旋转字形、行内部分 `\fscx`/`\fscy` 缩放段、
      // 或行内混用不同 `\blur` 值）：普通段仍合并成连续 `TextSpan` 保持塑形，
      // 特殊字形 / 特殊段通过 `WidgetSpan` 嵌入同一段落，保证基线与换行同源。
      //
      // 系统字体缩放在这里先折进字号，段落与子段一律 [TextScaler.noScaling]：`RichText` 会
      // 按 textScaler 把 `WidgetSpan` 的子组件整体再放大一次，子段里的 `Text` 自己又缩放
      // 一次，特殊段就比正文大一截（描边 / 阴影 / 折行宽也会跟着被放大）。
      final List<_ResolvedSubtitleGlyph> rowGlyphs = <_ResolvedSubtitleGlyph>[
        for (final _ResolvedSubtitleGlyph g in glyphs) g.textScaled(textScaler),
      ];
      final StrutStyle? rowStrut = rowStrutOf(rowGlyphs);
      final List<InlineSpan> spans = <InlineSpan>[];
      final List<({_SubtitleCharEntry entry, int start, int end})> hitBindings =
          <({_SubtitleCharEntry entry, int start, int end})>[];
      int outerUtf16 = 0;
      int? outerHlStart;
      int? outerHlEnd;
      bool outerHlStartsHere = false;
      bool outerHlEndsHere = false;
      double outerHlBleedX = 0;
      double outerHlBleedY = 0;
      int? outerCaretStart;
      int? outerCaretEnd;

      int k = 0;
      while (k < rowGlyphs.length) {
        final _ResolvedSubtitleGlyph g = rowGlyphs[k];
        // 同一段内模糊键一致，段首的有效模糊即整段的有效模糊。
        final double blur = effectiveBlurFor(g, pass);

        if (g.isVertical) {
          // `@` 竖排字体：逐字逆时针预旋转 90°（BUG-1331，承接调用必须留在
          // `_buildCueBox` 内以保竖排守卫）。
          final TextStyle glyphStyle = styleForPass(g, pass);
          Widget glyphWidget = Text(
            g.char,
            style: glyphStyle,
            strutStyle: g.strut,
            textDirection: TextDirection.ltr,
            textScaler: TextScaler.noScaling,
          );
          if (blur > 0) {
            glyphWidget = ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
              child: glyphWidget,
            );
          }
          if (g.scaleX != 1.0 || g.scaleY != 1.0) {
            final Size cs = _charSize(
              g.char,
              g.fillStyle,
              g.strut,
              TextScaler.noScaling,
            );
            glyphWidget = _wrapSpanScale(glyphWidget, cs, g.scaleX, g.scaleY);
          }
          glyphWidget = _applyVerticalGlyphRotation(
            glyphWidget,
            g.graphemeIndex,
            markup,
          );
          if (attachHits) {
            final _SubtitleCharEntry? entry =
                entriesByGrapheme[g.graphemeIndex];
            if (entry != null) {
              final Widget inner = glyphWidget;
              glyphWidget = Builder(
                builder: (BuildContext glyphContext) {
                  entry.attachBox(glyphContext);
                  return inner;
                },
              );
            }
          }
          final int uStart = outerUtf16;
          final int uEnd = outerUtf16 + 1;
          if (allowHighlight &&
              cueOwnsHighlight &&
              highlight.covers(
                sentence: text,
                cueStartMs: cue.startMs,
                graphemeIndex: g.graphemeIndex,
              )) {
            outerHlStart ??= uStart;
            outerHlEnd = uEnd;
            if (highlight.isFirst(g.graphemeIndex)) outerHlStartsHere = true;
            if (highlight.isLast(g.graphemeIndex)) outerHlEndsHere = true;
            if (g.bleedX > outerHlBleedX) outerHlBleedX = g.bleedX;
            if (g.bleedY > outerHlBleedY) outerHlBleedY = g.bleedY;
          }
          if (allowCaret &&
              caretEntryIndex != null &&
              entryIndexByGrapheme[g.graphemeIndex] == caretEntryIndex) {
            outerCaretStart = uStart;
            outerCaretEnd = uEnd;
          }
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: glyphWidget,
            ),
          );
          outerUtf16 = uEnd;
          k++;
          continue;
        }

        if (g.scaleX != 1.0 || g.scaleY != 1.0 || g.blurSigma > 0) {
          // 连续同 (scaleX, scaleY, 模糊键) 且非竖排的特殊段合为一段塑形子 `Text.rich`。
          final int startK = k;
          while (k < rowGlyphs.length &&
              !rowGlyphs[k].isVertical &&
              rowGlyphs[k].scaleX == g.scaleX &&
              rowGlyphs[k].scaleY == g.scaleY &&
              blurKeyOf(rowGlyphs[k]) == blurKeyOf(g)) {
            k++;
          }
          final List<_ResolvedSubtitleGlyph> subGlyphs = rowGlyphs.sublist(
            startK,
            k,
          );
          final Widget subWidget = buildPlainShapedRun(
            subGlyphs,
            pass,
            textDirection: rowDirection,
            scaler: TextScaler.noScaling,
            strut: rowStrutOf(subGlyphs),
            attachHits: attachHits,
            allowHighlight: allowHighlight,
            allowCaret: allowCaret,
            blurSigma: blur,
            scaleX: g.scaleX,
            scaleY: g.scaleY,
            runMaxWidth: maxTextWidth,
          );
          spans.add(
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: subWidget,
            ),
          );
          outerUtf16 += 1;
          continue;
        }

        // 普通无缩放无模糊段：合并连续同样式字素簇成单一 TextSpan。
        final TextStyle spanStyle = styleForPass(g, pass);
        final StringBuffer buf = StringBuffer();
        while (k < rowGlyphs.length &&
            !rowGlyphs[k].isVertical &&
            rowGlyphs[k].scaleX == 1.0 &&
            rowGlyphs[k].scaleY == 1.0 &&
            rowGlyphs[k].blurSigma == 0 &&
            _samePassStyle(styleForPass(rowGlyphs[k], pass), spanStyle)) {
          final _ResolvedSubtitleGlyph cur = rowGlyphs[k];
          final int uStart = outerUtf16;
          final int uEnd = outerUtf16 + cur.char.length;
          buf.write(cur.char);
          if (attachHits) {
            final _SubtitleCharEntry? entry =
                entriesByGrapheme[cur.graphemeIndex];
            if (entry != null) {
              hitBindings.add((entry: entry, start: uStart, end: uEnd));
            }
          }
          if (allowHighlight &&
              cueOwnsHighlight &&
              highlight.covers(
                sentence: text,
                cueStartMs: cue.startMs,
                graphemeIndex: cur.graphemeIndex,
              )) {
            outerHlStart ??= uStart;
            outerHlEnd = uEnd;
            if (highlight.isFirst(cur.graphemeIndex)) outerHlStartsHere = true;
            if (highlight.isLast(cur.graphemeIndex)) outerHlEndsHere = true;
            if (cur.bleedX > outerHlBleedX) outerHlBleedX = cur.bleedX;
            if (cur.bleedY > outerHlBleedY) outerHlBleedY = cur.bleedY;
          }
          if (allowCaret &&
              caretEntryIndex != null &&
              entryIndexByGrapheme[cur.graphemeIndex] == caretEntryIndex) {
            outerCaretStart = uStart;
            outerCaretEnd = uEnd;
          }
          outerUtf16 = uEnd;
          k++;
        }
        spans.add(TextSpan(text: buf.toString(), style: spanStyle));
      }

      Widget rowWidget = Text.rich(
        TextSpan(children: spans),
        strutStyle: rowStrut,
        textAlign: TextAlign.center,
        textDirection: rowDirection,
        textScaler: TextScaler.noScaling,
        textWidthBasis: TextWidthBasis.longestLine,
      );

      if (attachHits && hitBindings.isNotEmpty) {
        final Widget raw = rowWidget;
        rowWidget = Builder(
          builder: (BuildContext paragraphContext) {
            for (final ({_SubtitleCharEntry entry, int start, int end}) b
                in hitBindings) {
              b.entry.attachParagraph(paragraphContext, b.start, b.end);
            }
            return raw;
          },
        );
      }

      final ShapedParagraphHighlightSpec? hlSpec =
          (outerHlStart != null && outerHlEnd != null)
          ? ShapedParagraphHighlightSpec(
              utf16Start: outerHlStart,
              utf16End: outerHlEnd,
              color: highlightColor,
              textDirection: rowDirection,
              cornerRadius: 4,
              bleedX: outerHlBleedX,
              bleedY: outerHlBleedY,
              roundStart: outerHlStartsHere,
              roundEnd: outerHlEndsHere,
            )
          : null;
      final ShapedParagraphCaretSpec? caretSpec =
          (outerCaretStart != null && outerCaretEnd != null)
          ? ShapedParagraphCaretSpec(
              utf16Start: outerCaretStart,
              utf16End: outerCaretEnd,
              color: caretColor,
              borderWidth: 2,
              cornerRadius: 4,
              filled: false,
            )
          : null;
      if (hlSpec != null || caretSpec != null) {
        rowWidget = ShapedParagraphDecoration(
          highlight: hlSpec,
          caret: caretSpec,
          child: rowWidget,
        );
      }
      return rowWidget;
    }

    Widget layoutRows(_GlyphPass pass) {
      final List<Widget> rows = <Widget>[
        for (final List<_ResolvedSubtitleGlyph> rowGlyphs in resolvedRows)
          buildRow(rowGlyphs, pass),
      ];
      return rows.length == 1
          ? rows.single
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: rows,
            );
    }

    final Widget textContent = twoPass
        ? Stack(
            children: <Widget>[
              layoutRows(_GlyphPass.strokeOnly),
              layoutRows(_GlyphPass.fillOnly),
            ],
          )
        : layoutRows(_GlyphPass.composite);

    Widget box = DecoratedBox(
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(kVideoSubtitleBoxRadius),
      ),
      child: Padding(padding: kVideoSubtitleBoxPadding, child: textContent),
    );

    // 当前句已收藏：字幕盒左上角外侧叠一枚实心星角标（TODO-301 / BUG-264）。仅主层
    // （副字幕=翻译参考，不制卡/不收藏）。[isCueFavorited] 为 null（测试 / 无数据源）不叠；
    // 隐形占位（registerHits=false）不叠（离场 cue 无角标语义）。
    if (!isSecondary && registerHits) {
      final bool favorited = widget.isCueFavorited?.call(cue) ?? false;
      if (favorited) {
        final Color starColor =
            widget.textColor ?? Theme.of(context).colorScheme.tertiary;
        box = Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            box,
            Positioned(
              left: -6,
              top: -10,
              child: FushiIcon(
                Icons.star,
                size: widget.fontSize * 0.6,
                color: starColor,
                shadows: buildSubtitleShadows(
                  widget.shadowColor ?? Theme.of(context).colorScheme.shadow,
                  widget.shadowThickness,
                ),
              ),
            ),
          ],
        );
      }
    }
    // 缓存屏障（BUG-797 掉帧型闪烁）：\fad/\t/\move 动画期 [_fadeTicker] 每帧 setState、
    // 播放位置更新也随 controller 通知整树重绘——没有屏障时，上方 Opacity/Transform 每
    // tick 都把盒内**每段一个**的 ImageFiltered 高斯 saveLayer（双语长句 ~35 个/帧）
    // 重录重栅格化一遍，掉帧表现为字幕闪/卡。RepaintBoundary 让盒内容成为独立缓存层：
    // 动画只重合成缓存纹理。放在动画包装层之下、盒（含背景/收藏角标）之上；不改布局/
    // 命中几何（[_charEntries] 是 build 期登记，与 paint 无关）。
    box = RepaintBoundary(child: box);

    // \frz 旋转 / \fscx\fscy 缩放（+ \t 缩放动画）：绕字幕盒中心变换（TODO-1374）。招牌类
    // 字幕（\pos + \frz/缩放）据此复现 mpv/libass 摆位。Transform 不改布局尺寸（组内堆叠 /
    // 命中登记按未变换盒几何），旋转招牌本就不查词，可接受命中矩形不随旋转。
    box = _applyAssTransform(box, cue, markup);

    // \fad/\fade 行级淡入淡出（TODO-1373）：整条 cue（含背景 / 收藏角标）按不透明度淡变。
    // 仅 respectAssStyle 开且本 cue 带 fade 时包裹；Opacity 不改布局 / 命中几何，逐字查词
    // 照常。隐形占位（registerHits=false）已在外层 Opacity(0)，此处叠乘不影响其为 0。
    final SubtitleFade? fade = widget.respectAssStyle ? markup?.fade : null;
    if (fade == null) return box;
    return Opacity(opacity: _fadeOpacityFor(fade, cue), child: box);
  }

  /// `\frz` 旋转 + `\fscx`/`\fscy`（含 `\t` 动画）缩放：把字幕盒绕中心做仿射变换
  /// （TODO-1374）。仅 respectAssStyle 开且本 cue 带旋转 / 缩放时包裹；否则原样返回（零多余
  /// 层，历史几何不变）。缩放动画按 cue 内已播放时长逐帧插值（由 [_syncFadeTicker] 驱动）。
  Widget _applyAssTransform(Widget box, AudioCue cue, SubtitleMarkup? markup) {
    if (!widget.respectAssStyle || markup == null) return box;
    // Z 旋转基线：行内 \frz 优先，缺省回退样式表 Angle（0/缺省不旋转）。
    final double? styleAngle = markup.cueStyle?.angleDeg;
    double? rot =
        markup.rotationDeg ??
        ((styleAngle != null && styleAngle != 0) ? styleAngle : null);
    // \t(\frz) 旋转动画：从基线折叠到目标（逐帧，_syncFadeTicker 驱动）。
    // TODO-2837：等效位置按 cue 所属流取轴（副字幕独立调轴后主副轴可不同）。
    final int? posMs = widget.controller.effectivePositionMsForCue(cue)?.sinkMs;
    final int elapsed = (posMs ?? cue.startMs) - cue.startMs;
    final int durMs = cue.endMs - cue.startMs;
    for (final SubtitleTransition tr in markup.transitions) {
      if (tr.frzToDeg == null) continue;
      final double from = rot ?? 0;
      rot = from + (tr.frzToDeg! - from) * tr.progressAt(elapsed, durMs);
    }
    // 行内静态 \fscx/\fscy 已按 **span 级**语义在 [_buildCueBox] 逐段缩放
    // （行级「最后值生效」会把 `…{\fscx50}。` 整行压扁）；行级只保留 `\t` 缩放动画
    // （TODO-1374 招牌弹入，动画拥有整行）。
    final SubtitleScale? sc = (markup.scale?.isAnimated ?? false)
        ? markup.scale
        : null;
    // 样式表 ScaleX/ScaleY（百分比）作为基线缩放；行内 \fscx\fscy（sc）按 ASS 语义
    // **覆盖**样式值而非叠乘。
    final double styleSx = (markup.cueStyle?.scaleXPct ?? 100) / 100.0;
    final double styleSy = (markup.cueStyle?.scaleYPct ?? 100) / 100.0;
    final double? frx = markup.rotationXDeg;
    final double? fry = markup.rotationYDeg;
    final double? fax = markup.shearX;
    final double? fay = markup.shearY;
    final bool hasStyleScale = styleSx != 1.0 || styleSy != 1.0;
    if (rot == null &&
        sc == null &&
        !hasStyleScale &&
        frx == null &&
        fry == null &&
        fax == null &&
        fay == null) {
      return box;
    }
    double sx = styleSx;
    double sy = styleSy;
    if (sc != null) {
      final (double a, double b) = sc.scaleAt(elapsed, durMs);
      sx = a;
      sy = b;
    }
    final Matrix4 m = Matrix4.identity();
    // \frx/\fry 3D 旋转：加透视项（近似 libass 观感）；符号与 \frz 同取负
    // （ASS 逆时针为正 vs Flutter 顺时针）。
    if (frx != null || fry != null) {
      m.setEntry(3, 2, 0.0015);
      if (frx != null) m.rotateX(-frx * math.pi / 180.0);
      if (fry != null) m.rotateY(-fry * math.pi / 180.0);
    }
    // ASS \frz 逆时针为正；Flutter rotateZ 顺时针为正，故取负。
    if (rot != null) m.rotateZ(-rot * math.pi / 180.0);
    // \fax/\fay 切变（VSFilter：x' = x + fax·y / y' = y + fay·x）：作为**独立矩阵右乘**
    // （libass `calc_transform_matrix`：先切变再旋转，即 R·Shear）。此前用 setEntry 直接
    // 改 (0,1)/(1,0)，会把 rotateZ 已写进去的 ±sin θ 整个覆盖——带 `\frz` 的招牌一加
    // `\fax` 就既不是旋转也不是切变，用户看到的是「歪斜」的手写字。
    if (fax != null || fay != null) {
      m.multiply(assShearMatrix(fax ?? 0, fay ?? 0));
    }
    if (sx != 1.0 || sy != 1.0) m.scale(sx, sy, 1.0);
    // 变换原点 = 本行的 `\an` 对齐点，**不是盒中心**（BUG-1440）。VSFilter/libass 的
    // `\frz`/`\fscx` 都绕对齐点作用，而 [_absolutePositioned] 也正是把这个点落到 `\pos`
    // 上——两处同取一个锚点，旋转后盒子才不会整体平移。小角度招牌看不出差别，但 90°/270°
    // 的竖排行（`\fn@…\an2\frz270\pos(10,360)`）会被平移半个行高：应落在 x∈[10,10+行高]，
    // 绕中心转则落到 x∈[10-行高/2, 10+行高/2]，左半截溢出画面外（用户报「左边出框」）。
    // anchor 为 null 时 [_alignFor] 回落底居中，与 ASS 默认 Alignment=2 及 `\pos` 分支
    // （见 [_positionCueGroup] 的同名回落）一致。
    return Transform(
      alignment: _alignFor(markup.anchor),
      transform: m,
      child: box,
    );
  }

  /// 本 cue 是否有任一 grapheme 静态就带描边（不看 `\t`/`\ko` 时序）：[_buildCueBox] 据此
  /// 让 `\ko` 点亮前后都走整行两遍；`\t(\bord)` 动画出的描边由调用方按当前帧另判。
  bool _cueHasVisibleOutline(int graphemeCount, SubtitleMarkup markup) {
    for (int i = 0; i < graphemeCount; i++) {
      if (_resolveStroke(i, markup).$2 > 0) return true;
    }
    return false;
  }

  /// `\p` 矢量绘图盒：路径按 fit:contain 视频内容矩形从 PlayRes 空间缩放到显示像素，
  /// 盒尺寸 = 绘图包围盒（libass/VSFilter 按包围盒参与 `\an` 对齐 / `\pos` 定位，见
  /// [SubtitleDrawing]）。填充 / 描边 / 阴影 / 辉光与文字字形走同一套解析
  /// （[_spanAt] 对绘图返回 [SubtitleMarkup.drawingStyle]），`\t` 颜色 / 透明度动画经
  /// [_applyDynamicFill] 同源折叠；静态 `\fscx`/`\fscy` 直接缩放盒与路径（绕盒原点缩放
  /// 后再按锚点对齐 == 绕对齐点缩放）。视频未布局时画不出（尺寸未知）返回空盒。
  Widget _buildDrawingBox(
    AudioCue cue,
    SubtitleMarkup markup,
    SubtitleDrawing shape,
  ) {
    final double? contentW = _lastVideoContentWidth ?? _lastLayoutWidth;
    final double? contentH = _lastVideoContentHeight ?? _lastLayoutHeight;
    if (contentW == null ||
        contentH == null ||
        contentW <= 0 ||
        contentH <= 0) {
      return const SizedBox.shrink();
    }
    final SubtitleSpan? ds = markup.drawingStyle;
    final SubtitleCueStyle? cs = markup.cueStyle;
    final double scaleX = ds?.scaleX ?? (cs?.scaleXPct ?? 100) / 100.0;
    final double scaleY = ds?.scaleY ?? (cs?.scaleYPct ?? 100) / 100.0;
    final double sx = contentW * scaleX;
    final double sy = contentH * scaleY;
    final double boxW = shape.widthFraction * sx;
    final double boxH = shape.heightFraction * sy;

    final int? posMs = widget.controller.effectivePositionMsForCue(cue)?.sinkMs;
    final int elapsedMs = (posMs ?? cue.startMs) - cue.startMs;
    final int durMs = cue.endMs - cue.startMs;
    final int? fillArgb = ds?.colorArgb ?? cs?.primaryColorArgb;
    Color fill = fillArgb != null
        ? Color(fillArgb)
        : (widget.textColor ?? kDefaultSubtitleTextColor);
    final double? fillOp = ds?.fillOpacity;
    if (fillOp != null) fill = fill.withValues(alpha: fillOp);
    fill = _applyDynamicFill(
      TextStyle(color: fill),
      fill,
      markup,
      true,
      span: ds,
      cueStyle: cs,
      elapsedMs: elapsedMs,
      durMs: durMs,
    ).color!;
    final (Color strokeColor, double strokeWidth) = _resolveStroke(
      0,
      markup,
      elapsedMs: elapsedMs,
      durMs: durMs,
    );
    final List<Shadow>? shadows = _resolveAssShadows(
      ds,
      cs,
      _assFontScale(markup),
    );
    final double sigma = _blurSigmaFor(
      0,
      markup,
      elapsedMs: elapsedMs,
      durMs: durMs,
    );
    return SizedBox(
      width: boxW,
      height: boxH,
      child: CustomPaint(
        painter: AssDrawingPainter(
          shape: shape,
          scaleX: sx,
          scaleY: sy,
          fill: fill,
          strokeColor: strokeColor,
          strokeWidth: strokeWidth,
          shadow: shadows == null || shadows.isEmpty ? null : shadows.first,
          blurSigma: sigma,
        ),
      ),
    );
  }

  /// 本条 cue 的 `\fad`/`\fade` 不透明度（0..1）。无位置信息（未 load）时恒 1（不淡）。
  /// elapsed = 音画延迟校正后的等效位置 − cue 起点；duration = cue 时长。
  /// TODO-2837：等效位置按 cue 所属流取轴（副字幕独立调轴后主副轴可不同）。
  double _fadeOpacityFor(SubtitleFade fade, AudioCue cue) {
    final int? pos = widget.controller.effectivePositionMsForCue(cue)?.sinkMs;
    if (pos == null) return 1.0;
    return fade.opacityAt(pos - cue.startMs, cue.endMs - cue.startMs);
  }

  /// GDI/ASS「`@` 前缀 = 竖排字体」约定的字形预旋转（BUG-1331）。
  ///
  /// 语义（VSFilter/libass 与 GDI 一致）：`@` 开头的字体，其**字形本身**逆时针预旋转
  /// 90°（字顶朝左）存储，而文本**仍按水平方向排版**。字幕组据此写出竖排的标准组合
  ///
  /// ```
  /// {\fn@A-OTF Kaimin Tsuki Std H\an2\frz270\pos(10,360)}雨上がり　君は…
  /// ```
  ///
  /// ——`\frz270`（ASS 逆时针为正，270° 即顺时针 90°）把整行顺时针转 90°：行方向由水平
  /// 变竖直（自上而下），字形由躺倒转回正立。两次旋转互相抵消才得到「字正着、行竖排」。
  ///
  /// 纯字幕模式（respectAssStyle 关）位置/样式语义整体归零，竖排一并不生效。
  Widget _applyVerticalGlyphRotation(
    Widget glyph,
    int i,
    SubtitleMarkup? markup,
  ) {
    if (!widget.respectAssStyle || markup == null) return glyph;
    // 行内 \fn 优先于样式表 Fontname（与 [_styleForGrapheme] 的字体优先级同源）。
    final SubtitleSpan? span = _spanAt(i, markup);
    final String? spanFont = span?.fontName;
    final String? name = (spanFont != null && spanFont.isNotEmpty)
        ? spanFont
        : markup.cueStyle?.fontName;
    if (!isAssVerticalFontName(name)) return glyph;
    return Transform.rotate(angle: -math.pi / 2, child: glyph);
  }

  /// 第 [i] 个 grapheme 实际生效的 span 级静态缩放 (sx, sy)：[_wrapSpanScale] 与
  /// 查词高亮外扩共用的唯一判据。行级 `\t` 缩放动画在场时恒 (1, 1)——动画拥有整行，
  /// span 缩放不再单独作用。
  (double, double) _spanStaticScale(int i, SubtitleMarkup markup) {
    if (markup.scale?.isAnimated ?? false) return (1.0, 1.0);
    final SubtitleSpan? span = _spanAt(i, markup);
    return (span?.scaleX ?? 1.0, span?.scaleY ?? 1.0);
  }

  /// 把一段已测尺寸的塑形文本按 span 级静态 `\fscx`/`\fscy` 缩放包装：
  /// 布局盒宽压成 `unscaled.width * sx`（行内排版真实变窄），高保持 `unscaled.height`，
  /// [OverflowBox] + [Transform] 以底部中心为锚真缩放字形（基线贴行底，近似 libass）。
  Widget _wrapSpanScale(Widget child, Size unscaled, double sx, double sy) {
    return SizedBox(
      width: unscaled.width * sx,
      height: unscaled.height,
      child: OverflowBox(
        minWidth: unscaled.width,
        maxWidth: unscaled.width,
        minHeight: unscaled.height,
        maxHeight: unscaled.height,
        alignment: Alignment.bottomCenter,
        child: Transform(
          alignment: Alignment.bottomCenter,
          transform: Matrix4.diagonal3Values(sx, sy, 1),
          child: child,
        ),
      ),
    );
  }

  /// 两段同遍样式是否可合并进同一个 `TextSpan`（连写塑形不断开）。
  /// `Paint` 不重写 `==`，描边画笔须按可见属性比较。
  static bool _samePassStyle(TextStyle a, TextStyle b) {
    if (identical(a, b)) return true;
    final Paint? fa = a.foreground;
    final Paint? fb = b.foreground;
    if ((fa == null) != (fb == null)) return false;
    if (fa != null && fb != null) {
      if (fa.style != fb.style ||
          fa.strokeWidth != fb.strokeWidth ||
          fa.color.toARGB32() != fb.color.toARGB32() ||
          fa.strokeJoin != fb.strokeJoin ||
          fa.strokeCap != fb.strokeCap) {
        return false;
      }
      return a.copyWith(foreground: fb) == b;
    }
    return a == b;
  }

  static bool _sameStrut(StrutStyle a, StrutStyle b) =>
      a.fontFamily == b.fontFamily &&
      listEquals(a.fontFamilyFallback, b.fontFamilyFallback) &&
      a.fontSize == b.fontSize &&
      a.height == b.height &&
      a.leadingDistribution == b.leadingDistribution &&
      a.fontWeight == b.fontWeight &&
      a.fontStyle == b.fontStyle &&
      a.forceStrutHeight == b.forceStrutHeight;

  /// 覆盖第 [i] 个 grapheme 的 `\blur`/`\be` 换算成 Flutter 高斯模糊 sigma（逻辑像素）。
  /// respectAssStyle 关 / 无 blur 返回 0。真换算（含 libass `2/sqrt(ln256)` 因子 + 夹范围）
  /// 委托纯函数 [assBlurValueToSigma]（可单测），本方法只负责取 span 的 `\blur` 值 + 缩放。
  double _blurSigmaFor(
    int i,
    SubtitleMarkup? markup, {
    int? elapsedMs,
    int? durMs,
  }) {
    if (!widget.respectAssStyle || markup == null) return 0;
    double blur = _spanAt(i, markup)?.blur ?? 0;
    // \t(\blur) 动画：从静态基线逐段折叠到目标（p 已含 accel）。
    if (elapsedMs != null && durMs != null) {
      for (final SubtitleTransition tr in markup.transitions) {
        if (tr.blurTo == null) continue;
        blur = blur + (tr.blurTo! - blur) * tr.progressAt(elapsedMs, durMs);
      }
    }
    if (blur <= 0) return 0;
    return assBlurValueToSigma(blur, _assFontScale(markup));
  }

  /// 解析第 [i] 个 grapheme 的**描边色 + 描边宽**（[_buildCueBox] 的 ASS 尊重分支用）。
  ///
  /// respectAssStyle 关：恒返回用户统一 (shadowColor, shadowThickness)——与历史像素级一致。
  /// respectAssStyle 开：描边色取 span.\3c ?? cueStyle.OutlineColour ?? 统一色；描边宽取
  /// span.\bord ?? cueStyle.Outline ?? 统一宽（TODO-1105，行内覆盖 cue 默认覆盖统一样式），
  /// 且 ASS 描边宽按 显示区高/PlayResY 与字号同源缩放（TODO-1246，见下）。
  (Color, double) _resolveStroke(
    int i,
    SubtitleMarkup? markup, {
    int? elapsedMs,
    int? durMs,
  }) {
    final Color baseColor =
        widget.shadowColor ?? Theme.of(context).colorScheme.shadow;
    final double baseWidth = widget.shadowThickness;
    if (!widget.respectAssStyle || markup == null) {
      return (baseColor, baseWidth);
    }
    final SubtitleSpan? span = _spanAt(i, markup);
    final SubtitleCueStyle? cue = markup.cueStyle;
    // \ko 卡拉 OK：音节点亮前不画描边（宽 0 → 单层 fill）。
    if (span?.kMode == 'ko' &&
        elapsedMs != null &&
        elapsedMs < (span!.kStartCs ?? 0) * 10) {
      return (baseColor, 0);
    }
    final int? outlineArgb = span?.outlineColorArgb ?? cue?.outlineColorArgb;
    // ASS `Outline`/`\bord` 描边宽是相对 PlayResY 的**绝对像素**（`ScaledBorderAndShadow: yes`
    // 时随画面缩放，anime .ass 普遍如此），必须与字号（BUG-604 已按 显示区高/PlayResY 缩放）
    // **同源缩放**到显示尺寸；否则在小于 PlayResY 的显示区里，描边相对**已缩放**的字号偏粗——
    // 大制作字幕（PlayResY=1080、Outline=2.5）设计的细描边被渲染成一圈过重的黑边，「尊重自带
    // 样式」名不副实（用户报开关无明显区别；TODO-1246）。回退到用户统一描边宽（[baseWidth]，
    // 已是逻辑像素）时不缩放。缩放结果夹到 [0.5, 24] 防 PlayResY 缺失/异常时描边消失或撑爆
    // （与 _resolveAssShadows 阴影深度夹同量级）。
    double? outlineWidthAss = span?.outlineWidthPx ?? cue?.outlineWidthPx;
    // \t(\bord) 动画：从静态基线（无则 0）折叠到目标宽（ASS px，缩放前）。
    if (elapsedMs != null && durMs != null) {
      for (final SubtitleTransition tr in markup.transitions) {
        if (tr.bordTo == null) continue;
        final double from = outlineWidthAss ?? 0;
        outlineWidthAss =
            from + (tr.bordTo! - from) * tr.progressAt(elapsedMs, durMs);
      }
    }
    // BUG-897：ASS 值是「向外扩的半径」——缩放夹范围后经 [assOutlineStrokeWidth] ×2 成
    // 居中 strokeWidth（可见宽=半径，与 mpv 对齐）；Outline<=0 明示无描边 → 0（不再被
    // clamp 下限强制成 0.5px 细边）。回退用户统一宽（baseWidth，历史居中语义）不变换。
    final double outlineWidth;
    if (outlineWidthAss == null) {
      outlineWidth = baseWidth;
    } else if (outlineWidthAss <= 0) {
      outlineWidth = 0;
    } else {
      // 只夹上限（防 PlayResY 缺失 / 异常撑爆）：缩放后的细描边照实画——旧下限 0.5
      // 会在小窗口里把 Outline 随字号一起缩小的作者意图截断，描边相对字身越缩越粗。
      outlineWidth = assOutlineStrokeWidth(
        math.min(outlineWidthAss * _assFontScale(markup), 24.0),
      );
    }
    return (outlineArgb != null ? Color(outlineArgb) : baseColor, outlineWidth);
  }

  /// 覆盖第 [i] 个 grapheme 的行内 span（半开区间命中）；无则 null。
  SubtitleSpan? _spanAt(int i, SubtitleMarkup? markup) {
    if (markup == null) return null;
    for (final SubtitleSpan s in markup.spans) {
      if (i >= s.startGrapheme && i < s.endGrapheme) return s;
    }
    // `\p` 绘图事件没有 grapheme：行内样式快照挂在 [SubtitleMarkup.drawingStyle]，
    // 让描边 / 阴影 / 辉光解析对图形与文字走同一条路。
    if (markup.drawing != null && markup.spans.isEmpty) {
      return markup.drawingStyle;
    }
    return null;
  }

  /// 合并外观默认与覆盖第 [i] 个 grapheme 的 span 样式（**填充层**）。默认统一外观下柔和
  /// 投影由 [_buildCueBox] 挂到本样式上；尊重 .ass 时描边由其底层 stroke [Text] 单独
  /// 承载、.ass \shad 硬投影由本方法的 `shadows` 提供（BUG-323 / TODO-569 / TODO-1105）。
  ///
  /// respectAssStyle 关 = **纯字幕模式**（BUG-915/1264）：**颜色语义整体归零**——行内 `\c`
  /// / `\1c` 主色与 `\3c` 描边色（[_resolveStroke]）、`\1a` 填充透明度、cueStyle 主色、`\t`
  /// 颜色动画、卡拉 OK SecondaryColour（[_applyDynamicFill]）同源门控，一律回落用户
  /// textColor；行内 `\fs` 字号同样门控（BUG-2157，此前按裸像素放行、架空用户字号
  /// 滑块）。只保留行内 `\i \b \u \s` 这些**文本语义**；字体 / 字号 / 颜色的基线恒为
  /// 用户统一样式。
  /// respectAssStyle 开：字体名 / 主色 / 字号 / 粗斜下删线优先取 .ass 值（行内 span >
  /// [SubtitleCueStyle] cue 默认 > 用户统一样式，TODO-1105）。字体缺字时仍挂
  /// [_subtitleCjkFallback] 兜底。
  ///
  /// ASS 点名的字体本机没有时，字形 / 字重 / 字号换算 / 行盒改取系统回退面
  /// （[_withSystemFallback]，libass 同款）；返回的 `strut` 非 null 即该字要用的
  /// 整行共用行盒，null 时调用方用 [subtitleGlyphStrut]。
  ({TextStyle style, StrutStyle? strut}) _styleForGrapheme(
    String char,
    int i,
    SubtitleMarkup? markup, {
    required String lineText,
    int? elapsedMs,
    int? durMs,
  }) {
    final bool respect = widget.respectAssStyle && markup != null;
    final SubtitleCueStyle? cue = respect ? markup.cueStyle : null;
    final SubtitleSpan? span = _spanAt(i, markup);

    // 基线字体 / 颜色 / 字号：respect 时先叠 cueStyle（V4+ Styles）默认，否则恒用户统一样式。
    // ASS Fontname 是 GDI 全名（家族+字重后缀）：先解析成真实可用的家族名+字重覆盖
    // （[_resolveAssFontFamily]，装了字幕字体就真用它——与 libass/PotPlayer 行为对齐）；
    // 解析不到（未装）沿用原名字符串进回退链（历史行为，CJK 链兜底）。
    final ({String family, FontWeight? weight})? resolvedBase = respect
        ? _resolveAssFontFamily(cue?.fontName)
        : null;
    final String? cueFontName = respect ? cue?.fontName : null;
    final bool baseFontMissing =
        cueFontName != null && cueFontName.isNotEmpty && resolvedBase == null;

    final String? baseFontFamily =
        resolvedBase?.family ??
        (respect ? cue?.fontName : null) ??
        widget.fontFamily;
    final Color baseColor = (respect && cue?.primaryColorArgb != null)
        ? Color(cue!.primaryColorArgb!)
        : (widget.textColor ?? kDefaultSubtitleTextColor);
    // ASS 绝对字号（PlayRes 像素）按 显示区高 / PlayResY 缩放到播放尺寸（TODO-1246）；
    // cueStyle 无字号时回退用户统一样式（已含 subtitleScreenScaleFactor）。
    final double assFontScale = respect ? _assFontScale(markup) : 1.0;
    final double? cueFontPx = respect ? cue?.fontSizePx : null;
    // 字重：cueStyle 存在即以 ASS 为准——`Bold=0`（fansub 对白的常态）必须渲染
    // **常规字重**，不得回退用户统一字重（历史默认 700，现默认 400 与 mpv 对齐，但
    // 用户仍可显式调粗）。否则所有 ASS 字幕被
    // 合成假粗体（Fontname 多半未安装 → 回退字体再被 fake-bold），笔画变粗变宽、
    // 细描边被吞，观感与 mpv（同缺字体但按 Bold=0 常规渲染）差异巨大——用户报
    // 「字号/描边没尊重 ASS」的真凶。无 cueStyle（非 ASS / 样式失配）才用统一字重。
    // 字重：真字体的命名面字重（如 `... B` → w700）优先——那正是作者点名的面；其次
    // ASS Bold 语义（BUG-819：Bold=0 恒常规，不吃统一字重防假粗体）；无 cueStyle 才
    // 回退用户统一字重。
    final FontWeight requestedWeight =
        resolvedBase?.weight ??
        ((respect && cue != null)
            ? ((cue.bold ?? false) ? FontWeight.bold : FontWeight.normal)
            : _fontWeight(widget.fontWeight));
    // 渲染、行盒与 cell/em 换算都用这一个字重。点名了字体时保持请求值。
    final FontWeight baseWeight = baseFontFamily == null
        ? _chainWeight(requestedWeight)
        : requestedWeight;
    final bool baseItalic = respect && (cue?.italic ?? false);
    // ASS 字号 → em：先按 PlayRes 占比缩放，再按字体 cell/em 系数校准
    // （libass REAL_DIM 语义，见 [_assFontSizeToEm]），最后夹上限。尊重模式完全按作者字号（mpv 平价）：曾有 assUserFontScale 用户倍率通道
    // （mpv sub-scale），BUG-915 后按用户决策取消——尊重即尊重字号，滑块不参与。
    final double? baseAssPx = cueFontPx != null
        ? cueFontPx * assFontScale
        : null;
    final double baseFontSize = baseAssPx != null
        ? _scaleAssFontSize(
            _assFontSizeToEm(baseAssPx, baseFontFamily, baseWeight, baseItalic),
          )
        : widget.fontSize;

    final TextStyle base = TextStyle(
      color: baseColor,
      fontSize: baseFontSize,
      height: kVideoSubtitleLineHeight,
      fontFamily: baseFontFamily,
      // 统一的 CJK 日文回退链：主字体（自定义或平台默认）缺某字形（如假名「の」缺字）
      // 时，引擎按本列表顺序找到第一个存在的系统日文字体，而非各字符独立走引擎默认
      // fallback（不同字符可能落到不同字体、字形割裂）。引擎自动忽略当前平台不存在的
      // 项，故一条列表覆盖全平台、无需平台分支（TODO-088）。
      fontFamilyFallback: _subtitleCjkFallback,
      fontWeight: baseWeight,
      // 样式表 Spacing 字间距（px，PlayRes 空间）与字号同源缩放；行内 \fsp 在 span
      // 分支覆盖。respect 关恒 null（历史像素级不变）。
      letterSpacing: (respect && cue?.spacingPx != null)
          ? cue!.spacingPx! * assFontScale
          : null,
      // cueStyle 的斜体 / 下划线 / 删除线（respect 时）作为基线，行内 span 可再覆盖。
      fontStyle: baseItalic ? FontStyle.italic : null,
      decoration: (respect) ? _cueDecoration(cue) : null,
      // ASS 阴影（Shadow 深度 + BackColour；行内 span 覆盖 cueStyle 默认）映射成向右下
      // 的硬投影（TODO-1246）。respect 关或无阴影时为 null，与历史像素级一致。
      shadows: respect ? _resolveAssShadows(span, cue, assFontScale) : null,
    );
    if (span == null) {
      // 无行内 span：仍要施加行级 \t 颜色/透明度动画（若有）。
      final ({TextStyle style, StrutStyle? strut}) resolved =
          _withSystemFallback(
            base,
            char: char,
            lineText: lineText,
            fontMissing: baseFontMissing,
            assPx: baseAssPx,
          );
      return (
        style: _applyDynamicFill(
          resolved.style,
          baseColor,
          markup,
          respect,
          span: null,
          cueStyle: cue,
          elapsedMs: elapsedMs,
          durMs: durMs,
        ),
        strut: resolved.strut,
      );
    }

    final List<TextDecoration> decos = <TextDecoration>[];
    if (span.underline) decos.add(TextDecoration.underline);
    if (span.strike) decos.add(TextDecoration.lineThrough);
    // 行内 \fn 字体（respect 时）：优先于 base 的 cue 字体 / 统一字体；同样先按 GDI
    // 全名解析成真实家族（装了就用真字体）。
    final ({String family, FontWeight? weight})? resolvedSpan = respect
        ? _resolveAssFontFamily(span.fontName)
        : null;
    // 行内 \fn 点名了字体就以它为准判缺失，否则沿用 cue 样式字体的判定。
    final bool spanFontMissing =
        respect && span.fontName != null && span.fontName!.isNotEmpty
        ? resolvedSpan == null
        : baseFontMissing;
    final double? spanAssPx = (respect && span.fontSizePx != null)
        ? span.fontSizePx! * assFontScale
        : baseAssPx;

    final String? spanFontFamily =
        resolvedSpan?.family ?? (respect ? span.fontName : null);
    // \1a/\alpha 主填充透明度（respect 时）：施于最终生效的填充色（行内 \c 优先，否则
    // 基线色）。多层卡拉 OK 光晕层 `\1a&HFF&` 抹透明填充、只留模糊描边成辉光；描边层
    // 由 [_buildCueBox] 单独构建，不受本透明度影响（ASS \1a 仅主填充语义）。
    final double? fillOp = respect ? span.fillOpacity : null;
    // 行内 `\c`/`\1c` 主色**必须与 respect 同源门控**（BUG-1285）：纯字幕模式下这是最后一条
    // 穿透的颜色通道——兄弟属性（\3c 描边色、\1a 填充透明度、cueStyle 主色、\t 颜色动画、
    // 卡拉 OK SecondaryColour）早已全部门控，唯独它按「历史 span 样式」放行。多层卡拉 OK
    // 的 OP 歌词被 [_uniqueByText] 去重后只留发现顺序第一条（通常是最底的描边/光晕层），
    // 那层的 `\c` 是黑色、而给它兜底的白描边 \3c 与透明填充 \1a 又都被正确门控掉 → 整句
    // 渲染成裸黑字（用户报「关掉尊重字幕自带样式后 OP 字幕变黑」）。开关文案明示「关闭则
    // 一律使用你的外观设置」，故这里归零回落 baseColor（用户 textColor）。
    Color? spanColor = (respect && span.colorArgb != null)
        ? Color(span.colorArgb!)
        : null;
    if (fillOp != null) {
      spanColor = (spanColor ?? baseColor).withValues(alpha: fillOp);
    }
    // 行内没加粗时的字重：行内 `\fn` 点名了字体就不再由回退链选字形，用请求值。
    final FontWeight spanBaseWeight = spanFontFamily == null
        ? baseWeight
        : requestedWeight;
    final TextStyle merged = base.copyWith(
      fontFamily: spanFontFamily,
      fontStyle: span.italic ? FontStyle.italic : null,
      fontWeight:
          resolvedSpan?.weight ??
          (span.bold ? FontWeight.bold : spanBaseWeight),
      color: spanColor,
      // 行内 \fsp 字间距（respect 时）覆盖样式表 Spacing，与字号同源缩放。
      letterSpacing: (respect && span.letterSpacingPx != null)
          ? span.letterSpacingPx! * assFontScale
          : null,
      // 行内字号（respect 时）同按 ASS 缩放 + cell/em 校准。
      // respect 关 = 纯字幕模式：**字号与兄弟属性同源门控**（BUG-2157）。曾按「历史
      // 裸像素」放行 `span.fontSizePx`，那是最后一条穿透的外观通道——`\c` 主色
      // （BUG-1285）、`\3c` 描边色、`\1a` 填充透明度、`\fsp` 字距、`\shad` 阴影、
      // `\fscx/\fscy` 缩放早已全部门控，唯独它把作者字号直接写进 TextStyle，且写的是
      // **PlayRes 空间裸数字**（连显示几何缩放都没走）。fansub 对白普遍每行套
      // `{\fs...}` → 用户字号滑块被整条架空（用户报「尊重 ass 关了也是改不了大小」）。
      // 开关文案明示「关闭则一律使用你的外观设置」，故这里回落 base.fontSize。
      fontSize: (respect && span.fontSizePx != null)
          ? _scaleAssFontSize(
              _assFontSizeToEm(
                span.fontSizePx! * assFontScale,
                spanFontFamily ?? baseFontFamily,
                span.bold ? FontWeight.bold : spanBaseWeight,
                span.italic || baseItalic,
              ),
            )
          : base.fontSize,
      decoration: decos.isEmpty ? null : TextDecoration.combine(decos),
    );
    final ({TextStyle style, StrutStyle? strut}) resolved = _withSystemFallback(
      merged,
      char: char,
      lineText: lineText,
      fontMissing: spanFontMissing,
      assPx: spanAssPx,
    );
    return (
      style: _applyDynamicFill(
        resolved.style,
        spanColor ?? baseColor,
        markup,
        respect,
        span: span,
        cueStyle: cue,
        elapsedMs: elapsedMs,
        durMs: durMs,
      ),
      strut: resolved.strut,
    );
  }

  /// ASS 作者字体缺失时把 [style] 换成系统回退面（拍板台
  /// design-ass-missing-font-fallback，对照 libass `get_fallback`）。
  ///
  /// - 字形：本字（首码位）落到的面 [SubtitleSystemFontFallback.faceFor]——拉丁
  ///   字母是 libass 的基底面 Arial，假名 / 汉字是 DirectWrite 给的回退面；字重取
  ///   libass 在该面 Win32 族里对 ASS 粗细选中的面（如 `Yu Gothic UI Semibold`）。
  /// - 字号：ASS 像素按**该面自己的** cell/em 换算（libass 每个 face 各自
  ///   REAL_DIM），与渲染同一个面，不再乘任何手调补偿系数。
  /// - 行盒：整行共用 [SubtitleSystemFontFallback.lineFaceFor] 的面定 strut，
  ///   不同面的字（Arial 字母与日文字）落在同一条基线上（libass 整行共基线）。
  ///
  /// 作者字体在 / 本平台问不到系统回退 / 本字还没解析或系统也画不了时原样返回
  /// （走 [_subtitleCjkFallback] 兜底）；没解析的码位顺手补查，到货后重绘。
  ({TextStyle style, StrutStyle? strut}) _withSystemFallback(
    TextStyle style, {
    required String char,
    required String lineText,
    required bool fontMissing,
    required double? assPx,
  }) {
    if (!fontMissing || !_systemFallback.isActive || char.isEmpty) {
      return (style: style, strut: null);
    }
    final int codepoint = char.runes.first;
    if (!_systemFallback.isResolved(codepoint)) {
      _systemFallback.request(codepoint);
    }
    final SubtitleFallbackFace? face = _systemFallback.faceFor(codepoint);
    if (face == null) return (style: style, strut: null);
    final FontWeight requested = style.fontWeight ?? FontWeight.normal;
    final bool italic = style.fontStyle == FontStyle.italic;
    final FontWeight weight = face.weightFor(requested);
    final double? fontSize = assPx != null
        ? _scaleAssFontSize(
            _assFontSizeToEm(assPx, face.family, weight, italic),
          )
        : style.fontSize;
    final TextStyle glyphStyle = style.copyWith(
      fontFamily: face.family,
      fontWeight: weight,
      fontSize: fontSize,
    );
    final SubtitleFallbackFace lineFace =
        _systemFallback.lineFaceFor(lineText) ?? face;
    final FontWeight lineWeight = lineFace.weightFor(requested);
    final double? lineSize = assPx != null
        ? _scaleAssFontSize(
            _assFontSizeToEm(assPx, lineFace.family, lineWeight, italic),
          )
        : fontSize;
    return (
      style: glyphStyle,
      strut: subtitleGlyphStrut(
        glyphStyle.copyWith(
          fontFamily: lineFace.family,
          fontWeight: lineWeight,
          fontSize: lineSize,
        ),
      ),
    );
  }

  /// 在最终填充样式上施加**随播放位置变化**的颜色/透明度（逐帧由 _syncFadeTicker 驱动）：
  ///
  /// - 卡拉 OK（span 的 \k/\kf/\ko）：音节点亮前用样式表 SecondaryColour（缺省不变色），
  ///   `\k` 到点瞬切主色、`\kf`（含 \K）在音节窗口内从副色渐变到主色（扫填近似）、
  ///   `\ko` 只作用描边（见 [_resolveStroke]），填充不变。
  /// - `\t` 通用动画：按段折叠 `\c` 颜色插值与 `\1a`/`\alpha` 透明度插值（p 已含 accel）。
  ///
  /// respect 关 / 无动态 → 原样返回（零改动）。
  TextStyle _applyDynamicFill(
    TextStyle st,
    Color effColor,
    SubtitleMarkup? markup,
    bool respect, {
    required SubtitleSpan? span,
    required SubtitleCueStyle? cueStyle,
    int? elapsedMs,
    int? durMs,
  }) {
    if (!respect || markup == null || elapsedMs == null || durMs == null) {
      return st;
    }
    Color c = effColor;
    bool changed = false;
    // 卡拉 OK 音节变色。
    final String? kMode = span?.kMode;
    if (kMode == 'k' || kMode == 'kf') {
      final int startMs = (span!.kStartCs ?? 0) * 10;
      final int syllMs = (span.kDurCs ?? 0) * 10;
      final int? secArgb = cueStyle?.secondaryColorArgb;
      if (secArgb != null) {
        final Color secondary = Color(secArgb);
        if (elapsedMs < startMs) {
          c = secondary;
          changed = true;
        } else if (kMode == 'kf' &&
            syllMs > 0 &&
            elapsedMs < startMs + syllMs) {
          final double p = (elapsedMs - startMs) / syllMs;
          c = Color.lerp(secondary, c, p)!;
          changed = true;
        }
      }
    }
    // \t 颜色 / 透明度折叠。
    double? alphaAcc;
    for (final SubtitleTransition tr in markup.transitions) {
      final double p = tr.progressAt(elapsedMs, durMs);
      if (tr.colorToArgb != null && p > 0) {
        c = Color.lerp(c, Color(tr.colorToArgb!), p)!;
        changed = true;
      }
      if (tr.alphaTo != null) {
        final double from = alphaAcc ?? c.a;
        alphaAcc = from + (tr.alphaTo! - from) * p;
      }
    }
    if (alphaAcc != null) {
      c = c.withValues(alpha: alphaAcc.clamp(0.0, 1.0));
      changed = true;
    }
    return changed ? st.copyWith(color: c) : st;
  }

  /// [SubtitleCueStyle] 的下划线 / 删除线合成 [TextDecoration]（respect 基线用）；都无则 null。
  static TextDecoration? _cueDecoration(SubtitleCueStyle? cue) {
    if (cue == null) return null;
    final List<TextDecoration> decos = <TextDecoration>[];
    if (cue.underline ?? false) decos.add(TextDecoration.underline);
    if (cue.strikeOut ?? false) decos.add(TextDecoration.lineThrough);
    return decos.isEmpty ? null : TextDecoration.combine(decos);
  }

  static FontWeight _fontWeight(int value) => videoSubtitleFontWeight(value);

  /// ASS 字号 / 阴影深度是相对 [SubtitleMarkup.playResY] 的绝对像素（TODO-1246）；本因子把
  /// 它们缩放到 fit:contain 的**视频内容矩形**高（[_lastVideoContentHeight]，BUG-820——
  /// mpv/libass 锚定视频帧显示尺寸；窗口比≠视频比时容器高偏大）；首帧未解出分辨率时
  /// 回退容器高（[_lastLayoutHeight]，历史行为）。缺 playResY / 未布局时返回 1.0。
  double _assFontScale(SubtitleMarkup? markup) {
    final double? playResY = markup?.playResY;
    final double? displayH = _lastVideoContentHeight ?? _lastLayoutHeight;
    if (playResY == null ||
        playResY <= 0 ||
        displayH == null ||
        displayH <= 0) {
      return 1.0;
    }
    return displayH / playResY;
  }

  /// 字体存在性探测缓存：key=family，value=是否解析到真实字体（而非引擎默认回退）。
  final Map<String, bool> _fontExistsCache = <String, bool>{};

  /// [family] 是否真实存在（Skia 能解析出该家族，而非落到引擎默认字体）。
  ///
  /// Flutter 无系统字体枚举 API，用双测量近似：同一探针串分别以 [family] 与一个必不
  /// 存在的哨兵家族测量（都**不带**回退链），全部度量（宽/高）一致 → 判定 [family]
  /// 缺失（两者都落到引擎默认字体）。任一度量不同 → 存在。极小概率误判（真字体与
  /// 引擎默认度量完全一致），后果只是沿用现状回退，安全。测试环境（FlutterTest 所有
  /// 家族同字体）恒判缺失 → 走既有回退路径，既有测试像素不变。
  bool _fontFamilyExists(String family) {
    return _fontExistsCache.putIfAbsent(family, () {
      (double, double) measure(String? fam) {
        final TextPainter tp = TextPainter(
          text: TextSpan(
            text: 'あ永Aw1。',
            style: TextStyle(fontSize: 100, fontFamily: fam),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        final double w = tp.width;
        final double h = tp.height;
        tp.dispose();
        return (w, h);
      }

      final (double w1, double h1) = measure(family);
      final (double w2, double h2) = measure('FushiNoSuchFontSentinel7f3a');
      return (w1 - w2).abs() > 0.25 || (h1 - h2).abs() > 0.25;
    });
  }

  /// 解析 ASS `Fontname` 到「可解析的 Flutter 家族名 + 字重覆盖」。
  ///
  /// ASS 存的是 GDI **全名**（家族+字重后缀，如 `FOT-Matisse ProN B` = 家族
  /// `FOT-Matisse ProN` 的 Bold 面；libass/GDI/PotPlayer 按全名解析）；Flutter
  /// `fontFamily` 需要 DirectWrite **家族名**——全名查不到就静默掉进回退链，用户装了
  /// 字体也不生效（本修复的用户报告）。顺序尝试：①原名（有些字体全名即家族名注册）
  /// ②剥尾部字重后缀（B/DB/EB/H/L/UL/M/R/Bold/Light/…/W\d+）后的家族名+映射字重。
  /// 找不到返回 null（调用方沿用统一回退链与 cueStyle 字重语义，BUG-819 不回归）。
  /// 名字 → 引擎家族名的映射（MKV 内嵌 > 用户导入的派生家族名 > 系统字体）只在
  /// [resolveAssFontName] 一处。
  ({String family, FontWeight? weight})? _resolveAssFontFamily(String? name) =>
      resolveAssFontName(name, systemFamilyExists: _fontFamilyExists);

  /// libass/VSFilter 的字号语义（`ass_face_set_size` + `FT_SIZE_REQUEST_TYPE_REAL_DIM`）：
  /// ASS `Fontsize` 等于字体 **OS/2 win cell 高**（`usWinAscent+usWinDescent`，净效果
  /// `em = Fontsize × upem / winCell`，推导见 [AssFontCellIndex] 文件头），不是 em；
  /// Flutter `TextStyle.fontSize` 是 em，故换算 em' = px / k（k=cell/em）。
  /// 结果按 (family|weight|italic) 缓存；真相源见 [_cellPerEmFor]。
  double _assFontSizeToEm(
    double px,
    String? family,
    FontWeight weight,
    bool italic,
  ) {
    final String key = '${family ?? ''}|${weight.index}|${italic ? 1 : 0}';
    final double k = _fontCellFactorCache.putIfAbsent(
      key,
      () => _cellPerEmFor(family, weight, italic),
    );
    return px / k;
  }

  /// k=cell/em 的真相源（BUG-897 根修）：
  ///
  /// ① **真字体表**：沿「显式家族 → CJK 回退链」找 Skia 实际会解析到的第一个存在家族，
  ///   查 [AssFontCellIndex]（MKV 内嵌字体 + 系统字体目录扫描）的 `winCell/upem`——与
  ///   libass 完全同源。只对第一个真实存在的家族查表（后续家族不会被用来渲染）；同时
  ///   懒惰踢一次系统扫描（测试环境所有家族都解析不到 → 不踢、恒走 ②，既有测试像素不变）。
  /// ② **TextPainter 行高近似**（仅兜底：扫描未就绪 / 平台受限 / 家族无表）：实测段落
  ///   自然行高当 cell。注意它**含 hhea lineGap**：日文系统字体 lineGap 极大（Yu Gothic
  ///   lineGap=0.5em、winCell=1.287em → 行高 ≈1.79em），把字算小 20%~40%，正是「字号比
  ///   mpv 小一截」的旧病根——真表就绪后 [AssFontCellIndex.revision] bump → 清缓存重算，
  ///   自动校正到 ①。异常度量（k∉(0.5,2.0)）回退 1.0 不校准。
  double _cellPerEmFor(String? family, FontWeight weight, bool italic) {
    for (final String candidate in <String>[
      if (family != null && family.isNotEmpty) family,
      ..._subtitleCjkFallback,
    ]) {
      if (!_fontFamilyExists(candidate)) continue;
      AssFontCellIndex.instance.ensureSystemScan();
      final double? k = AssFontCellIndex.instance.cellPerEmOf(candidate);
      if (k != null) return k;
      break; // Skia 会用它渲染但表未就绪/未收录 → 落到 ② 近似。
    }
    final TextPainter tp = TextPainter(
      text: TextSpan(
        text: 'Ｍぽ',
        style: TextStyle(
          fontSize: 100,
          fontFamily: family,
          fontFamilyFallback: _subtitleCjkFallback,
          fontWeight: weight,
          fontStyle: italic ? FontStyle.italic : FontStyle.normal,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final double factor = tp.height / 100.0;
    tp.dispose();
    return (factor.isFinite && factor > 0.5 && factor < 2.0) ? factor : 1.0;
  }

  /// 缩放后的 ASS 字号夹到合理范围：下限 8px、上限 = 显示区高的 40%（防 PlayResY 缺失 /
  /// 异常时字号撑爆整屏；PlayResY 正确时常规字号远低于该上限、不受影响）。
  double _scaleAssFontSize(double px) {
    final double maxPx = (_lastLayoutHeight ?? 720) * 0.4;
    return px.clamp(8.0, maxPx > 8.0 ? maxPx : 8.0).toDouble();
  }

  /// ASS `MarginV`（竖直边距，PlayRes 像素）按 显示区高 / PlayResY 缩放到显示尺寸（与字号 /
  /// 阴影同源，TODO-1246），供 [_paddingFor] 把同锚点不同 MarginV 的 cue（标题 + 多行歌词）
  /// 各放到 authored 高度。无 MarginV / 无法缩放（<=0 / 缺 PlayResY）返回 null（回退历史
  /// bottomPadding 基线）。夹到 [0, 显示区高]，防 PlayResY 异常时偏移撑爆。MarginV 仅 ASS
  /// 非空（srt/vtt cueStyle 为 null），故 srt/vtt 恒 null、几何像素级不变。
  double? _scaledMarginV(SubtitleMarkup? markup) {
    final double? mv = markup?.cueStyle?.marginV;
    if (mv == null || mv <= 0) return null;
    final double h = _lastLayoutHeight ?? 720;
    return (mv * _assFontScale(markup)).clamp(0.0, h).toDouble();
  }

  /// ASS `MarginL`/`MarginR`（水平边距，PlayResX 像素）按 显示区宽 / PlayResX 缩放到显示
  /// 尺寸（与 [_scaledMarginV] 之于 PlayResY 同构）。缺 PlayResX 时回退 [_assFontScale]
  /// （等比视频两者相等）。无边距（null / <=0）返回 null。夹到 [0, 显示区宽] 防异常撑爆。
  /// fit:contain 后视频内容矩形**单侧**黑边宽（pillarbox）。letterbox / 未知分辨率
  /// 时为 0。字幕排版盒的水平可用区必须是视频内容矩形而不是整个容器，否则换行宽度
  /// 会跟着窗口宽高比变（见 [_paddingFor] 的说明）。
  double _pillarboxSideInset() {
    final double? contentW = _lastVideoContentWidth;
    final double? layoutW = _lastLayoutWidth;
    if (contentW == null || layoutW == null) return 0;
    final double bar = (layoutW - contentW) / 2;
    return bar > 0 ? bar : 0;
  }

  double? _scaledMarginX(SubtitleMarkup? markup, double? margin) {
    if (margin == null || margin <= 0) return null;
    final double? playResX = markup?.playResX;
    // BUG-820：与 [_assFontScale] 同源——基准优先视频内容矩形宽，回退容器宽。
    final double? w = _lastVideoContentWidth ?? _lastLayoutWidth;
    final double scale =
        (playResX != null && playResX > 0 && w != null && w > 0)
        ? w / playResX
        : _assFontScale(markup);
    return (margin * scale).clamp(0.0, w ?? 1280).toDouble();
  }

  /// 把 ASS 阴影（Shadow 深度 + BackColour 阴影色，行内 span 覆盖 cueStyle 默认）解析成
  /// 向右下偏移的硬投影 [Shadow]（TODO-1246）。深度按 [scale] 与字号同步缩放。深度<=0 /
  /// 无阴影返回 null（不加 shadows，历史像素级一致）。阴影色缺失时按 ASS 默认取黑，而非
  /// 描边色（描边由 [_resolveStroke] 单独承载）。
  List<Shadow>? _resolveAssShadows(
    SubtitleSpan? span,
    SubtitleCueStyle? cue,
    double scale,
  ) {
    final double? depth = span?.shadowDepthPx ?? cue?.shadowDepthPx;
    if (depth == null || depth <= 0) return null;
    final int? colorArgb = span?.shadowColorArgb ?? cue?.shadowColorArgb;
    final Color color = colorArgb != null
        ? Color(colorArgb)
        : const Color(0xFF000000);
    final double off = (depth * scale).clamp(0.5, 24.0).toDouble();
    return <Shadow>[Shadow(color: color, offset: Offset(off, off))];
  }

  /// \pos 映射到容器局部坐标；无 \pos 或视频未解码返回 null（走 anchor 对齐）。
  Offset? _posScreen(SubtitleMarkup? markup, Size container, {AudioCue? cue}) {
    SubtitlePos? pf = markup?.posFraction;
    // \move(...)：无静态 \pos 时按 cue 内时间在起止点间线性插值（TODO-1374）。ticker 已在
    // build 里对带 move 的活动 cue 启动，故每帧重算。
    final SubtitleMove? move = widget.respectAssStyle ? markup?.move : null;
    if (pf == null && move != null && cue != null) {
      // TODO-2837：等效位置按 cue 所属流取轴（副字幕独立调轴后主副轴可不同）。
      final int? posMs = widget.controller
          .effectivePositionMsForCue(cue)
          ?.sinkMs;
      final int elapsed = (posMs ?? cue.startMs) - cue.startMs;
      pf = move.posAt(elapsed, cue.endMs - cue.startMs);
    }
    if (pf == null) return null;
    final int? w = widget.controller.videoWidth;
    final int? h = widget.controller.videoHeight;
    if (w == null || h == null) return null;
    return mapPosFractionToContainer(pf, w, h, container);
  }

  /// 带静态 `\clip` 的无 \pos cue 的帧空间锚点 → 容器局部坐标（BUG-1775，语义见
  /// [resolveClipCueAnchorFraction]）。无 clip / 视频未解码返回 null（回退锚点路径）。
  Offset? _clipFrameAnchorScreen(SubtitleMarkup? markup, Size container) {
    if (markup?.clip == null) return null;
    final int? w = widget.controller.videoWidth;
    final int? h = widget.controller.videoHeight;
    if (w == null || h == null) return null;
    return mapPosFractionToContainer(
      resolveClipCueAnchorFraction(markup!),
      w,
      h,
      container,
    );
  }

  static double _hFrac(SubtitleHAlign h) => switch (h) {
    SubtitleHAlign.left => 0,
    SubtitleHAlign.center => 0.5,
    SubtitleHAlign.right => 1,
  };

  static double _vFrac(SubtitleVAlign v) => switch (v) {
    SubtitleVAlign.top => 0,
    SubtitleVAlign.middle => 0.5,
    SubtitleVAlign.bottom => 1,
  };

  /// anchor → Align 对齐（无 \pos 时用）。null=历史底居中。
  Alignment _alignFor(SubtitleAnchor? a) {
    if (a == null) return Alignment.bottomCenter;
    final double x = switch (a.horizontal) {
      SubtitleHAlign.left => -1,
      SubtitleHAlign.center => 0,
      SubtitleHAlign.right => 1,
    };
    final double y = switch (a.vertical) {
      SubtitleVAlign.top => -1,
      SubtitleVAlign.middle => 0,
      SubtitleVAlign.bottom => 1,
    };
    return Alignment(x, y);
  }

  /// 该层的**用户位置基线**：主字幕恒 [VideoSubtitleOverlay.bottomPadding]，副字幕在用户
  /// 单独调过（[VideoSubtitleOverlay.secondaryBottomPadding] 非 null）时用自己的值、否则
  /// 跟随主字幕（历史行为）。位置计算全部经此取值，不再有第二处直读 `widget.bottomPadding`
  /// 的层无关分支——这正是「调主字幕位置把副字幕一起挪走」的根因。
  /// 拖拽调整模式内（TODO-2838）该层的拖拽预览值优先——预览与提交同一条消费路径，
  /// 「预览即所得」。
  double _layerBaseline(bool isSecondary) {
    final ({SubtitleLayerVAnchor anchor, double padding})? preview =
        _dragPreviewFor(isSecondary);
    if (preview != null) return preview.padding;
    final double raw = isSecondary && widget.secondaryBottomPadding != null
        ? widget.secondaryBottomPadding!
        : widget.bottomPadding;
    return raw;
  }

  /// 该层的拖拽预览态（TODO-2838）；null = 无预览（用 widget 持久化值）。
  ({SubtitleLayerVAnchor anchor, double padding})? _dragPreviewFor(
    bool isSecondary,
  ) => isSecondary ? _dragPreviewSecondary : _dragPreviewMain;

  /// 该层的**用户显式锚定**输入（喂给 [resolveLayerForcedAnchor] 的 `userAnchor`）：
  /// 拖拽预览优先；否则主层只有选了顶部才算显式（底部 = 历史默认、不构成对 ASS 位置的
  /// 覆盖），副层直接透传（null = 自动对侧）。
  SubtitleLayerVAnchor? _layerUserAnchor(bool isSecondary) {
    final ({SubtitleLayerVAnchor anchor, double padding})? preview =
        _dragPreviewFor(isSecondary);
    if (preview != null) return preview.anchor;
    if (isSecondary) return widget.secondaryAnchor;
    return widget.mainAnchor == SubtitleLayerVAnchor.top
        ? SubtitleLayerVAnchor.top
        : null;
  }

  /// 该层对一组 cue 的**强制锚定边**（统一锚定解析的实例入口，TODO-2838）：
  /// null = 不强制（遵 cue 自带 ASS 位置 / 主层历史底部路径）。纯逻辑在
  /// [resolveLayerForcedAnchor]（可单测），此处只是把 widget 状态折成其输入。
  SubtitleLayerVAnchor? _layerForcedAnchor({
    required bool isSecondary,
    required bool ownNonBottom,
  }) => resolveLayerForcedAnchor(
    isSecondary: isSecondary,
    userAnchor: _layerUserAnchor(isSecondary),
    // 副层自动对侧要跟的是主层**当前生效**的锚定：拖拽主字幕的预览期也实时对侧，
    // 预览与提交后行为一致。
    mainUserAnchor: _dragPreviewMain?.anchor ?? widget.mainAnchor,
    ownNonBottom: ownNonBottom,
  );

  /// 顶部锚点用顶部 padding、中部不加、底部按 [controlsVisible] 取避让下限。
  ///
  /// 底部锚点避让是「字幕底缘 ≥ 控制条顶缘」的约束，故控制条可见时底部 padding 取
  /// `max(bottomPadding, controlsBottomReserve)`——而**不是** `bottomPadding + reserve`
  /// 的加法叠加。加法会把高位字幕凭空多抬一个基线、顶出可视底带（TODO-161 用户报「桌面
  /// hover 字幕消失」，BUG-226）；取下限只把字幕抬到 reserve（=进度条上缘）恰骑控制条顶，
  /// 避开进度条又不飞。reserve 是按平台真实控制条几何加总 + 随界面缩放的值（视频页传入
  /// `videoSubtitleControlsReserve`，BUG-238），移动端 ≈140×缩放 > 默认基线 75，故默认字幕
  /// 在控制条可见时真正被抬升盖过被抬高的移动进度条。用户手选高位（> reserve）时 max 取其
  /// 值、不被避让改写；手选低位（< reserve）时控制条可见仍抬到 reserve 躲进度条、隐藏落回
  /// 原值。避让只对底部锚点生效——控制条在底部，顶部 / 中部字幕不会被进度条遮挡。
  ///
  /// [isSecondary] 决定取哪条用户基线（[_layerBaseline]）：主字幕恒 [bottomPadding]，
  /// 副字幕在用户单独调过后用 [secondaryBottomPadding]。避让/MarginV 的 max 语义两层同构。
  EdgeInsets _paddingFor(
    SubtitleAnchor? a,
    bool controlsVisible,
    double? scaledMarginV,
    double? scaledMarginL,
    double? scaledMarginR, {
    required bool isSecondary,
    double? rawMarginV,
  }) {
    final SubtitleVAlign v = a?.vertical ?? SubtitleVAlign.bottom;
    // 本层的用户基线：主字幕恒 bottomPadding，副字幕在用户单独调过时用自己的基线。
    final double userBase = _layerBaseline(isSecondary);
    // 底部锚点基线走**唯一真相源** [resolveBottomBaseline]，与 [_positionKey] 的基线桶
    // 判据同源（BUG-1335）：桶内一律用用户基线，桶外才按缩放 MarginV 单调抬升。旧代码
    // 直接 `max(userBase, scaledMarginV)`，与分组键脱节 → 同组内代表切换时 padding 跳变，
    // AnimatedPadding 把差值动画播出来（高分屏「字幕动一下才正常」）。
    final double bottomBase = resolveBottomBaseline(
      userBase: userBase,
      rawMarginV: rawMarginV,
      scaledMarginV: scaledMarginV,
    );
    // ASS MarginL/MarginR 水平边距：Align 内侧 padding 恰是 ASS 排版盒语义——居中对齐时
    // 盒宽 = 文本 + L + R、Align 居中该盒 → 文本中心右移 (L-R)/2；左/右对齐时文本起点 /
    // 终点分别落在 L / 宽-R。无 ASS 边距时该项为 0。
    //
    // 再叠一层 pillarbox 侧边条（BUG-1730 续）：字号锚在**视频内容矩形高**
    // （[_assFontScale]，与 mpv/libass 同口径），换行宽度此前却锚在**容器宽**，两者
    // 不同源。pillarbox（窗口比视频扁，1080p 视频 + 带标题栏的窗口正是这一档）下
    // 字号 ∝ 容器高、可用宽 ∝ 容器宽，于是换行容量 ∝ 窗口宽高比：同一句字幕在
    // 1920×1048 窗口里放得下，最大化到 2560×1440（宽高比 1.832→1.778，容量少约 3%）
    // 就被推过阈值多断一行——用户报的「窗口一最大化字幕排版就变」。
    // 把黑边宽度算进左右 padding 后，可用宽 ∝ 视频内容宽，与字号同源，换行位置
    // 对窗口尺寸恒定不变（与其它播放器一致）。letterbox 时侧边条为 0，零行为变化。
    // 侧边条对 srt/vtt 同样施加（字幕本来就属于视频画面、不该排进黑边）：居中对齐
    // 下视觉中心不动，只是换行宽度收窄到画面宽——pillarbox 下这是行为变化，不是
    // 像素级不变，属于有意的口径修正。
    final double sideBar = _pillarboxSideInset();
    final double left = sideBar + (scaledMarginL ?? 0);
    final double right = sideBar + (scaledMarginR ?? 0);
    final double? layoutHeight = _lastLayoutHeight;
    final double scaledFont = MediaQuery.textScalerOf(
      context,
    ).scale(widget.fontSize);
    final double minSubtitleHeight =
        scaledFont * kVideoSubtitleLineHeight +
        kVideoSubtitleBoxPadding.vertical;
    double clampVerticalInset(double inset) {
      if (layoutHeight == null || layoutHeight <= 0) return inset;
      final double maxInset = math.max(0.0, layoutHeight - minSubtitleHeight);
      return math.min(inset, maxInset);
    }

    return switch (v) {
      SubtitleVAlign.bottom => EdgeInsets.only(
        left: left,
        right: right,
        bottom: clampVerticalInset(
          controlsVisible
              ? math.max(bottomBase, widget.controlsBottomReserve)
              : bottomBase,
        ),
      ),
      // 顶部锚点：有 ASS MarginV 时用缩放 MarginV 作顶部偏移（标题 / 多行歌词各就其位），
      // 否则回退用户基线 bottomPadding（历史行为，像素级不变）。BUG-1069：控制条可见时对
      // 顶栏（标题栏 + 右上角菜单）避让——顶部 padding 取 `max(用户顶距, controlsTopReserve)`
      // （与底部锚点对称、同为取下限非加法：基线更高时不下移、不凭空多推一段）→ 顶部字幕
      // 整体落到顶栏下方，UI 赢重叠；控制条隐藏时落回用户基线（历史外观）。
      SubtitleVAlign.top => EdgeInsets.only(
        left: left,
        right: right,
        top: clampVerticalInset(() {
          final double topBase = scaledMarginV ?? userBase;
          return controlsVisible
              ? math.max(topBase, widget.controlsTopReserve)
              : topBase;
        }()),
      ),
      SubtitleVAlign.middle => EdgeInsets.only(left: left, right: right),
    };
  }

  /// 给字幕盒套底部 padding。无 [VideoSubtitleOverlay.controlsVisible]（测试 / 有声书 /
  /// 无控制条场景）走静态 [Padding]，与历史像素级一致（controlsVisible=false → 贴
  /// bottomPadding 基线）。有控制条可见性时改 [ValueListenableBuilder] 监听 +
  /// [AnimatedPadding]：控制条出现 → 底部 padding 取 `max(bottomPadding, reserve)`（字幕
  /// 底缘骑到控制条顶、躲开进度条）、隐藏 → 落回 bottomPadding 基线（TODO-129/161，几何
  /// 见 [_paddingFor]）。取下限而非加法，故基线 < 控制条高时不会把字幕顶飞、手选高位也
  /// 不被改写（同一字段无特例分支）。
  Widget _anchoredPadded(
    SubtitleAnchor? anchor,
    Widget child,
    double? scaledMarginV,
    double? scaledMarginL,
    double? scaledMarginR, {
    required bool isSecondary,
    double? rawMarginV,
  }) {
    final ValueListenable<bool>? visible = widget.controlsVisible;
    if (visible == null) {
      return Padding(
        padding: _paddingFor(
          anchor,
          false,
          scaledMarginV,
          scaledMarginL,
          scaledMarginR,
          isSecondary: isSecondary,
          rawMarginV: rawMarginV,
        ),
        child: child,
      );
    }
    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (BuildContext _, bool controlsVisible, Widget? padded) {
        return AnimatedPadding(
          // 与 media_kit 控制条淡入淡出同量级（~200ms），字幕上顶/落回跟随控制条显隐。
          duration: fushiMotionDuration(context, Durations.short4),
          curve: Curves.easeOut,
          padding: _paddingFor(
            anchor,
            controlsVisible,
            scaledMarginV,
            scaledMarginL,
            scaledMarginR,
            isSecondary: isSecondary,
            rawMarginV: rawMarginV,
          ),
          child: padded,
        );
      },
      child: child,
    );
  }

  /// `\pos` / `\move` / 帧锚 `\clip` 绝对定位盒：把字幕盒的 `\an` 锚点精确落到
  /// [posScreen]，**不参与控制条避让**。
  ///
  /// 定位字幕（招牌 / 特效 / OP 逐字歌词）是作者按画面内容摆的，位置本身就是语义——
  /// mpv/libass 也从不因 OSC 显隐挪动它们。BUG-1332 曾让 `\pos` 盒与锚点分支共用
  /// 「盒底探进控制条带就上抬」的避让契约，代价是招牌随控制条显隐上下跳、还会把
  /// 落在鼠标停放点的招牌盒再挪一次而自激唤起控制条；2026-09-14 所有者拍板：
  /// 非标（定位）字幕不随控制条移动，避让只留给锚点对白（[_anchoredPadded] →
  /// [_paddingFor]，那是没有作者坐标、只有「贴底 / 贴顶」语义的行）。
  ///
  /// 水平方向同样**不做任何钳制**：`\pos` 的 x 是作者语义，横向出屏另有根因（`\fn@…`
  /// 竖排字体前缀未支持），钳到屏内只会把那个 bug 盖住。
  Widget _absolutePositioned(
    Offset posScreen,
    SubtitleAnchor anchor,
    Widget content,
  ) {
    return CustomSingleChildLayout(
      delegate: _AbsoluteCueLayoutDelegate(
        pos: posScreen,
        anchorFx: _hFrac(anchor.horizontal),
        anchorFy: _vFrac(anchor.vertical),
      ),
      // 定位盒是碰撞的**障碍物**：自己逐像素落在作者位，副字幕锚点组让开它
      // （[_CueCollisionStack]）。
      child: _CueCollisionProbe(
        role: _CueCollisionRole.positioned,
        direction: _CueYieldDirection.none,
        cues: const <AudioCue>[],
        child: content,
      ),
    );
  }

  /// 求 [entry] 对应字素簇的全局屏幕矩形：普通塑形段经所属 [RenderParagraph] 的
  /// `getBoxesForSelection` 反查真实字形盒，独立竖排预旋转字形取自身 [RenderBox]。
  /// 未挂载 / 未布局时退化成 [Rect.zero]。
  static Rect _globalRectOfEntry(_SubtitleCharEntry entry) {
    final BuildContext? ctx = entry.context;
    if (ctx == null) return Rect.zero;
    final RenderObject? ro = ctx.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return Rect.zero;
    final int? start = entry.utf16Start;
    final int? end = entry.utf16End;
    if (start != null && end != null) {
      final RenderParagraph? rp = findDescendantRenderParagraph(ro);
      if (rp == null) return Rect.zero;
      return paragraphRangeGlobalRect(rp, start, end);
    }
    return MatrixUtils.transformRect(
      ro.getTransformTo(null),
      Offset.zero & ro.size,
    );
  }
}

/// 底部锚点 cue 的**渲染基线**（距底边的距离）。分组键与 padding 的**唯一真相源**。
///
/// BUG-1335 根因：这两处本该同源，实际用了不同的量——
/// - 分组键（`_positionKey`）用 **原始 MarginV**（PlayRes 像素）比用户基线，判断是否折进
///   「基线桶」；
/// - 渲染 padding（`_paddingFor`）却用 **缩放后 MarginV**（显示像素）取 `max(基线, ·)`。
///
/// 于是在高分屏上二者会脱节。用户片源（`PlayResY 720`）在 4K（×3）下：
///
/// | 样式 | MarginV | 分组键 | 旧 padding |
/// |---|---|---|---|
/// | `Text_JP`（对白） | 30 | 30 ≤ 75 → 基线桶 | `max(75, 90)` = **90** |
/// | `OP_JP`（歌词） | 10 | 10 ≤ 75 → 基线桶 | `max(75, 30)` = **75** |
///
/// 两者被判进**同一组**却有不同 padding，而组的 padding 取自「组代表」（`cues.first`）
/// ——代表随活动集切换，padding 就在 75 ↔ 90 之间跳，[AnimatedPadding] 忠实地把这 15px
/// 差值动画播出来：用户报的「字幕渲染出来动一下才正常，只有特定的话会这样」。
/// 1080p 下 `Text_JP` 缩放后 45 会被基线夹回 75、与 `OP_JP` 相同，故只有高分屏触发。
///
/// 为什么 libass/mpv 不跳：它**每条事件各自独立定位**，没有「组」也没有「组代表」这个
/// 共享量。分组是 Fushi 为消除同位叠印引入的，代价就是引入了这个共享量——那么它就必须
/// 由**分组键唯一决定**，不能由「谁碰巧当代表」决定。
///
/// 本函数即该不变量的载体：**同分组键 → 同基线**。既然判据宣称「原始 MarginV ≤ 用户基线
/// 的都折进基线桶」，桶内就一律用用户基线；只有真正超出基线的高位标题（如 MarginV=400）
/// 才按自己的缩放值抬升（TODO-1341 不回归）。
@visibleForTesting
double resolveBottomBaseline({
  required double userBase,
  required double? rawMarginV,
  required double? scaledMarginV,
}) {
  if (isBaselineBucketMarginV(userBase: userBase, rawMarginV: rawMarginV)) {
    return userBase;
  }
  return scaledMarginV == null ? userBase : math.max(userBase, scaledMarginV);
}

/// 该 MarginV 是否落在**基线桶**（渲染基线 == 用户基线）。分组键与 [resolveBottomBaseline]
/// 共用的判据本体（BUG-1335 的「同源」落点）。
///
/// 判据**只看原始 MarginV**（PlayRes 像素、显示无关），不看缩放值——这既是 BUG-709 的要求
/// （组身份不得随显示尺寸漂移，否则大屏上第二语言对白会脱离基线桶、与第一语言各自定位落在
/// 相邻高度而相交），也让分组键在拿不到缩放值时仍能问出同一个答案。
///
/// 曾经的错误写法是让分组键调 `resolveBottomBaseline(scaledMarginV: null)` 再比 `userBase`：
/// 缺缩放值时该函数回退 `userBase`，于是 `MarginV=400` 的高位标题被误判成「在基线桶」，
/// 与贴底对白折叠（既有守卫 TODO-1341 当场变红）。判据必须独立于缩放值，故单独成函数。
@visibleForTesting
bool isBaselineBucketMarginV({
  required double userBase,
  required double? rawMarginV,
}) => rawMarginV == null || rawMarginV <= 0 || rawMarginV <= userBase;

/// 拖拽调整落点解析（TODO-2838，纯函数）：给定字幕盒当前顶缘（overlay 局部坐标）、盒高
/// 与 overlay 高度，返回锚定边 + 距锚定边的 padding。
///
/// 盒**中心**落在上半屏 = 顶锚 + 离顶距离（盒顶到顶边），下半屏 = 底锚 + 离底距离
/// （盒底到底边）——锚定自动跟随落点，消除「先选锚再拖」的两步特例。两分支在屏幕中线
/// 处数值连续（盒中心恰在中线时顶距 == 底距），拖过中线不跳变。padding 夹进
/// [0, [kVideoSubtitleMaxPadding]]，与滑条 / 持久化同一上限；controls reserve 避让在
/// 渲染侧照旧对结果取下限（[_paddingFor]），本函数不参与。
@visibleForTesting
({SubtitleLayerVAnchor anchor, double padding}) resolveDragAdjustDrop({
  required double boxTop,
  required double boxHeight,
  required double containerHeight,
}) {
  final double center = boxTop + boxHeight / 2;
  final bool top = center < containerHeight / 2;
  final double raw = top ? boxTop : containerHeight - (boxTop + boxHeight);
  return (
    anchor: top ? SubtitleLayerVAnchor.top : SubtitleLayerVAnchor.bottom,
    padding: raw.clamp(0.0, kVideoSubtitleMaxPadding).toDouble(),
  );
}

/// ASS/GDI 字体名是否声明了**竖排书写**（`@` 前缀约定，BUG-1331）。
///
/// `@` 只是「字形已预旋转 90°」的标记，不属于家族名——故 [_resolveAssFontFamily] 按家族名
/// 解析时剥掉它是对的，本判据负责把被剥掉的那半语义接住（见 `_applyVerticalGlyphRotation`）。
@visibleForTesting
bool isAssVerticalFontName(String? name) =>
    name != null && name.startsWith('@');

/// `\pos` / `\move` 绝对定位盒的最终左上角（容器局部坐标）。纯函数，几何真相源。
///
/// [pos] 是 `\pos` 映射到容器的锚点；[anchorFx]/[anchorFy] 是 `\an` 锚点在盒内的比例
/// （左/上=0、中=0.5、右/下=1），故左上角 = `pos - (anchorFx*w, anchorFy*h)`——逐像素
/// 等于作者位，控制条显隐不参与（见 [_VideoSubtitleOverlayState._absolutePositioned]）。
@visibleForTesting
Offset resolveAbsoluteCueOffset({
  required Offset pos,
  required Size child,
  required double anchorFx,
  required double anchorFy,
}) {
  return Offset(
    pos.dx - anchorFx * child.width,
    pos.dy - anchorFy * child.height,
  );
}

/// [resolveAbsoluteCueOffset] 的布局壳：`\an` 对齐要用**子盒真实尺寸**换算左上角，故
/// 不能用 [Positioned] + [FractionalTranslation]（两者都在布局前定位）。
class _AbsoluteCueLayoutDelegate extends SingleChildLayoutDelegate {
  const _AbsoluteCueLayoutDelegate({
    required this.pos,
    required this.anchorFx,
    required this.anchorFy,
  });

  final Offset pos;
  final double anchorFx;
  final double anchorFy;

  // 字幕盒按内容自然尺寸排版（与旧 Positioned(child:) 的无界宽同义）：不被层尺寸拉伸。
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      const BoxConstraints();

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      resolveAbsoluteCueOffset(
        pos: pos,
        child: childSize,
        anchorFx: anchorFx,
        anchorFy: anchorFy,
      );

  @override
  bool shouldRelayout(_AbsoluteCueLayoutDelegate old) =>
      pos != old.pos || anchorFx != old.anchorFx || anchorFy != old.anchorFy;
}

/// 字幕盒在碰撞布局里的身份（[_CueCollisionStack]）。
enum _CueCollisionRole {
  /// `\pos` / `\move` / 帧锚 `\clip` 定位盒：逐像素落在作者位，是障碍物，自己不让。
  positioned,

  /// 主字幕锚点组：与 libass 同构、不让任何东西，但它占的位置副字幕要让开。
  mainAnchored,

  /// 副字幕锚点组（含被强制置顶 / 置底的）：让开定位盒与主字幕。
  secondaryAnchored,
}

/// 锚点组让位的方向：顶锚往下让、底锚往上让，中锚没有「远离锚边」的方向，不让。
enum _CueYieldDirection { down, up, none }

/// 副字幕锚点组的**让位**解析（纯函数，几何真相源）。
///
/// 根因（用户报：英文作副字幕时顶部字幕互相压字）：副字幕的对白行（字幕组样式常是
/// `\an2` / `\an3` 底部）被「副字幕对侧置顶」规则拽到顶部，而同一轨的罗马音 / 招牌是
/// `\pos` 定位行、留在作者位——两者被硬叠在一起；控制条一出现，强制置顶的那行又按
/// 顶栏避让单独下移，于是「一个动一个不动」。强制锚定是 Fushi 自己加的排版（libass
/// 里副字幕根本不存在），它就必须为自己挪动的行负责：摆放时让开已在屏的盒子。
///
/// [box] 是未让位时的字幕盒（容器坐标）；[obstacles] 是要让开的盒；[down] 为真往下让
/// （顶锚），否则往上让（底锚）。让位线只由障碍物决定：往下让时盒顶 = max(原盒顶,
/// 让位线)，往上让时盒底 = min(原盒底, 让位线)——控制条避让抬高原盒顶时两者取下限而非
/// 叠加，不会把字幕多推一段。
///
/// 让位最多让到 [limit]（往下让：盒顶不越过它；往上让：盒底不越过它，调用方传画面
/// 中线）：要越线才躲得开的障碍物（全屏底板、占半屏的招牌）不躲，照常重叠——越过中线
/// 就跑到对侧字幕的地盘了。
///
/// [stickyEdge] 是本组上一帧的让位线：同一批 cue 在屏期间让位线只增不减（往上让时只减
/// 不增），障碍物先走一步也不会让字幕弹回去——libass「事件在屏期间位置不变」的同义。
/// 返回本帧位移与新的让位线（null = 没让）。
@visibleForTesting
({double dy, double? edge}) resolveCueYieldOffset({
  required Rect box,
  required List<Rect> obstacles,
  required bool down,
  required double limit,
  double? stickyEdge,
}) {
  double? edge = stickyEdge;
  bool hits(Rect o, Rect r) =>
      !o.isEmpty &&
      o.left < r.right &&
      o.right > r.left &&
      o.top < r.bottom &&
      o.bottom > r.top;
  Rect placed() {
    if (down) {
      final double top = edge == null ? box.top : math.max(box.top, edge);
      return Rect.fromLTWH(box.left, top, box.width, box.height);
    }
    final double bottom = edge == null
        ? box.bottom
        : math.min(box.bottom, edge);
    return Rect.fromLTWH(box.left, bottom - box.height, box.width, box.height);
  }

  // 每轮至少越过一个障碍物，轮数上限 = 障碍物数（链式相邻的障碍物逐个越过）。
  for (int round = 0; round <= obstacles.length; round++) {
    final Rect r = placed();
    bool moved = false;
    for (final Rect o in obstacles) {
      if (!hits(o, r)) continue;
      if (down) {
        if (o.bottom > limit) continue;
        if (edge == null || o.bottom > edge) {
          edge = o.bottom;
          moved = true;
        }
      } else {
        if (o.top < limit) continue;
        if (edge == null || o.top < edge) {
          edge = o.top;
          moved = true;
        }
      }
    }
    if (!moved) break;
  }
  final Rect r = placed();
  return (dy: down ? r.top - box.top : r.bottom - box.bottom, edge: edge);
}

/// 字幕层的碰撞布局容器：两层（主 / 副）的各位置组都是填满 overlay 的子节点，按
/// 子节点顺序绘制（= 原先的 z 序）。布局完后读各组里的 [_CueCollisionProbe]，把
/// 副字幕锚点组整组平移去让开定位盒与主字幕（规则见 [resolveCueYieldOffset]）。
///
/// 主字幕与定位盒的位置一律不动（libass 同构，历史几何不变）；只有副字幕锚点组会
/// 被平移。平移写在子节点的 parentData 偏移里，绘制与命中测试（查词点字）同一几何。
class _CueCollisionStack extends MultiChildRenderObjectWidget {
  const _CueCollisionStack({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCueCollisionStack();
}

class _CueStackParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderCueCollisionStack extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _CueStackParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _CueStackParentData> {
  /// 挂在本容器子树里的探针（探针 attach / detach 时自行登记 / 注销）。
  final Set<_RenderCueCollisionProbe> _probes = <_RenderCueCollisionProbe>{};

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _CueStackParentData) {
      child.parentData = _CueStackParentData();
    }
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    size = constraints.biggest;
    // 松约束 + parentUsesSize：子节点不成为重布局边界，组内任何几何变化（\move 逐帧、
    // 控制条避让动画、换句）都会冒泡到这里重算让位。
    final BoxConstraints inner = BoxConstraints.loose(size);
    RenderBox? child = firstChild;
    while (child != null) {
      final _CueStackParentData pd = child.parentData! as _CueStackParentData;
      pd.offset = Offset.zero;
      child.layout(inner, parentUsesSize: true);
      child = pd.nextSibling;
    }
    _resolveCollisions();
  }

  void _resolveCollisions() {
    final List<Rect> fixed = <Rect>[];
    final List<_RenderCueCollisionProbe> yielding =
        <_RenderCueCollisionProbe>[];
    for (final _RenderCueCollisionProbe probe in _probes) {
      if (probe.laidOutSize == null) continue;
      switch (probe.role) {
        case _CueCollisionRole.positioned:
        case _CueCollisionRole.mainAnchored:
          fixed.add(_rectOf(probe));
        case _CueCollisionRole.secondaryAnchored:
          if (probe.direction != _CueYieldDirection.none) yielding.add(probe);
      }
    }
    for (final _RenderCueCollisionProbe probe in yielding) {
      final RenderBox? child = _directChildOf(probe);
      if (child == null) continue;
      final bool down = probe.direction == _CueYieldDirection.down;
      final ({double dy, double? edge}) r = resolveCueYieldOffset(
        box: _rectOf(probe),
        obstacles: fixed,
        down: down,
        limit: size.height / 2,
        stickyEdge: probe.stickyEdge,
      );
      probe.stickyEdge = r.edge;
      (child.parentData! as _CueStackParentData).offset = Offset(0, r.dy);
    }
  }

  // 探针不是本容器的直接子节点，按框架约定不能读它的 size：用它布局时自己记下的尺寸。
  Rect _rectOf(_RenderCueCollisionProbe probe) => MatrixUtils.transformRect(
    probe.getTransformTo(this),
    Offset.zero & probe.laidOutSize!,
  );

  RenderBox? _directChildOf(RenderObject node) {
    RenderObject? cur = node;
    while (cur != null && cur.parent != this) {
      cur = cur.parent;
    }
    return cur is RenderBox ? cur : null;
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// 给 [_CueCollisionStack] 标出一个字幕盒（不改布局 / 绘制）：[role] 决定它是障碍物还是
/// 要让位的副字幕锚点组，[cues] 是该组当前的 cue（换了一批 = 新事件，让位线重置）。
class _CueCollisionProbe extends SingleChildRenderObjectWidget {
  const _CueCollisionProbe({
    required this.role,
    required this.direction,
    required this.cues,
    required super.child,
  });

  final _CueCollisionRole role;
  final _CueYieldDirection direction;
  final List<AudioCue> cues;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCueCollisionProbe(role: role, direction: direction, cues: cues);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderCueCollisionProbe renderObject,
  ) {
    renderObject.update(role: role, direction: direction, cues: cues);
  }
}

class _RenderCueCollisionProbe extends RenderProxyBox {
  _RenderCueCollisionProbe({
    required _CueCollisionRole role,
    required _CueYieldDirection direction,
    required List<AudioCue> cues,
  }) : _role = role,
       _direction = direction,
       _cues = cues;

  _CueCollisionRole _role;
  _CueYieldDirection _direction;
  List<AudioCue> _cues;
  _RenderCueCollisionStack? _stack;

  /// 本组上一帧的让位线（[resolveCueYieldOffset]）；换了一批 cue 即清空。
  double? stickyEdge;

  /// 最近一次布局的尺寸，给祖先 [_RenderCueCollisionStack] 读（它不是父节点，不能读
  /// [size]）。每次布局都经过这里，所以与 [size] 同步。
  Size? laidOutSize;

  @override
  void performLayout() {
    super.performLayout();
    laidOutSize = size;
  }

  _CueCollisionRole get role => _role;
  _CueYieldDirection get direction => _direction;

  void update({
    required _CueCollisionRole role,
    required _CueYieldDirection direction,
    required List<AudioCue> cues,
  }) {
    final bool sameCues =
        cues.length == _cues.length &&
        Iterable<int>.generate(
          cues.length,
        ).every((int i) => identical(cues[i], _cues[i]));
    if (!sameCues) stickyEdge = null;
    final bool changed = role != _role || direction != _direction || !sameCues;
    _role = role;
    _direction = direction;
    _cues = cues;
    if (changed) _stack?.markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    RenderObject? p = parent;
    while (p != null && p is! _RenderCueCollisionStack) {
      p = p.parent;
    }
    _stack = p as _RenderCueCollisionStack?;
    _stack?._probes.add(this);
  }

  @override
  void detach() {
    _stack?._probes.remove(this);
    _stack = null;
    super.detach();
  }
}

/// ASS `\clip`/`\iclip` 的 [CustomClipper]：把 [SubtitleClip] 的归一化分数路径映射到
/// fit:contain 视频内容矩形（居中 + 黑边偏移，与 `\pos` 定位同一几何），构建 [Path]。
/// `\iclip` 用全区减路径（挖孔）。视频分辨率未知回退整容器为映射基准（历史近似）。
/// 字形绘制遍（[_VideoSubtitleOverlayState._buildCueBox]）：尊重 .ass 时整行先画描边遍
/// 再画填充遍；默认外观单遍合成。
enum _GlyphPass { composite, strokeOnly, fillOnly }

/// ASS `\fax`/`\fay` 切变矩阵（VSFilter：x' = x + fax·y，y' = y + fay·x）。纯函数可单测。
@visibleForTesting
Matrix4 assShearMatrix(double fax, double fay) {
  final Matrix4 m = Matrix4.identity();
  m.setEntry(0, 1, fax);
  m.setEntry(1, 0, fay);
  return m;
}

/// 这条 cue 是否**显式定位**（BUG-4352）：带 `\pos`，或在尊重 ASS 样式时带 `\move`。
///
/// 与 libass `explicit` 同义：显式定位事件不参与碰撞避让，同一位置上的多条事件原地叠画，
/// 不竖排堆叠。overlay 据此让它们各自成组（见 `_groupMainCuesByPosition`）。
/// 纯字幕模式（[respectAssStyle] 关）不分组，`\move` 也不参与定位，故只认 `\pos`
/// ——与分组键里 `\move` 的判据同一个开关。
@visibleForTesting
bool isExplicitlyPositionedCue(
  SubtitleMarkup? markup, {
  required bool respectAssStyle,
}) {
  if (markup == null) return false;
  if (markup.posFraction != null) return true;
  return respectAssStyle && markup.move != null;
}

/// 分组绘制 z 序（libass）：ASS `Layer` 升序、同层按事件序（[AudioCue.sentenceIndex]，
/// 解析器按起始时间稳定排序后的文件序）——Stack 后者盖前者。稳定排序（同键保持输入
/// 顺序），分组键不变故 element 复用不受影响。纯函数可单测。
@visibleForTesting
List<(String, List<AudioCue>)> sortCueGroupsForPaint(
  List<(String, List<AudioCue>)> groups,
) {
  if (groups.length < 2) return groups;
  int layerOf((String, List<AudioCue>) g) => g.$2.first.markup?.layer ?? 0;
  int orderOf((String, List<AudioCue>) g) {
    int best = -1;
    for (final AudioCue c in g.$2) {
      if (best < 0 || c.sentenceIndex < best) best = c.sentenceIndex;
    }
    return best;
  }

  final List<int> idx = List<int>.generate(groups.length, (int i) => i)
    ..sort((int a, int b) {
      final int byLayer = layerOf(groups[a]).compareTo(layerOf(groups[b]));
      if (byLayer != 0) return byLayer;
      final int byOrder = orderOf(groups[a]).compareTo(orderOf(groups[b]));
      return byOrder != 0 ? byOrder : a.compareTo(b);
    });
  return <(String, List<AudioCue>)>[for (final int i in idx) groups[i]];
}

/// 纯字幕模式（respectAssStyle 关，BUG-915）把整层 cue 折进**一个**锚定堆叠组、位置
/// 语义归零后，组内行序按**作者排版的竖直次序**排（BUG-3608）：返回「锚点侧在前」的
/// 顺序（与 `_syncGroupSlots` 的槽位次序同构）——[anchorBottom] 时最靠下的在前（slot0
/// 贴底），否则最靠上的在前（slot0 贴顶）。
///
/// 病根：旧实现直接按活动集发现顺序（文件序）入槽，底部锚组 slot0 贴底，于是先写的行
/// 恒在下面。作者用 `\pos` 把同时间戳的两行**显式**排成上下（文件序第一行 y=900 在上、
/// 第二行 y=1020 在下）时，纯字幕模式把它们上下颠倒；asbplayer 剥掉位置后按文件序自上
/// 而下排，恰好与这类字幕的作者次序一致，所以「asb 正常、Fushi 反了」。
///
/// 竖直位置相同（典型：无 \pos 的同锚点同 MarginV 对白）保持发现顺序（稳定排序），即
/// 沿用 libass 碰撞语义「先出的贴锚点、后出的往外推」，既有纯 SRT / 普通 ASS 行为不变。
@visibleForTesting
List<AudioCue> orderPlainCuesByAuthoredPosition(
  List<AudioCue> cues, {
  required bool anchorBottom,
}) {
  if (cues.length < 2) return cues;
  final List<double> ys = <double>[
    for (final AudioCue c in cues) subtitleAuthoredVerticalFraction(c.markup),
  ];
  final List<int> idx = List<int>.generate(cues.length, (int i) => i)
    ..sort((int a, int b) {
      final int byY = anchorBottom
          ? ys[b].compareTo(ys[a])
          : ys[a].compareTo(ys[b]);
      return byY != 0 ? byY : a.compareTo(b);
    });
  return <AudioCue>[for (final int i in idx) cues[i]];
}

/// ASS `\p` 矢量绘图画笔：路径坐标（归一化分数）减去包围盒左上角后乘 [scaleX]/[scaleY]
/// 落到本盒局部像素。绘制顺序与文字字形一致：阴影（路径平移拷贝）< 描边（居中
/// stroke，宽已含 ×2）< 填充；`\bord>0` 时辉光只糊描边 / 阴影层、填充锐利，`\bord==0`
/// 才糊填充（libass `ass_bitmap.c` 语义，见 [_VideoSubtitleOverlayState._buildCueBox]）。
/// 每个 `m` 起一个子路径并隐式闭合；非零环绕（libass 光栅化规则）。
@visibleForTesting
class AssDrawingPainter extends CustomPainter {
  const AssDrawingPainter({
    required this.shape,
    required this.scaleX,
    required this.scaleY,
    required this.fill,
    required this.strokeColor,
    required this.strokeWidth,
    this.shadow,
    this.blurSigma = 0,
  });

  final SubtitleDrawing shape;
  final double scaleX;
  final double scaleY;
  final Color fill;
  final Color strokeColor;
  final double strokeWidth;
  final Shadow? shadow;
  final double blurSigma;

  /// 路径坐标 = 盒原点 + **原始**绘图坐标 × 缩放，**不**减包围盒最小角（反馈
  /// ZjYzWc8Wfz）。libass 实测（ffmpeg `subtitles` 滤镜）：包围盒只决定参与 `\an`
  /// 对齐的盒**尺寸**，绘图点相对盒左上角按原坐标落笔——
  /// `{\an7\pos(0,0)\p1}m 500 300 l 700 300 700 500 500 500` 画在 (500,300)–(700,500)，
  /// `{\an5\pos(960,700)\p1}` 的 100..300 方块画在 (960,700)–(1160,900)。字幕组招牌
  /// 遮罩几乎都是 `\an7\pos(0,0)` + 画面绝对坐标；此前减掉最小角，遮罩整体朝左上平移
  /// (minX, minY)，白底盖不住原文、错位成一条白条。路径可以越出盒子（盒子不裁剪）。
  Path buildPath() {
    double px(double fx) => fx * scaleX;
    double py(double fy) => (fy + shape.baselineOffsetFraction) * scaleY;
    final Path p = Path()..fillType = PathFillType.nonZero;
    bool open = false;
    for (final SubtitleClipSegment seg in shape.segments) {
      switch (seg.op) {
        case SubtitleClipOp.move:
          if (open) p.close();
          p.moveTo(px(seg.x1), py(seg.y1));
          open = true;
        case SubtitleClipOp.line:
          p.lineTo(px(seg.x1), py(seg.y1));
        case SubtitleClipOp.cubic:
          p.cubicTo(
            px(seg.x1),
            py(seg.y1),
            px(seg.x2),
            py(seg.y2),
            px(seg.x3),
            py(seg.y3),
          );
      }
    }
    if (open) p.close();
    return p;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final Path path = buildPath();
    final bool hasStroke = strokeWidth > 0;
    final ui.MaskFilter? glow = blurSigma > 0
        ? ui.MaskFilter.blur(ui.BlurStyle.normal, blurSigma)
        : null;
    final Shadow? sh = shadow;
    if (sh != null) {
      canvas.save();
      canvas.translate(sh.offset.dx, sh.offset.dy);
      final Paint shadowFill = Paint()
        ..color = sh.color
        ..maskFilter = glow;
      canvas.drawPath(path, shadowFill);
      if (hasStroke) {
        canvas.drawPath(
          path,
          Paint()
            ..color = sh.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeWidth
            ..strokeJoin = StrokeJoin.round
            ..maskFilter = glow,
        );
      }
      canvas.restore();
    }
    if (hasStroke) {
      canvas.drawPath(
        path,
        Paint()
          ..color = strokeColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = strokeWidth
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = glow,
      );
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = fill
        ..maskFilter = hasStroke ? null : glow,
    );
  }

  @override
  bool shouldRepaint(covariant AssDrawingPainter old) =>
      !identical(old.shape, shape) ||
      old.scaleX != scaleX ||
      old.scaleY != scaleY ||
      old.fill != fill ||
      old.strokeColor != strokeColor ||
      old.strokeWidth != strokeWidth ||
      old.shadow != shadow ||
      old.blurSigma != blurSigma;
}

class _AssClipClipper extends CustomClipper<Path> {
  _AssClipClipper({required this.clip, this.videoW, this.videoH});

  final SubtitleClip clip;
  final int? videoW;
  final int? videoH;

  @override
  Path getClip(Size size) {
    final Size content = (videoW != null && videoH != null)
        ? (fitVideoContentSize(videoW!, videoH!, size) ?? size)
        : size;
    final double ox = (size.width - content.width) / 2;
    final double oy = (size.height - content.height) / 2;
    double mx(double fx) => ox + fx * content.width;
    double my(double fy) => oy + fy * content.height;
    final Path p = Path();
    for (final SubtitleClipSegment seg in clip.segments) {
      switch (seg.op) {
        case SubtitleClipOp.move:
          p.moveTo(mx(seg.x1), my(seg.y1));
        case SubtitleClipOp.line:
          p.lineTo(mx(seg.x1), my(seg.y1));
        case SubtitleClipOp.cubic:
          p.cubicTo(
            mx(seg.x1),
            my(seg.y1),
            mx(seg.x2),
            my(seg.y2),
            mx(seg.x3),
            my(seg.y3),
          );
      }
    }
    p.close();
    if (!clip.inverse) return p;
    return Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      p,
    );
  }

  @override
  bool shouldReclip(covariant _AssClipClipper oldClipper) =>
      !identical(oldClipper.clip, clip) ||
      oldClipper.videoW != videoW ||
      oldClipper.videoH != videoH;
}

/// `_buildCueBox` 每帧预先解析好的单字素簇渲染属性（描边遍与填充遍共享同一份，
/// 避免两遍重复算样式并保证两遍布局严格同构）。
final class _ResolvedSubtitleGlyph {
  const _ResolvedSubtitleGlyph({
    required this.graphemeIndex,
    required this.char,
    required this.fillStyle,
    required this.strokeStyle,
    required this.fillTopStyle,
    required this.hasStroke,
    required this.strut,
    required this.blurSigma,
    required this.scaleX,
    required this.scaleY,
    required this.isVertical,
    required this.bleedX,
    required this.bleedY,
  });

  final int graphemeIndex;
  final String char;
  final TextStyle fillStyle;
  final TextStyle? strokeStyle;
  final TextStyle fillTopStyle;
  final bool hasStroke;
  final StrutStyle strut;
  final double blurSigma;
  final double scaleX;
  final double scaleY;
  final bool isVertical;
  final double bleedX;
  final double bleedY;

  /// 把系统字体缩放 [scaler] 折进字号与行盒字号（其余几何不变，与 `Text` 自己按
  /// textScaler 排版等价），供混合特殊段落在 [TextScaler.noScaling] 下排版。
  _ResolvedSubtitleGlyph textScaled(TextScaler scaler) {
    if (scaler == TextScaler.noScaling) return this;
    TextStyle scaled(TextStyle style) => style.fontSize == null
        ? style
        : style.copyWith(fontSize: scaler.scale(style.fontSize!));
    final TextStyle? stroke = strokeStyle;
    return _ResolvedSubtitleGlyph(
      graphemeIndex: graphemeIndex,
      char: char,
      fillStyle: scaled(fillStyle),
      strokeStyle: stroke == null ? null : scaled(stroke),
      fillTopStyle: scaled(fillTopStyle),
      hasStroke: hasStroke,
      strut: StrutStyle(
        fontFamily: strut.fontFamily,
        fontFamilyFallback: strut.fontFamilyFallback,
        fontSize: strut.fontSize == null ? null : scaler.scale(strut.fontSize!),
        height: strut.height,
        leadingDistribution: strut.leadingDistribution,
        leading: strut.leading,
        fontWeight: strut.fontWeight,
        fontStyle: strut.fontStyle,
        forceStrutHeight: strut.forceStrutHeight,
      ),
      blurSigma: blurSigma,
      scaleX: scaleX,
      scaleY: scaleY,
      isVertical: isVertical,
      bleedX: bleedX,
      bleedY: bleedY,
    );
  }
}

/// TODO-1312 / BUG-6504：一个已渲染字幕字符的登记项（[_VideoSubtitleOverlayState._charEntries]
/// 一条）。按严格逻辑字素序预登记，渲染时绑定所属 [RenderParagraph] 的 [BuildContext]
/// 与 UTF-16 区间 `[utf16Start, utf16End)`（或独立竖排字形的 [BuildContext]），按全局坐标
/// 反查命中能回到「哪条 cue + 该 cue 内第几个 grapheme」。
class _SubtitleCharEntry {
  _SubtitleCharEntry({
    required this.sentence,
    required this.graphemeIndex,
    required this.blurred,
    required this.isSecondary,
    required this.cue,
  });

  /// 该字符所属的整条 cue 文本（查词 / 制卡取整句用）。
  final String sentence;

  /// 该字符所属的那条 cue 本身（BUG-1592：制卡区间/句子音频的锚点）。
  final AudioCue cue;

  /// 该字符在其所属 cue 内的 grapheme 下标（从该位置起最长匹配取词）。
  final int graphemeIndex;

  /// 所属段落或独立竖排字形的 [BuildContext]（求其全局屏幕矩形做命中 / 弹窗定位）。
  BuildContext? context;

  /// 非 null 时表示该字素簇落在 [context] 对应 [RenderParagraph] 的 `[utf16Start, utf16End)`；
  /// null 时表示 [context] 自身的 [RenderBox] 即该字形盒（`@` 竖排预旋转字形）。
  int? utf16Start;
  int? utf16End;

  /// 该字符所在层是否模糊（听力沉浸主层模糊时为 true）——模糊字符不参与命中反查
  /// （与点击不查词一致），命中扫描时按 [Rect.zero] 跳过。
  final bool blurred;

  /// 是否属于副字幕层。选词光标进入锚点优先选主字幕层（副字幕是翻译参考）。
  final bool isSecondary;

  void attachParagraph(BuildContext paragraphContext, int start, int end) {
    context = paragraphContext;
    utf16Start = start;
    utf16End = end;
  }

  void attachBox(BuildContext boxContext) {
    context = boxContext;
    utf16Start = null;
    utf16End = null;
  }
}

/// [_VideoSubtitleOverlayState._groupSlots] 的一格（TODO-1372/BUG-698）：槽主 cue + 是否
/// 仍在活动集。离场（[alive] 为 false）且远端仍有在屏 cue 时，本格以隐形占位渲染（保高度
/// 撑住槽位不塌）。
class _GroupSlot {
  _GroupSlot(this.cue);

  /// 槽主（可能已离场——那时本格作隐形占位保持高度）。新 cue 补空槽时顶替。
  AudioCue cue;

  /// 槽主是否仍在活动集。false = 隐形占位。
  bool alive = true;
}
