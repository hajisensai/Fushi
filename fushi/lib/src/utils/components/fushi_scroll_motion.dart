import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:material_ui/material_ui.dart';

/// 某个 [ScrollNotificationObserver] 之下「内容正在滚动」的共享判据：悬停反馈
/// （[FushiHoverLift] 的抬升、音乐曲目行的悬停铺色）在滚动期间一律压住。纯状态
/// 层，与设计系统无关。
///
/// 为什么要压：桌面上滚滚轮时指针不动、内容在它底下走，`MouseRegion` 会对每一张
/// 经过指针的卡 / 每一行各发一对 enter / exit。不压的话，滚动全程都有卡在指针
/// 底下起悬停动效（重建整卡、跑取色、开缓动），且放大 / 铺色总是落在已经滚走的
/// 那张上（BUG-2124）。
///
/// 判据只认 [ScrollUpdateNotification]（真的发生了位移），**不认**
/// `ScrollStart` / `ScrollEnd` 那对通知：Flutter 不保证它们配对（
/// `ScrollPosition.dispose()` 不发 End、被 `TickerMode` 冻住的惯性滚动永远发不出
/// End），拿它们当判据，命中一次整片卡的悬停反馈就永久失效。
///
/// 起落规则：任一帧（或帧间的事件处理里）收到位移 → [moving] 立刻为 true；连续
/// 一整帧没有再收到位移 → 落回 false。只在这两次翻转时通知监听者，所以滚动全程
/// （根部 `SmoothWheelScrollScope` 的补间每帧一条位移）悬停方不重建；旧实现每帧
/// 落位、下一帧又置位，指针底下那张卡逐帧整卡重建（BUG-5618）。
///
/// 一个 observer 共用一份（[maybeOf] 按 observer 懒建，随 observer 一起回收）：
/// 卡片进入指针时问一下 [moving] 就知道此刻是不是滚动带过来的，不必各自订阅、
/// 各自记账。
class FushiScrollMotion extends ChangeNotifier {
  FushiScrollMotion._(ScrollNotificationObserverState observer) {
    observer.addListener(_onScroll);
  }

  static final Expando<FushiScrollMotion> _byObserver =
      Expando<FushiScrollMotion>('FushiScrollMotion');

  /// [context] 最近一层 [ScrollNotificationObserver] 的滚动判据；没有 observer
  /// （测试里裸挂的组件、外壳之外）时为 null，调用方按「从不滚动」处理。
  ///
  /// 注册的是 [ScrollNotificationObserver.maybeOf] 的依赖：observer 换了，调用方
  /// 的 `didChangeDependencies` 会再跑一次。
  static FushiScrollMotion? maybeOf(BuildContext context) {
    final ScrollNotificationObserverState? observer =
        ScrollNotificationObserver.maybeOf(context);
    if (observer == null) return null;
    return _byObserver[observer] ??= FushiScrollMotion._(observer);
  }

  bool _moving = false;

  /// 本帧或上一帧发生过滚动位移。
  bool get moving => _moving;

  /// 上次帧末检查之后又收到过位移。
  bool _movedSinceCheck = false;

  /// 已挂了帧末检查（一帧只挂一次）。
  bool _checkArmed = false;

  void _onScroll(ScrollNotification notification) {
    // depth / 轴向都不过滤：横滚行在纵向页里滚、纵向页里嵌横滚行，指针底下的
    // 内容都在走。
    if (notification is! ScrollUpdateNotification) return;
    // observer 把版面变化（[ScrollMetricsNotification]，帧末才发）也转成一条
    // 不带位移的 update：内容长度变了不是滚动，不压悬停。
    final double? delta = notification.scrollDelta;
    if (delta == null || delta == 0) return;
    _movedSinceCheck = true;
    _armCheck();
    if (_moving) return;
    _moving = true;
    notifyListeners();
  }

  void _armCheck() {
    if (_checkArmed) return;
    _checkArmed = true;
    final SchedulerBinding binding = SchedulerBinding.instance;
    binding.addPostFrameCallback(_check, debugLabel: 'FushiScrollMotion');
    // 帧间事件处理里收到的位移（Flutter 默认滚轮在一次事件里把整段位移发完）
    // 也要有一帧来跑检查；位移本身通常已经排了帧，这里只是兜住。
    binding.ensureVisualUpdate();
  }

  void _check(Duration _) {
    _checkArmed = false;
    if (!_moving) return;
    if (_movedSinceCheck) {
      // 这一帧还在滚：留到下一帧末再看。下一帧不一定已经排上（滚动恰好停在
      // 这一帧），所以要自己排一帧，否则判据会一直挂在 true。
      _movedSinceCheck = false;
      _armCheck();
      return;
    }
    _moving = false;
    notifyListeners();
  }
}
