import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:fluttertoast/fluttertoast.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_card.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_stack.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/notice_dwell.dart';
import 'package:fushi/src/utils/misc/notice_placement.dart';
import 'package:fushi/src/utils/misc/toast_severity.dart';

export 'package:fluttertoast/fluttertoast.dart' show Toast, ToastGravity;
// 语义与调色板住在 toast_severity.dart（视频页 OSD 也用，见该文件头注释），
// 这里再导出一次，让既有 `import fushi_toast.dart` 的调用点无需改 import。
export 'package:fushi/src/utils/misc/toast_severity.dart';
export 'package:fushi/src/utils/misc/notice_dwell.dart';
export 'package:fushi/src/utils/components/fushi_mine_notice_card.dart'
    show MineNoticeAction, kMineNoticeActionVisibleFor;

/// Global navigator key used by the toast overlay.
/// Must be assigned to the MaterialApp's navigatorKey.
GlobalKey<NavigatorState>? _toastNavigatorKey;

/// 全局短时通知。有 navigator overlay 时（主 app 桌面与移动、Android 查词弹窗进程）自绘
/// [_FushiToastView]；没装 [navigatorKey] 的入口降级为原生 Fluttertoast——Android 12+
/// 的系统文字 toast 最多两行，长句会被截断（BUG-4287），所以有界面的入口都该装 key。
abstract final class FushiToast {
  /// Assign the app's navigator key so toasts can find the overlay.
  static set navigatorKey(GlobalKey<NavigatorState> key) =>
      _toastNavigatorKey = key;

  /// 制卡结果通知的用户开关（[mineToastShown] 的接线点）。各 entry point 在拿到
  /// `AppModel` 后装上读偏好的闭包（`AppModel.mineNoticeFilter`）；没装时一律弹
  /// （存量行为）。闭包每次现读偏好，设置页改完立即生效。
  ///
  /// 真值住在 [MineNotices.filter]——toast 之外还有弹窗就地提示与视频 OSD 两个出口，
  /// 三处问同一个裁决点；这里只是转发，保留 entry point 的既有接线写法。
  static bool Function(MineToastStatus status) get mineNoticeFilter =>
      MineNotices.filter;

  static set mineNoticeFilter(bool Function(MineToastStatus status) filter) =>
      MineNotices.filter = filter;

  /// [severity] 决定前置图标与图标的语义色（见 [ToastSeverity]）；底色恒为主题的
  /// 浮条色，不再整块铺饱和色。显式传 [backgroundColor] / [textColor] 仍然优先
  /// ——少数调用点（如 tag chip 透传自身颜色）不是语义着色。
  ///
  /// **制卡结果（成功 / 重复 / 制卡中 / 待发 / 失败）不许走这里**，一律
  /// [showMine]——这里不过「制卡提示」开关（守卫
  /// `test/anki/mine_notice_single_exit_guard_test.dart`）。
  static void show({
    required String msg,
    Toast toastLength = Toast.LENGTH_SHORT,
    ToastGravity gravity = ToastGravity.BOTTOM,
    Color? backgroundColor,
    Color? textColor,
    ToastSeverity severity = ToastSeverity.neutral,
  }) {
    // 前台宿主（视频页）接管时落它的 OSD（BUG-931）；调用点自带的配色随提示一起交过去。
    final MineNoticeHost? host = MineNoticeHost.foreground;
    if (host != null) {
      host.show(
        HostedNotice(
          message: msg,
          severity: severity,
          backgroundColor: backgroundColor,
          textColor: textColor,
        ),
      );
      return;
    }
    final ({Color background, Color foreground, IconData icon})? palette =
        toastSeverityPalette(severity);
    final int durationMs =
        (toastLength == Toast.LENGTH_LONG
                ? FushiNoticeDwell.long
                : FushiNoticeDwell.short)
            .inMilliseconds;
    final OverlayState? overlay = _toastNavigatorKey?.currentState?.overlay;
    if (overlay == null) {
      // 原生 toast 只做无 overlay 时的兜底：它不跟主题、画不了图标，只能用固定
      // 语义色板整块着色（此时颜色是唯一的语义通道）。
      if (Platform.isAndroid || Platform.isIOS) {
        Fluttertoast.showToast(
          msg: msg,
          toastLength: toastLength,
          gravity: gravity,
          backgroundColor: backgroundColor ?? palette?.background,
          textColor: textColor ?? palette?.foreground,
        );
      }
      return;
    }
    // 调用点自带颜色就照它的颜色画、不配语义图标；否则底色交给主题，语义只
    // 落在前置图标上。
    final bool customColors = backgroundColor != null || textColor != null;
    _insertToastEntry(
      overlay: overlay,
      durationMs: durationMs,
      builder: (BuildContext context) => _FushiToastView(
        msg: msg,
        icon: customColors ? null : palette?.icon,
        severity: customColors ? ToastSeverity.neutral : severity,
        backgroundColor: backgroundColor,
        textColor: textColor,
      ),
    );
  }

  /// 制卡结果通知（TODO-1325 #6；用户 2026-11-22 重设计）。有 navigator overlay
  /// （主 app，桌面与移动）时进 [FushiMineNoticeStack]：处理中的卡被结果原地替换，
  /// 连续几张结果叠起来、不互相顶掉；无 overlay 的独立弹窗 Activity 降级为原生着色
  /// toast（无图标但仍着色，绝不静默）。
  ///
  /// 先过 [mineNoticeFilter]：用户在「制卡提示」里关掉的那类结果直接不弹。所有制卡
  /// 结果 toast 都从这里出，所以开关只需在这一处生效。
  ///
  /// [term] / [reading]：这次制卡的词，卡片第一行（调用点拿不到就不传，第一行改放
  /// 状态标题）。[detail]：第二行标题后的短说明（牌组名 / 原因，见
  /// `describeMineOutcome().detail`），不传就用 [msg]。
  ///
  /// [action]（撤销 / 重试 / 仍要添加 / 查看队列）只在自绘 overlay 上画：点下立即
  /// 收起这张再执行。无 overlay 的降级原生 toast 点不了，按钮不出——调用方据此不能
  /// 把动作当成必达。
  static void showMine({
    required String msg,
    required MineToastStatus status,
    MineNoticeAction? action,
    String? term,
    String? reading,
    String? detail,
  }) {
    if (!mineNoticeFilter(status)) return;
    final MineNotice notice = MineNotice(
      status: status,
      message: msg,
      term: term,
      reading: reading,
      detail: detail,
      action: action,
    );
    // 前台宿主（视频页）接管时进它的制卡结果队列（左上角 OSD，BUG-931）。
    final MineNoticeHost? host = MineNoticeHost.foreground;
    if (host != null) {
      host.showMine(notice);
      return;
    }
    final overlay = _toastNavigatorKey?.currentState?.overlay;
    if (overlay != null) {
      _showMineOverlay(overlay: overlay, notice: notice);
      return;
    }
    // pending 是过渡态（只有能被结果原地替换时才有意义）。无 overlay 的降级路径
    // 用的是会排队的原生 toast，若也弹 pending 会把「制卡中…」卡在结果之前，故跳过。
    if (status == MineToastStatus.pending) return;
    final palette = mineToastPalette(status);
    show(
      msg: term == null || term.isEmpty ? msg : '$term · $msg',
      backgroundColor: palette.background,
      textColor: palette.foreground,
    );
  }

  /// 登记一块正文区域：登记期间（最后登记的那块生效）制卡结果卡改成小号
  /// （[FushiMineNoticeCard.compact]），放在 [region] 的**起始侧下角**（LTR 左下，
  /// RTL 右下；见 [mineToastOffsetInRegion]），而不是屏幕左下的大卡。给正文铺满
  /// 全屏的页面用（歌词模式）：大卡正好压在正文上；区域下方是时间读数与进度条，
  /// 不能挪出区域（反馈 OOZ-lrCsU0）。2026-11-24 维护者要求制卡提示统一放左下角
  /// （反馈 RZpvO4Dl3y），取代此前的「行流收尾一侧的上角」。
  ///
  /// [region] 返回全局坐标矩形，调用方给的就是正文区域（已避开顶栏 / 安全区 /
  /// 底部控件）；返回 null（页面还没布局 / 已不可见）时退回默认位置与尺寸。
  /// 返回的句柄在页面销毁时 [FushiToastCornerAnchor.release]。
  static FushiToastCornerAnchor anchorMineToCorner(ValueGetter<Rect?> region) {
    final FushiToastCornerAnchor anchor = FushiToastCornerAnchor._(region);
    _cornerAnchors.add(anchor);
    return anchor;
  }

  static final List<FushiToastCornerAnchor> _cornerAnchors =
      <FushiToastCornerAnchor>[];

  /// 此刻生效的角落区域（全局坐标）：最后登记的那块；没有登记、页面被盖住 /
  /// 还没布局（region 返回 null）或矩形为空时为 null。
  ///
  /// 每次 [_FushiToastView] 重建都重新解析一次，并且「小卡还是大卡」与「贴角还是
  /// 默认位置」只取这一次的结果——不能只换位置不换尺寸，也不能贴到已经看不见
  /// 的区域角上（显示期间退出歌词模式时，下一次重建就整张退回默认大卡）。
  static Rect? _activeCornerRect() {
    if (_cornerAnchors.isEmpty) return null;
    final Rect? rect = _cornerAnchors.last._region();
    if (rect == null || rect.isEmpty) return null;
    return rect;
  }

  /// 锚点集合变了（页面销毁撤销登记）：让正在显示的 toast 下一帧按新的锚点重新
  /// 解析尺寸与位置，而不是停在已经消失的区域角上。撤销通常发生在页面 dispose
  /// （树卸载阶段，此时不能 setState），所以挪到帧后再标脏。
  static void _onCornerAnchorsChanged() {
    // 角落锚点只影响制卡结果卡（[anchorMineToCorner]）；通用条目一并标脏无害。
    final List<OverlayEntry> entries = <OverlayEntry>[
      ?_mineEntry,
      ?_currentEntry,
    ];
    if (entries.isEmpty) return;
    SchedulerBinding.instance.addPostFrameCallback((Duration _) {
      for (final OverlayEntry entry in entries) {
        if ((entry == _mineEntry || entry == _currentEntry) && entry.mounted) {
          entry.markNeedsBuild();
        }
      }
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 制卡结果队列（全局唯一）：[FushiMineNoticeStack] 画它。
  static final MineNoticeController _mineNotices = MineNoticeController();

  /// 承载 [_mineNotices] 的 overlay 条目；队列清空并播完退场后摘掉。
  static OverlayEntry? _mineEntry;
  static _FushiToastHandle? _mineHandle;

  static void _showMineOverlay({
    required OverlayState overlay,
    required MineNotice notice,
  }) {
    // 制卡结果与普通提示都在底部：结果来了，普通提示让位。
    _removeGenericEntry();
    _mineNotices.show(notice);
    final _FushiToastHandle? handle = _mineHandle;
    if (_mineEntry != null && handle != null) {
      // 队列空了正在播退场时又来一张：把同一条目拉回来，不重建。
      handle.reshow?.call();
      return;
    }
    final _FushiToastHandle newHandle = _FushiToastHandle();
    _mineHandle = newHandle;
    final OverlayEntry entry = OverlayEntry(
      builder: (BuildContext context) => _FushiToastExitScope(
        handle: newHandle,
        child: _FushiToastView(
          msg: '',
          icon: null,
          severity: ToastSeverity.neutral,
          interactive: true,
          // 制卡提示落起始侧下角（左下，RTL 右下；反馈 RZpvO4Dl3y），普通提示
          // 仍是底部正中。
          startAligned: true,
          cornerRegion: _activeCornerRect,
          bodyBuilder: (bool compact) => FushiMineNoticeStack(
            controller: _mineNotices,
            compact: compact,
            maxWidth: compact ? 300 : _kMineCardMaxWidth,
            // 默认位置与贴角小卡都在下角，旧卡朝上露边。
            anchor: MineNoticeStackAnchor.bottom,
          ),
        ),
      ),
    );
    _mineEntry = entry;
    overlay.insert(entry);
    _mineNotices.removeListener(_onMineNoticesChanged);
    _mineNotices.addListener(_onMineNoticesChanged);
  }

  /// 队列清空：先播退场再摘条目；退场期间又来了新卡就留着条目（见上面的 reshow）。
  static void _onMineNoticesChanged() {
    if (!_mineNotices.isEmpty) return;
    final OverlayEntry? entry = _mineEntry;
    final _FushiToastHandle? handle = _mineHandle;
    if (entry == null) return;
    void remove() {
      if (_mineEntry != entry || !_mineNotices.isEmpty) return;
      entry.remove();
      _mineEntry = null;
      _mineHandle = null;
    }

    final Future<void> Function()? dismiss = handle?.dismiss;
    if (dismiss == null) {
      remove();
      return;
    }
    dismiss().whenComplete(remove);
  }

  static void _removeMineEntry() {
    _mineNotices.clear();
    _mineEntry?.remove();
    _mineEntry = null;
    _mineHandle = null;
  }

  static void _removeGenericEntry() {
    _dismissTimer?.cancel();
    _dismissTimer = null;
    _currentEntry?.remove();
    _currentEntry = null;
  }

  /// 立即收起当前 toast 与全部制卡结果卡（不播退场）。
  static void dismissCurrent() {
    _removeGenericEntry();
    _removeMineEntry();
  }

  /// 测试用：清掉全局队列与计时器，避免计时器跨用例泄漏。
  @visibleForTesting
  static void debugReset() => dismissCurrent();

  @visibleForTesting
  static MineNoticeController get debugMineNotices => _mineNotices;

  /// 进行中的提示（BUG-5815）：带不定态转圈、**不自动消失**，事情做完时由调用方
  /// [FushiOngoingNotice.close] 收起（播退场）。用于「点了以后要等几秒、页面上又没有别的
  /// 反馈」的后台步骤，例如安卓文件选择器把选中的大文件复制进 app 缓存。
  ///
  /// 和普通 toast 共用底部那一个位置：新的 toast 会顶替它（此后 close 什么也不做），
  /// 它也会顶替正在显示的 toast。没装 [navigatorKey] 的入口没有 overlay，原生 toast
  /// 做不出「一直显示到做完」，这时返回的句柄什么也不做。
  static FushiOngoingNotice showOngoing({required String msg}) {
    final OverlayState? overlay = _toastNavigatorKey?.currentState?.overlay;
    if (overlay == null) return const FushiOngoingNotice._(null);
    return FushiOngoingNotice._(
      _insertToastEntry(
        overlay: overlay,
        durationMs: null,
        builder: (BuildContext context) => _FushiToastView(
          msg: msg,
          icon: null,
          severity: ToastSeverity.neutral,
          busy: true,
        ),
      ),
    );
  }

  /// 插入一条 toast，返回「播退场再摘」的收起函数（已被顶替时什么也不做）。
  /// [durationMs] 为 null 时不自动收起（[showOngoing]）。
  static void Function() _insertToastEntry({
    required OverlayState overlay,
    required int? durationMs,
    required WidgetBuilder builder,
  }) {
    // 被新 toast 顶替时旧条立即撤；底部同一个位置上的制卡结果卡也让位。
    _removeGenericEntry();
    _removeMineEntry();

    final _FushiToastHandle handle = _FushiToastHandle();
    final entry = OverlayEntry(
      builder: (BuildContext context) =>
          _FushiToastExitScope(handle: handle, child: builder(context)),
    );
    _currentEntry = entry;
    overlay.insert(entry);

    void remove() {
      if (_currentEntry != entry) return;
      entry.remove();
      _currentEntry = null;
    }

    // 先播退场（M3E：淡出 + 轻微下沉缩小），播完再摘 overlay；视图已不在
    // （宿主卸载）就直接摘。已被顶替的条目什么也不做。
    void close() {
      if (_currentEntry != entry) return;
      _dismissTimer?.cancel();
      _dismissTimer = null;
      final Future<void> Function()? dismiss = handle.dismiss;
      if (dismiss == null) {
        remove();
        return;
      }
      dismiss().whenComplete(remove);
    }

    if (durationMs != null) {
      _dismissTimer = Timer(Duration(milliseconds: durationMs), close);
    }
    return close;
  }

  static OverlayEntry? _currentEntry;
  static Timer? _dismissTimer;
}

/// [FushiToast.showOngoing] 的句柄。
final class FushiOngoingNotice {
  const FushiOngoingNotice._(this._close);

  final void Function()? _close;

  /// 播退场后收起；可重复调用，提示已被别的 toast 顶替时什么也不做。
  void close() => _close?.call();
}

/// [FushiToast.anchorMineToCorner] 的登记句柄。
final class FushiToastCornerAnchor {
  FushiToastCornerAnchor._(this._region);

  final ValueGetter<Rect?> _region;

  /// 撤销登记（可重复调用）。正在显示的 toast 随后按剩下的锚点重新定尺寸与位置。
  void release() {
    if (FushiToast._cornerAnchors.remove(this)) {
      FushiToast._onCornerAnchorsChanged();
    }
  }
}

/// overlay 条目与条目里 [_FushiToastView] 之间的退场握手：视图挂载后把自己的
/// 退场动画登记进来，到时由计时器调用。
class _FushiToastHandle {
  Future<void> Function()? dismiss;

  /// 退场途中重新进场（制卡结果队列空了又来新卡）。
  VoidCallback? reshow;
}

/// 把 [_FushiToastHandle] 交给条目里的 [_FushiToastView]（视图由调用方 builder
/// 构造，构造时拿不到条目）。
class _FushiToastExitScope extends InheritedWidget {
  const _FushiToastExitScope({required this.handle, required super.child});

  final _FushiToastHandle handle;

  static _FushiToastHandle? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_FushiToastExitScope>()?.handle;

  @override
  bool updateShouldNotify(_FushiToastExitScope oldWidget) =>
      handle != oldWidget.handle;
}

/// 自绘 toast 距底边的**基线**距离：桌面 50；移动端让出系统手势条与底部导航栏
/// （原生 toast 在 Android 上也落在导航栏上方）。页面底部 chrome 比它高时由
/// [noticeBottomOffset] 抬到 chrome 上方（见 [_FushiToastViewState._bottomOffset]）。
double _toastBottomOffset(BuildContext context) {
  if (Platform.isAndroid || Platform.isIOS) {
    return MediaQuery.viewPaddingOf(context).bottom + 96;
  }
  return 50;
}

/// MD3 下语义图标的颜色。浮条是 inverseSurface（与页面明暗相反），所以语义色
/// 按浮条自身明暗取 MD3 基线色阶：深底取 tone 80、浅底取 tone 40，保证图标在
/// 浮条上对比达标；info 取与浮条明暗相反的那档主色（inverse 浮条上就是
/// inversePrimary；视频 OSD 这类非反色浮条上取 primary）。
/// 墨水屏一律前景色——灰阶下颜色塌掉，靠图标形状区分。
Color? _md3SeverityColor(
  BuildContext context,
  ToastSeverity severity,
  Color surface,
  Color foreground,
) {
  if (isEinkTheme(context)) return foreground;
  final bool darkSurface =
      ThemeData.estimateBrightnessForColor(surface) == Brightness.dark;
  switch (severity) {
    case ToastSeverity.neutral:
      return null;
    case ToastSeverity.info:
      final ColorScheme cs = Theme.of(context).colorScheme;
      final bool darkScheme = cs.brightness == Brightness.dark;
      // 深底要浅色主色（tone 80）、浅底要深色主色（tone 40）：深色方案的 primary
      // 是 tone 80，浅色方案的 inversePrimary 是 tone 80。
      return darkSurface == darkScheme ? cs.primary : cs.inversePrimary;
    case ToastSeverity.success:
      return darkSurface ? const Color(0xFF7DDC8C) : const Color(0xFF1E6B30);
    case ToastSeverity.warning:
      return darkSurface ? const Color(0xFFFFB870) : const Color(0xFF8F4A00);
    case ToastSeverity.error:
      return darkSurface ? const Color(0xFFFFB4AB) : const Color(0xFFBA1A1A);
  }
}

/// Apple 下语义图标的颜色：iOS 系统色（单色强调色主题下 info 就是黑 / 白）。
Color? _appleSeverityColor(FushiAppleColors apple, ToastSeverity severity) {
  switch (severity) {
    case ToastSeverity.neutral:
      return null;
    case ToastSeverity.info:
      return apple.accent;
    case ToastSeverity.success:
      return apple.success;
    case ToastSeverity.warning:
      return apple.warning;
    case ToastSeverity.error:
      return apple.destructive;
  }
}

/// Apple toast 胶囊的圆角：单行高 48 时正好是全胶囊，多行退成圆角块（与
/// Apple 版 SnackBar 同一形态）。
const Radius _kAppleToastCorner = Radius.circular(24);

/// M3E toast 浮条的圆角：单行 48 高时 24 = 全胶囊，与提示条（snackBarTheme）
/// 同一副反色浮层（见 fushi_m3e_misc_themes.dart）。
const Radius _kMd3ToastCorner = Radius.circular(24);

/// 进场时长与曲线：M3E expressive fast spatial 弹簧的 cubic 近似（≈350ms、带过冲）。
const Duration _kToastEnterDuration = Duration(milliseconds: 350);
const Duration _kToastExitDuration = Duration(milliseconds: 150);
const Curve _kToastSpatialCurve = Cubic(0.42, 1.67, 0.21, 0.90);

/// 应用内 toast 的唯一渲染器（中性 / 语义 / 制卡共用，同类通知一副长相）。
///
/// - MD3：inverseSurface 浮条，圆角 14、轻阴影（elevation 3 档，墨水屏改细边），
///   文字 onInverseSurface；严重度只体现在前置图标颜色上，不整块着色。
/// - Apple：iOS 26 HUD 胶囊——深色 #2C2C2E / 浅色白 @92% + 背景模糊，15 号字，
///   单色 SF 图标，与 Apple 版 SnackBar 同一视觉。
///
/// 普通提示底部居中；制卡结果落起始侧下角（[_FushiToastView.startAligned]）。
/// 淡入 + 轻微上浮。
/// 制卡结果小卡与正文区域 / 屏幕边缘的间距。
const double kMineToastClearInset = 12;

/// 默认位置（屏幕下角）制卡结果大卡的最大宽度。
const double _kMineCardMaxWidth = 440;

/// 默认位置的制卡结果卡离屏幕起始边多远（与普通提示两侧留白同一档）。
const double _kToastSideInset = 16;

/// 制卡结果小卡相对 overlay 的左上角：正文区域 [region]（overlay 本地坐标）的
/// **起始侧下角**——[direction] 为 LTR 时左下、RTL 时右下（反馈 RZpvO4Dl3y：维护者
/// 要求制卡提示放左下角）。
///
/// 纵向贴区域下沿内缩 [inset]——区域由登记方给成正文区域（已在顶栏 / 安全区之下、
/// 底部控件之上），所以既不进顶栏也不压底部进度条（反馈 OOZ-lrCsU0）。横纵都夹在
/// 屏幕内。
Offset mineToastOffsetInRegion({
  required Size overlay,
  required Rect region,
  required Size card,
  required TextDirection direction,
  double inset = kMineToastClearInset,
}) {
  final double startX = direction == TextDirection.rtl
      ? region.right - inset - card.width
      : region.left + inset;
  final double x = startX.clamp(
    inset,
    math.max(inset, overlay.width - inset - card.width),
  );
  final double y = (region.bottom - inset - card.height).clamp(
    0.0,
    math.max(0.0, overlay.height - inset - card.height),
  );
  return Offset(x, y);
}

/// 按 [mineToastOffsetInRegion] 摆放制卡结果小卡：铺满 overlay，只摆一个孩子；
/// 宽度不超过正文区域（内缩后）。自身不命中，卡片以外的地方照样点穿到下面。
class _RegionCornerLayout extends SingleChildLayoutDelegate {
  const _RegionCornerLayout({required this.region, required this.direction});

  final Rect region;
  final TextDirection direction;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.loose(
        Size(
          math.max(0, region.width - 2 * kMineToastClearInset),
          constraints.maxHeight,
        ),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      mineToastOffsetInRegion(
        overlay: size,
        region: region,
        card: childSize,
        direction: direction,
      );

  @override
  bool shouldRelayout(_RegionCornerLayout oldDelegate) =>
      oldDelegate.region != region || oldDelegate.direction != direction;
}

/// 默认位置的 toast 占用的竖向通道（overlay 本地横坐标）：卡片宽至多
/// [_kMineCardMaxWidth]、两侧各留 [_kToastSideInset]。居中的普通提示取中间那条；
/// [startAligned]（制卡结果）取起始边那条——LTR 贴左、RTL 贴右。
({double left, double right}) _toastLane({
  required double overlayWidth,
  required bool startAligned,
  required TextDirection direction,
}) {
  final double width = math.max(
    0,
    math.min(_kMineCardMaxWidth, overlayWidth - 2 * _kToastSideInset),
  );
  if (!startAligned) {
    return (
      left: overlayWidth / 2 - width / 2,
      right: overlayWidth / 2 + width / 2,
    );
  }
  if (direction == TextDirection.rtl) {
    final double right = overlayWidth - _kToastSideInset;
    return (left: right - width, right: right);
  }
  return (left: _kToastSideInset, right: _kToastSideInset + width);
}

class _FushiToastView extends StatefulWidget {
  const _FushiToastView({
    required this.msg,
    required this.icon,
    required this.severity,
    this.backgroundColor,
    this.textColor,
    this.bodyBuilder,
    this.interactive = false,
    this.cornerRegion,
    this.startAligned = false,
    this.busy = false,
  });

  /// 进行中的提示（[FushiToast.showOngoing]）：图标位换成不定态转圈。
  final bool busy;

  /// 非空时代替默认浮条（制卡结果卡）；进退场不变。参数 `compact`：这次重建贴角
  /// （true，画小卡）还是默认位置（false，画大卡），与定位取同一次区域解析。
  final Widget Function(bool compact)? bodyBuilder;

  /// 卡片上有可点的按钮（「撤销」）时为 true：不再整体忽略指针。只有卡片本身
  /// 接收指针（外层 Positioned 只有卡片那么高），不挡下面页面的点击。默认位置与
  /// 角落位置同一口径。
  final bool interactive;

  /// 每次重建解析一次：非空且能换算到 overlay 坐标时，画小卡并放在这块正文区域
  /// （全局坐标）的起始侧下角（[mineToastOffsetInRegion]），否则默认位置画大卡（见
  /// [FushiToast.anchorMineToCorner]）。
  final ValueGetter<Rect?>? cornerRegion;

  /// 默认位置落屏幕起始侧下角（LTR 左下，RTL 右下）而不是底部正中：制卡结果卡
  /// （反馈 RZpvO4Dl3y）。避让底部 chrome 的竖向通道随之取起始侧那一条。
  final bool startAligned;

  final String msg;
  final IconData? icon;
  final ToastSeverity severity;
  final Color? backgroundColor;
  final Color? textColor;

  @override
  State<_FushiToastView> createState() => _FushiToastViewState();
}

class _FushiToastViewState extends State<_FushiToastView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    // M3E 进场：淡入（effects，不过冲）+ 自下浮起并从 0.86 弹到 1（spatial，
    // 带过冲的 expressive fast spatial 曲线）；退场反向走更短的 150ms。
    _controller = AnimationController(
      vsync: this,
      duration: _kToastEnterDuration,
      reverseDuration: _kToastExitDuration,
    );
    _opacity = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0, 0.45, curve: FushiMotion.enter),
      reverseCurve: FushiMotion.exit,
    );
    _slide = Tween<Offset>(begin: const Offset(0, 0.35), end: Offset.zero)
        .animate(
          CurvedAnimation(
            parent: _controller,
            curve: _kToastSpatialCurve,
            reverseCurve: FushiMotion.exit,
          ),
        );
    _scale = Tween<double>(begin: 0.86, end: 1).animate(
      CurvedAnimation(
        parent: _controller,
        curve: _kToastSpatialCurve,
        reverseCurve: FushiMotion.exit,
      ),
    );
    _controller.forward();
    // 页面 chrome 显隐 / 移动时重新摆位（底栏抬起时卡片跟着抬）。
    FushiNoticeObstacles.instance.addListener(_onObstaclesChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 墨水屏 / 减弱动态效果：不做进退场（连续重绘 = 残影），直接落到终态。
    if (!fushiMotionEnabled(context)) _controller.value = 1;
    final _FushiToastHandle? handle = _FushiToastExitScope.maybeOf(context);
    handle?.dismiss = dismiss;
    handle?.reshow = _reshow;
  }

  void _reshow() {
    if (!mounted) return;
    if (!fushiMotionEnabled(context)) {
      _controller.value = 1;
      return;
    }
    _controller.forward();
  }

  void _onObstaclesChanged() {
    if (mounted) setState(() {});
  }

  /// 退场动画；播完（或无动效时立即）完成。
  Future<void> dismiss() {
    if (!mounted || !fushiMotionEnabled(context)) return Future<void>.value();
    return _controller.reverse().orCancel.catchError((Object _) {});
  }

  @override
  void dispose() {
    FushiNoticeObstacles.instance.removeListener(_onObstaclesChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 区域只解析一次，尺寸（小卡 / 大卡）与位置（贴角 / 默认）都取这次的结果。
    final Rect? region = _regionInOverlay(context);
    final Widget Function(bool compact)? bodyBuilder = widget.bodyBuilder;
    final Widget body = bodyBuilder != null
        ? bodyBuilder(region != null)
        : isGlassDesign(context)
        ? _buildApple(context)
        : _buildMaterial(context);
    final Widget animated = FadeTransition(
      opacity: _opacity,
      child: SlideTransition(
        position: _slide,
        child: ScaleTransition(
          // 制卡结果从所在的下角弹出（贴角小卡 / 默认位置同一口径）。
          alignment: widget.startAligned || region != null
              ? AlignmentDirectional.bottomStart.resolve(
                  Directionality.of(context),
                )
              : Alignment.center,
          scale: _scale,
          child: Material(type: MaterialType.transparency, child: body),
        ),
      ),
    );
    if (region != null) {
      return Positioned.fill(
        child: IgnorePointer(
          ignoring: !widget.interactive,
          child: CustomSingleChildLayout(
            delegate: _RegionCornerLayout(
              region: region,
              direction: Directionality.of(context),
            ),
            child: animated,
          ),
        ),
      );
    }
    return Positioned(
      bottom: _bottomOffset(context),
      left: _kToastSideInset,
      right: _kToastSideInset,
      child: IgnorePointer(
        ignoring: !widget.interactive,
        child: Align(
          alignment: widget.startAligned
              ? AlignmentDirectional.bottomStart
              : Alignment.bottomCenter,
          child: animated,
        ),
      ),
    );
  }

  /// 默认位置离底边多远：基线 [_toastBottomOffset]，页面底部 chrome（漫画 /
  /// 阅读器底栏、有声播放条、底部浮动工具栏…，经 [FushiNoticeObstacle] 登记）横在
  /// 卡片竖向通道上时抬到它上方（[noticeBottomOffset]）。通道跟着落点走：居中的
  /// 普通提示取中间那条，起始侧的制卡结果取起始边那条（[_toastLane]）。
  double _bottomOffset(BuildContext context) {
    final double fallback = _toastBottomOffset(context);
    final RenderObject? overlayBox = Overlay.maybeOf(
      context,
    )?.context.findRenderObject();
    if (overlayBox is! RenderBox || !overlayBox.hasSize) return fallback;
    final Size size = overlayBox.size;
    final ({double left, double right}) lane = _toastLane(
      overlayWidth: size.width,
      startAligned: widget.startAligned,
      direction: Directionality.of(context),
    );
    return noticeBottomOffset(
      overlayHeight: size.height,
      fallback: fallback,
      obstacles: FushiNoticeObstacles.instance.inOverlay(overlayBox),
      laneLeft: lane.left,
      laneRight: lane.right,
    );
  }

  /// 正文区域换到 overlay 本地坐标。没有区域、区域为空或 overlay 还没布局时返回
  /// null——此时调用方整张卡走默认位置与默认大卡。
  ///
  /// 指针口径与默认位置一致（[_FushiToastView.interactive]）：带「撤销」时卡片
  /// 可点；摆放层本身不命中，卡片以外的地方照样点穿到下面的页面。
  Rect? _regionInOverlay(BuildContext context) {
    final Rect? global = widget.cornerRegion?.call();
    if (global == null || global.isEmpty) return null;
    final RenderObject? overlayBox = Overlay.maybeOf(
      context,
    )?.context.findRenderObject();
    if (overlayBox is! RenderBox || !overlayBox.hasSize) return null;
    return overlayBox.globalToLocal(global.topLeft) & global.size;
  }

  Widget _content({
    required Color foreground,
    required Color? iconColor,
    required TextStyle textStyle,
    required double iconSize,
    required double gap,
  }) {
    final IconData? icon = widget.icon;
    final bool lead = icon != null || widget.busy;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (widget.busy) ...<Widget>[
          SizedBox.square(
            dimension: iconSize,
            child: FushiCircularProgressIndicator(
              strokeWidth: 2,
              color: iconColor ?? foreground,
            ),
          ),
          SizedBox(width: gap),
        ] else if (icon != null) ...<Widget>[
          FushiIcon(icon, color: iconColor ?? foreground, size: iconSize),
          SizedBox(width: gap),
        ],
        Flexible(
          child: Text(
            widget.msg,
            textAlign: lead ? TextAlign.start : TextAlign.center,
            style: textStyle.copyWith(color: foreground),
          ),
        ),
      ],
    );
  }

  Widget _buildMaterial(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return FushiToastCapsule(
      message: widget.msg,
      icon: widget.icon,
      busy: widget.busy,
      severity: widget.severity,
      surfaceColor: widget.backgroundColor ?? cs.inverseSurface,
      foregroundColor: widget.textColor ?? cs.onInverseSurface,
    );
  }

  Widget _buildApple(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiAppleColors apple = appleColorsOf(context);
    final bool dark = theme.colorScheme.brightness == Brightness.dark;
    // 系统「降低透明度」/ 增强对比度下（材质 off）不模糊、实色铺满。
    final bool translucent = glassMaterialOf(context) != FushiGlassMaterial.off;
    final Color fill =
        widget.backgroundColor ??
        (dark ? const Color(0xFF2C2C2E) : Colors.white).withValues(
          alpha: translucent ? 0.92 : 1,
        );
    final Color foreground = widget.textColor ?? apple.label;
    final Widget content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48, maxWidth: 480),
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: widget.icon != null || widget.busy ? 16 : 20,
          end: 20,
          top: 12,
          bottom: 12,
        ),
        child: _content(
          foreground: foreground,
          iconColor: _appleSeverityColor(apple, widget.severity),
          textStyle: (theme.textTheme.bodyMedium ?? const TextStyle()).copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            height: 1.25,
          ),
          iconSize: 18,
          gap: 10,
        ),
      ),
    );
    return DecoratedBox(
      // 柔和大半径投影只画在胶囊外圈，把 HUD 从内容上托起来。
      decoration: BoxDecoration(
        borderRadius: const BorderRadius.all(_kAppleToastCorner),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.40 : 0.14),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.all(_kAppleToastCorner),
        child: translucent
            ? BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                child: ColoredBox(color: fill, child: content),
              )
            : ColoredBox(color: fill, child: content),
      ),
    );
  }
}

/// M3E 通知胶囊的本体（无定位、无进退场），全应用短时通知同一副长相：
/// 底部 [FushiToast] 与视频页左上角 OSD 共用（视频页传播放器浮层的表面色）。
///
/// 全胶囊（单行 48 高时圆角 24 = 半高），多行退成 24 圆角块；语义图标落在同色
/// 20% 的圆形色块里（图标本身是语义色，见 [ToastSeverity]），不整块铺饱和色；
/// elevation 3 档阴影，墨水屏改一圈前景色细边。[progress] 非空时在文字下方画
/// 一条细进度条（视频页下载 / 加载进度 OSD）。
class FushiToastCapsule extends StatelessWidget {
  const FushiToastCapsule({
    super.key,
    required this.message,
    required this.surfaceColor,
    required this.foregroundColor,
    this.icon,
    this.severity = ToastSeverity.neutral,
    this.progress,
    this.maxWidth = 440,
    this.busy = false,
  });

  final String message;
  final Color surfaceColor;
  final Color foregroundColor;
  final IconData? icon;
  final ToastSeverity severity;

  /// 进行中（[FushiToast.showOngoing]）：图标位画不定态转圈，优先于 [icon]。
  final bool busy;

  /// 0..1；null 不画进度条。
  final double? progress;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final bool eink = isEinkTheme(context);
    final Color foreground = foregroundColor;
    final Color? semantic = _md3SeverityColor(
      context,
      severity,
      surfaceColor,
      foreground,
    );
    final IconData? icon = this.icon;
    final double? progress = this.progress;
    final bool lead = icon != null || busy;
    final Widget label = Text(
      message,
      textAlign: !lead && progress == null ? TextAlign.center : TextAlign.start,
      style: tokens.type.controlLabel.copyWith(color: foreground),
    );
    final Widget content = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (busy) ...<Widget>[
          SizedBox.square(
            dimension: 32,
            child: Center(
              child: SizedBox.square(
                dimension: 20,
                child: FushiCircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: semantic ?? foreground,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
        ] else if (icon != null) ...<Widget>[
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: ShapeDecoration(
              shape: const CircleBorder(),
              color: eink
                  ? Colors.transparent
                  : (semantic ?? foreground).withValues(alpha: 0.2),
            ),
            child: FushiIcon(icon, color: semantic ?? foreground, size: 20),
          ),
          const SizedBox(width: 12),
        ],
        Flexible(
          child: progress == null
              ? label
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    label,
                    const SizedBox(height: 6),
                    SizedBox(
                      width: 112,
                      child: FushiLinearProgressIndicator(
                        value: progress,
                        minHeight: 4,
                        backgroundColor: foreground.withValues(alpha: 0.25),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          semantic ?? foreground,
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
    return Container(
      constraints: BoxConstraints(minHeight: 48, maxWidth: maxWidth),
      padding: EdgeInsetsDirectional.only(
        start: lead ? 8 : 24,
        end: 24,
        top: 8,
        bottom: 8,
      ),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: const BorderRadius.all(_kMd3ToastCorner),
        // 墨水屏不画阴影（灰阶抖动成脏边），改一圈前景色细边界定浮条。
        border: eink ? Border.all(color: foreground) : null,
        boxShadow: eink
            ? null
            : <BoxShadow>[
                // M3 elevation level 3。
                BoxShadow(
                  color: cs.shadow.withValues(alpha: 0.18),
                  blurRadius: 8,
                  spreadRadius: 3,
                  offset: const Offset(0, 4),
                ),
                BoxShadow(
                  color: cs.shadow.withValues(alpha: 0.24),
                  blurRadius: 3,
                  offset: const Offset(0, 1),
                ),
              ],
      ),
      child: content,
    );
  }
}
