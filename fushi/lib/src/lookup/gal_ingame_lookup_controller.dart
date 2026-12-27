// KiriKiri 游戏内查词 — Dart 编排层（仅 Windows）。
//
// 见 docs/specs/2026-08-10-kirikiri-ingame-lookup-plan.md。三段职责里 Dart 只占中间
// 一小段，而且**位图永远不经过这里**：
//
//   注入进游戏的 hook（几何传感 / 命中测试 / 输入转发）
//        │ onGalLookupHit(整行台词, 字符下标, 字形矩形, 视口尺寸)
//        ▼
//   本控制器 ── 走 app 既有查词链（GlobalLookupController.lookupText →
//        │       DictionaryLookupService.lookup → 离屏 WebView2 popup.html）
//        │ galLookupPresent(seq, anchor, card/view size)
//        ▼
//   runner → 透明 WebView2 composition HWND 贴住游戏客户区
//          ↘ 找不到可用游戏 HWND 时才 CapturePreview → hook bitmap 回退
//
// 本文件里**一行查词逻辑都没有**：不分词、不筛词典、不定 maximumTerms、不排版。
// 词条从哪来、去屈折怎么做、卡片长什么样，全部与阅读器 / 视频 / 剪贴板查词同一份
// 实现；这里只回答三个问题——查哪个串、卡片放哪、高亮哪一段。
//
// 坐标域纪律：hook 报上来的 glyph/view 尺寸在**游戏 primaryLayer 像素**域，
// GlobalLookupController.onRoutedRevealed 回报卡片 WebView 的物理像素。两者先在同域
// 算 anchor，再由 runner 用真实游戏客户区 / view 比例整体映射；Dart 全程不乘 dpr。

import 'dart:async';
import 'dart:math' as math;

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi/src/lookup/global_lookup_channel.dart';
import 'package:fushi/src/sync/desktop_foreground_guard.dart';
import 'package:fushi/src/lookup/global_lookup_controller.dart';
import 'package:fushi/src/lookup/global_lookup_layout.dart';
import 'package:fushi/src/lookup/gal_lookup_latency_trace.dart';
import 'package:fushi/src/lookup/global_lookup_log.dart';
import 'package:fushi/src/lookup/overlay_bridge_handlers.dart';
import 'package:fushi/src/lookup/sentence_extraction.dart';
import 'package:fushi/src/mining/galgame_window_gif.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';
import 'package:fushi/src/shortcuts/dictionary_popup_gamepad.dart';

/// 偏好读取口。与 `GalHookPreferenceReader` 同形——独立声明只为不让台词浮窗控制器与
/// 本控制器互相 import 成环，语义完全一致（key + 默认值，测试可注入替身）。
typedef GalIngameLookupPreferenceReader =
    Object? Function(String key, {required Object? defaultValue});

/// 按 native 文本代数回溯本局会话里的行，给出该行的 gal 制卡 handler（截图 + 语音 + 标签）。
///
/// 制卡链本身在 [GalHookTextOverlayController] 里（`_mineFromLookup`）——它持有
/// mining coordinator、Anki repo 与全部制卡偏好。这里只透传 native `TextSlot.seq`
/// （[GalLookupHit.textGeneration]）和句子；resolver 用 seq 锁定 occurrence，只有旧载荷
/// 没有合法 seq 时才允许文本回退。找不到对应行返回 null（卡照样能建，只是没有 gal 媒体）。
typedef GalIngameMiningResolver =
    OverlayMiningHandler? Function(String line, {required int? textGeneration});

/// Test-only replacement for the shared popup lookup pipeline. Production
/// instances leave this null and continue to call GlobalLookupController.
@visibleForTesting
typedef GalIngameLookupRunner =
    Future<bool> Function(String query, GalLookupHit hit);

/// Text-hook occurrence ids are intentionally distinct even when an engine
/// republishes the same visible sentence. Only the sentence payload may retire
/// an already-open game lookup surface.
@visibleForTesting
bool shouldRetireGalLookupForLineChange({
  required String? activeLine,
  required String? nextLine,
}) => activeLine != null && activeLine != nextLine;

/// Converts the fixed root-card anchor into the current nested-union anchor.
/// All values are primaryLayer/WebView physical pixels; no DPR conversion is
/// legal at this boundary.
@visibleForTesting
({int x, int y}) offsetGalLookupAnchor(
  ({int x, int y}) root,
  int bboxDx,
  int bboxDy,
) => (x: root.x + bboxDx, y: root.y + bboxDy);

/// BUG-2082 — 根卡的落点不是一个左上角，而是「贴着被点字形的那条边」。
///
/// [edgeY] 是根卡贴字形的边在视口里的 Y：翻到字形上方时是**底边**，放在下方时是
/// **顶边**。根卡的实际高度只有渲染完才知道（还会随词典尾批 / 改字号变），把不动点
/// 放在贴字形的边上，卡片无论多高都紧挨台词；放在远端（旧实现用 8 MB 上限尺寸算
/// 左上角）则 4K 下卡片比上限矮 300 多 px 时，卡片和台词之间就空出一大段。
typedef GalRootPlacement = ({int x, int edgeY, bool above});

/// 根卡左上角（primaryLayer px）：由 [placement] 与根卡**实际**高度 [rootHeight]
/// 推出，再夹进 `[0, viewH - rootHeight]`（卡比上方空间还高时钉住顶边，绝不给负坐标）。
@visibleForTesting
({int x, int y}) resolveGalRootTopLeft(
  GalRootPlacement placement,
  int rootHeight,
  int viewH,
) {
  final int top = placement.above
      ? placement.edgeY - rootHeight
      : placement.edgeY;
  return (
    x: placement.x,
    y: GalIngameLookupController._clampInt(top, 0, viewH - rootHeight),
  );
}

/// 游戏内查词编排器（进程级单例）。
class GalIngameLookupController {
  GalIngameLookupController._({
    GalIngameLookupPreferenceReader? preferenceReader,
    GalIngameLookupRunner? lookupRunner,
  }) : _preferenceReader = preferenceReader,
       _lookupRunner = lookupRunner;

  static final GalIngameLookupController instance =
      GalIngameLookupController._();

  @visibleForTesting
  GalIngameLookupController.test({
    GalIngameLookupPreferenceReader? preferenceReader,
    GalIngameLookupRunner? lookupRunner,
  }) : this._(preferenceReader: preferenceReader, lookupRunner: lookupRunner);

  /// 「游戏内查词」开关的持久化 key（与其余 gal hook 偏好同一命名族）。
  static const String enabledPreferenceKey = 'gal_hook_ingame_lookup_enabled';

  GalIngameLookupPreferenceReader? _preferenceReader;
  final GalIngameLookupRunner? _lookupRunner;

  AppModel? _appModel;
  GalIngameMiningResolver? _miningResolver;
  bool _started = false;

  /// galgame 会话是否在跑（由台词浮窗控制器的会话同步喂进来，不另起第二个监听）。
  bool _sessionActive = false;
  int? _sessionEpochKey;

  /// 当前 Dart 本地接收门是否允许 native geometry provider 把命中送进查词链。
  ///
  /// 这与 [_sessionActive] / 用户总开关刻意分离：`attachedOnly` 仍需保持 IPC v21
  /// mapping 与通用输入盾运行，但 native provider 的命中、卡片输入和旧 route 必须
  /// 被拒绝。enable 时它先于 native allow 打开，disable 时只在 runner 接受并持久化
  /// native deny 后关闭；因此任一侧的短暂不同步都不会先消费再无处交付。
  bool _providerAdmission = false;

  /// 中央 provider 仲裁的最新意图。它与本地接收门分开保存，因为 MethodChannel 调用
  /// 可能在 await 期间失败或收到反向意图；只看 [_providerAdmission] 会让同值重试被
  /// 误判成幂等并永久卡住。
  bool _providerAdmissionDesired = false;

  /// 最近一次被 runner 接受并持久化的 NativeInputAllowed 意图。null 表示调用结果
  /// 未知（包括 MethodChannel 异常），下一次相同意图仍必须重发。
  bool? _pushedProviderAdmission;
  bool _providerAdmissionPushPending = true;

  /// Provider admission 串行 drain。新意图只置 again；当前 channel 回执返回后重读
  /// [_providerAdmissionDesired]，避免 enable/disable 并发乱序覆盖。
  bool _providerAdmissionSyncAgain = false;
  Completer<void>? _providerAdmissionSyncCompleter;

  GalLookupGeometryAdmissionMode _geometryAdmissionMode =
      GalLookupGeometryAdmissionMode.disabled;
  bool _geometryAttachedReady = false;

  /// 服务层缓存的「已被注入侧 ack 的」允许位。它与 mode/attachedReady 一起
  /// 构成完整 admission 字，使本类可以在不劳烦调用方的情况下独立重发。
  bool _geometryNativeInputAllowed = false;

  /// 本局游戏的**查词准入**（v19）。真值在注入侧的 adapter registry，经共享内存
  /// → runner → `onGalLookupAdmission` 推上来，本控制器只存不解释。
  ///
  /// 用 ValueNotifier 而不是普通字段：设置页要在准入异步到达时刷新那一行，而设置页
  /// 的 refresh 是交互驱动的 setState，事件走不到它。[GalLookupAdmission] 是值类型，
  /// 同内容不会重复通知。
  final ValueNotifier<GalLookupAdmission> _admission =
      ValueNotifier<GalLookupAdmission>(GalLookupAdmission.unknown);

  /// 最近一次被 runner **确认成功**的开关值，仅供诊断使用。
  /// 它不是跨 shared mapping 的真值：mapping 换代后
  /// runner 中的实际状态可能已丢失，所以 [_syncEnabled] 绝不用它跳过 native 调用。
  bool _pushedEnabled = false;

  /// enable/disable 串行 drain。channel 调用在 await 期间可能又收到会话或
  /// 偏好变更；新意图只置 pending，不再并发第二个 native 调用。当前回执
  /// 返回后重读 [_enabledNow]，直到 native 最后收到的值与最新意图一致。
  bool _enableSyncPending = false;
  Completer<void>? _enableSyncCompleter;

  /// 当前屏上这张卡对应的命中。null = 游戏里没有卡（此时 onRoutedRevealed
  /// 的回调属于普通桌面查词，不该投进游戏）。
  GalLookupHit? _activeHit;

  /// [_activeHit] 所属查词代数。新 submit 一到就使旧 reveal 回调过期，
  /// 防止慢卡在较新点击后闪回。
  int _activeLookupGeneration = 0;

  /// 一个 galgame 会话一个 route epoch；同一会话内每次 submit 再分配唯一 lookup
  /// epoch。两者共同构成不可复用的 [GlobalLookupRoute]，使旧 Future / Timer / JS
  /// bridge 即便迟到也只能落回自己的离屏卡片代数，不能串到下一次点击或桌面浮窗。
  int _sessionRouteEpoch = 0;
  String? _lastGeometryDiagnostic;
  int _lookupRouteEpoch = 0;
  GlobalLookupRoute? _activeRoute;

  /// 最近一次真正提交查词的命中。hover 也有自己的 seq，但它只在 TJS 内即时移动高亮，
  /// 不能作废正在查词的 submit，也不能拿来给卡片 present / dismiss 做身份。
  GalLookupHit? _latestSubmitHit;

  /// A native dismiss is a lifecycle acknowledgement, not a fire-and-forget
  /// visual hint. Preserve both the hit and route identities across transient
  /// channel failures. Hit sequences restart with a replacement shared-memory
  /// mapping, so a sequence from an older route epoch must never be written to
  /// the current mapping.
  ({int seq, int routeEpoch})? _pendingDismiss;

  /// 同一 submit 的重复文本 occurrence 只记一次诊断；KiriKiri 人物动画可能
  /// 持续重发，不能因为我们正在保护 route 反而每帧刷日志。
  int? _sameLineReplayLoggedSubmitSeq;

  /// latest-wins 待处理命中：查词在途时又点了新字，只留最后一个（连点不排队）。
  ({GalLookupHit hit, int generation, GlobalLookupRoute route})? _pendingLookup;
  bool _draining = false;
  Completer<void>? _drainCompleter;

  /// 卡片输入必须按 hook 上报顺序进入同一个 WebView。MethodChannel 当前通常会串行
  /// dispatch，但这里不把 LEFT_DOWN/LEFT_UP 的正确性押在该实现细节上；每个调用者仍
  /// 等自己的事件真正注入完成，失败也不会毒死后续输入链。
  Future<void> _inputTail = Future<void>.value();

  /// 离屏 WebView 的内容变化不会自动进入游戏：游戏里显示的是上一次 CapturePreview
  /// 发布的 BGRA 快照。所有需要重抓的信号都汇进这条单飞队列：
  ///
  ///  * 同一事件循环内重复信号只抓一次；
  ///  * 抓帧在途时 move/wheel 只保留一个 dirty bit，不排无界队列；
  ///  * host 已用双 rAF 等待 WebView2 paint；这里的零时长 turn 只合并同批通知，不用
  ///    经验毫秒数猜渲染完成。
  Timer? _recaptureTurn;
  bool _recaptureDirty = false;
  bool _recaptureInFlight = false;
  bool _directSurfaceActive = false;
  bool _recaptureTraceLogged = false;
  int _cardPhysicalWidth = 0;
  int _cardPhysicalHeight = 0;
  int _cardPhysicalDx = 0;
  int _cardPhysicalDy = 0;
  // BUG-2082 — 根卡贴字形的边（cap 尺寸决定上/下方），与根卡实际渲染高度分开存：
  // 前者在 submit 时定死，后者每次 reveal 跟着内容变。
  GalRootPlacement? _rootPlacement;
  int _rootPhysicalHeight = 0;

  /// 游戏画面截图期间的原子可见性门。native 的 capture-suppress 在游戏主线程确认
  /// 卡片与高亮都已隐藏后才回执；Dart 同时挡住所有 dirty/reveal 触发的 recapture，
  /// 否则截图循环中途一张普通 present 就会提前把 popup 画回来。
  bool _captureSuppressed = false;
  int _captureLeaseEpoch = 0;
  int? _captureSuppressedSeq;
  int _captureSuppressedSessionEpoch = 0;

  /// 每次查词意图/消场都递增。异步词典结果与 channel 回执只有代数仍相等才可落屏，
  /// 因此慢查询永远不能在较新的点击之后闪回旧卡。
  int _lookupGeneration = 0;

  /// enable/disable 路由收尾代数。串行 drain 每次决定一个 native 意图
  /// 就递增；迟到的 disable routing 收尾只能在代数仍匹配时生效。
  int _enableSyncGeneration = 0;

  /// 平台门：galgame hook 只做 Windows，且必须有覆盖窗（卡片像素的唯一来源）。
  static bool get isSupported =>
      GalHookTextOverlayChannel.supportsCurrentPlatform &&
      GlobalLookupController.isSupported;

  /// 当前会话的查词准入。UI 据此决定「游戏内查词」开关的副标题说什么、以及那行
  /// 「复制 exe 摘要」要不要出现。**开关本身不置灰**——它是全局偏好（用户意图），
  /// 准入是当前这一局的能力，两者正交（理由写在 settings_schema_game.dart 的开关处）。
  ///
  /// 没有会话时恒为 [GalLookupAdmission.unknown]——**「还不知道」不是「不支持」**，
  /// 拿它当"挡住"会让每次启动的头几百毫秒都误报一次原因文案。
  ValueListenable<GalLookupAdmission> get admission => _admission;

  /// runner 推上来的准入快照。只存，不解释：状态机在注入侧，这里做任何"补全"
  /// 都是在猜。
  void handleAdmission(GalLookupAdmission admission) {
    _admission.value = admission;
  }

  @visibleForTesting
  bool get debugSessionActive => _sessionActive;

  @visibleForTesting
  bool get debugPushedEnabled => _pushedEnabled;

  /// Whether the most recent native acknowledgement matches the controller's
  /// current effective intent. Provider arbitration must not open a route on
  /// a transport-level error that happened to complete without throwing.
  bool get runtimeEnabledAcknowledged => _pushedEnabled == _enabledNow;

  /// Reconciles the launch identity independently from the active boolean.
  /// Two games can replace each other without an observable idle snapshot;
  /// that active -> active rollover still needs a fresh route namespace and
  /// must discard the previous game's admission report.
  void setSessionEpoch(int? sessionEpochKey) {
    if (_sessionEpochKey == sessionEpochKey) return;
    _sessionEpochKey = sessionEpochKey;
    _admission.value = GalLookupAdmission.unknown;
    // Observe the lifecycle edge before attempting to retire the old route.
    // The Reader may already have swapped mappings when the host receives the
    // active -> active snapshot; advancing now makes every old dismiss
    // unaddressable instead of accidentally applying its recycled seq to the
    // replacement mapping.
    if (_sessionActive) {
      _sessionRouteEpoch++;
      _lastGeometryDiagnostic = null;
      _lookupRouteEpoch = 0;
    }
    _providerAdmission = false;
  }

  @visibleForTesting
  bool get debugProviderAdmission => _providerAdmission;

  @visibleForTesting
  bool get debugProviderAdmissionDesired => _providerAdmissionDesired;

  @visibleForTesting
  bool? get debugPushedProviderAdmission => _pushedProviderAdmission;

  @visibleForTesting
  bool get debugProviderAdmissionPushPending => _providerAdmissionPushPending;

  @visibleForTesting
  GalLookupGeometryAdmissionMode get debugGeometryAdmissionMode =>
      _geometryAdmissionMode;

  @visibleForTesting
  bool get debugGeometryAttachedReady => _geometryAttachedReady;

  @visibleForTesting
  bool get debugGeometryNativeInputAllowed => _geometryNativeInputAllowed;

  @visibleForTesting
  GalLookupHit? get debugActiveHit => _activeHit;

  /// 接线。幂等；非 Windows 上直接空转（不是崩）。
  ///
  /// [miningResolver] 由台词浮窗控制器提供，见 [GalIngameMiningResolver]。
  /// [preferenceReader] 同样由它透传（测试替身；生产为 null 时读 [AppModel]）。
  ///
  /// 重复调用只刷新依赖、不重复挂回调链——覆盖窗的两个回调是单消费者字段，挂两遍
  /// 会让同一次 reveal 投两帧。
  Future<void> start({
    required AppModel appModel,
    GalIngameMiningResolver? miningResolver,
    GalIngameLookupPreferenceReader? preferenceReader,
  }) async {
    if (!isSupported) return;
    _appModel = appModel;
    _miningResolver = miningResolver;
    _preferenceReader = preferenceReader ?? _preferenceReader;
    if (_started) return;
    _started = true;
    final GlobalLookupController overlay = GlobalLookupController.instance;
    overlay.onRoutedRevealed =
        (GlobalLookupRoute route, int w, int h, int dx, int dy, int rootH) {
          if (!_acceptsRoute(route)) return;
          _onOverlayRevealed(route, w, h, dx, dy, rootH);
        };
    overlay.onRoutedHidden = (GlobalLookupRoute route) {
      if (!_acceptsRoute(route)) return;
      unawaited(_onOverlayHidden(route));
    };
    overlay.onRoutedDirty = markRoutedDirty;
    // 手柄重设计 P5：会话期把游戏内卡片登记为手柄的**独占**路由。卡片可见
    // （_activeRoute 非空）时 GamepadService 把弹窗动作转发进卡片、吞掉其余
    // 按钮——绝不让游戏里的手柄输入驱动后台 app 的页面/焦点/返回。
    GalIngameLookupGamepadRoute.set(
      DictionaryPopupGamepadHooks(
        // 前台门是独占的**前提**，不是可选项：独占的全部理由是「游戏在前台、app 在
        // 后台，手柄输入属于游戏那一侧」。少了它，用户在游戏里查了词、不 dismiss 直接
        // Alt-Tab 回 Fushi，卡片仍活着（_activeRoute 非空）⇒ app 内按钮 / 左摇杆 /
        // 长按被**全部**吞掉转发给游戏后面那张看不见的卡片，连 B 都吞，app 里没有任何
        // 出路。卡片是 blit 进游戏 Layer 的，不是独立窗口，native 的前台钩子收不掉它，
        // 所以只能在这里判。非 Windows 恒 false，但那边 isSupported 早已挡住不登记。
        hasVisiblePopup: () =>
            _started &&
            _enabledNow &&
            _providerAdmission &&
            _activeRoute != null &&
            !DesktopForegroundGuard.isForegroundOwnedByCurrentProcess(),
        entryMove: (bool forward) =>
            _dispatchGamepadAction(forward ? 'next' : 'prev'),
        mineFirstEntry: () => _dispatchGamepadAction('mine'),
        playFirstAudio: () => _dispatchGamepadAction('audio'),
        scrollBy: (double dy) => _dispatchGamepadAction('scroll', dy: dy),
        // 目录经卡片 popup.js 的 fushiPopupRunAction('toc')；内容内搜索不接——卡片是
        // blit 进游戏画面的离屏窗，永远拿不到键盘，打开搜索框也打不了字。
        toggleToc: () => _dispatchGamepadAction('toc'),
        jump: (DictionaryPopupJump jump) =>
            _dispatchGamepadAction(jump.actionId),
      ),
    );
  }

  /// 手柄动作 → 卡片窗 host（native gamepadAction → 顶层帧 popup.js 入口）。
  /// 必须在**当前卡片 route 的 zone**里下发，channel 才会把调用送到 galCard
  /// 窗口而不是桌面查词窗；route 已失效时静默丢弃（瞬时输入，不排队）。
  Future<void> _dispatchGamepadAction(String action, {double dy = 0}) async {
    final GlobalLookupRoute? route = _activeRoute;
    if (route == null || !GlobalLookupChannel.isRouteValid(route)) return;
    await GlobalLookupChannel.runWithRoute(
      route,
      () => GlobalLookupChannel.gamepadAction(action, dy: dy),
    );
  }

  @visibleForTesting
  Future<void> stopForTesting() async {
    GalIngameLookupGamepadRoute.set(null);
    _sessionActive = false;
    _admission.value = GalLookupAdmission.unknown;
    await _terminateCurrentLookup();
    final Future<void>? lookupDrain = _drainCompleter?.future;
    if (lookupDrain != null) await lookupDrain;
    _started = false;
    _providerAdmissionDesired = false;
    _providerAdmission = false;
    _pushedProviderAdmission = null;
    _providerAdmissionPushPending = true;
    _providerAdmissionSyncAgain = false;
    _providerAdmissionSyncCompleter = null;
    _geometryAdmissionMode = GalLookupGeometryAdmissionMode.disabled;
    _geometryAttachedReady = false;
    _geometryNativeInputAllowed = false;
    GlobalLookupController.instance.onRoutedDirty = null;
    // 若此刻正有 enable 在 channel 里，不能直接作废 drain：它可能
    // 在 stop 后才成功把 native 打开。留一个 pending，让同一串行 drain
    // 再下发 false 后才完成清理。
    _enableSyncPending = _enableSyncCompleter != null;
    final Future<void>? enabling = _enableSyncCompleter?.future;
    if (enabling != null) await enabling;
    _enableSyncPending = false;
    _enableSyncGeneration++;
    _pushedEnabled = false;
    _sessionEpochKey = null;
    _activeHit = null;
    _latestSubmitHit = null;
    _pendingDismiss = null;
    _pendingLookup = null;
    _draining = false;
    _drainCompleter = null;
    await _inputTail;
    _cancelRecapture();
    _inputTail = Future<void>.value();
    _lookupGeneration++;
    _activeLookupGeneration = 0;
  }

  /// galgame 会话开始 / 结束。会话不在跑时游戏内查词必须彻底关掉——hook 侧
  /// `lookup_enabled=0` 即零写入，不留半开状态。
  Future<bool> setSessionActive(
    bool active, {
    bool Function()? stillCurrent,
  }) async {
    if (active && stillCurrent != null && !stillCurrent()) return false;
    if (_sessionActive == active) {
      // ReaderState owns mapping-generation replay: Open() reapplies its
      // persisted lookup_enabled_desired to every new shared-memory segment.
      // Session line/audio updates can arrive many times per second, so do not
      // resend the same platform call (and synchronously flush a diagnostic log)
      // after the desired state was acknowledged. A failed first send remains
      // retryable because [_pushedEnabled] remains the last acknowledged
      // effective value. This must cover both directions: a failed disable
      // must not leave a stale native input shield active indefinitely.
      if (_pushedEnabled != _enabledNow) await _syncEnabled();
      if (active && stillCurrent != null && !stillCurrent()) {
        _sessionActive = false;
        await _syncEnabled();
        return false;
      }
      return true;
    }
    // 准入是**上一局**的事实，会话一换代/结束就必须丢掉。留着它，下一局（引擎不同、
    // exe 不同）的设置页会照着上一局说话。新段的第一份快照由 runner 在 Open 之后
    // 必发一条（哪怕内容是 Unknown），所以这里清空不留信息缺口。
    _admission.value = GalLookupAdmission.unknown;
    if (active) {
      _sessionRouteEpoch++;
      _lastGeometryDiagnostic = null;
      _lookupRouteEpoch = 0;
    }
    _sessionActive = active;
    await _syncEnabled();
    if (active && stillCurrent != null && !stillCurrent()) {
      // The positive native edge may have completed after its lifecycle round
      // was superseded. Compensate in the same serialized enable drain before
      // returning so the queued current round starts from a closed shield.
      _sessionActive = false;
      await _syncEnabled();
      return false;
    }
    return true;
  }

  /// Applies the central provider arbitration result without disabling the IPC
  /// runtime needed by the attached surface's input shield.
  ///
  /// Closing admission is a lifecycle edge, not merely an event filter: any
  /// card and queued lookup owned by the previous native provider are retired
  /// before the attached provider may publish its next transaction.
  Future<bool> setProviderAdmission(
    bool admitted, {
    bool Function()? stillCurrent,
  }) async {
    _providerAdmissionDesired = admitted;
    _providerAdmissionPushPending = _pushedProviderAdmission != admitted;
    _providerAdmissionSyncAgain = true;

    final Future<void>? syncing = _providerAdmissionSyncCompleter?.future;
    if (syncing != null) {
      await syncing;
      return _providerAdmission == admitted;
    }

    final Completer<void> completer = Completer<void>();
    _providerAdmissionSyncCompleter = completer;
    try {
      while (_providerAdmissionSyncAgain) {
        _providerAdmissionSyncAgain = false;
        final bool desired = _providerAdmissionDesired;
        await _syncProviderAdmissionTarget(desired, stillCurrent: stillCurrent);
        if (_providerAdmissionDesired != desired) {
          _providerAdmissionSyncAgain = true;
        }
      }
    } finally {
      if (!completer.isCompleted) completer.complete();
      if (identical(_providerAdmissionSyncCompleter, completer)) {
        _providerAdmissionSyncCompleter = null;
      }
    }
    return _providerAdmission == admitted;
  }

  Future<void> _syncProviderAdmissionTarget(
    bool admitted, {
    bool Function()? stillCurrent,
  }) async {
    if (admitted) {
      if (_pendingDismiss != null) {
        await _terminateCurrentLookup(requireNativeAck: true);
      }
      // 这个判定与本地正边沿刻意相邻、中间没有 await：上面那次严格 dismiss 在飞
      // 期间生命周期版本可能已变，那个更旧的调用方不得把门重新打开。
      if (stillCurrent != null && !stillCurrent()) return;
      // Enable ordering is intentional: Dart becomes willing to receive a hit
      // first, then the applied native bit permits semantic input consumption.
      // Until that request is applied the injected registry remains fail-closed.
      _providerAdmission = true;
    }

    bool nativeAccepted =
        !_providerAdmissionPushPending && _pushedProviderAdmission == admitted;
    if (!nativeAccepted) {
      nativeAccepted = await _pushProviderAdmission(admitted);
    }

    if (admitted && nativeAccepted) _prewarmCardIfIdle();

    if (!admitted && nativeAccepted) {
      // Disable ordering is the inverse: only an accepted/persisted native deny
      // may close the local gate. If delivery is unknown, keeping Dart open is
      // what prevents a still-allowed native owner from consuming a click and
      // publishing a hit that Dart would then discard. The same value retries.
      //
      // 拆除每次都做，不因「本地门已经是关的」而早退：路由退役要跟原生浮窗说话、
      // 可能瞬时失败，重复的 false 边沿必须重试它。
      _providerAdmission = false;
      await _terminateCurrentLookup(requireNativeAck: true);
    }
  }

  /// 查词门刚打开、还没有卡片时，把卡片宿主页预热好（建窗 + 装静态段），首次点词
  /// 不再现场付这笔冷启动账。用一个新铸的路由：它比之后任何查词的路由都旧，查词
  /// 一来自然接管原生的路由上下文；有卡片在场或查词在排队时不做——换路由上下文会
  /// 清掉在场卡片的直绘状态。宿主已装过同一版静态段时由 overlay 控制器跳过。
  void _prewarmCardIfIdle() {
    if (!_started || !_enabledNow || !_providerAdmission) return;
    if (_activeRoute != null || _pendingLookup != null || _draining) return;
    final GlobalLookupRoute route = GlobalLookupRoute.galCard(
      routeEpoch: _sessionRouteEpoch,
      lookupEpoch: ++_lookupRouteEpoch,
    );
    unawaited(GlobalLookupController.instance.prewarmGalCardStatic(route));
  }

  /// 这一位的**唯一**所有者是本类。调用方（overlay 控制器）只表达意图
  /// [setProviderAdmission]，不再自己往 [setGeometryAdmission] 传第四参——两处
  /// 各持一份台账写同一个 IPC 字会互相覆盖。发布值是两个输入的与：
  /// 「宿主已准入 native」且「Dart 此刻接得住命中」。
  bool get _effectiveNativeInputAllowed =>
      _providerAdmissionDesired && _providerAdmission;

  Future<bool> _pushProviderAdmission(bool admitted) async {
    bool accepted = false;
    try {
      // 重发完整 admission 字：mode / attachedReady 用本类缓存的已 ack 值，
      // 允许位用上面那个与。只有一条通道、一个写入者、一个字。
      final GalLookupCallResult result =
          await GalHookTextOverlayChannel.galLookupSetGeometryAdmission(
            mode: _geometryAdmissionMode,
            attachedReady: _geometryAttachedReady,
            nativeInputAllowed: _effectiveNativeInputAllowed,
          );
      // not_open 只有**负边沿**才算已接受：VoiceHookReader 在 gate 之前无条件
      // 把 desired 清成 false，所以撤销一定会被重放；而正边沿只有在真正发布到
      // 活映射之后才会被持久化（voice_hook_reader.cpp 的
      // SetLookupGeometryAdmission），not_open 不会武装替换映射。把正边沿的
      // not_open 也当成已推送，会让 _providerAdmissionPushPending 归零、后续
      // 同值 sync 直接早退——位永远上不去，整局查词静默失效。
      // 其他 error token 一律保持可重试。
      if (result.ok || (!admitted && result.error == 'not_open')) {
        _pushedProviderAdmission = admitted;
        accepted = true;
        if (result.ok && result.requestSeq > 0) {
          _geometryNativeInputAllowed = _effectiveNativeInputAllowed;
        }
      } else {
        _pushedProviderAdmission = null;
      }
      glog(
        'gal-ingame: nativeInputAllowed=$admitted '
        'request=${result.requestSeq} applied=${result.appliedSeq} '
        '-> ${result.error ?? "ok"}',
      );
    } catch (error) {
      // A MethodChannel exception has unknown delivery semantics.  Never mark
      // it as pushed: the next central sync (even with the same desired value)
      // must retry instead of returning early on the local gate.
      _pushedProviderAdmission = null;
      glog(
        'gal-ingame: nativeInputAllowed=$admitted channel_error=$error '
        '(retry pending)',
      );
    } finally {
      _providerAdmissionPushPending =
          _pushedProviderAdmission != _providerAdmissionDesired;
    }
    return accepted;
  }

  /// Drives the injected registry owner independently from lookup_enabled.
  /// Callers must close [setProviderAdmission] before excluding native so an
  /// old card/queued lookup cannot outlive the provider handoff. A successful
  /// request may still be pending in the hook until down/up/tail is neutral;
  /// the attached runner gates publication on the registry's active identity.
  Future<GalLookupCallResult> setGeometryAdmission(
    GalLookupGeometryAdmissionMode mode, {
    required bool attachedReady,
    bool Function()? stillCurrent,
  }) async {
    // 第四参已移除：允许位的唯一所有者是本类的 [setProviderAdmission]。调用方
    // 再传一份自己的台账会与它互相覆盖（两个所有者写同一个 IPC 字）。
    final bool nativeInputAllowed = _effectiveNativeInputAllowed;
    final GalLookupCallResult result =
        await GalHookTextOverlayChannel.galLookupSetGeometryAdmission(
          mode: mode,
          attachedReady: attachedReady,
          nativeInputAllowed: nativeInputAllowed,
        );
    if ((stillCurrent == null || stillCurrent()) &&
        result.ok &&
        result.requestSeq > 0) {
      _geometryAdmissionMode = mode;
      _geometryAttachedReady = attachedReady;
      _geometryNativeInputAllowed = nativeInputAllowed;
    }
    final String diagnosticState =
        '${mode.name}:$attachedReady:$nativeInputAllowed:${result.ok}:'
        '${result.error}:${result.requestSeq == result.appliedSeq}';
    final String diagnostic =
        'gal-ingame: geometryAdmission=${mode.name} '
        'attachedReady=$attachedReady nativeInputAllowed=$nativeInputAllowed '
        'request=${result.requestSeq} '
        'applied=${result.appliedSeq} -> ${result.error ?? "ok"}';
    if (_lastGeometryDiagnostic != diagnosticState) {
      _lastGeometryDiagnostic = diagnosticState;
      glog(diagnostic);
    }
    return result;
  }

  /// 设置页改完开关后调用，与 `applyHoverAutoLookupFromPreferences` 同款纪律：
  /// 漏掉这一步，开关只落了盘，本局游戏里不生效。
  Future<void> applyEnabledFromPreferences() async {
    if (!_started) return;
    await _syncEnabled();
  }

  /// 文本 hook 收到了新行身份。只有它的句子内容与当前 submit 不同
  /// 时才退役游戏内卡片。
  ///
  /// KiriKiriZ / EmbedKrkrZ 会在人物动画、renderer 重绑时重发同一句：文本环
  /// 为了语音配对与制卡必须保留那个新 line id，但 line id 本身不是句界。
  /// 若在这里无条件 terminate，会 hide + invalidate 离屏 WebView route，DOM 选区也
  /// 就随人物帧一起被刷掉。
  Future<void> onLineChanged(String? nextLine) async {
    final GalLookupHit? current = _latestSubmitHit ?? _activeHit;
    if (current == null) return;
    if (!shouldRetireGalLookupForLineChange(
      activeLine: current.line,
      nextLine: nextLine,
    )) {
      if (_sameLineReplayLoggedSubmitSeq != current.seq) {
        _sameLineReplayLoggedSubmitSeq = current.seq;
        glog('gal-ingame: same-line replay preserves route seq=${current.seq}');
      }
      return;
    }
    glog('gal-ingame: line-change retires route seq=${current.seq}');
    await _terminateCurrentLookup();
  }

  /// hook 报上来一次命中。
  ///
  /// [GalLookupHit.submit] 分流：
  ///  - false（悬停）：**不查词**，只把高亮挪到光标那个字。悬停事件是鼠标移动的
  ///    频率，每次都查词会把词典引擎打爆。
  ///  - true（点击 / hook 侧判定的悬停即查词）：走完整查词链。
  ///
  /// 「悬停要不要自动查词」由 hook 侧决定并体现在 submit 上，Dart 不再解释一遍——
  /// 两处各判一次必然漂。
  Future<void> handleHit(GalLookupHit hit) async {
    if (!_started || !_enabledNow || !_providerAdmission) {
      if (hit.submit) {
        glog(
          'gal-ingame: rejected hit seq=${hit.seq} '
          'started=$_started enabled=$_enabledNow '
          'providerAdmission=$_providerAdmission',
        );
      }
      return;
    }
    if (!hit.submit) {
      // hover 高亮已在游戏线程的 fushiLookupReport 中同步绘制；再投一张 host→hook
      // highlight 帧不仅重复，还会和查词卡争双缓冲的最新发布序。
      return;
    }
    GalLookupLatencyTrace.begin(hit);
    _latestSubmitHit = hit;
    _sameLineReplayLoggedSubmitSeq = null;
    // latest-wins：在途查词不打断，但只保留最后一次意图。代数也在入队时递增，
    // 所以当前 await 返回时就能判断自己是否已过期。
    final int generation = ++_lookupGeneration;
    final GlobalLookupRoute route = GlobalLookupRoute.galCard(
      routeEpoch: _sessionRouteEpoch,
      lookupEpoch: ++_lookupRouteEpoch,
    );
    // A new route must not inherit the previous card's physical size or a
    // queued dirty recapture. Its first bitmap is allowed only after this
    // route's overlaySize -> captureReady handshake has completed.
    _cancelRecapture();
    // 新 submit 到达即废止旧 token，而不是等旧词典 Future 返回。旧 reveal / Timer
    // 从这一行起就无法投帧；同一个 galCard surface 会由新 route 的 lookupText 首步
    // hide(notify:false) 清场。
    final GlobalLookupRoute? previousRoute = _activeRoute;
    _activeRoute = route;
    if (previousRoute != null) {
      GlobalLookupChannel.invalidateRoute(previousRoute);
    }
    _pendingLookup = (hit: hit, generation: generation, route: route);
    if (_draining) return;
    _draining = true;
    final Completer<void> drainCompleter = Completer<void>();
    _drainCompleter = drainCompleter;
    try {
      while (_pendingLookup != null) {
        final ({GalLookupHit hit, int generation, GlobalLookupRoute route})
        next = _pendingLookup!;
        _pendingLookup = null;
        await _runLookup(next.hit, next.generation, next.route);
      }
    } finally {
      _draining = false;
      if (!drainCompleter.isCompleted) drainCompleter.complete();
      if (identical(_drainCompleter, drainCompleter)) {
        _drainCompleter = null;
      }
    }
  }

  /// hook 转发的卡片内输入：严格按上报顺序丢回 runner 的既有 popup 输入注入口。
  Future<void> handleInput(GalLookupInput input) {
    if (!_providerAdmission) return Future<void>.value();
    if (input.kind == GalLookupInput.dismissOutsideKind) {
      final Completer<void> done = Completer<void>();
      _inputTail = _inputTail.then<void>(
        (_) => _runQueuedOutsideDismiss(input, done),
        onError: (Object _, StackTrace __) =>
            _runQueuedOutsideDismiss(input, done),
      );
      return done.future;
    }
    final GlobalLookupRoute? route = _activeRoute;
    final int generation = _activeLookupGeneration;
    if (_captureSuppressed ||
        !_started ||
        !_enabledNow ||
        _activeHit == null ||
        route == null) {
      if (input.kind != 0) {
        glog(
          'gal-ingame: input DROP seq=${input.seq} kind=${input.kind} '
          'at=entry_gate',
        );
      }
      return Future<void>.value();
    }
    final Completer<void> done = Completer<void>();
    _inputTail = _inputTail.then<void>(
      (_) => _runQueuedInput(input, generation, route, done),
      onError: (Object _, StackTrace __) =>
          _runQueuedInput(input, generation, route, done),
    );
    return done.future;
  }

  Future<void> _runQueuedOutsideDismiss(
    GalLookupInput input,
    Completer<void> done,
  ) async {
    try {
      // This is a session control event, not route-scoped WebView input.  The
      // visible bitmap may have been followed by a newer hit before the event
      // crosses native -> Dart; always retire the lookup that is current when
      // this ordered control operation executes.
      if (_started) await _terminateCurrentLookup();
      if (!done.isCompleted) done.complete();
    } catch (error, stackTrace) {
      glog(
        'gal-ingame: outside dismiss seq=${input.seq} EXCEPTION '
        '$error\n$stackTrace',
      );
      if (!done.isCompleted) done.complete();
    }
  }

  Future<void> _runQueuedInput(
    GalLookupInput input,
    int generation,
    GlobalLookupRoute route,
    Completer<void> done,
  ) async {
    try {
      await _forwardInput(input, generation, route);
      if (!done.isCompleted) done.complete();
    } on Exception catch (error, stackTrace) {
      glog(
        'gal-ingame: input kind=${input.kind} EXCEPTION $error\n$stackTrace',
      );
      if (!done.isCompleted) done.complete();
    }
  }

  Future<void> _forwardInput(
    GalLookupInput input,
    int generation,
    GlobalLookupRoute route,
  ) async {
    // 卡片已经从游戏渲染树隐藏，采样期间迟到/排队的输入没有合法命中目标；继续注入
    // 只会在不可见 DOM 上触发按钮或滚轮，并制造一张本不该在截图中途恢复的 dirty 帧。
    if (_captureSuppressed || !_isCurrentLookup(generation, route)) {
      if (input.kind != 0) {
        glog(
          'gal-ingame: input DROP seq=${input.seq} kind=${input.kind} '
          'at=queue_gate',
        );
      }
      return;
    }

    final GalLookupCallResult result =
        await GalHookTextOverlayChannel.galLookupInput(input);
    if (!result.ok) {
      glog('gal-ingame: input kind=${input.kind} FAILED ${result.error}');
      return;
    }
    if (!_isCurrentLookup(generation, route)) {
      if (input.kind != 0) {
        glog(
          'gal-ingame: input DROP seq=${input.seq} kind=${input.kind} '
          'at=reply_gate',
        );
      }
      return;
    }

    // SendMouseInput 的回执只证明事件已入 WebView2，不证明 renderer 已完成布局/绘制。
    // 实际重抓严格等待 host 的 route-stamped、双-rAF `galFrameDirty`；否则这里立即
    // CapturePreview 仍可能拿到输入前的旧帧。leftDown/up 的顺序由 [_inputTail]
    // 保证，host 的多个 dirty 再由 [_scheduleRecapture] 单帧合并。
  }

  /// 给离屏 host/bridge 的 paint-ready 信号使用。调用方必须带原始 route；旧代即便
  /// 在异步制卡、收藏或嵌套查词完成后迟到，也只能在这里被丢弃，绝不刷新新卡。
  void markRoutedDirty(GlobalLookupRoute route) {
    final int generation = _activeLookupGeneration;
    if (!_isCurrentLookup(generation, route)) return;
    // composition HWND 上屏后 DOM 与滚动由 WebView2 自己以显示器刷新率合成。继续响应
    // galFrameDirty 只会无意义地重走压缩截图回退，并把 60Hz 输入拖回约 6 FPS。
    if (_directSurfaceActive) return;
    _scheduleRecapture(generation, route);
  }

  /// 为游戏内 popup 发起的一次场景截图获取可见性 lease。
  ///
  /// acquire 只有在 hook 明确 ack「卡片 + 高亮均已从游戏渲染树隐藏」后才成功；
  /// timeout/错误具有“可能已隐藏但回执丢失”的歧义，因此失败也会走同一恢复补偿，
  /// 随后抛出专用异常让 mining fail-closed，绝不在未知状态下继续 WGC。
  Future<GalHookCaptureLease> acquireMiningCaptureLease() async {
    final GalLookupHit? hit = _activeHit;
    final GlobalLookupRoute? route = _activeRoute;
    final int generation = _activeLookupGeneration;
    if (hit == null || route == null || !_isCurrentLookup(generation, route)) {
      throw const GalHookCaptureSuppressionException(
        'the in-game lookup card is no longer current',
      );
    }
    if (_captureSuppressed) {
      // GalHookMiningCoordinator 已串行化作业；命中这里意味着绕过了那条唯一入口。
      // 绝不让第二个调用在第一个 suspend ack 之前开始采样。
      throw const GalHookCaptureSuppressionException(
        'another game-window capture is already active',
      );
    }

    final int leaseEpoch = ++_captureLeaseEpoch;
    _captureSuppressed = true;
    _captureSuppressedSeq = hit.seq;
    _captureSuppressedSessionEpoch = _sessionRouteEpoch;
    // 保留尺寸与 route/DOM，只停掉待执行的位图重抓。dirty 留真，使 release 能把
    // 捕获期间发生的滚轮、按钮状态、新 reveal 合成一次最新帧恢复。
    _recaptureTurn?.cancel();
    _recaptureTurn = null;
    _recaptureDirty = true;

    try {
      final GalLookupCallResult result =
          await GalHookTextOverlayChannel.galLookupSuspendForCapture(hit.seq);
      if (!result.explicitOk) {
        throw GalHookCaptureSuppressionException(
          'native capture suspend failed: '
          '${result.error ?? "malformed_reply"}',
        );
      }
      // BUG-2922 — the direct composition card is NOT hidden here. It is a
      // separate top-level HWND (owned by the game, never the game's child),
      // and every game-window capture path is per-window: WGC CreateForWindow
      // and the PrintWindow fallback render only the target window's own
      // visual, never another top-level window stacked above it (probed: an
      // owned topmost popup over the window stays out of the WGC frame while
      // it is on screen). Hiding it only made the card blink off and back on
      // for every mining click. The hook ack above still hides what really
      // lives in the game render tree: the bitmap-fallback card and the term
      // highlight.
      return _GalIngameCaptureLease(
        () => _releaseMiningCaptureLease(leaseEpoch),
      );
    } catch (error) {
      // 回执失败不等于 hook 没执行：可能是“已隐藏，ack 超时”。无条件跑恢复，
      // 同时保持 fail-closed（异常继续抛，调用方不会截图）。
      await _releaseMiningCaptureLease(leaseEpoch);
      if (error is GalHookCaptureSuppressionException) rethrow;
      throw GalHookCaptureSuppressionException(
        'native capture suspend threw: $error',
      );
    }
  }

  Future<void> _releaseMiningCaptureLease(int leaseEpoch) async {
    if (!_captureSuppressed || leaseEpoch != _captureLeaseEpoch) return;
    final int? suspendedSeq = _captureSuppressedSeq;
    final int suspendedSessionEpoch = _captureSuppressedSessionEpoch;
    _captureSuppressed = false;
    _captureSuppressedSeq = null;

    try {
      final GalLookupHit? hit = _activeHit;
      final GlobalLookupRoute? route = _activeRoute;
      final int generation = _activeLookupGeneration;
      if (hit != null &&
          route != null &&
          _isCurrentLookup(generation, route) &&
          _cardPhysicalWidth > 0 &&
          _cardPhysicalHeight > 0) {
        // 恢复“现在仍最新”的 route，不保存/复活 acquire 时那张旧卡。新查询若在采样
        // 期间完成，这里投的是新卡；若尚未 reveal，其回调稍后会自行投第一帧。
        _recaptureDirty = true;
        if (!_recaptureInFlight) await _drainRecapture();
        return;
      }

      if (route != null && _isCurrentLookup(generation, route)) {
        // 新 route 仍在查词或尚未完成尺寸握手。保持 native suppress，等它自己的
        // reveal/present 解除；现在投旧尺寸会把上一张卡闪回。
        return;
      }

      // 当前 route 已结束时没有后续 full present 可以解除 native suppress。只有同一
      // 会话才用原 seq 发普通 dismiss 做幂等清理；跨会话旧 lease 不能误伤新 mapping。
      if (suspendedSeq != null && suspendedSessionEpoch == _sessionRouteEpoch) {
        final GalLookupCallResult result =
            await GalHookTextOverlayChannel.galLookupDismiss(suspendedSeq);
        final ({int seq, int routeEpoch}) pending = (
          seq: suspendedSeq,
          routeEpoch: suspendedSessionEpoch,
        );
        if ((result.explicitOk ||
                _nativeLookupConsumerUnavailable(result.error)) &&
            _pendingDismiss == pending) {
          _pendingDismiss = null;
        } else if (!result.explicitOk &&
            !_nativeLookupConsumerUnavailable(result.error)) {
          _pendingDismiss = pending;
          _providerAdmission = false;
        }
        glog(
          'gal-ingame: capture restore dismiss seq=$suspendedSeq '
          '-> ${result.error ?? (result.explicitOk ? "ok" : "malformed_reply")}',
        );
      }
    } on Exception catch (error, stackTrace) {
      // release 位于 capture 的 finally；它绝不能用恢复异常覆盖“已成功采到的像素”，
      // 更不能让 acquire 失败被 GIF 的普通 fail-open 路径吞掉。记录后尽力发普通
      // dismiss 清掉 native suppress；下一次查询仍可按正常 full present 重建卡片。
      glog('gal-ingame: capture restore EXCEPTION $error\n$stackTrace');
      if (suspendedSeq != null && suspendedSessionEpoch == _sessionRouteEpoch) {
        final ({int seq, int routeEpoch}) pending = (
          seq: suspendedSeq,
          routeEpoch: suspendedSessionEpoch,
        );
        _pendingDismiss = pending;
        _providerAdmission = false;
        try {
          final GalLookupCallResult result =
              await GalHookTextOverlayChannel.galLookupDismiss(suspendedSeq);
          if ((result.explicitOk ||
                  _nativeLookupConsumerUnavailable(result.error)) &&
              _pendingDismiss == pending) {
            _pendingDismiss = null;
          }
        } catch (_) {}
      }
    }
  }

  // ── 内部 ──────────────────────────────────────────────────────────────────

  bool get _enabledNow => _sessionActive && _readEnabledPreference();

  static bool _nativeLookupConsumerUnavailable(String? error) {
    return error == 'not_open' ||
        error == 'no_lookup_region' ||
        error == 'lookup_disabled';
  }

  bool _readEnabledPreference() {
    final GalIngameLookupPreferenceReader? reader = _preferenceReader;
    if (reader != null) {
      return reader(
            enabledPreferenceKey,
            defaultValue: PreferencesRepository.galIngameLookupEnabledDefault,
          ) ==
          true;
    }
    final AppModel? model = _appModel;
    if (model == null) return false;
    // galgame 会话只在 AppModel 初始化完成后由界面发起，偏好已装载：直接读用户设置，
    // 不靠异常问「装载了没有」再给默认（BUG-207 一类）。
    return model.prefsRepo.galIngameLookupEnabled;
  }

  Future<void> _syncEnabled() async {
    _enableSyncPending = true;
    final Completer<void>? activeDrain = _enableSyncCompleter;
    if (activeDrain != null) {
      await activeDrain.future;
      // 解决 drain 已看到 pending=false、但尚未清掉 completer 时的
      // lost-wakeup 窗口：新调用者在这个窗口置 pending 后，醒来必须
      // 自己再开一轮，不能把最后一个意图留在队列里。
      if (_enableSyncPending) await _syncEnabled();
      return;
    }

    final Completer<void> drain = Completer<void>();
    _enableSyncCompleter = drain;
    try {
      while (_enableSyncPending) {
        _enableSyncPending = false;
        final bool desired = _enabledNow;
        final int generation = ++_enableSyncGeneration;
        if (!desired) {
          await _terminateCurrentLookup();
        }
        if (generation != _enableSyncGeneration) continue;
        if (desired != _enabledNow) {
          _enableSyncPending = true;
          continue;
        }

        // A real state edge/retry is always sent. Mapping-generation replay is
        // lower-layer state owned by VoiceHookReader::Open, which carries the
        // last desired value into a replacement shared-memory segment.
        final GalLookupCallResult result =
            await GalHookTextOverlayChannel.galLookupSetEnabled(desired);
        if (generation != _enableSyncGeneration) continue;

        final bool latestDesired = _enabledNow;
        final bool acknowledged =
            result.explicitOk ||
            (!desired && _nativeLookupConsumerUnavailable(result.error));
        if (acknowledged && desired == latestDesired) {
          _pushedEnabled = desired;
        }
        // On failure keep the last acknowledged value. In particular, a failed
        // disable must remain distinguishable from a confirmed false reply so
        // the next same-state sync retries instead of assuming the shield closed.
        glog(
          'gal-ingame: setEnabled=$desired session=$_sessionActive '
          '-> ${result.error ?? "ok"}',
        );

        if (desired != latestDesired) {
          _enableSyncPending = true;
          continue;
        }
        if (!desired) await _finishDisableRouting(generation);
      }
    } catch (error) {
      // owner 依旧把异常抛给调用者；Completer 只是唤醒同期进来的
      // waiters，不再单独 completeError，避免没有 waiter 时制造未处理的异步错误。
      if (!drain.isCompleted) drain.complete();
      rethrow;
    } finally {
      if (identical(_enableSyncCompleter, drain)) {
        _enableSyncCompleter = null;
      }
      if (!drain.isCompleted) drain.complete();
    }
  }

  Future<void> _finishDisableRouting(int enableGeneration) async {
    final Future<void>? draining = _drainCompleter?.future;
    if (draining != null) await draining;
    if (enableGeneration != _enableSyncGeneration || _enabledNow) return;
    // 严格顺序：旧 route 仍有效时先 hide；native 回执后再 invalidate。全局没有
    // 可变 target，因此 disable 不可能把迟到 render/reveal 改道成桌面第二弹窗。
    await _hideThenInvalidateActiveRoute();
  }

  /// 真查词：把「从命中字起的一段」交给 app 既有查词链。
  ///
  /// 查询串用共享的 [lookupQueryFromIndex]（与 texthooker 逐字查词同一份）：引擎按
  /// 查询串做最长匹配并回报 `bestLength`，所以点「永」命中「永遠」、点「遠」能单独
  /// 查到「遠」。整行原样当作 `sentence`给制卡上下文；内嵌卡不显示顶部整句横幅。
  static const int _kCardBitmapBytes = 8 * 1024 * 1024;
  static const double _kCardViewportFraction = 0.6;

  void _applyCardSizeCap(GalLookupHit hit) {
    if (hit.viewW <= 0 || hit.viewH <= 0) {
      _rootPlacement = null;
      GlobalLookupController.instance.setPhysicalCap();
      return;
    }
    // 卡片**尺寸**的上界同时受两个容器约束，取两者的下界：
    //   * 直连覆盖窗：卡片是屏幕空间的真实窗口，容器是游戏**客户区**物理像素；
    //   * 位图回退：卡片被画进**画布**(primaryLayer)，1 卡片像素 = 1 画布像素，
    //     所以容器是画布本身。
    // 本次查词会走哪条路要等 present 回执才知道，而 cap 必须在 present 之前定死。
    // 取下界就不需要这份知识——不必按上一次的模式猜，也就没有那个特例分支。
    //
    // 只按画布算的后果是：放大运行的游戏里客户区远大于画布，卡片被系统性压小
    // （真机 1280x720 画布 / 1902x1069 客户区 → 纵向钉死 0.6×720 = 432 物理像素），
    // 用户把「最大高度」调多大都不生效（BUG-2066）。
    //
    // 客户区是 runner 随**每一条 hit** 现量现报的（[GalLookupHit.clientW]），不是会话
    // 级缓存：所以本局第一次查词就已按客户区口径出卡，玩家中途全屏↔窗口化也在下一次
    // 查词立刻跟上，不存在读到上一次 present 旧值的窗口。量不到（0）时退回画布口径。
    final int clientW = hit.clientW > 0 ? hit.clientW : hit.viewW;
    final int clientH = hit.clientH > 0 ? hit.clientH : hit.viewH;
    double w = math.min(clientW * _kCardViewportFraction, hit.viewW.toDouble());
    double h = math.min(clientH * _kCardViewportFraction, hit.viewH.toDouble());
    const int budgetPixels = _kCardBitmapBytes ~/ 4;
    final double area = w * h;
    if (area > budgetPixels) {
      final double shrink = math.sqrt(budgetPixels / area);
      w *= shrink;
      h *= shrink;
    }
    final int capW = w.floor();
    final int capH = h.floor();
    // anchor 是**画布**坐标（位图回退路径按它把卡片贴进 primaryLayer），解它必须用
    // 卡片在画布域的实际占位。位图是 1:1 贴的，所以那个占位就是 capW/capH 本身——
    // 上面的 min 已经保证 capW <= viewW、capH <= viewH，夹取区间恒非空。
    // 用另一份「画布口径」的尺寸去解 anchor 会让两者错开：卡片按 cap 大小画，位置却按
    // 一个更小的矩形夹，右/下边就会溢出画布。
    //
    // BUG-2082 — the cap-sized root decides WHICH side of the glyph the card
    // lives on (above when the line sits near the bottom) and pins the edge that
    // touches the glyph. The rendered body is usually far shorter than the cap
    // (8 MB budget → 1087 px tall at 4K vs ~770 px of content); anchoring the
    // far edge left a 300 px gap between card and line. The root's top-left is
    // recomputed from that pinned edge on every reveal (see _drainRecapture),
    // so the card hugs the line at any content height while the layout origin
    // handed to the cascade still starts from the conservative cap-sized box.
    final GalRootPlacement placement = _resolveRootPlacement(hit, capW, capH);
    _rootPlacement = placement;
    final ({int x, int y}) capOrigin = resolveGalRootTopLeft(
      placement,
      capH,
      hit.viewH,
    );
    GlobalLookupController.instance.setPhysicalCap(
      width: capW,
      height: capH,
      // 布局工作区与 workOrigin **必须同域**。origin 是 _resolveAnchor 在**画布**坐标
      // 系里解出来的根卡原点（也正是投给 native 的 anchor 的域），所以工作区也只能是
      // 画布尺寸。把它换成客户区尺寸会让级联子卡的 spaceRight/spaceBelow 判定系统性
      // 偏乐观：放大运行时工作区变成 1902x1069，而原点的上界仍 <= 1280x720。
      // 这一对是**布局视口**，与上面的 width/height（卡片尺寸上界，屏幕物理像素）
      // 是两件事，不要因为改动前它们碰巧同源就再合到一起。
      workWidth: hit.viewW,
      workHeight: hit.viewH,
      workOriginX: capOrigin.x,
      workOriginY: capOrigin.y,
    );
  }

  /// 根卡贴字形的边：cap 尺寸决定卡片落在字形**哪一侧**（以及水平 clamp），不动点
  /// 则直接由字形算——翻到上方取「字形顶 − 间距」（卡底边），放下方取「字形底 +
  /// 间距」（卡顶边）。
  ///
  /// 侧别只能取 [computeFrameRect] 自己算的 `showBelow`，**不许**拿它返回的坐标反推。
  /// 那个坐标经过两道夹子（`screenBorderPadding` 的 centerY clamp，以及这里的
  /// `[0, viewH - capH]`），而 cap 高度又常常远超锚侧空间：卡片明明放在下方，夹子
  /// 却把 top 拽到 `viewH - capH` 之上，反推出来就是「above」，edgeY 随之变成视口
  /// 底边——与字形完全脱钩，正是 BUG-2082 要消灭的那段空隙的镜像形态。
  GalRootPlacement _resolveRootPlacement(GalLookupHit hit, int capW, int capH) {
    final ({({int x, int y}) anchor, bool showBelow}) solution = _solveAnchor(
      hit,
      capW,
      capH,
    );
    final bool above = !solution.showBelow;
    return (
      x: solution.anchor.x,
      edgeY: above
          ? hit.glyphY - _kCardGap
          : hit.glyphY + hit.glyphH + _kCardGap,
      above: above,
    );
  }

  Future<void> _runLookup(
    GalLookupHit hit,
    int generation,
    GlobalLookupRoute route,
  ) async {
    if (!_isCurrentLookup(generation, route)) return;
    GalLookupLatencyTrace.mark(GalLookupLatencyStage.run);
    final String query = lookupQueryFromIndex(hit.line, hit.charIndex);
    if (query.isEmpty) {
      GalLookupLatencyTrace.finish('empty-query');
      if (_isCurrentLookup(generation, route)) {
        await _terminateCurrentLookup();
      }
      return;
    }
    if (!hit.hasConsistentCharCount) {
      // 不丢弃（下标本身已经过范围校验），但必须留痕：这是「两侧字符计数单位漂了」
      // 的唯一早期信号，静默下去只会表现成「高亮总是偏几个字」。
      glog(
        'gal-ingame: charCount mismatch seq=${hit.seq} '
        'reported=${hit.charCount} actual=${hit.line.length}',
      );
    }
    // 必须在进入 lookupText 前挂上 active token：host 的 overlaySize/reveal 可以在
    // lookupText Future 返回前已经到达。generation 门会拒绝后来新 submit 已作废的旧回调。
    _activeHit = hit;
    _activeLookupGeneration = generation;
    _applyCardSizeCap(hit);
    glog(
      'gal-ingame: lookup seq=${hit.seq} idx=${hit.charIndex} '
      'query="$query"',
    );
    final bool taken = await GlobalLookupChannel.runWithRoute(route, () {
      final GalIngameLookupRunner? lookupRunner = _lookupRunner;
      if (lookupRunner != null) return lookupRunner(query, hit);
      return GlobalLookupController.instance.lookupText(
        query,
        sentence: hit.line,
        hostModule: ModuleId.games,
        miningHandler: _miningResolver?.call(
          hit.line,
          textGeneration: hit.textGeneration > 0 ? hit.textGeneration : null,
        ),
      );
    });
    if (!_isCurrentLookup(generation, route)) {
      return;
    }
    if (!taken) {
      glog('gal-ingame: overlay refused lookup seq=${hit.seq}');
      GalLookupLatencyTrace.finish('refused');
      await _terminateCurrentLookup();
      return;
    }
  }

  /// 覆盖窗回报「卡片已渲染、尺寸已定」（物理 px）→ 投帧。
  ///
  /// 只接受当前 lookup generation 的 reveal；新 submit 已经到达时，旧 WebView 的迟到尺寸
  /// 绝不能投进游戏。
  void _onOverlayRevealed(
    GlobalLookupRoute route,
    int physicalWidth,
    int physicalHeight,
    int physicalDx,
    int physicalDy,
    int physicalRootHeight,
  ) {
    final GalLookupHit? hit = _activeHit;
    if (hit == null || !_enabledNow) return;
    if (!_isCurrentLookup(_activeLookupGeneration, route)) return;
    if (physicalWidth <= 0 || physicalHeight <= 0) return;
    _cardPhysicalWidth = physicalWidth;
    _cardPhysicalHeight = physicalHeight;
    _cardPhysicalDx = physicalDx;
    _cardPhysicalDy = physicalDy;
    // BUG-2082 — root height from the host; a host that predates the field
    // reports 0, and the first reveal's union IS the root (no children yet).
    _rootPhysicalHeight = physicalRootHeight > 0
        ? physicalRootHeight
        : (_rootPhysicalHeight > 0 ? _rootPhysicalHeight : physicalHeight);
    final int rootHeight = _rootPhysicalHeight;
    glog(
      'gal-ingame: rendered seq=${hit.seq} '
      'card=${physicalWidth}x$physicalHeight root=$rootHeight',
    );
    _scheduleRecapture(_activeLookupGeneration, route);
  }

  void _scheduleRecapture(int generation, GlobalLookupRoute route) {
    if (!_isCurrentLookup(generation, route)) return;
    if (_cardPhysicalWidth <= 0 || _cardPhysicalHeight <= 0) return;
    _recaptureDirty = true;
    if (_captureSuppressed) return;
    if (_recaptureInFlight || _recaptureTurn != null) return;
    _recaptureTurn = Timer(Duration.zero, () {
      _recaptureTurn = null;
      unawaited(_drainRecapture());
    });
  }

  Future<void> _drainRecapture() async {
    if (_captureSuppressed || _recaptureInFlight || !_recaptureDirty) return;
    _recaptureInFlight = true;
    _recaptureDirty = false;
    try {
      final GalLookupHit? hit = _activeHit;
      final GlobalLookupRoute? route = _activeRoute;
      final int generation = _activeLookupGeneration;
      final int physicalWidth = _cardPhysicalWidth;
      final int physicalHeight = _cardPhysicalHeight;
      if (hit == null ||
          route == null ||
          physicalWidth <= 0 ||
          physicalHeight <= 0) {
        return;
      }
      if (!_isCurrentLookup(generation, route)) return;
      final int start = hit.charIndex;
      final int len = _highlightLength(hit);
      final GalRootPlacement? placement = _rootPlacement;
      final ({int x, int y}) rootAnchor = placement == null
          ? _resolveAnchor(hit, physicalWidth, physicalHeight)
          : resolveGalRootTopLeft(
              placement,
              _rootPhysicalHeight > 0 ? _rootPhysicalHeight : physicalHeight,
              hit.viewH,
            );
      final ({int x, int y}) anchor = offsetGalLookupAnchor(
        rootAnchor,
        _cardPhysicalDx,
        _cardPhysicalDy,
      );
      if (!_recaptureTraceLogged) {
        _recaptureTraceLogged = true;
        glog(
          'gal-ingame: present seq=${hit.seq} '
          'anchor=(${anchor.x},${anchor.y}) '
          'card=${physicalWidth}x$physicalHeight hl=$start+$len',
        );
      }
      await _present(hit, anchor, start, len, generation, route);
    } finally {
      _recaptureInFlight = false;
      if (_directSurfaceActive) {
        _recaptureDirty = false;
      } else {
        // 输入/bridge 在 CapturePreview 期间又把页面改脏：下一 turn 再抓一张，既给
        // WebView compositor 提交绘制的机会，也避免在一个 async while 里自旋。
        final GlobalLookupRoute? route = _activeRoute;
        if (!_captureSuppressed && _recaptureDirty && route != null) {
          _scheduleRecapture(_activeLookupGeneration, route);
        }
      }
    }
  }

  void _cancelRecapture() {
    _recaptureTurn?.cancel();
    _recaptureTurn = null;
    _recaptureDirty = false;
    _directSurfaceActive = false;
    _recaptureTraceLogged = false;
    _cardPhysicalWidth = 0;
    _cardPhysicalHeight = 0;
    _cardPhysicalDx = 0;
    _cardPhysicalDy = 0;
    _rootPlacement = null;
    _rootPhysicalHeight = 0;
    // 客户区不需要在这里（或任何地方）失效：它不再是被缓存的会话级事实，而是随每条
    // hit 现量现报的瞬时事实（[GalLookupHit.clientW]）。
  }

  Future<void> _present(
    GalLookupHit hit,
    ({int x, int y}) anchor,
    int highlightStart,
    int highlightLen,
    int generation,
    GlobalLookupRoute route,
  ) async {
    if (_captureSuppressed || !_isCurrentLookup(generation, route)) return;
    final GalLookupCallResult result =
        await GalHookTextOverlayChannel.galLookupPresent(
          seq: hit.seq,
          anchorX: anchor.x,
          anchorY: anchor.y,
          highlightStart: highlightStart,
          highlightLen: highlightLen,
          cardWidth: _cardPhysicalWidth,
          cardHeight: _cardPhysicalHeight,
          viewWidth: hit.viewW,
          viewHeight: hit.viewH,
          glyphX: hit.glyphX,
          glyphY: hit.glyphY,
          glyphW: hit.glyphW,
          glyphH: hit.glyphH,
        );
    if (_captureSuppressed || !_isCurrentLookup(generation, route)) return;
    if (!result.ok) {
      glog('gal-ingame: present seq=${hit.seq} FAILED ${result.error}');
      GalLookupLatencyTrace.finish('present-failed');
      return;
    }
    GalLookupLatencyTrace.mark(
      GalLookupLatencyStage.presented,
      detail: result.directSurface ? 'surface=direct' : 'surface=bitmap',
    );
    GalLookupLatencyTrace.finish('ok');
    // A successful present is the authoritative mode transition. In
    // particular, direct composition may become unavailable after a mining
    // hide; a successful bitmap fallback must re-enable dirty recaptures.
    _directSurfaceActive = result.directSurface;
    if (_directSurfaceActive) {
      _recaptureDirty = false;
      glog('gal-ingame: direct WebView surface active seq=${hit.seq}');
      // BUG-2921 — nested child cards must be laid out in the domain the card
      // actually lives in: the game client area around the runner-placed root.
      final int? rootClientX = result.rootClientX;
      final int? rootClientY = result.rootClientY;
      if (rootClientX != null && rootClientY != null) {
        GlobalLookupController.instance.adoptGalDirectLayoutViewport(
          route: route,
          clientWidth: result.clientWidth > 0
              ? result.clientWidth
              : hit.clientW,
          clientHeight: result.clientHeight > 0
              ? result.clientHeight
              : hit.clientH,
          rootClientX: rootClientX,
          rootClientY: rootClientY,
        );
      }
      // BUG-2087 — the direct route hands the card to the host-owned surface
      // and only writes a dismiss frame to the hook, so the looked-up term's
      // highlight range never reached the engine side. Send the pixel-free
      // highlight-only frame so adapters that paint their own highlight (SGRE
      // hover/term highlight window) can mark the term while the card is up.
      if (highlightLen > 0) {
        final GalLookupCallResult highlight =
            await GalHookTextOverlayChannel.galLookupPresentHighlight(
              seq: hit.seq,
              anchorX: anchor.x,
              anchorY: anchor.y,
              highlightStart: highlightStart,
              highlightLen: highlightLen,
            );
        if (!highlight.ok) {
          glog(
            'gal-ingame: term highlight seq=${hit.seq} FAILED '
            '${highlight.error}',
          );
        }
      }
    }
    if (result.clamped) {
      glog(
        'gal-ingame: present seq=${hit.seq} CLAMPED to '
        '${result.width}x${result.height}',
      );
    }
  }

  Future<void> _onOverlayHidden(GlobalLookupRoute route) async {
    if (!_acceptsRoute(route)) return;
    await _terminateCurrentLookup();
  }

  /// Ends the current gal lookup on both surfaces.
  ///
  /// The game Layer is dismissed first; the off-screen Fushi popup is then
  /// hidden while its immutable route is still valid, and only after native has
  /// accepted that hide do we retire the token. Invalidating first would make
  /// the channel boundary drop the hide and leave a stale WebView frame capable
  /// of reappearing. This is used for line changes, empty/refused lookups,
  /// genuine popup dismissal, session disable and test shutdown alike.
  Future<void> _terminateCurrentLookup({bool requireNativeAck = false}) async {
    GalLookupLatencyTrace.finish('terminated');
    final GlobalLookupRoute? route = _activeRoute;
    final GalLookupHit? hit = _latestSubmitHit ?? _activeHit;
    final ({int seq, int routeEpoch})? pending = _pendingDismiss;
    final ({int seq, int routeEpoch})? dismiss = hit != null
        ? (seq: hit.seq, routeEpoch: route?.routeEpoch ?? _sessionRouteEpoch)
        : pending;
    _lookupGeneration++;
    _activeHit = null;
    _activeLookupGeneration = 0;
    _latestSubmitHit = null;
    _sameLineReplayLoggedSubmitSeq = null;
    _pendingLookup = null;
    _cancelRecapture();
    try {
      if (dismiss != null && dismiss.routeEpoch != _sessionRouteEpoch) {
        // The mapping namespace has already changed. Writing this recycled hit
        // sequence through the current Reader could dismiss a new game's first
        // lookup, so the only safe retirement left is local route invalidation.
        if (_pendingDismiss == dismiss) _pendingDismiss = null;
        glog(
          'gal-ingame: drop stale dismiss seq=${dismiss.seq} '
          'route=${dismiss.routeEpoch} current=$_sessionRouteEpoch',
        );
      } else if (dismiss != null && !_captureSuppressed) {
        _pendingDismiss = dismiss;
        try {
          final GalLookupCallResult result =
              await GalHookTextOverlayChannel.galLookupDismiss(dismiss.seq);
          final bool acknowledged =
              result.explicitOk ||
              _nativeLookupConsumerUnavailable(result.error);
          glog(
            'gal-ingame: dismiss seq=${dismiss.seq} -> '
            '${result.error ?? (result.explicitOk ? "ok" : "malformed_reply")}',
          );
          if (acknowledged && _pendingDismiss == dismiss) {
            _pendingDismiss = null;
          } else {
            _providerAdmission = false;
            if (requireNativeAck) {
              throw GalLookupDismissUnacknowledged(
                'native lookup dismiss was not acknowledged: '
                '${result.error ?? "malformed_reply"}',
              );
            }
          }
        } catch (error, stackTrace) {
          _providerAdmission = false;
          if (requireNativeAck) rethrow;
          glog(
            'gal-ingame: dismiss seq=${dismiss.seq} EXCEPTION '
            '$error\n$stackTrace',
          );
        }
      } else if (dismiss != null) {
        // capture-suppress 已经把 card/highlight 收掉；此刻普通 dismiss 会提前解除
        // native 的持续 suppress，让 WGC 采样后半段重新吃到 hover 高亮。lease release
        // 会在截图结束后做同会话 dismiss 补偿。
        _pendingDismiss = dismiss;
        _providerAdmission = false;
        glog(
          'gal-ingame: defer dismiss seq=${dismiss.seq} until capture release',
        );
        if (requireNativeAck) {
          throw const GalLookupDismissUnacknowledged(
            'native lookup dismiss is deferred for capture',
          );
        }
      }
    } finally {
      await _hideThenInvalidateRoute(route);
    }
  }

  /// 命中高亮跨度（UTF-16）= 引擎匹配长度 `bestLength`，钳进行尾。
  ///
  /// 与弹窗内高亮、剪贴板面板横幅高亮同一真值口径；引擎没给（无结果）时退回光标那
  /// 一个字素簇，绝不给 0 —— 0 会让游戏里「点了没反应」。
  int _highlightLength(GalLookupHit hit) {
    final int bestLength = GlobalLookupController.instance.rootBestLength;
    final int remaining = hit.line.length - hit.charIndex;
    if (bestLength <= 0) return _graphemeLengthAt(hit.line, hit.charIndex);
    return bestLength > remaining ? remaining : bestLength;
  }

  bool _acceptsRoute(GlobalLookupRoute route) =>
      route == _activeRoute && GlobalLookupChannel.isRouteValid(route);

  bool _isCurrentLookup(int generation, GlobalLookupRoute route) =>
      _started &&
      _enabledNow &&
      _providerAdmission &&
      generation == _lookupGeneration &&
      _acceptsRoute(route);

  Future<void> _hideThenInvalidateActiveRoute() async {
    await _hideThenInvalidateRoute(_activeRoute);
  }

  Future<void> _hideThenInvalidateRoute(GlobalLookupRoute? route) async {
    if (route == null) {
      if (_activeRoute == null) {
        GlobalLookupController.instance.setPhysicalCap();
      }
      return;
    }
    try {
      await GlobalLookupChannel.runWithRoute(
        route,
        () => GlobalLookupChannel.hide(notify: false),
      );
    } finally {
      // hide() 是尽力而为的视觉收尾，WebView2 崩溃 / 窗口已销毁时会抛
      // PlatformException；作废 route 是账本，必须无条件发生。写在 await 之后就会
      // 被跳过：_activeRoute 残留非空 ⇒ P5 的独占手柄路由 hasVisiblePopup() 恒真，
      // 本会话剩余时间内手柄被**全吞**（B 也被吞，app 内没有任何出路），要等下一次
      // handleHit 换新 route 或整个会话结束才自愈。
      if (_activeRoute == route) {
        GlobalLookupChannel.invalidateRoute(route);
        _activeRoute = null;
        GlobalLookupController.instance.setPhysicalCap();
      }
    }
  }

  /// 卡片左上角（primaryLayer px）。
  ///
  /// 复用公共级联定位纯函数 [computeFrameRect]：卡片放在被点字形的下方，
  /// 下方空间不够就翻到上方（这就是「避让字幕」——字形矩形本身即台词所在的那一行），
  /// 中心 X 取字形中心并 clamp 进视口。**不另写一套定位**。
  ///
  /// 之后再夹一次 `[0, view - card]`：[computeFrameRect] 在空间不足时会把**它算出来
  /// 的**宽高收缩，而我们交给游戏 Layer 的卡片尺寸是固定的，所以卡片比视口还大的
  /// 退化情形要显式贴边，否则右/下会溢出到视口外被裁掉。
  /// 测试入口：定位算法必须被**直接**测到，不许在测试里转写一份。
  ///
  /// 这条不是洁癖。本次改造里 replay 的判据就是「参照实现」，生产代码的收卡判据改完
  /// 之后它照样绿——那种绿只证明参照实现自洽。定位算法同理：转写一份就等于把 bug
  /// 复制两遍，然后互相验证说没问题。
  /// 直接跑一次卡片尺寸上界解析（[_applyCardSizeCap]）。
  ///
  /// 这一步发生在 `lookupText` **之前**，其输入只有这条 hit——没有任何会话级缓存。
  /// 测试据此验「本局第一次查词就按客户区口径出卡」，不必先造一次成功的 present。
  @visibleForTesting
  void debugApplyCardSizeCap(GalLookupHit hit) => _applyCardSizeCap(hit);

  @visibleForTesting
  ({int x, int y}) debugResolveAnchor(GalLookupHit hit, int cardW, int cardH) =>
      _resolveAnchor(hit, cardW, cardH);

  /// BUG-2082 测试入口：cap 尺寸 → 根卡贴字形的边。同样直接调生产实现。
  @visibleForTesting
  GalRootPlacement debugResolveRootPlacement(
    GalLookupHit hit,
    int capW,
    int capH,
  ) => _resolveRootPlacement(hit, capW, capH);

  ({int x, int y}) _resolveAnchor(GalLookupHit hit, int cardW, int cardH) =>
      _solveAnchor(hit, cardW, cardH).anchor;

  /// 一次定位的完整结果：夹进视口的左上角 + [computeFrameRect] 自己选的那一侧。
  ///
  /// 两个消费者（[_resolveAnchor] 的位图回退落点、[_resolveRootPlacement] 的贴边
  /// 不动点）必须读同一次计算：分成两次算或者从坐标反推侧别，就是把同一个判据写两
  /// 遍再指望它们永远一致。
  ({({int x, int y}) anchor, bool showBelow}) _solveAnchor(
    GalLookupHit hit,
    int cardW,
    int cardH,
  ) {
    if (hit.viewW <= 0 || hit.viewH <= 0) {
      // hook 没报视口（老 hook / 取不到 primaryLayer 尺寸）：退化成「字形正下方」，
      // 不猜屏幕边界。
      return (
        anchor: (x: hit.glyphX, y: hit.glyphY + hit.glyphH + _kCardGap),
        showBelow: true,
      );
    }
    final GlobalLookupFrameRect frame = computeFrameRect(
      selectionRect: hit.glyphRect,
      screenW: hit.viewW.toDouble(),
      screenH: hit.viewH.toDouble(),
      maxWidth: cardW.toDouble(),
      maxHeight: cardH.toDouble(),
      // 本样本（KiriKiri + textrender.dll）是横排；竖排排期在 P1 之后，届时由
      // profile 给出真值再传进来，不在这里猜。
      isVertical: false,
    );
    return (
      anchor: (
        x: _clampInt(frame.left.round(), 0, hit.viewW - cardW),
        y: _clampInt(frame.top.round(), 0, hit.viewH - cardH),
      ),
      showBelow: frame.showBelow,
    );
  }

  /// [index] 处**字素簇**的 UTF-16 长度（绝不劈开代理对 / 浊点 / 组合字，与
  /// texthooker 逐字命中同一粒度）。越界返回 0。
  static int _graphemeLengthAt(String text, int index) {
    if (index < 0 || index >= text.length) return 0;
    int offset = 0;
    for (final String grapheme in text.characters) {
      if (offset == index) return grapheme.length;
      if (offset > index) break;
      offset += grapheme.length;
    }
    // 下标落在某个字素簇中间（脏数据）：按一个 code unit 处理，不抛。
    return 1;
  }

  static int _clampInt(int value, int min, int max) {
    if (max < min) return min;
    if (value < min) return min;
    if (value > max) return max;
    return value;
  }
}

class _GalIngameCaptureLease implements GalHookCaptureLease {
  _GalIngameCaptureLease(this._onRelease);

  final Future<void> Function() _onRelease;
  bool _released = false;

  @override
  Future<void> release() async {
    if (_released) return;
    _released = true;
    await _onRelease();
  }
}

/// 卡片与被点字形之间的间距（primaryLayer px）。与覆盖窗 `computeFrameRect` 的
/// `popupPadding` 同量级，仅用于「hook 没报视口」的退化分支。
const int _kCardGap = 4;

/// 严格退役（`requireNativeAck`）时原生浮窗没确认这次 dismiss：回包不是 ok，或截图静默窗内
/// dismiss 被推迟。运行期状态（原生一侧此刻不收），不是编程错误：调用方按失败处理、下次边沿重试。
final class GalLookupDismissUnacknowledged implements Exception {
  const GalLookupDismissUnacknowledged(this.message);

  final String message;

  @override
  String toString() => 'GalLookupDismissUnacknowledged: $message';
}
