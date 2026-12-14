/// 首页（仪表盘）的浮动工具栏与「继续」FAB（2026-10 统一浮动工具栏）。
///
/// 小说 / 漫画 / 视频的顶底栏统一成 M3 Expressive floating toolbar 之后，首页
/// 也换成同一套组件（`fushi_floating_toolbar.dart` 的 [FushiFloatingTopBar] /
/// [FushiToolbarFab] / [FushiChromeReveal]）：页面顶上不再是贴边的实体条，而是
/// 悬浮胶囊——起始侧头像胶囊（2026-10 精简：原「首页」标题胶囊换成用户头像，
/// 页面名本就写在导航栏上）、末尾侧动作按钮组（更新中心 · 统计中心 · 排行榜 ·
/// 反馈）。MD3 = M3E 胶囊 + 阴影；Apple = iOS 26 浮动材质胶囊。
///
/// 滚动行为（M3 Expressive「floating toolbar 随滚动退场」）：内容离开顶部后继续
/// 向下滚，整条栏弹簧上滑退场；任意位置向上回滚，栏弹簧回落；顶部一屏栏高之内
/// 恒显示。退场中的栏 [ExcludeFocus] + 不吃指针：看不见的按钮不该被点到或 Tab
/// 到。墨水屏 / 系统「减弱动态效果」下瞬时切换（[FushiChromeReveal] 自带）。
///
/// FAB：「继续」主角卡滚出视野后，右下角弹出「继续阅读 / 继续观看 / 打开」FAB
/// （首屏主角卡自己就有这颗主按钮，首屏不重复）。
///
/// Apple（iOS 26 / macOS 26 HIG）：没有 FAB 这个控件——「继续」只走主角卡封面行
/// 本身（[HomeChromeSkin.resumeFab] 为 null，列表底部也不再为 FAB 让位）；头像是
/// 导航栏里的纯圆账户钮，栏高随 [fushiAppleFloatingExtent]（桌面 36 / 移动 44）。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';

/// 栏离内容区顶边的距离。
const double kHomeToolbarTopGap = 8;

/// 悬浮条高（[FushiFloatingTopBar] 的动作组走紧凑档 48）。
const double kHomeToolbarHeight = kFushiFloatingToolbarCompactExtent;

/// 内容列表顶部要让出的高度（栏 + 上留白）；列表自己的内边距另算。
const double kHomeToolbarExtent = kHomeToolbarTopGap + kHomeToolbarHeight;

/// FAB 离内容区底边 / 末尾边的距离（M3：16）。
const double kHomeFabMargin = kFushiFloatingToolbarEdgeMargin;

/// FAB 边长（M3E FAB 56 档，[FushiToolbarFab] 默认）。
const double kHomeFabSize = 56;

/// 列表底部为 FAB 预留的高度：最后一张卡滚到底时不被 FAB 压住。
const double kHomeFabClearance = kHomeFabSize + kHomeFabMargin;

/// 首页浮动栏 / FAB 在两套设计系统下的形态（页面级皮肤契约，
/// [fushiStyleBySkin]）。
sealed class HomeChromeSkin implements FushiSkinStyle {
  const HomeChromeSkin();

  static HomeChromeSkin of(BuildContext context) =>
      fushiStyleBySkin<HomeChromeSkin>(
        context,
        material: () => const _HomeMaterialChrome(),
        apple: () => const _HomeAppleChrome(),
      );

  /// 悬浮条高：MD3 = [kHomeToolbarHeight]；Apple = 工具栏按钮边长
  /// [fushiAppleFloatingExtent]（与 Apple 分组玻璃胶囊同高）。
  double toolbarHeight(BuildContext context);

  /// 「继续」FAB（[build] 造出摆好位置的 FAB）；Apple 没有 FAB（主操作留在主角卡
  /// 封面行），为 null。
  Widget? resumeFab(Widget Function() build);

  /// 列表底部为 FAB 预留的高度；没有 FAB 时为 0。
  double get fabClearance;
}

final class _HomeMaterialChrome extends HomeChromeSkin {
  const _HomeMaterialChrome();

  @override
  double toolbarHeight(BuildContext context) => kHomeToolbarHeight;

  @override
  Widget? resumeFab(Widget Function() build) => build();

  @override
  double get fabClearance => kHomeFabClearance;
}

final class _HomeAppleChrome extends HomeChromeSkin {
  const _HomeAppleChrome();

  @override
  double toolbarHeight(BuildContext context) =>
      fushiAppleFloatingExtent(context);

  @override
  Widget? resumeFab(Widget Function() build) => null;

  @override
  double get fabClearance => 0;
}

/// 内容列表顶部要让出的高度（栏 + 上留白），按当前设计系统的栏高。
double homeToolbarExtent(BuildContext context) =>
    kHomeToolbarTopGap + HomeChromeSkin.of(context).toolbarHeight(context);

/// 列表底部为 FAB 预留的高度；没有 FAB 时不留。
double homeFabClearance(BuildContext context) =>
    HomeChromeSkin.of(context).fabClearance;

/// 同一方向累计滚过这么多才切换显隐，避免手指微抖导致栏来回闪。
const double _kRevealHysteresis = 24;

/// 首页浮动栏 / FAB 的滚动驱动状态。
///
/// 只认仪表盘主列表（`depth == 0` 的纵向滚动）——卡片里的横滑行、热力图横滚
/// 是横向或更深的通知，不参与。[handle] 恒返回 false，通知照常冒泡给外壳（Apple
/// 底栏最小化 / 大标题收起都还要读它）。
class HomeToolbarScrollState extends ChangeNotifier {
  HomeToolbarScrollState({this.fabRevealOffset = 280});

  /// 滚过这个偏移（≈「继续」主角卡底边）后 FAB 才出现。
  final double fabRevealOffset;

  bool _visible = true;
  bool _pastHero = false;
  double _accumulated = 0;

  /// 栏是否显示。
  bool get visible => _visible;

  /// 主角卡是否已滚出视野（FAB 出现的条件之一）。
  bool get pastHero => _pastHero;

  bool handle(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is! ScrollUpdateNotification) return false;
    final double pixels = notification.metrics.pixels;
    final double delta = notification.scrollDelta ?? 0;
    bool visible = _visible;
    if (pixels <= kHomeToolbarExtent) {
      // 顶部一屏栏高之内恒显示：此时栏下压的是列表自己让出的空白。
      visible = true;
      _accumulated = 0;
    } else if (delta != 0) {
      // 换向就重新累计。
      if (delta.sign != _accumulated.sign) _accumulated = 0;
      _accumulated += delta;
      if (_accumulated > _kRevealHysteresis) {
        visible = false;
        _accumulated = 0;
      } else if (_accumulated < -_kRevealHysteresis) {
        visible = true;
        _accumulated = 0;
      }
    }
    _set(visible: visible, pastHero: pixels > fabRevealOffset);
    return false;
  }

  /// 喂一条 [ScrollMetricsNotification]（内容长度 / 视口变化后的版面修正）。
  ///
  /// 版面把位置夹回顶部（窗口变大 / 面板收起后整页放得下）只发这类通知、**不发**
  /// ScrollUpdate——[handle] 看不见它，栏会停在收起态，而列表已经滚不动，用户
  /// 再也唤不回顶栏（同库页 BUG-3133）。位置落回顶部一屏栏高之内就弹回栏。
  bool handleMetrics(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    final ScrollMetrics metrics = notification.metrics;
    if (metrics.axis != Axis.vertical) return false;
    final double pixels = metrics.pixels;
    if (pixels <= kHomeToolbarExtent) _accumulated = 0;
    _set(
      visible: pixels <= kHomeToolbarExtent ? true : _visible,
      pastHero: pixels > fabRevealOffset,
    );
    return false;
  }

  void _set({required bool visible, required bool pastHero}) {
    if (visible == _visible && pastHero == _pastHero) return;
    _visible = visible;
    _pastHero = pastHero;
    notifyListeners();
  }
}

/// 更新中心未读总数（工具栏按钮的状态），订阅 [UpdateFeedService.watchChanged]。
///
/// 与 `UpdatesDashboardBanner` 同一信号流（不是裸 drift watch，见 BUG-834）。
class HomeUpdateCount extends ValueNotifier<int> {
  HomeUpdateCount(this._service) : super(0) {
    _changes = _service.watchChanged().listen((_) => unawaited(reload()));
    unawaited(reload());
  }

  final UpdateFeedService _service;
  StreamSubscription<void>? _changes;
  bool _disposed = false;

  Future<void> reload() async {
    final Map<UpdateFeedKind, int> counts = await _service.unseenCounts();
    if (_disposed) return;
    value = counts.values.fold<int>(0, (int a, int b) => a + b);
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_changes?.cancel());
    super.dispose();
  }
}

/// 首页浮动工具栏：起始侧 [leading]（头像胶囊）+ [FushiFloatingTopBar] 的动作按钮组
/// 胶囊（放不下才收进「⋯」），外包 [FushiChromeReveal] 做弹簧显隐。
class HomeFloatingToolbar extends StatelessWidget {
  const HomeFloatingToolbar({
    super.key,
    required this.leading,
    required this.actions,
    required this.visible,
  });

  /// 起始侧胶囊（首页 = 用户头像）。
  final Widget leading;
  final List<FushiToolbarItem> actions;

  /// 栏是否在场（false = 弹簧上滑退场）。
  final bool visible;

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(
      excluding: !visible,
      child: FushiChromeReveal(
        visible: visible,
        // 整栏连同投影一起滑出顶边。
        distance: homeToolbarExtent(context) + 16,
        // 整行（头像 + 动作组）一起按顶部胶囊比例缩，内层顶栏不再重复缩。
        child: FushiCapsuleScale(
          child: Padding(
            padding: const EdgeInsets.only(top: kHomeToolbarTopGap),
            child: SizedBox(
              height: HomeChromeSkin.of(context).toolbarHeight(context),
              child: FocusTraversalGroup(
                child: Row(
                  children: <Widget>[
                    leading,
                    const SizedBox(width: 8),
                    // 动作组的自适应溢出按剩余宽度测（无标题胶囊，不保底标题宽）。
                    Expanded(
                      child: FushiFloatingTopBar(
                        actions: <List<FushiToolbarItem>>[actions],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 「继续」FAB：主角卡滚出视野后弹出（[FushiChromeReveal] 自下而上 + 淡入）。
/// 本体是 [FushiToolbarFab]（MD3 = primaryContainer 圆角方 56；Apple = 强调色
/// 圆钮），tooltip / 语义标签是动作文案。
class HomeResumeFab extends StatelessWidget {
  const HomeResumeFab({
    super.key,
    required this.visible,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final bool visible;
  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(
      excluding: !visible,
      child: FushiChromeReveal(
        visible: visible,
        from: AxisDirection.down,
        distance: kHomeFabClearance,
        child: FushiToolbarFab(
          icon: icon,
          tooltip: label,
          onPressed: onPressed,
        ),
      ),
    );
  }
}
