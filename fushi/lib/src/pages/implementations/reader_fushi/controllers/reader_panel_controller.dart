import 'package:flutter/foundation.dart';

/// 小说阅读器「面板与侧板」子域（G6 从阅读器 State 拆出）：导航 / 有声书 / 阅读设置 /
/// 统计四类侧板同一时刻只开一个，这一子域的会话状态全在这里。
///
/// 页面只做编排（读书签 / 收藏、推侧板路由、建面板内容、关掉后同步词典主题），状态只经
/// 这里读写：
///
/// - **面板会话**（[sessionOpen]）：从按下按钮到侧板路由关掉的整段。它是重入守卫
///   （快速连点时 DB 读 await 期间二次进入不再弹第二个面板）、顶部进度 pill 停模糊
///   （BUG-969）与顶部 chrome「被遮挡」的判据。[tryBeginSession] 必须在第一个 await
///   之前调，[endSession] 放 finally（异常也复位）。
/// - **原地换内容**（[switchTo]）：面板开着时只改种类，路由不动、内容交叉淡入。
/// - **此刻显示哪一类**（[openKind]）：底部迷你播放条在有声书面板开着时让位，看它。
/// - **停表**：导航 / 有声书 / 设置压着正文期间持有阅读时钟的一层停表（BUG-2208），
///   统计侧板不停表（它自己画实时秒表）——按当前种类实时持有 / 释放，切换种类时跟着
///   变（[kindHoldsClock] 判种类，[holdModal] 执行）。
/// - **透明遮罩侧抽屉**（[sideSheetOpen]，BUG-2276）：正压在正文上的是不画像素的透明
///   遮罩侧抽屉。只在 [whileSideSheet] 两侧翻，没有第二个写者。
///
/// 三种 view mode（paginated / continuous / vn）共用这一套，没有 mode 分支。
class ReaderPanelController {
  ReaderPanelController({
    required bool Function(String kind) kindHoldsClock,
    required void Function(bool hold) holdModal,
  }) : _kindHoldsClock = kindHoldsClock,
       _holdModal = holdModal;

  final bool Function(String kind) _kindHoldsClock;
  final void Function(bool hold) _holdModal;

  bool _sessionOpen = false;
  bool _sideSheetOpen = false;
  ValueNotifier<String>? _kind;
  final ValueNotifier<String?> _openKind = ValueNotifier<String?>(null);
  bool _holdsClock = false;

  /// 面板会话开着（含推路由前的 DB 读阶段）。
  bool get sessionOpen => _sessionOpen;

  /// 当前压在正文之上的是透明遮罩侧抽屉（BUG-2276）。
  bool get sideSheetOpen => _sideSheetOpen;

  /// 正显示的面板种类；没开面板为 null。面板关掉（任何退出路径）或原地换种类时通知。
  ValueListenable<String?> get openKind => _openKind;

  /// 当前会话是否持有阅读时钟的一层停表。
  @visibleForTesting
  bool get holdsClock => _holdsClock;

  /// 面板已开着：只把种类换成 [kind]（路由不动），返回 true；没开返回 false。
  bool switchTo(String kind) {
    final ValueNotifier<String>? live = _kind;
    if (live == null) return false;
    live.value = kind;
    return true;
  }

  /// 开面板会话（重入守卫）：已有会话在途返回 false，调用方直接退出。
  bool tryBeginSession() {
    if (_sessionOpen) return false;
    _sessionOpen = true;
    return true;
  }

  /// 会话的种类通知器装好（推路由之前）：按当前种类持有停表，此后随种类变化跟着变。
  void attach(ValueNotifier<String> kind) {
    _kind = kind;
    _syncClockHold(kind.value);
    _openKind.value = kind.value;
    kind.addListener(_onKindChanged);
  }

  /// 会话结束（finally）：摘监听、释放停表、复位会话旗。会话在 [attach] 之前就
  /// 结束（读库期间页面卸载）时摘监听是空操作。
  void endSession(ValueNotifier<String> kind) {
    kind.removeListener(_onKindChanged);
    if (identical(_kind, kind)) _kind = null;
    _syncClockHold(null);
    _openKind.value = null;
    _sessionOpen = false;
  }

  void _onKindChanged() {
    final ValueNotifier<String>? kind = _kind;
    if (kind == null) return;
    _syncClockHold(kind.value);
    _openKind.value = kind.value;
  }

  /// 按种类 [kind] 持有 / 释放一层停表；null = 会话结束。
  void _syncClockHold(String? kind) {
    final bool want = kind != null && _kindHoldsClock(kind);
    if (want == _holdsClock) return;
    _holdsClock = want;
    _holdModal(want);
  }

  /// 透明遮罩侧抽屉开始 / 结束的唯一两点：[present] 期间 [sideSheetOpen] 为真，
  /// 任何退出路径（含异常）都复位。
  Future<void> whileSideSheet(Future<void> Function() present) async {
    _sideSheetOpen = true;
    try {
      await present();
    } finally {
      _sideSheetOpen = false;
    }
  }
}
