import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/lookup/gal_attached_measured_frame.dart';
import 'package:fushi/src/lookup/gal_lookup_surface_profile.dart';
import 'package:fushi/src/lookup/global_lookup_log.dart';
import 'package:fushi/src/mining/gal_measured_text_feed.dart';
import 'package:fushi/src/platform/gal_hook_text_overlay_channel.dart';

/// 读一个 exe 的取词面 profile 存档的原值（[exePath] 是规范化后的 exe 路径；
/// `galgame_lookup_surfaces` 表里的键由 [GalLookupSurfaceProfileV1.storeKeyForExePath]
/// 在读写口里派生）。读写口只认 exe、不收任意键：注入的是「这一族 profile」的读写，
/// 不是整张状态表。
typedef GalAttachedProfileReader = Object? Function(String exePath);

/// 写一个 exe 的取词面 profile 存档（同 [GalAttachedProfileReader]）。
typedef GalAttachedProfileWriter =
    Future<void> Function(String exePath, Object? value);
typedef GalAttachedLayoutBuilder =
    GalLookupTextLayoutV1 Function(GalLookupReferenceClientV1 referenceClient);
typedef GalAttachedLookupCallback =
    FutureOr<void> Function(GalAttachedLookupHitV19 hit);
typedef GalAttachedBeforeActivationCallback =
    Future<void> Function(
      GalLookupSurfaceMode profileMode, {
      required bool forceAttached,
    });

/// Public plan state. The enum mirrors the user-facing decision flow rather
/// than leaking runner implementation tokens.
enum GalAttachedTextStatus {
  disabled,
  resolvingTarget,
  waitingForBodyThread,
  needsRiskAcceptance,
  needsCalibration,
  calibrating,
  activeNative,
  activeAttached,
  suspended,
  fallback,
}

/// A live calibration remains open while its game surface is temporarily hidden.
enum GalAttachedCalibrationStatus { idle, preparing, ready, paused, failed }

/// Immutable identity for one visible unsafe-input consent request.
///
/// The dialog must return this exact request when committing. Otherwise a
/// dialog opened for one executable could authorize a different target that
/// became current while the dialog was open.
@immutable
class GalAttachedUnsafeRiskAcceptanceRequest {
  const GalAttachedUnsafeRiskAcceptanceRequest({
    required this.token,
    required this.target,
    required this.exePath,
    required this.exeSha256,
  });

  final int token;
  final GalAttachedSurfaceTarget target;
  final String exePath;
  final String exeSha256;
}

abstract interface class GalAttachedTextSurfacePort {
  Future<GalAttachedCallResult> inspectTarget(
    GalAttachedSurfaceTarget target, {
    String? launchExePath,
  });

  Future<GalAttachedCallResult> calibrationStart({
    required GalAttachedSurfaceTarget target,
    required GalLookupNormalizedRectV1 bodyRect,
    required GalLookupReferenceClientV1 referenceClient,
    required GalLookupTextLayoutV1 layout,
    required bool riskAccepted,
  });

  Future<GalAttachedCallResult> calibrationUpdate({
    required GalAttachedSurfaceTarget target,
    required GalLookupNormalizedRectV1 bodyRect,
    required GalAttachedCalibrationProbes probes,
  });

  Future<GalAttachedCallResult> calibrationCommit({
    required GalAttachedSurfaceTarget target,
    required GalLookupNormalizedRectV1 bodyRect,
    required GalAttachedCalibrationProbes probes,
  });

  Future<GalAttachedCallResult> calibrationCancel(
    GalAttachedSurfaceTarget target,
  );

  Future<GalAttachedCallResult> configure({
    required GalAttachedSurfaceTarget target,
    required GalLookupSurfaceVariantV1 variant,
    required GalLookupSurfaceMode mode,
    required bool riskAccepted,
  });

  Future<GalAttachedCallResult> updateText({
    required GalAttachedSurfaceTarget target,
    required String sourceText,
    required int textGeneration,
  });

  Future<GalAttachedCallResult> updateStyle({
    required GalAttachedSurfaceTarget target,
    required GalLookupTextLayoutV1 layout,
  });

  Future<GalAttachedCallResult> suspendForCapture({
    required GalAttachedSurfaceTarget target,
    required int textGeneration,
    required int captureGeneration,
  });

  Future<GalAttachedCallResult> restoreAfterCapture({
    required GalAttachedSurfaceTarget target,
    required int textGeneration,
    required int captureGeneration,
  });

  Future<GalAttachedCallResult> detach(GalAttachedSurfaceTarget target);

  /// 实测排版路线：代替 [configure]（见
  /// [GalHookTextOverlayChannel.attachedConfigureMeasured]）。
  Future<GalAttachedCallResult> configureMeasured({
    required GalAttachedSurfaceTarget target,
    required String measuredSource,
  });

  /// 实测排版路线：发布当前行与逐字几何（见
  /// [GalHookTextOverlayChannel.attachedUpdateMeasuredText]）。
  Future<GalAttachedCallResult> updateMeasuredText({
    required GalAttachedSurfaceTarget target,
    required String sourceText,
    required int textGeneration,
    required List<GalAttachedMeasuredGlyph> glyphs,
    required int clientWidth,
    required int clientHeight,
    required int clientSizeTolerance,
  });
}

class GalAttachedMethodChannelSurfacePort
    implements GalAttachedTextSurfacePort {
  const GalAttachedMethodChannelSurfacePort();

  @override
  Future<GalAttachedCallResult> inspectTarget(
    GalAttachedSurfaceTarget target, {
    String? launchExePath,
  }) => GalHookTextOverlayChannel.attachedInspectTarget(
    target,
    launchExePath: launchExePath,
  );

  @override
  Future<GalAttachedCallResult> calibrationStart({
    required GalAttachedSurfaceTarget target,
    required GalLookupNormalizedRectV1 bodyRect,
    required GalLookupReferenceClientV1 referenceClient,
    required GalLookupTextLayoutV1 layout,
    required bool riskAccepted,
  }) => GalHookTextOverlayChannel.attachedCalibrationStart(
    target: target,
    bodyRect: bodyRect,
    referenceClient: referenceClient,
    layout: layout,
    riskAccepted: riskAccepted,
  );

  @override
  Future<GalAttachedCallResult> calibrationUpdate({
    required GalAttachedSurfaceTarget target,
    required GalLookupNormalizedRectV1 bodyRect,
    required GalAttachedCalibrationProbes probes,
  }) => GalHookTextOverlayChannel.attachedCalibrationUpdate(
    target: target,
    bodyRect: bodyRect,
    probes: probes,
  );

  @override
  Future<GalAttachedCallResult> calibrationCommit({
    required GalAttachedSurfaceTarget target,
    required GalLookupNormalizedRectV1 bodyRect,
    required GalAttachedCalibrationProbes probes,
  }) => GalHookTextOverlayChannel.attachedCalibrationCommit(
    target: target,
    bodyRect: bodyRect,
    probes: probes,
  );

  @override
  Future<GalAttachedCallResult> calibrationCancel(
    GalAttachedSurfaceTarget target,
  ) => GalHookTextOverlayChannel.attachedCalibrationCancel(target);

  @override
  Future<GalAttachedCallResult> configure({
    required GalAttachedSurfaceTarget target,
    required GalLookupSurfaceVariantV1 variant,
    required GalLookupSurfaceMode mode,
    required bool riskAccepted,
  }) => GalHookTextOverlayChannel.attachedConfigure(
    target: target,
    variant: variant,
    mode: mode,
    riskAccepted: riskAccepted,
  );

  @override
  Future<GalAttachedCallResult> updateText({
    required GalAttachedSurfaceTarget target,
    required String sourceText,
    required int textGeneration,
  }) => GalHookTextOverlayChannel.attachedUpdateText(
    target: target,
    sourceText: sourceText,
    textGeneration: textGeneration,
  );

  @override
  Future<GalAttachedCallResult> updateStyle({
    required GalAttachedSurfaceTarget target,
    required GalLookupTextLayoutV1 layout,
  }) => GalHookTextOverlayChannel.attachedUpdateStyle(
    target: target,
    layout: layout,
  );

  @override
  Future<GalAttachedCallResult> suspendForCapture({
    required GalAttachedSurfaceTarget target,
    required int textGeneration,
    required int captureGeneration,
  }) => GalHookTextOverlayChannel.attachedSuspendForCapture(
    target: target,
    textGeneration: textGeneration,
    captureGeneration: captureGeneration,
  );

  @override
  Future<GalAttachedCallResult> restoreAfterCapture({
    required GalAttachedSurfaceTarget target,
    required int textGeneration,
    required int captureGeneration,
  }) => GalHookTextOverlayChannel.attachedRestoreAfterCapture(
    target: target,
    textGeneration: textGeneration,
    captureGeneration: captureGeneration,
  );

  @override
  Future<GalAttachedCallResult> detach(GalAttachedSurfaceTarget target) =>
      GalHookTextOverlayChannel.attachedDetach(target);

  @override
  Future<GalAttachedCallResult> configureMeasured({
    required GalAttachedSurfaceTarget target,
    required String measuredSource,
  }) => GalHookTextOverlayChannel.attachedConfigureMeasured(
    target: target,
    measuredSource: measuredSource,
  );

  @override
  Future<GalAttachedCallResult> updateMeasuredText({
    required GalAttachedSurfaceTarget target,
    required String sourceText,
    required int textGeneration,
    required List<GalAttachedMeasuredGlyph> glyphs,
    required int clientWidth,
    required int clientHeight,
    required int clientSizeTolerance,
  }) => GalHookTextOverlayChannel.attachedUpdateMeasuredText(
    target: target,
    sourceText: sourceText,
    textGeneration: textGeneration,
    glyphs: glyphs,
    clientWidth: clientWidth,
    clientHeight: clientHeight,
    clientSizeTolerance: clientSizeTolerance,
  );
}

/// Child state machine fed by the app's existing single gal session listener.
class GalAttachedTextController extends ChangeNotifier {
  GalAttachedTextController({
    required GalAttachedProfileReader profileReader,
    required GalAttachedProfileWriter profileWriter,
    GalAttachedTextSurfacePort surfacePort =
        const GalAttachedMethodChannelSurfacePort(),
    GalAttachedLayoutBuilder? layoutBuilder,
    GalAttachedBeforeActivationCallback? onBeforeAttachedActivation,
    GalAttachedLookupCallback? onLookup,
    void Function(String message) calibrationLog = glog,
  }) : _profileReader = profileReader,
       _profileWriter = profileWriter,
       _surfacePort = surfacePort,
       _layoutBuilder =
           layoutBuilder ??
           ((GalLookupReferenceClientV1 _) => const GalLookupTextLayoutV1()),
       _onBeforeAttachedActivation = onBeforeAttachedActivation,
       _onLookup = onLookup,
       _calibrationLog = calibrationLog;

  static const GalLookupNormalizedRectV1 defaultBodyRect =
      GalLookupNormalizedRectV1(
        left: 0.08,
        top: 0.68,
        width: 0.84,
        height: 0.24,
      );

  final GalAttachedProfileReader _profileReader;
  final GalAttachedProfileWriter _profileWriter;
  final GalAttachedTextSurfacePort _surfacePort;
  final GalAttachedLayoutBuilder _layoutBuilder;
  final GalAttachedBeforeActivationCallback? _onBeforeAttachedActivation;
  final GalAttachedLookupCallback? _onLookup;
  final void Function(String message) _calibrationLog;

  GalAttachedTextStatus _status = GalAttachedTextStatus.disabled;
  String? _statusReason;
  String? _nativeStatus;
  GalAttachedShieldStatus _shieldStatus = const GalAttachedShieldStatus();
  int? _providerKind;
  int? _providerId;
  int? _providerStatus;
  int? _probeStartObservedIndex;
  int? _probeMiddleObservedIndex;
  int? _probeEndObservedIndex;
  bool _surfaceVisible = false;
  GalAttachedSurfaceTarget? _target;
  GalLookupSurfaceProfileV1? _profile;
  GalLookupSurfaceVariantV1? _activeVariant;
  GalLookupSurfaceVariantV1? _activationVariantInFlight;
  int? _activationOperationInFlight;
  GalLookupReferenceClientV1? _currentClient;

  /// 目标身份已确认、但客户区暂时为空（最小化 / 切显示模式）：等 runner 的状态事件
  /// 带来 referenceClient 再激活。`_awaitingClientInspectOnly` 记录当时是否还在
  /// 两阶段握手的第一阶段（是则只放行 `_activationDeferred`，由第二阶段激活）。
  bool _awaitingClient = false;
  bool _awaitingClientInspectOnly = false;

  /// 首次绑定的 inspect 被拒（runner 报错，或没给出可确认的 exe 身份）：这个目标从未被
  /// 接管，状态停在 [_activationFailure] 给的终态（auto 档 = fallback）。之后 runner 对
  /// 同一目标发来的生命周期事件（客户区回来、前后台切换、校准）都不归本控制器处理——
  /// 否则一条 `targetBackground` 会把 fallback 改写成 suspended，应用外查词回落就没了。
  /// 只由新一轮绑定（[_resetLocalState]）清掉。
  bool _targetRejected = false;
  String? _exePath;
  String? _exeSha256;
  String? _launchExePath;
  String _latestSourceText = '';
  String _sentSourceText = '';
  int _textGeneration = 0;
  int _nextSurfaceEpoch = 0;
  int _nextCaptureGeneration = 0;
  GalAttachedMiningCaptureLease? _activeCaptureLease;
  Future<void>? _captureReleaseFuture;
  int? _captureReleaseGeneration;
  Future<bool>? _textPushFuture;
  GalAttachedSurfaceTarget? _textPushTarget;
  String? _textPushSource;
  bool _textPushStagesProviderPending = false;
  int _textPushOperation = 0;
  int _operationGeneration = 0;
  ({GalAttachedSurfaceTarget target, Future<GalAttachedCallResult> completion})?
  _modeDetach;
  bool _activationDeferred = false;
  bool _attachedProviderClaimed = false;
  bool _forceAttachedProvider = false;
  int _nextUnsafeRiskAcceptanceRequestToken = 0;
  int? _unsafeRiskAcceptanceRequestToken;
  int? _unsafeRiskAcceptanceCommitToken;
  int _unsafeRiskAcceptanceLifecycleRevision = 0;
  Future<void> _preferenceWriteTail = Future<void>.value();
  int _nextPreferenceWriteSequence = 0;
  final Map<String, int> _latestPreferenceWriteSequence = <String, int>{};
  final Set<int> _retiredTargetHwnds = <int>{};
  GalLookupNormalizedRectV1? _draftBodyRect;
  GalLookupTextLayoutV1? _draftLayout;
  GalLookupCalibrationSlotV1? _calibrationSlot;
  int _calibrationProbeMask = 0;
  GalAttachedCalibrationStatus _calibrationStatus =
      GalAttachedCalibrationStatus.idle;
  int _calibrationLogCount = 0;
  String? _lastCalibrationLog;
  int _calibrationGeneration = 0;
  int? _committedCalibrationGeneration;

  // -- 实测排版路线（TyranoScript DOM 源 / OCR 游戏模式，[GalMeasuredTextFeed]）--
  // 有实测 feed 时不走校准 profile：inspect -> attachedOnly 交接 -> configureMeasured，
  // 之后由 DOM 帧驱动 updateMeasuredText。texthooker 送来的 sourceText 在这条路线上
  // 不参与几何（它与 DOM 正文同源，但下标契约只对 DOM 帧成立）。
  GalMeasuredTextFeed? _measuredFeed;
  bool _measuredConfigured = false;
  StreamSubscription<GalMeasuredTextFrame>? _measuredFrameSubscription;
  GalAttachedMeasuredPayload? _measuredLastPayload;
  GalAttachedMeasuredPayload? _measuredRejectedPayload;

  /// runner 拒收 [_measuredRejectedPayload] 时它报告的实时客户区尺寸。拒收只对**这个
  /// 尺寸**成立：切屏时客户区会短暂变样（3840x2160 → 3840x2127）再变回来，变回之后
  /// 被拒的那份测量重新有效，必须允许重发（BUG：切屏后查词要等下一句才恢复）。
  ({int width, int height})? _measuredRejectedClientSize;
  String? _measuredStaleReason;
  GalMeasuredTextFrame? _measuredPendingFrame;
  bool _measuredPendingForce = false;
  bool _measuredPushing = false;
  Future<void>? _measuredDrain;
  String? _lastMeasuredDiagnostic;

  GalAttachedTextStatus get status => _status;

  /// 当前 surface 走实测排版路线（有实测数据源：TyranoScript DOM / OCR 游戏模式）。
  bool get measuredLayoutActive => _measuredFeed != null;

  /// 等当前排队的实测载荷全部发完（测试用）。
  @visibleForTesting
  Future<void> get measuredPushIdle async {
    while (_measuredPushing) {
      await (_measuredDrain ?? Future<void>.value());
    }
  }

  String? get statusReason => _statusReason;
  String? get nativeStatus => _nativeStatus;
  GalAttachedShieldStatus get shieldStatus => _shieldStatus;
  int? get providerKind => _providerKind;
  int? get providerId => _providerId;
  int? get providerStatus => _providerStatus;
  int? get probeStartObservedIndex => _probeStartObservedIndex;
  int? get probeMiddleObservedIndex => _probeMiddleObservedIndex;
  int? get probeEndObservedIndex => _probeEndObservedIndex;
  bool get surfaceVisible => _surfaceVisible;
  GalAttachedSurfaceTarget? get target => _target;
  GalLookupSurfaceProfileV1? get profile => _profile;
  GalLookupSurfaceVariantV1? get activeVariant => _activeVariant;
  GalLookupReferenceClientV1? get currentClient => _currentClient;
  String? get executablePath => _exePath;
  String? get executableSha256 => _exeSha256;
  String get latestSourceText => _latestSourceText;
  int get textGeneration => _textGeneration;
  int get calibrationProbeMask => _calibrationProbeMask;
  bool get attachedProviderClaimed => _attachedProviderClaimed;
  bool get forceAttachedProvider => _forceAttachedProvider;
  GalLookupNormalizedRectV1? get draftBodyRect => _draftBodyRect;
  GalLookupTextLayoutV1? get draftLayout => _draftLayout;
  bool get calibrationActive => _draftBodyRect != null && _draftLayout != null;
  GalAttachedCalibrationStatus get calibrationStatus => _calibrationStatus;

  /// WGC can capture a background game while the user operates the Fushi
  /// sample dialog. Only that explicit hidden state is admissible; minimized,
  /// lost-target, unknown suspension and an active live calibration are not.
  bool get canCaptureCalibrationSample =>
      sampleCalibrationEnabled &&
      _target != null &&
      _currentClient != null &&
      _exePath != null &&
      _exeSha256 != null &&
      _draftBodyRect == null &&
      _draftLayout == null &&
      (_status == GalAttachedTextStatus.needsCalibration ||
          _status == GalAttachedTextStatus.activeAttached ||
          // The engine provides glyph positions; a calibration prepared now is
          // kept as the fallback for when that provider is unavailable. The
          // attached surface is not shown, so the screenshot stays clean.
          (_status == GalAttachedTextStatus.activeNative && !_surfaceVisible) ||
          (_status == GalAttachedTextStatus.suspended &&
              // While Fushi is in front the native gate may report a pending
              // re-handshake before it reaches targetBackground; either way
              // the glyph surface is hidden and the screenshot is clean.
              (_statusReason == 'targetBackground' ||
                  _statusReason == 'input_shield_rehandshake_pending') &&
              !_surfaceVisible));

  /// Screenshot samples never draw over the game: capture hides the surface
  /// and applying a measured grid only stores a variant. They are available
  /// wherever the attached surface may run (auto or attached-only), matching
  /// the workbench entry; the live probe calibration stays behind
  /// [calibrationManuallyEnabled].
  bool get sampleCalibrationEnabled {
    if (_measuredFeed != null) return false;
    final GalLookupSurfaceMode mode =
        _profile?.mode ?? GalLookupSurfaceMode.auto;
    return mode == GalLookupSurfaceMode.auto ||
        mode == GalLookupSurfaceMode.attachedOnly;
  }

  bool get calibrationCaptureNeedsAttachedLease =>
      _status == GalAttachedTextStatus.activeAttached ||
      (_status == GalAttachedTextStatus.suspended &&
          _statusReason == 'targetBackground' &&
          _attachedProviderClaimed &&
          _activeVariant != null);

  /// 手动校准只在用户显式把模式切到「仅贴附层」之后才存在。自动模式下原生几何
  /// 缺席时不再把校准入口推到用户面前——那条路的第一步就是往游戏正文上盖一个
  /// 预置矩形，属于用户没要过的干扰。
  bool get calibrationManuallyEnabled =>
      _measuredFeed == null &&
      (_profile?.mode ?? GalLookupSurfaceMode.auto) ==
          GalLookupSurfaceMode.attachedOnly;
  bool get canCalibrate =>
      calibrationManuallyEnabled &&
      !calibrationActive &&
      _target != null &&
      _currentClient != null &&
      _exePath != null &&
      _exeSha256 != null &&
      _latestSourceText.isNotEmpty;
  bool get isReady =>
      _status == GalAttachedTextStatus.activeAttached ||
      _status == GalAttachedTextStatus.activeNative;

  /// 裸左击风险恒为已接受（BUG-2154，用户 2026-09-05 拍板去掉这道门）。
  ///
  /// 为什么是「恒定接受」而不是「删掉这个概念」：`riskAccepted` 不只是 UI，它作为
  /// `allow_risk` 一路传到 hook 的遮罩层契约（`kLookupShieldStatusRiskAllowed`）。把它
  /// 从这一侧删掉会让 IPC 两端对同一次事务的理解分叉；恒定为 true 则等价于「用户每次都
  /// 点了那个按钮」，两侧契约不变，而用户看得见的那道门消失。
  ///
  /// 这道门原本是**恒成立**而不是偶尔成立：通用遮罩层的结论永远只能是 Partial
  /// （`hook/generic_input_shield.inc:115-119` 写死 never Verified），而
  /// `kLookupShieldStatusVerified` 在整个 hook 里没有任何生产者（全仓 status_flags 只有
  /// Faulted / KnownUncovered / Partial 三个赋值点）。于是每一个游戏、每一次启动都要先去
  /// texthooker 工具条上点一次「确认点击风险」，而游戏里没有任何提示指向它；同意还按
  /// exe SHA-256 存，换个版本要重来一次。真机 フタマタ恋愛 上就卡在这里一整天。
  ///
  /// 持久化字段 `unsafeLeftClickAccepted` **保留不动**：存量 profile 里有它，
  /// `GalLookupSurfaceProfileV1.fromMap` 缺字段会整条解析失败。
  static const bool _unsafeLeftClickAlwaysAccepted = true;

  bool get isUnsafeInputActive =>
      (_status == GalAttachedTextStatus.activeAttached ||
          _status == GalAttachedTextStatus.activeNative) &&
      (_profile?.mode ?? GalLookupSurfaceMode.auto) !=
          GalLookupSurfaceMode.off &&
      _shieldStatus.conclusion != GalAttachedShieldConclusion.verified &&
      _unsafeLeftClickAlwaysAccepted;

  /// 「还需要向用户索要裸左击风险确认吗」——由 [_unsafeLeftClickAlwaysAccepted]
  /// 这一个真相源决定，不写字面量 `false`。恒定接受时它恒 false，于是
  /// [unsafeRiskAcceptanceRequest] 恒 null，工具条上那个按钮不再出现
  /// （`GalAttachedLookupWorkbench` 只在 request 非 null 时渲染它）。
  ///
  /// 写成派生而不是硬编码 false 的理由：这条门将来若要按引擎/按遮罩层结论重新开
  /// 一部分，只需要把那个 const 换成条件，索要确认、令牌校验、profile 回写整条链
  /// 仍然是接好的；硬编码 false 会让「改一个常量」变成「先考古哪些分支已经死了」。
  bool get needsUnsafeRiskAcceptance => !_unsafeLeftClickAlwaysAccepted;
  GalAttachedUnsafeRiskAcceptanceRequest? get unsafeRiskAcceptanceRequest {
    final int? token = _unsafeRiskAcceptanceRequestToken;
    final GalAttachedSurfaceTarget? target = _target;
    final String? exePath = _exePath;
    final String? exeSha256 = _exeSha256;
    if (_unsafeRiskAcceptanceCommitToken != null ||
        !needsUnsafeRiskAcceptance ||
        token == null ||
        target == null ||
        exePath == null ||
        exeSha256 == null) {
      return null;
    }
    return GalAttachedUnsafeRiskAcceptanceRequest(
      token: token,
      target: target,
      exePath: exePath,
      exeSha256: exeSha256,
    );
  }

  Future<void> syncSession({
    required bool active,
    required int? sessionEpoch,
    required int targetPid,
    required int targetHwnd,
    String? sourceText,
    String? launchExePath,
    bool inspectOnly = false,
    bool Function()? stillCurrent,

    /// 实测数据源（会话控制器发布：TyranoScript DOM / OCR 游戏模式）；非 null 时走实测排版路线。
    GalMeasuredTextFeed? measuredFeed,
  }) async {
    if (stillCurrent != null && !stillCurrent()) return;
    final bool hasTarget =
        active &&
        sessionEpoch != null &&
        sessionEpoch > 0 &&
        targetPid > 0 &&
        targetHwnd != 0;
    if (!hasTarget) {
      await detach();
      return;
    }
    final String nextText = sourceText ?? '';
    final String? nextLaunchExePath = switch (launchExePath?.trim()) {
      final String value when value.isNotEmpty => value,
      _ => null,
    };
    final GalAttachedSurfaceTarget? current = _target;
    final bool changed =
        current == null ||
        current.sessionEpoch != sessionEpoch ||
        current.targetPid != targetPid ||
        _launchExePath != nextLaunchExePath ||
        !identical(_measuredFeed, measuredFeed) ||
        (current.targetHwnd != targetHwnd &&
            !_retiredTargetHwnds.contains(targetHwnd));
    // A phase-2 call means the phase-1 deferral (if any) is already released.
    if (!inspectOnly) _awaitingClientInspectOnly = false;
    if (changed) {
      await _attachTarget(
        sessionEpoch: sessionEpoch,
        targetPid: targetPid,
        targetHwnd: targetHwnd,
        sourceText: nextText,
        launchExePath: nextLaunchExePath,
        inspectOnly: inspectOnly,
        stillCurrent: stillCurrent,
        measuredFeed: measuredFeed,
      );
      return;
    }
    if (_measuredFeed != null) {
      // 实测路线的正文与几何只来自 DOM 帧；这里只负责把 phase 1 推迟的激活放行。
      if (_activationDeferred && !inspectOnly) {
        _activationDeferred = false;
        await _evaluateAndActivate(
          ++_operationGeneration,
          current,
          stillCurrent: stillCurrent,
        );
      }
      return;
    }
    _latestSourceText = nextText;
    if (calibrationActive) {
      if (!inspectOnly) await _pushLatestTextIfActive();
      return;
    }
    if (_activationDeferred) {
      if (inspectOnly) return;
      _activationDeferred = false;
      await _evaluateAndActivate(
        ++_operationGeneration,
        current,
        stillCurrent: stillCurrent,
      );
      return;
    }
    if (!inspectOnly &&
        nextText.isNotEmpty &&
        _activationVariantInFlight != null &&
        _profile != null &&
        _currentClient != null) {
      final GalLookupSurfaceVariantV1? selected = _profile!
          .bestVariantForSourceText(_currentClient!, nextText);
      if (selected != null &&
          !identical(selected, _activationVariantInFlight)) {
        await _evaluateAndActivate(
          ++_operationGeneration,
          current,
          stillCurrent: stillCurrent,
        );
        return;
      }
      // Same-slot text can arrive while the old layout is still active. Let
      // the pending configure publish the latest text after it installs the
      // matching layout; never expose new text with the previous slot's grid.
      if (selected != null) return;
    }
    // BUG-2139：`waitingForBodyThread` 的恢复原本只挂在「正文从无到有」这一个边沿上。
    // 但该状态还有第二个来源——子面在正文真正落地前回 `noGlyphClusters`，那时
    // `_latestSourceText` 早已非空，`bodyArrived` 这个边沿**再也不会出现**，于是状态
    // 永久停在「等正文」，尽管正文每一行都在到。判据改成「还在等正文 && 手上确实有
    // 正文」：`bodyArrived` 是它的真子集，只放宽恢复时机，不放宽任何准入。
    // BUG-2141：`needsRiskAcceptance` 在「profile 里风险已经接受」时是一个**死局**：
    //   · 状态由注入侧 SyncToTarget 的 `riskAcceptanceRequired` 钉住（它在 Configure
    //     把 risk_accepted_ 置真之前就会跑，且不带 reason）；
    //   · 而 `needsUnsafeRiskAcceptance` 要求 `!unsafeLeftClickAccepted`，profile 里
    //     已是 true ⇒ 永远不生成 request ⇒ 工作台那颗「接受风险」按钮**永远不渲染**；
    //   · 从这个状态又没有任何重新评估的触发点。
    // 三者叠起来：风险明明已授权，用户既回不去也没有按钮可点，游戏内查词永久不可达。
    // 真机（用户自己的 Fushi + WoH）上就停在这里。这里只补**恢复时机**：已经授权过的
    // 局，新正文到达时重新走一遍 `_evaluateAndActivate`，由它照常调 configure 把
    // riskAccepted 传下去；准入判据一字未改，没授权的局仍旧停在 needsRiskAcceptance
    // 等用户点按钮。
    const bool riskAlreadyGranted = _unsafeLeftClickAlwaysAccepted;
    if (nextText.isNotEmpty &&
        (_status == GalAttachedTextStatus.waitingForBodyThread ||
            (riskAlreadyGranted &&
                _status == GalAttachedTextStatus.needsRiskAcceptance))) {
      if (inspectOnly) {
        _activationDeferred = true;
        return;
      }
      await _evaluateAndActivate(
        ++_operationGeneration,
        current,
        stillCurrent: stillCurrent,
      );
      return;
    }
    if (nextText.isEmpty && _status == GalAttachedTextStatus.activeAttached) {
      await _pushText('');
      _setStatus(
        GalAttachedTextStatus.waitingForBodyThread,
        reason: 'target_detached_waiting_body_thread',
      );
      return;
    }
    if (!inspectOnly &&
        nextText.isNotEmpty &&
        _status == GalAttachedTextStatus.activeAttached &&
        _profile != null &&
        _currentClient != null) {
      final GalLookupSurfaceVariantV1? selected = _profile!
          .bestVariantForSourceText(_currentClient!, nextText);
      final bool activationNeedsReplacement = _activationVariantInFlight == null
          ? !identical(selected, _activeVariant)
          : !identical(selected, _activationVariantInFlight);
      if (selected != null && activationNeedsReplacement) {
        await _evaluateAndActivate(
          ++_operationGeneration,
          current,
          stillCurrent: stillCurrent,
        );
        return;
      }
    }
    // Inspection only resolves the profile; sending the next sentence here
    // would rebuild native hit boxes with the previous slot's layout.
    if (!inspectOnly) await _pushLatestTextIfActive();
  }

  Future<void> _attachTarget({
    required int sessionEpoch,
    required int targetPid,
    required int targetHwnd,
    required String sourceText,
    required String? launchExePath,
    required bool inspectOnly,
    bool Function()? stillCurrent,
    GalMeasuredTextFeed? measuredFeed,
  }) async {
    await detach();
    if (stillCurrent != null && !stillCurrent()) return;
    _measuredFeed = measuredFeed;
    _latestSourceText = measuredFeed == null ? sourceText : '';
    _launchExePath = launchExePath;
    final int operation = ++_operationGeneration;
    final GalAttachedSurfaceTarget target = GalAttachedSurfaceTarget(
      sessionEpoch: sessionEpoch,
      surfaceEpoch: ++_nextSurfaceEpoch,
      targetPid: targetPid,
      targetHwnd: targetHwnd,
    );
    _target = target;
    _setStatus(GalAttachedTextStatus.resolvingTarget);
    final GalAttachedCallResult inspection = await _surfacePort.inspectTarget(
      target,
      launchExePath: launchExePath,
    );
    if (!_isCurrent(operation, target) ||
        (stillCurrent != null && !stillCurrent())) {
      return;
    }
    _adoptNativeMetadata(inspection);
    final String exePath = inspection.exePath ?? '';
    final String exeSha256 = inspection.exeSha256 ?? '';
    final GalLookupReferenceClientV1? client = inspection.referenceClient;
    if (!inspection.ok ||
        exePath.trim().isEmpty ||
        !GalLookupSurfaceProfileV1.isValidSha256(exeSha256)) {
      _targetRejected = true;
      _activationFailure(inspection.error ?? 'invalid_target_inspection');
      return;
    }
    // An accepted inspection with a valid identity means the runner created
    // the surface. A missing client is then purely a geometry fact (minimized,
    // display-mode switch): the client arrives with a later state event, so
    // this is a wait, not a failure. It is deliberately NOT read off
    // `inspection.status`: a new surface epoch always starts with the shield
    // handshake reset, and the status string may name that instead (BUG-6183).
    final bool clientPending = client == null;
    _exePath = GalLookupSurfaceProfileV1.normalizeExePath(exePath);
    _exeSha256 = GalLookupSurfaceProfileV1.normalizeSha256(exeSha256);
    _currentClient = client;
    _loadProfile();
    if (clientPending) {
      _awaitingClient = true;
      _awaitingClientInspectOnly = inspectOnly;
      _surfaceVisible = false;
      _setStatus(
        GalAttachedTextStatus.suspended,
        reason: 'target_client_unavailable',
      );
      return;
    }
    if (inspectOnly) {
      _activationDeferred = true;
      return;
    }
    await _evaluateAndActivate(operation, target, stillCurrent: stillCurrent);
  }

  /// 读回磁盘上这个 exe 的 profile；解析失败 / 路径不符一律当没有。
  ///
  /// `acceptUnsafeRiskAndRetry` 用它当底稿，避免用新建的空壳覆盖可解析的存量校准。
  GalLookupSurfaceProfileV1? _readPersistedProfile(String exePath) {
    final Object? stored = _profileReader(exePath);
    if (stored == null || stored == '') return null;
    try {
      final Object? decoded = stored is String ? jsonDecode(stored) : stored;
      final GalLookupSurfaceProfileV1? loaded =
          GalLookupSurfaceProfileV1.tryFromJson(decoded);
      if (loaded == null ||
          GalLookupSurfaceProfileV1.normalizeExePath(loaded.exePath) !=
              exePath) {
        return null;
      }
      return loaded;
    } catch (_) {
      return null;
    }
  }

  void _loadProfile() {
    _profile = null;
    final String? exePath = _exePath;
    final String? exeSha256 = _exeSha256;
    if (exePath == null || exeSha256 == null) return;
    final Object? stored = _profileReader(exePath);
    if (stored == null || stored == '') return;
    try {
      final Object? decoded = stored is String ? jsonDecode(stored) : stored;
      final GalLookupSurfaceProfileV1? loaded =
          GalLookupSurfaceProfileV1.tryFromJson(decoded);
      if (loaded == null ||
          GalLookupSurfaceProfileV1.normalizeExePath(loaded.exePath) !=
              exePath) {
        return;
      }
      // An updated executable keeps all calibration variants as seeds, but raw
      // left-click authorization is revoked until the user confirms again.
      _profile =
          GalLookupSurfaceProfileV1.normalizeSha256(loaded.exeSha256) ==
              exeSha256
          ? loaded
          : loaded.copyWith(
              exeSha256: exeSha256,
              unsafeLeftClickAccepted: false,
            );
    } catch (_) {
      _profile = null;
    }
  }

  Future<void> _evaluateAndActivate(
    int operation,
    GalAttachedSurfaceTarget target, {
    bool Function()? stillCurrent,
  }) async {
    if (calibrationActive) return;
    if (stillCurrent != null && !stillCurrent()) return;
    final GalAttachedSurfaceTarget? callTarget = _target;
    if (callTarget == null || !_sameLogicalSurface(callTarget, target)) return;
    if (_measuredFeed != null) {
      await _evaluateAndActivateMeasured(
        operation,
        callTarget,
        stillCurrent: stillCurrent,
      );
      return;
    }
    final GalLookupSurfaceProfileV1? profile = _profile;
    final GalLookupSurfaceMode mode =
        profile?.mode ?? GalLookupSurfaceMode.auto;
    final GalLookupReferenceClientV1? client = _currentClient;
    if (client == null) {
      _setAttachedProviderClaim(false);
      _setStatus(
        GalAttachedTextStatus.needsCalibration,
        reason: 'profile_load_failed',
      );
      return;
    }
    if (mode == GalLookupSurfaceMode.off) {
      _setAttachedProviderClaim(false);
      _setStatus(GalAttachedTextStatus.disabled);
      return;
    }
    if (_shieldStatus.conclusion == GalAttachedShieldConclusion.faulted) {
      _activationFailure('input_shield_faulted');
      return;
    }
    if (_suspendNativeActivationIfPending(mode, _nativeStatus)) return;
    if (_nativeProviderReady(
      mode: mode,
      providerKind: _providerKind,
      providerId: _providerId,
      providerStatus: _providerStatus,
    )) {
      _activateNativeOrRequestRisk();
      return;
    }
    if (mode == GalLookupSurfaceMode.nativeOnly) {
      _setAttachedProviderClaim(false);
      _activeVariant = null;
      _surfaceVisible = false;
      _setStatus(
        GalAttachedTextStatus.suspended,
        reason: 'evaluate_native_only_provider_unavailable',
      );
      return;
    }
    if (_latestSourceText.isEmpty) {
      if (_sentSourceText.isEmpty) _setAttachedProviderClaim(false);
      _activeVariant = profile?.bestVariantForClient(client);
      _setStatus(
        GalAttachedTextStatus.waitingForBodyThread,
        reason: 'evaluate_no_source_text',
      );
      return;
    }
    if (profile == null) {
      _setAttachedProviderClaim(false);
      // 没有档案时只有「仅贴附层」才提示去校准；其余模式安静挂起，不再引导用户
      // 走那条会在游戏上画框的路。
      if (mode != GalLookupSurfaceMode.attachedOnly) {
        _activeVariant = null;
        _surfaceVisible = false;
        _setStatus(
          GalAttachedTextStatus.suspended,
          reason: 'evaluate_calibration_manual_only',
        );
        return;
      }
      _setStatus(
        GalAttachedTextStatus.needsCalibration,
        reason: 'evaluate_profile_missing',
      );
      return;
    }
    // 风险恒定接受（见 _unsafeLeftClickAlwaysAccepted 的说明）：这里原本是
    // `!riskAccepted && conclusion != verified` 的准入门，而 conclusion 永远不可能是
    // verified，于是它对每个游戏恒成立、把面板整个挡在门外。
    const bool riskAccepted = _unsafeLeftClickAlwaysAccepted;
    final GalLookupSurfaceVariantV1? variant = profile.bestVariantForSourceText(
      client,
      _latestSourceText,
    );
    if (variant == null) {
      _setAttachedProviderClaim(false);
      // 已有档案但当前客户区没有匹配 variant：同样只在手动模式下提示重新校准。
      // 老用户已校准过的 variant 走的是上面 `variant != null` 那条，不受影响。
      if (mode != GalLookupSurfaceMode.attachedOnly) {
        _activeVariant = null;
        _surfaceVisible = false;
        _setStatus(
          GalAttachedTextStatus.suspended,
          reason: 'evaluate_variant_manual_only',
        );
        return;
      }
      _setStatus(
        GalAttachedTextStatus.needsCalibration,
        reason: 'evaluate_no_variant_for_client',
      );
      return;
    }
    // Keep the selected slot visible to a newer body snapshot until configure
    // returns. Otherwise a second snapshot can see the old active variant and
    // skip the reconfigure needed to switch back to that slot.
    _activationOperationInFlight = operation;
    _activationVariantInFlight = variant;
    bool claimed;
    try {
      claimed = await _claimAttachedProvider(
        operation,
        callTarget,
        profileMode: mode,
        stillCurrent: stillCurrent,
      );
    } catch (_) {
      _clearActivationInFlight(operation);
      rethrow;
    }
    if (!claimed) {
      _clearActivationInFlight(operation);
      return;
    }
    late final GalAttachedCallResult result;
    try {
      result = await _surfacePort.configure(
        target: callTarget,
        variant: variant,
        mode: mode,
        riskAccepted: riskAccepted,
      );
    } finally {
      _clearActivationInFlight(operation);
    }
    if (!_isCurrent(operation, callTarget) ||
        (stillCurrent != null && !stillCurrent())) {
      return;
    }
    _adoptNativeMetadata(result);
    if (result.shield.conclusion == GalAttachedShieldConclusion.faulted) {
      _activationFailure('input_shield_faulted');
      return;
    }
    if (!result.ok || result.status == 'riskAcceptanceRequired') {
      if (result.status == 'riskAcceptanceRequired') {
        _setStatus(
          GalAttachedTextStatus.needsRiskAcceptance,
          reason: result.reason ?? 'configure_risk_acceptance_required',
        );
      } else {
        _activationFailure(result.reason ?? result.error);
      }
      return;
    }
    if (_suspendNativeActivationIfPending(mode, result.status)) return;
    if (_nativeProviderReady(
      mode: mode,
      providerKind: result.providerKind,
      providerId: result.providerId,
      providerStatus: result.providerStatus,
    )) {
      if (!_nativeRiskGateSatisfied) {
        _activeVariant = null;
        _surfaceVisible = false;
        _setStatus(
          GalAttachedTextStatus.needsRiskAcceptance,
          reason: 'native_provider_risk_gate_unsatisfied',
        );
        return;
      }
      _activeVariant = null;
      _surfaceVisible = false;
      _setStatus(GalAttachedTextStatus.activeNative);
      return;
    }
    if (result.status == 'geometryProviderPending') {
      _activeVariant = variant;
      _nativeStatus = result.status;
      _surfaceVisible = false;
      _setStatus(
        GalAttachedTextStatus.suspended,
        reason: 'geometryProviderPending',
      );
      // Store the text while the injected registry drains the previous
      // down/up/tail. Once kind=4/id=11 becomes active the native health event
      // can build clusters immediately; waiting for activeAttached here would
      // deadlock on an emptyText state.
      if (_latestSourceText.isNotEmpty &&
          _sentSourceText != _latestSourceText) {
        await _pushText(_latestSourceText, stageWhileProviderPending: true);
      }
      return;
    }
    if (!_attachedRegistryProviderReady(
      result.providerKind,
      result.providerId,
      result.providerStatus,
    )) {
      // A successful MethodChannel reply is not an ownership lease.  Only the
      // registry's authoritative attached pair may make this controller route
      // lookups through the transparent surface.
      _activeVariant = variant;
      _surfaceVisible = false;
      _setStatus(
        GalAttachedTextStatus.suspended,
        reason: 'geometryProviderPending',
      );
      if (_latestSourceText.isNotEmpty &&
          _sentSourceText != _latestSourceText) {
        await _pushText(_latestSourceText, stageWhileProviderPending: true);
      }
      return;
    }
    _activeVariant = variant;
    _nativeStatus = result.status;
    _surfaceVisible = result.surfaceVisible;
    if (result.status == 'targetMappingUnavailable') {
      _surfaceVisible = false;
      _setStatus(
        GalAttachedTextStatus.suspended,
        reason: 'targetMappingUnavailable',
      );
      await _pushText(_latestSourceText);
      _surfaceVisible = false;
      return;
    }
    _setStatus(GalAttachedTextStatus.activeAttached);
    await _pushLatestTextIfActive();
  }

  /// [withdrawClaim] = false 用于「本轮渲染不出内容，但 attached 通路本身没坏」的
  /// 情形。`_attachedProviderClaimed` 是**跨轮次共享**、发布给注入侧 registry 的单一
  /// 状态，撤回它等于告诉 registry「attached 永远不 ready」，而宿主又在等 registry 把
  /// kind=4/id=11 判成 ready —— 两边互等成活锁（BUG-2142 / BUG-2137）。
  void _activationFailure(String? reason, {bool withdrawClaim = true}) {
    final GalLookupSurfaceMode mode =
        _profile?.mode ?? GalLookupSurfaceMode.auto;
    if (withdrawClaim) _setAttachedProviderClaim(false);
    _surfaceVisible = false;
    _setStatus(
      mode == GalLookupSurfaceMode.auto
          ? GalAttachedTextStatus.fallback
          : GalAttachedTextStatus.suspended,
      reason: reason ?? 'attached_surface_failed',
    );
  }

  /// Applies measured screenshot geometry through the normal activation path.
  /// This does not manufacture probe observations or a calibration commit.
  Future<bool> applyMeasuredCalibration({
    required GalAttachedSurfaceTarget expectedTarget,
    required String expectedExeSha256,
    required GalLookupSurfaceVariantV1 variant,
  }) async {
    final GalAttachedSurfaceTarget? target = _target;
    final GalLookupReferenceClientV1? client = _currentClient;
    if (!sampleCalibrationEnabled ||
        calibrationActive ||
        _exePath == null ||
        _latestSourceText.isEmpty ||
        target == null ||
        client == null ||
        !target.matches(expectedTarget) ||
        _exeSha256 != expectedExeSha256 ||
        _activeCaptureLease != null ||
        !variant.isValid ||
        variant.layout.cellGrid == null ||
        variant.relativeAspectError(client.aspectRatio) >
            GalLookupSurfaceProfileV1.maxRelativeAspectError ||
        _shieldStatus.conclusion == GalAttachedShieldConclusion.faulted) {
      return false;
    }
    final int operation = ++_operationGeneration;
    final GalLookupSurfaceProfileV1? previous = _profile;
    final GalLookupSurfaceProfileV1 measured = _profileWithVariant(variant);
    _profile = measured;
    try {
      await _persistProfile(measured);
    } catch (_) {
      if (_isCurrent(operation, target) && identical(_profile, measured)) {
        _profile = previous;
        notifyListeners();
      }
      return false;
    }
    if (!_isCurrent(operation, target) ||
        !identical(_profile, measured) ||
        _currentClient == null ||
        variant.relativeAspectError(_currentClient!.aspectRatio) >
            GalLookupSurfaceProfileV1.maxRelativeAspectError) {
      return false;
    }
    await _evaluateAndActivate(operation, target);
    return _isCurrent(operation, target) &&
        identical(_profile, measured) &&
        _shieldStatus.conclusion != GalAttachedShieldConclusion.faulted &&
        (_status == GalAttachedTextStatus.activeAttached ||
            // Saved as the fallback while the engine's own geometry is used.
            _status == GalAttachedTextStatus.activeNative ||
            _status == GalAttachedTextStatus.waitingForBodyThread ||
            (_status == GalAttachedTextStatus.suspended &&
                (_statusReason == 'targetBackground' ||
                    _statusReason == 'targetMappingUnavailable' ||
                    _statusReason == 'geometryProviderPending' ||
                    _statusReason == 'shieldHandshakePending' ||
                    // The native gate reports its reason, not the status.
                    _statusReason == 'input_shield_rehandshake_pending')));
  }

  Future<bool> beginCalibration({
    GalLookupNormalizedRectV1? initialBodyRect,
    GalLookupTextLayoutV1? initialLayout,
    required bool acceptUnsafeLeftClick,
    GalLookupCalibrationSlotV1? slot,
  }) async {
    final GalAttachedSurfaceTarget? target = _target;
    final GalLookupReferenceClientV1? client = _currentClient;
    if (calibrationActive ||
        _measuredFeed != null ||
        target == null ||
        client == null ||
        _latestSourceText.isEmpty) {
      return false;
    }
    // UI 门控之外再守一道：校准只能由「仅贴附层」这一显式手动模式触发，
    // 任何其它入口（自动模式下的残留回调、测试、真机驱动）都不得把游戏窗口
    // 拖进校准态。
    if (!calibrationManuallyEnabled) return false;
    if (!acceptUnsafeLeftClick) {
      _setStatus(
        GalAttachedTextStatus.needsRiskAcceptance,
        reason: 'calibration_risk_not_accepted',
      );
      return false;
    }
    final GalLookupSurfaceVariantV1? seed = _profile?.nearestVariantForClient(
      client,
      slot: slot,
    );
    final GalLookupNormalizedRectV1 rect =
        initialBodyRect ?? seed?.bodyRect ?? defaultBodyRect;
    final GalLookupTextLayoutV1 layout =
        initialLayout ?? seed?.layout ?? _layoutBuilder(client);
    if (!rect.isValid || !layout.isValid) return false;
    final int calibrationOperation = ++_operationGeneration;
    ++_calibrationGeneration;
    ++_unsafeRiskAcceptanceLifecycleRevision;
    _unsafeRiskAcceptanceRequestToken = null;
    _unsafeRiskAcceptanceCommitToken = null;
    _draftBodyRect = rect;
    _draftLayout = layout;
    _calibrationSlot = slot;
    _calibrationLogCount = 0;
    _lastCalibrationLog = null;
    _surfaceVisible = false;
    _calibrationStatus = GalAttachedCalibrationStatus.preparing;
    _setStatus(GalAttachedTextStatus.suspended, reason: 'calibrationPreparing');
    _calibrationProbeMask = 0;
    _probeStartObservedIndex = null;
    _probeMiddleObservedIndex = null;
    _probeEndObservedIndex = null;
    if (!await _claimAttachedProvider(
      calibrationOperation,
      target,
      profileMode: _profile?.mode ?? GalLookupSurfaceMode.auto,
      forceAttached: true,
    )) {
      if (_isCurrent(calibrationOperation, target)) {
        _clearDraft();
        notifyListeners();
      }
      return false;
    }
    final GalAttachedCallResult result = await _surfacePort.calibrationStart(
      target: target,
      bodyRect: rect,
      referenceClient: client,
      layout: layout,
      riskAccepted: true,
    );
    if (!_isCurrent(calibrationOperation, target)) return false;
    _adoptNativeMetadata(result);
    if (!result.ok) {
      _clearDraft();
      _activationFailure(result.reason ?? result.error);
      return false;
    }
    if (_sentSourceText != _latestSourceText) {
      await _pushText(_latestSourceText);
    }
    return _isCurrent(calibrationOperation, target) && calibrationActive;
  }

  Future<bool> updateCalibration({
    required GalLookupNormalizedRectV1 bodyRect,
    required GalAttachedCalibrationProbes probes,
  }) async {
    final GalAttachedSurfaceTarget? target = _target;
    if (target == null ||
        !calibrationActive ||
        !bodyRect.isValid ||
        !probes.hasValidIndicesForSourceLength(_latestSourceText.length)) {
      return false;
    }
    final GalAttachedCalibrationProbes observedProbes =
        _onlyObservedConfirmations(probes);
    final int operation = _operationGeneration;
    final GalAttachedCallResult result = await _surfacePort.calibrationUpdate(
      target: target,
      bodyRect: bodyRect,
      probes: observedProbes,
    );
    if (!_isCurrent(operation, target) || !calibrationActive) return false;
    _adoptNativeMetadata(result);
    if (!result.ok) return false;
    _draftBodyRect = bodyRect;
    _calibrationProbeMask = result.calibrationProbeMask & 7;
    notifyListeners();
    return true;
  }

  /// Applies a DirectWrite draft style while calibration is active. The
  /// visible preview remains in the workbench; the attached surface only
  /// updates its invisible hit layout and calibration bounds.
  Future<bool> updateCalibrationStyle(GalLookupTextLayoutV1 layout) async {
    final GalAttachedSurfaceTarget? target = _target;
    if (target == null || !calibrationActive || !layout.isValid) {
      return false;
    }
    final int operation = _operationGeneration;
    final GalAttachedCallResult result = await _surfacePort.updateStyle(
      target: target,
      layout: layout,
    );
    if (!_isCurrent(operation, target) || !calibrationActive) return false;
    _adoptNativeMetadata(result);
    if (!result.ok) return false;
    _draftLayout = result.layout ?? layout;
    notifyListeners();
    return true;
  }

  Future<bool> commitCalibration({
    required GalAttachedCalibrationProbes probes,
  }) async {
    final GalAttachedSurfaceTarget? target = _target;
    final GalLookupNormalizedRectV1? bodyRect = _draftBodyRect;
    if (target == null ||
        bodyRect == null ||
        !calibrationActive ||
        _calibrationStatus == GalAttachedCalibrationStatus.failed ||
        !probes.isCommitReadyForSourceLength(_latestSourceText.length) ||
        !_allProbeIndicesObserved(probes)) {
      return false;
    }
    final int operation = _operationGeneration;
    final int calibrationGeneration = _calibrationGeneration;
    final GalAttachedCallResult result = await _surfacePort.calibrationCommit(
      target: target,
      bodyRect: bodyRect,
      probes: probes,
    );
    if (!_isCurrentSurface(target)) return false;
    if (!calibrationActive) {
      return result.ok &&
          _committedCalibrationGeneration == calibrationGeneration;
    }
    if (!_isCurrent(operation, target)) return false;
    _adoptNativeMetadata(result);
    if (!result.ok) return false;
    _calibrationProbeMask = result.calibrationProbeMask & 7;
    notifyListeners();
    if (result.bodyRect != null &&
        result.referenceClient != null &&
        result.calibrationProbeMask == 7) {
      await handleCalibrationCommitted(
        GalAttachedCalibrationEvent(
          target: target,
          bodyRect: result.bodyRect!,
          referenceClient: result.referenceClient!,
          layout: result.layout,
          riskAccepted: true,
          calibrationProbeMask: result.calibrationProbeMask,
        ),
      );
    }
    return true;
  }

  Future<void> cancelCalibration() async {
    final GalAttachedSurfaceTarget? target = _target;
    if (target == null || !calibrationActive) return;
    final int operation = ++_operationGeneration;
    final GalAttachedCallResult result = await _surfacePort.calibrationCancel(
      target,
    );
    if (!_isCurrent(operation, target)) return;
    _adoptNativeMetadata(result);
    _clearDraft();
    _setAttachedProviderClaim(_attachedProviderClaimed, forceAttached: false);
    if (!result.ok) {
      _activationFailure(result.reason ?? result.error);
      return;
    }
    await _evaluateAndActivate(++_operationGeneration, target);
  }

  Future<void> handleCalibrationCommitted(
    GalAttachedCalibrationEvent event,
  ) async {
    if (!calibrationActive ||
        !_adoptLifecycleTarget(event.target) ||
        !event.riskAccepted ||
        event.calibrationProbeMask != 7) {
      return;
    }
    final String? exePath = _exePath;
    final String? exeSha256 = _exeSha256;
    if (exePath == null || exeSha256 == null) return;
    final GalLookupSurfaceVariantV1 variant = GalLookupSurfaceVariantV1(
      aspectRatio: event.referenceClient.aspectRatio,
      referenceClient: event.referenceClient,
      bodyRect: event.bodyRect,
      layout: event.layout ?? _draftLayout ?? const GalLookupTextLayoutV1(),
      slot: _calibrationSlot,
    );
    if (!variant.isValid) return;
    final GalLookupSurfaceProfileV1 committed = _profileWithVariant(variant);
    _profile = committed;
    _currentClient = event.referenceClient;
    _committedCalibrationGeneration = _calibrationGeneration;
    _clearDraft();
    _setAttachedProviderClaim(true, forceAttached: false);
    await _persistProfile(committed);
    await _evaluateAndActivate(++_operationGeneration, event.target);
  }

  GalLookupSurfaceProfileV1 _profileWithVariant(
    GalLookupSurfaceVariantV1 variant,
  ) {
    final GalLookupSurfaceProfileV1? previous = _profile;
    final List<GalLookupSurfaceVariantV1> variants =
        List<GalLookupSurfaceVariantV1>.of(previous?.variants ?? const []);
    int replacement = -1;
    double bestError = double.infinity;
    for (int i = 0; i < variants.length; i++) {
      if (variants[i].slot != variant.slot) continue;
      if (!GalLookupSurfaceProfileV1.sameReferenceClient(
        variants[i].referenceClient,
        variant.referenceClient,
      )) {
        continue;
      }
      final double error = variants[i].relativeAspectError(variant.aspectRatio);
      if (error <= GalLookupSurfaceProfileV1.maxRelativeAspectError &&
          error < bestError) {
        replacement = i;
        bestError = error;
      }
    }
    if (replacement < 0) {
      variants.add(variant);
    } else {
      variants[replacement] = variant;
    }
    return GalLookupSurfaceProfileV1(
      exePath: _exePath!,
      exeSha256: _exeSha256!,
      mode: previous?.mode ?? GalLookupSurfaceMode.auto,
      unsafeLeftClickAccepted: true,
      variants: List<GalLookupSurfaceVariantV1>.unmodifiable(variants),
    );
  }

  Future<void> handleCalibrationCancelled(
    GalAttachedCalibrationCancelledEvent event,
  ) async {
    if (!_adoptLifecycleTarget(event.target)) return;
    _clearDraft();
    _setAttachedProviderClaim(_attachedProviderClaimed, forceAttached: false);
    await _evaluateAndActivate(++_operationGeneration, event.target);
  }

  void handleSurfaceStateChanged(GalAttachedSurfaceStateEvent event) {
    if (!_adoptLifecycleTarget(event.target)) return;
    _nativeStatus = event.status;
    _shieldStatus = event.shield;
    _providerKind = event.providerKind;
    _providerId = event.providerId;
    _providerStatus = event.providerStatus;
    _probeStartObservedIndex = event.probeStartObservedIndex;
    _probeMiddleObservedIndex = event.probeMiddleObservedIndex;
    _probeEndObservedIndex = event.probeEndObservedIndex;
    _surfaceVisible = _activeCaptureLease == null && event.surfaceVisible;
    _calibrationProbeMask = event.calibrationProbeMask & 7;
    if (event.referenceClient != null) _currentClient = event.referenceClient;
    if (_awaitingClient && event.referenceClient != null) {
      _awaitingClient = false;
      if (_awaitingClientInspectOnly) {
        _activationDeferred = true;
      } else {
        unawaited(_evaluateAndActivate(++_operationGeneration, event.target));
      }
      notifyListeners();
      return;
    }
    if (calibrationActive) {
      if (event.bodyRect != null) _draftBodyRect = event.bodyRect;
      if (event.layout != null) _draftLayout = event.layout;
      _setCalibrationState(
        status: event.status,
        reason: event.reason,
        visible: _surfaceVisible,
        failed: event.state == 'error' || event.state == 'unavailable',
      );
      notifyListeners();
      return;
    }
    if (_measuredFeed != null) {
      _handleMeasuredSurfaceState(event);
      notifyListeners();
      return;
    }
    final GalLookupSurfaceMode mode =
        _profile?.mode ?? GalLookupSurfaceMode.auto;
    if (_shieldStatus.conclusion == GalAttachedShieldConclusion.faulted) {
      _activationFailure(event.reason ?? 'input_shield_faulted');
      notifyListeners();
      return;
    }
    if (_suspendNativeActivationIfPending(mode, event.status)) {
      notifyListeners();
      return;
    }
    if (_nativeProviderReady(
      mode: mode,
      providerKind: event.providerKind,
      providerId: event.providerId,
      providerStatus: event.providerStatus,
    )) {
      _activateNativeOrRequestRisk(reason: event.reason);
      notifyListeners();
      return;
    }
    if (event.status == 'geometryProviderPending') {
      _surfaceVisible = false;
      _setStatus(
        _forceAttachedProvider
            ? GalAttachedTextStatus.calibrating
            : GalAttachedTextStatus.suspended,
        reason: 'geometryProviderPending',
      );
      notifyListeners();
      return;
    }
    switch (event.status) {
      case 'riskAcceptanceRequired':
        _setStatus(
          GalAttachedTextStatus.needsRiskAcceptance,
          reason: event.reason,
        );
        break;
      case 'calibrating':
        _setStatus(GalAttachedTextStatus.calibrating, reason: event.reason);
        break;
      case 'ready':
      case 'visible':
      case 'visibleRisky':
        if (mode == GalLookupSurfaceMode.nativeOnly) {
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.suspended,
            reason: 'state_event_native_only_provider_unavailable',
          );
          break;
        }
        if (!_attachedProviderClaimed ||
            !_attachedRegistryProviderReady(
              event.providerKind,
              event.providerId,
              event.providerStatus,
            )) {
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.suspended,
            reason: 'geometryProviderPending',
          );
          if (!_attachedProviderClaimed) {
            // An auto-mode native provider can retire without an attached
            // Configure call having run.  Re-enter arbitration so the host
            // claims kind=4/id=11, instead of waiting forever for an event the
            // unconfigured surface cannot produce.
            unawaited(
              _evaluateAndActivate(++_operationGeneration, event.target),
            );
          }
          break;
        }
        final GalLookupSurfaceProfileV1? profile = _profile;
        final GalLookupReferenceClientV1? client = _currentClient;
        if (profile == null || client == null) {
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.needsCalibration,
            reason: 'state_event_profile_missing',
          );
          break;
        }
        final GalLookupSurfaceVariantV1? variant = profile
            .bestVariantForSourceText(client, _latestSourceText);
        if (variant == null) {
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.needsCalibration,
            reason: 'state_event_no_variant_for_client',
          );
          break;
        }
        if (_latestSourceText.isEmpty) {
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.waitingForBodyThread,
            reason: 'state_event_no_source_text',
          );
          break;
        }
        // Visibility does not prove which slot is configured. Only a
        // successful Configure response may advance _activeVariant; otherwise
        // phase 2 mistakes the desired slot for an installed one.
        if (!identical(variant, _activeVariant)) {
          if (!identical(variant, _activationVariantInFlight)) {
            _activationDeferred = true;
          }
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.suspended,
            reason: 'state_event_layout_pending',
          );
          break;
        }
        _setStatus(GalAttachedTextStatus.activeAttached, reason: event.reason);
        unawaited(_pushLatestTextIfActive());
        break;
      case 'noGlyphClusters':
        // BUG-2137：建不出字形簇要 fail-closed 地藏面（下面照旧不可见、状态照旧
        // fallback/suspended），但**不得**撤回 `_attachedProviderClaimed`。那是跨轮次
        // 共享、发布给注入侧 registry 的单一状态；撤掉之后 registry 永远不把
        // kind=4/id=11 判成 ready，而宿主又在等这个 ready 才肯进 activeAttached ——
        // 两边互等成活锁，此后**每一行**都救不回来。与 BUG-2142 是同一个活锁，只是
        // 换了这道门进来：真机 WoH 上稳定复现为「认领 8ms 后被 noGlyphClusters 撤回，
        // 随后永久停在 suspended/geometryProviderPending」。
        // 认领的释放仍由当前轮次的 detach / 真失败分支负责。
        if (_sentSourceText.isEmpty) {
          // 还一个字都没推给子面时「建不出簇」是**必然**，不是失败。若在这里降级成
          // `fallback`，状态就再也回不来了：`syncSession` 只在 `waitingForBodyThread`
          // 上因新正文触发重新评估，`_pushLatestTextIfActive` 又只在激活态推送——
          // 于是后面每一行都停在 fallback/noGlyphClusters。真机 WoH 实测正是如此。
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.waitingForBodyThread,
            reason: 'state_event_no_glyph_clusters_before_text',
          );
          if (_latestSourceText.isNotEmpty) {
            unawaited(
              _pushText(_latestSourceText, stageWhileProviderPending: true),
            );
          }
          break;
        }
        if (_status == GalAttachedTextStatus.suspended &&
            _statusReason == 'geometryProviderPending') {
          // registry 交接还没完成时，正文只是被 staged（`stageWhileProviderPending`），
          // 子面本来就还没渲染——这条 `noGlyphClusters` 是**预期**而不是失败。旧实现
          // 在这里降级成 `fallback` 并 `HideSurface`，交接于是永远完不成，后面每一行
          // 都停在 fallback/noGlyphClusters。保持 suspended/geometryProviderPending，
          // 等注入侧把 kind=4/id=11 判成 ready 再往下走。
          _surfaceVisible = false;
          break;
        }
        _activationFailure(event.reason ?? event.status, withdrawClaim: false);
        break;
      case 'emptyText':
        _setStatus(
          GalAttachedTextStatus.waitingForBodyThread,
          reason: event.reason,
        );
        break;
      case 'targetUnavailable':
      case 'surfaceUnavailable':
      case 'invalidConfiguration':
      case 'exclusiveFullscreenUnavailable':
        _activationFailure(event.reason);
        break;
      case 'captureSuppressed':
      // A scaling window publishes its viewport separately from SrcHWND.
      // Hide hit geometry while that mapping is unavailable, but keep the
      // provider claim so native can recover when Magpie closes or stabilizes.
      case 'targetMappingUnavailable':
      case 'targetMinimized':
      case 'hitSnapshotUnavailable':
        _surfaceVisible = false;
        _setStatus(
          GalAttachedTextStatus.suspended,
          reason: _stateEventReason(event),
        );
        break;
      case 'targetBackground':
        _surfaceVisible = false;
        _setStatus(
          GalAttachedTextStatus.suspended,
          reason: _stateEventReason(event),
        );
        // The overlay routing key does not include status reason. A prior
        // noGlyphClusters suspension therefore cannot rely on a fresh session
        // sync when the native health tick reports targetBackground. This
        // method only stages an attached, hidden background calibration state.
        unawaited(_pushLatestTextIfActive());
        break;
      case 'detached':
        _setStatus(
          GalAttachedTextStatus.suspended,
          reason: _stateEventReason(event),
        );
        break;
      default:
        if (event.state == 'error' || event.state == 'unavailable') {
          _activationFailure(_stateEventReason(event));
        } else if (event.state == 'suspended') {
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.suspended,
            reason: _stateEventReason(event),
          );
        } else {
          notifyListeners();
        }
        break;
    }
    // State tokens often stay `calibrating` while the native drag rectangle
    // or style changes. Notify even when [_setStatus] sees no enum change so
    // the workbench adopts the newest native draft before commit.
    notifyListeners();
  }

  /// 状态事件必须留下**可读的**原因（BUG-2143）。
  ///
  /// 运行器对 `targetBackground` / `hitSnapshotUnavailable` 这一族状态并不总是填
  /// `reason`，而这些分支过去把它原样转发，于是宿主侧出现「status=suspended、
  /// reason=null」——真机上这正是 attached 兜底停住却查不出是哪条分支的原因：
  /// 状态名本身（`status`）明明带着答案，却被丢掉了。空原因一律回落到状态名。
  static String? _stateEventReason(GalAttachedSurfaceStateEvent event) {
    final String? reason = event.reason;
    if (reason != null && reason.trim().isNotEmpty) return reason;
    final String status = event.status.trim();
    return status.isEmpty ? null : status;
  }

  Future<void> handleLookupText(GalAttachedLookupHitV19 hit) async {
    final String? dropped = !_matches(hit.target)
        ? 'target_changed'
        : _status != GalAttachedTextStatus.activeAttached
        ? 'status_${_status.name}/$_statusReason'
        : !hit.hasConsistentSourceLength
        ? 'inconsistent_source_length'
        : hit.textGeneration != _textGeneration
        ? 'text_generation_changed'
        : hit.sourceText != _sentSourceText ||
              hit.sourceText != _latestSourceText
        ? 'source_text_changed'
        : null;
    if (dropped != null) {
      // The native click was already swallowed; say why no lookup follows.
      glog('gal-click: dropped reason=$dropped (host)');
      return;
    }
    await _onLookup?.call(hit);
  }

  Future<bool> acceptUnsafeRiskAndRetry(
    GalAttachedUnsafeRiskAcceptanceRequest request,
  ) async {
    if (_unsafeRiskAcceptanceCommitToken != null ||
        !_matchesUnsafeRiskAcceptanceRequest(request)) {
      return false;
    }
    final GalAttachedSurfaceTarget? target = _target;
    final String? exePath = _exePath;
    final String? exeSha256 = _exeSha256;
    if (target == null || exePath == null || exeSha256 == null) return false;
    final String preferenceKey = GalLookupSurfaceProfileV1.storeKeyForExePath(
      exePath,
    );
    // 加固（非已复现 bug）：`_profile` 为 null 时旧实现直接新建一份 `variants: []` 的
    // profile 落盘。正常路径下 `_loadProfile()` 已经把磁盘那份读进来了，所以 null 通常
    // 意味着磁盘本来就空；但只要磁盘上存在一份**能解析**的 profile，就不该被这里新建的
    // 空壳覆盖。先读盘当底稿，读不到才新建。（本轮真机上看到的 `variants: []` 已查明是
    // 集成测试宿主每个 RunId 换一个隔离根导致的，与本分支无关，故不记 bug。）
    final GalLookupSurfaceProfileV1 profile =
        _profile ??
        _readPersistedProfile(exePath) ??
        GalLookupSurfaceProfileV1(
          exePath: exePath,
          exeSha256: exeSha256,
          mode: GalLookupSurfaceMode.auto,
          unsafeLeftClickAccepted: false,
          variants: const <GalLookupSurfaceVariantV1>[],
        );
    final GalLookupSurfaceProfileV1 accepted = profile.copyWith(
      exeSha256: exeSha256,
      unsafeLeftClickAccepted: true,
    );
    final Object? previousPreferenceValue = _profileReader(exePath);
    _unsafeRiskAcceptanceCommitToken = request.token;
    final int acceptanceRevision = ++_unsafeRiskAcceptanceLifecycleRevision;
    notifyListeners();
    final Future<void> persistence = _persistProfile(accepted);
    final int acceptanceWriteSequence =
        _latestPreferenceWriteSequence[preferenceKey]!;
    try {
      await persistence;
    } catch (_) {
      if (_latestPreferenceWriteSequence[preferenceKey] ==
          acceptanceWriteSequence) {
        try {
          // PreferencesRepository updates its cache before awaiting the DB.
          // Restore the previous value even when that compensating DB write
          // also fails, so a same-process reattach cannot observe consent
          // that never became durable.
          await _writeProfileValue(exePath, previousPreferenceValue ?? '');
        } catch (_) {}
      }
      if (_unsafeRiskAcceptanceCommitToken == request.token) {
        _unsafeRiskAcceptanceCommitToken = null;
        ++_unsafeRiskAcceptanceLifecycleRevision;
        notifyListeners();
      }
      return false;
    }
    if (_unsafeRiskAcceptanceCommitToken != request.token ||
        _unsafeRiskAcceptanceLifecycleRevision != acceptanceRevision ||
        _latestPreferenceWriteSequence[preferenceKey] !=
            acceptanceWriteSequence ||
        !_matchesUnsafeRiskAcceptanceRequest(request)) {
      if (_unsafeRiskAcceptanceCommitToken == request.token) {
        _unsafeRiskAcceptanceCommitToken = null;
        ++_unsafeRiskAcceptanceLifecycleRevision;
        notifyListeners();
      }
      return true;
    }
    _profile = accepted;
    _unsafeRiskAcceptanceRequestToken = null;
    _unsafeRiskAcceptanceCommitToken = null;
    ++_unsafeRiskAcceptanceLifecycleRevision;
    notifyListeners();
    final GalAttachedSurfaceTarget? currentTarget = _target;
    if (currentTarget != null &&
        _sameLogicalSurface(currentTarget, target) &&
        _exePath == exePath &&
        _exeSha256 == exeSha256) {
      await _evaluateAndActivate(++_operationGeneration, currentTarget);
    }
    return true;
  }

  Future<void> setMode(
    GalLookupSurfaceMode mode, {
    bool Function()? ifCurrent,
  }) async {
    if (calibrationActive) await cancelCalibration();
    if (ifCurrent?.call() == false) return;
    GalLookupSurfaceProfileV1? profile = _profile;
    final GalAttachedSurfaceTarget? target = _target;
    final pendingDetach = _modeDetach;
    final bool joiningDetach =
        pendingDetach != null &&
        target != null &&
        _sameLogicalSurface(pendingDetach.target, target);
    if (profile == null) {
      final String? exePath = _exePath;
      final String? exeSha256 = _exeSha256;
      if (exePath == null || exeSha256 == null) return;
      profile = GalLookupSurfaceProfileV1(
        exePath: exePath,
        exeSha256: exeSha256,
        mode: GalLookupSurfaceMode.auto,
        unsafeLeftClickAccepted: false,
        variants: const <GalLookupSurfaceVariantV1>[],
      );
    }
    final int modeRevision = ++_unsafeRiskAcceptanceLifecycleRevision;
    final int modeOperation = ++_operationGeneration;
    final GalLookupSurfaceProfileV1 updated = profile.copyWith(mode: mode);
    _profile = updated;
    if (mode == GalLookupSurfaceMode.off) {
      _unsafeRiskAcceptanceRequestToken = null;
      _unsafeRiskAcceptanceCommitToken = null;
      _surfaceVisible = false;
      _setAttachedProviderClaim(false);
      _setStatus(GalAttachedTextStatus.disabled);
    } else if (mode == GalLookupSurfaceMode.nativeOnly || joiningDetach) {
      // Detach retires the runner's HWND/epoch handshake as well as its layout.
      // Close native input before that await, then inspect for a fresh probe.
      _nativeStatus = 'shieldHandshakePending';
      _shieldStatus = const GalAttachedShieldStatus();
      _suspendNativeActivationIfPending(mode, _nativeStatus);
    }
    notifyListeners();
    final Future<void> persistence = _persistProfile(updated);
    try {
      if (target != null) {
        if (mode == GalLookupSurfaceMode.off ||
            mode == GalLookupSurfaceMode.nativeOnly ||
            joiningDetach) {
          _setAttachedProviderClaim(false);
          final Future<GalAttachedCallResult> detaching = joiningDetach
              ? pendingDetach.completion
              : _surfacePort.detach(target);
          _modeDetach = (target: target, completion: detaching);
          try {
            final GalAttachedCallResult detached = await detaching;
            if (_unsafeRiskAcceptanceLifecycleRevision != modeRevision ||
                !_isCurrent(modeOperation, target)) {
              return;
            }
            _adoptNativeMetadata(detached);
            _surfaceVisible = false;
            if (!detached.ok) {
              _activationFailure(detached.error ?? 'mode_detach_failed');
              return;
            }
          } finally {
            if (_unsafeRiskAcceptanceLifecycleRevision == modeRevision &&
                identical(_modeDetach?.completion, detaching)) {
              _modeDetach = null;
            }
          }
        }
        if (mode != GalLookupSurfaceMode.off &&
            (mode == GalLookupSurfaceMode.nativeOnly ||
                _nativeStatus == 'detached')) {
          final GalAttachedCallResult inspection = await _surfacePort
              .inspectTarget(target, launchExePath: _launchExePath);
          if (_unsafeRiskAcceptanceLifecycleRevision != modeRevision ||
              !_isCurrent(modeOperation, target)) {
            return;
          }
          _adoptNativeMetadata(inspection);
          if (!inspection.ok) {
            _activationFailure(inspection.error ?? 'invalid_target_inspection');
            return;
          }
        }
        if (_unsafeRiskAcceptanceLifecycleRevision == modeRevision &&
            _isCurrent(modeOperation, target)) {
          await _evaluateAndActivate(modeOperation, target);
        }
      }
    } finally {
      await persistence;
    }
  }

  Future<void> clearProfile() async {
    final String? exePath = _exePath;
    if (exePath == null) return;
    final GalAttachedSurfaceTarget? target = _target;
    ++_operationGeneration;
    ++_unsafeRiskAcceptanceLifecycleRevision;
    _unsafeRiskAcceptanceRequestToken = null;
    _unsafeRiskAcceptanceCommitToken = null;
    _profile = null;
    _activeVariant = null;
    _activationVariantInFlight = null;
    _activationOperationInFlight = null;
    _clearDraft();
    _setAttachedProviderClaim(false);
    _surfaceVisible = false;
    _setStatus(
      GalAttachedTextStatus.needsCalibration,
      reason: 'profile_cleared',
    );
    final Future<void> persistence = _writeProfileValue(exePath, '');
    try {
      if (target != null) await _surfacePort.detach(target);
    } finally {
      await persistence;
    }
  }

  Future<void> updateActiveStyle(GalLookupTextLayoutV1 layout) async {
    final GalLookupSurfaceProfileV1? profile = _profile;
    final GalLookupReferenceClientV1? client = _currentClient;
    final GalAttachedSurfaceTarget? target = _target;
    if (profile == null ||
        client == null ||
        target == null ||
        _measuredFeed != null ||
        !layout.isValid) {
      return;
    }
    final GalLookupSurfaceVariantV1? selected = profile
        .bestVariantForSourceText(client, _latestSourceText);
    if (selected == null) return;
    final GalLookupSurfaceVariantV1 updatedVariant = GalLookupSurfaceVariantV1(
      aspectRatio: selected.aspectRatio,
      referenceClient: selected.referenceClient,
      bodyRect: selected.bodyRect,
      layout: layout,
      slot: selected.slot,
    );
    final List<GalLookupSurfaceVariantV1> variants = profile.variants
        .map(
          (GalLookupSurfaceVariantV1 variant) =>
              identical(variant, selected) ? updatedVariant : variant,
        )
        .toList(growable: false);
    final GalLookupSurfaceProfileV1 updated = profile.copyWith(
      variants: variants,
    );
    _profile = updated;
    _activeVariant = updatedVariant;
    await _persistProfile(updated);
    if (_status == GalAttachedTextStatus.activeAttached) {
      final GalAttachedCallResult result = await _surfacePort.updateStyle(
        target: target,
        layout: layout,
      );
      _adoptNativeMetadata(result);
      if (!result.ok && _isCurrentSurface(target)) {
        _activationFailure(result.reason ?? result.error);
      }
    }
  }

  /// Hides the attached catch surface for one mining screenshot transaction.
  ///
  /// Acquisition is fenced by the current text generation. Release is fenced
  /// by the exact surface epoch and capture token: text may advance while the
  /// surface is hidden, in which case release stages/synchronizes the current
  /// generation instead of ever reviving the acquisition-time geometry.
  Future<GalAttachedMiningCaptureLease?> acquireMiningCaptureLease({
    bool allowBackgroundCalibrationCapture = false,
  }) async {
    final GalAttachedSurfaceTarget? target = _target;
    final int generation = _textGeneration;
    // The dictionary card owns the singleton mouse hook while it is open, and
    // the mine click itself runs a shield transaction that the attached
    // surface then re-handshakes after. None of these input states invalidate
    // the current text or the configured surface; refusing them made the first
    // mine click fail at random. Native still acknowledges hiding the exact
    // epoch/generation; the caller separately fences the card.
    final bool transientInputOwner =
        (_nativeStatus == 'mouseHookBusy' &&
            (_statusReason ==
                    'low_level_mouse_arm_failed:singleton_owned_by_other_hwnd' ||
                _statusReason ==
                    'low_level_mouse_arm_failed:conflicting_transaction_pending')) ||
        (_nativeStatus == 'shieldHandshakePending' &&
            _statusReason == 'input_shield_rehandshake_pending');
    final bool cardOwnsInput =
        _status == GalAttachedTextStatus.suspended &&
        transientInputOwner &&
        !_surfaceVisible &&
        _attachedProviderClaimed &&
        _activeVariant != null &&
        !calibrationActive;
    if (target == null ||
        _activeCaptureLease != null ||
        !(_status == GalAttachedTextStatus.activeAttached ||
            cardOwnsInput ||
            (allowBackgroundCalibrationCapture &&
                canCaptureCalibrationSample &&
                calibrationCaptureNeedsAttachedLease)) ||
        generation <= 0 ||
        _sentSourceText != _latestSourceText) {
      return null;
    }
    final GalAttachedMiningCaptureLease lease = GalAttachedMiningCaptureLease(
      target: target,
      textGeneration: generation,
      captureGeneration: ++_nextCaptureGeneration,
    );
    _activeCaptureLease = lease;
    final GalAttachedCallResult result;
    try {
      result = await _surfacePort.suspendForCapture(
        target: target,
        textGeneration: generation,
        captureGeneration: lease.captureGeneration,
      );
    } catch (_) {
      // The local channel may lose a reply after native has already hidden the
      // HWND. Always attempt the same-token unwind before propagating.
      await releaseMiningCaptureLease(lease);
      rethrow;
    }
    if (!result.ok) {
      // Production MethodChannel failures are returned as a non-ok result,
      // including a malformed/lost reply after native may already have
      // consumed this exact token and hidden the catch surface.  Treat those
      // exactly like a thrown transport error: release the same token.  A
      // native rejection during that unwind detaches fail-closed, so neither
      // side can retain an orphaned capture_suppressed state.
      await releaseMiningCaptureLease(lease);
      return null;
    }
    if (!_matches(target) || generation != _textGeneration) {
      // A sentence/HWND race after the native acknowledgement must not strand
      // capture_suppressed_. Same epoch/token release synchronizes the newer
      // text; an epoch transition has already reset native state and is a no-op.
      await releaseMiningCaptureLease(lease);
      return null;
    }
    _adoptNativeMetadata(result);
    _surfaceVisible = false;
    notifyListeners();
    return lease;
  }

  Future<void> releaseMiningCaptureLease(GalAttachedMiningCaptureLease lease) {
    if (_activeCaptureLease?.captureGeneration != lease.captureGeneration) {
      return Future<void>.value();
    }
    final Future<void>? pending = _captureReleaseFuture;
    if (pending != null &&
        _captureReleaseGeneration == lease.captureGeneration) {
      return pending;
    }
    final Future<void> operation = _releaseMiningCaptureLeaseOnce(lease);
    _captureReleaseGeneration = lease.captureGeneration;
    _captureReleaseFuture = operation;
    return operation;
  }

  Future<void> _releaseMiningCaptureLeaseOnce(
    GalAttachedMiningCaptureLease lease,
  ) async {
    try {
      GalAttachedSurfaceTarget? current = _target;
      if (current == null || !_sameLogicalSurface(current, lease.target)) {
        // Detach/adopt-new-epoch clears native suppression as part of the same
        // lifecycle transition. Never send an old epoch/token into the new one.
        if (_activeCaptureLease?.captureGeneration == lease.captureGeneration) {
          _activeCaptureLease = null;
        }
        return;
      }

      // captureSuppressed is a public suspended state, so ordinary active-only
      // pushing may not have staged a sentence that arrived during capture.
      // Do it while the HWND is still hidden; native release then lays out only
      // its internally current generation.
      while (_sentSourceText != _latestSourceText) {
        final String textAtRelease = _latestSourceText;
        final bool staged;
        try {
          staged = await _pushText(textAtRelease);
        } catch (error) {
          current = _target;
          final Object? detachError = current == null
              ? null
              : await _detachCaptureFailClosed(
                  current,
                  lease,
                  reason: 'capture_restore_text_push_threw',
                );
          throw StateError(
            'capture_restore_text_push_threw: $error'
            '${detachError == null ? '' : '; fail_closed_detach_failed: $detachError'}',
          );
        }
        if (!staged && _latestSourceText != textAtRelease) {
          // A newer source superseded this push. Converge to that generation
          // while the exact capture token still keeps all geometry hidden.
          continue;
        }
        if (!staged && _sentSourceText != _latestSourceText) {
          // A response-level layout rejection means releasing would expose the
          // acquisition sentence. Detach is the only fail-closed unwind: it
          // clears native suppression and all hit geometry together.
          current = _target;
          final Object? detachError = current == null
              ? null
              : await _detachCaptureFailClosed(
                  current,
                  lease,
                  reason: 'capture_restore_text_layout_rejected',
                );
          throw StateError(
            'capture_restore_text_layout_rejected'
            '${detachError == null ? '' : '; fail_closed_detach_failed: $detachError'}',
          );
        }
      }

      current = _target;
      if (current == null || !_sameLogicalSurface(current, lease.target)) {
        if (_activeCaptureLease?.captureGeneration == lease.captureGeneration) {
          _activeCaptureLease = null;
        }
        return;
      }
      final int currentTextGeneration = _textGeneration;
      final GalAttachedCallResult result;
      try {
        result = await _surfacePort.restoreAfterCapture(
          target: current,
          textGeneration: currentTextGeneration,
          captureGeneration: lease.captureGeneration,
        );
      } catch (error, stackTrace) {
        // The reply can be lost after native has consumed the token. Retrying
        // would only produce stale_capture_lease and leave Dart permanently
        // busy. Detach is the fail-closed reconciliation: whether restore ran
        // or not, it clears suppression and geometry without reviving the old
        // sentence, then the next explicit activation starts a fresh lease.
        final Object? detachError = await _detachCaptureFailClosed(
          current,
          lease,
          reason: 'capture_restore_reply_lost',
        );
        if (detachError != null) {
          throw StateError(
            'capture_restore_reply_lost; fail_closed_detach_failed: '
            '$detachError; original: $error',
          );
        }
        Error.throwWithStackTrace(error, stackTrace);
      }
      if (_activeCaptureLease?.captureGeneration != lease.captureGeneration ||
          _target == null ||
          !_sameLogicalSurface(_target!, lease.target)) {
        return;
      }
      _adoptNativeMetadata(result);
      _surfaceVisible = result.surfaceVisible;
      final bool barrierFailedAfterTokenConsumed =
          result.reason == 'capture_dwm_flush_failed' ||
          result.error == 'capture_dwm_flush_failed';
      if (result.ok || barrierFailedAfterTokenConsumed) {
        // Native consumes the exact token before its restore barrier. A failed
        // DwmFlush is reported, but must not keep Dart believing the HWND is
        // suppressed and block every later mining transaction.
        _activeCaptureLease = null;
      }
      notifyListeners();
      if (!result.ok) {
        if (!barrierFailedAfterTokenConsumed) {
          final Object? detachError = await _detachCaptureFailClosed(
            current,
            lease,
            reason: result.reason ?? result.error ?? 'capture_restore_rejected',
          );
          if (detachError != null) {
            throw StateError(
              '${result.reason ?? result.error ?? 'capture_restore_rejected'}; '
              'fail_closed_detach_failed: $detachError',
            );
          }
        }
        throw StateError(
          result.reason ?? result.error ?? 'attached_capture_restore_rejected',
        );
      }
    } finally {
      if (_captureReleaseGeneration == lease.captureGeneration) {
        _captureReleaseGeneration = null;
        _captureReleaseFuture = null;
      }
    }
  }

  Future<Object?> _detachCaptureFailClosed(
    GalAttachedSurfaceTarget target,
    GalAttachedMiningCaptureLease lease, {
    required String reason,
  }) async {
    Object? detachError;
    try {
      final GalAttachedCallResult result = await _surfacePort.detach(target);
      if (!result.ok) {
        detachError = StateError(
          result.reason ??
              result.error ??
              'capture_fail_closed_detach_rejected',
        );
      }
    } catch (error) {
      detachError = error;
    }
    if (_activeCaptureLease?.captureGeneration == lease.captureGeneration &&
        _target != null &&
        _sameLogicalSurface(_target!, lease.target)) {
      _surfaceVisible = false;
      if (detachError == null) {
        _activeCaptureLease = null;
        // Native Detach clears its source/layout. Force the next explicit
        // activation to republish the current hooked sentence even if the
        // Dart source string itself did not change.
        _sentSourceText = '';
        _activationFailure(reason);
      } else {
        // A non-ok MethodChannel result is transport-ambiguous: native may
        // still own the capture token. Keep the Dart lease latched and the
        // surface unusable instead of claiming that fail-closed detach ran.
        // A later session/surface epoch reset is the only safe reconciliation.
        _activationFailure('capture_fail_closed_detach_unconfirmed');
      }
      notifyListeners();
    }
    return detachError;
  }

  Future<void> _persistProfile(GalLookupSurfaceProfileV1 profile) =>
      _writeProfileValue(profile.exePath, jsonEncode(profile.toJson()));

  Future<void> _writeProfileValue(String exePath, Object? value) {
    // Every mutation writes the complete profile object. Preserve invocation
    // order so a slower stale consent write cannot resurrect authorization
    // after a later mode change or clear. Sequenced per preference key (the
    // one [GalLookupSurfaceProfileV1.storeKeyForExePath] derives).
    final int sequence = ++_nextPreferenceWriteSequence;
    _latestPreferenceWriteSequence[GalLookupSurfaceProfileV1.storeKeyForExePath(
          exePath,
        )] =
        sequence;
    final Future<void> operation = _preferenceWriteTail.then(
      (_) => _profileWriter(exePath, value),
    );
    _preferenceWriteTail = operation.catchError((Object _, StackTrace __) {});
    return operation;
  }

  Future<void> _pushLatestTextIfActive() async {
    if (_measuredFeed != null) {
      // 实测路线没有「按 texthooker 文本排版」这回事：只重发 DOM 最新快照。
      _scheduleMeasuredPush(_measuredFeed!.latest);
      return;
    }
    // While the samples dialog owns the foreground, the native surface stays
    // hidden as targetBackground. Its text still has to advance: a later
    // calibration capture requires the exact current text generation before it
    // may acquire a visibility lease.
    final bool stageForBackgroundCalibrationCapture =
        _status == GalAttachedTextStatus.suspended &&
        _statusReason == 'targetBackground' &&
        calibrationCaptureNeedsAttachedLease;
    if ((_status != GalAttachedTextStatus.activeAttached &&
            !calibrationActive &&
            _activeCaptureLease == null &&
            !stageForBackgroundCalibrationCapture) ||
        _latestSourceText == _sentSourceText) {
      return;
    }
    // A newer inspected sentence can arrive while Configure is in flight.
    // Never publish it with the slot that just finished installing.
    if (!calibrationActive &&
        _activeCaptureLease == null &&
        !stageForBackgroundCalibrationCapture &&
        _latestSourceText.isNotEmpty) {
      final GalLookupSurfaceVariantV1? selected =
          _profile != null && _currentClient != null
          ? _profile!.bestVariantForSourceText(
              _currentClient!,
              _latestSourceText,
            )
          : null;
      if (selected == null || !identical(selected, _activeVariant)) return;
    }
    await _pushText(_latestSourceText);
  }

  Future<bool> _pushText(
    String sourceText, {
    bool stageWhileProviderPending = false,
  }) {
    final GalAttachedSurfaceTarget? target = _target;
    // 实测模式下 runner 对 attachedUpdateText 一律回 measured_layout_active。
    if (target == null || _measuredFeed != null) {
      return Future<bool>.value(false);
    }
    final Future<bool>? pending = _textPushFuture;
    if (pending != null &&
        _textPushTarget?.matches(target) == true &&
        _textPushSource == sourceText &&
        _textPushStagesProviderPending == stageWhileProviderPending) {
      return pending;
    }
    final int operation = ++_textPushOperation;
    final Future<bool> future = _runPushText(
      operation: operation,
      target: target,
      sourceText: sourceText,
      stageWhileProviderPending: stageWhileProviderPending,
    );
    _textPushTarget = target;
    _textPushSource = sourceText;
    _textPushStagesProviderPending = stageWhileProviderPending;
    _textPushFuture = future;
    return future;
  }

  Future<bool> _runPushText({
    required int operation,
    required GalAttachedSurfaceTarget target,
    required String sourceText,
    required bool stageWhileProviderPending,
  }) async {
    final String? providerPendingStatus = _nativeStatus;
    final int? providerPendingKind = _providerKind;
    final int? providerPendingId = _providerId;
    final int? providerPendingState = _providerStatus;
    final int generation = ++_textGeneration;
    try {
      final GalAttachedCallResult result = await _surfacePort.updateText(
        target: target,
        sourceText: sourceText,
        textGeneration: generation,
      );
      if (!_isCurrentSurface(target) || generation != _textGeneration) {
        return false;
      }
      _adoptNativeMetadata(result);
      if (!result.ok) {
        if (calibrationActive) {
          _setCalibrationState(
            status: result.status,
            reason: result.reason ?? result.error,
            visible: false,
            failed: true,
          );
        } else {
          _activationFailure(result.reason ?? result.error);
        }
        return false;
      }
      _sentSourceText = sourceText;
      if (stageWhileProviderPending) {
        // updateText may stage clusters while the registry drains the previous
        // mouse transaction, but its reply is not a provider-ownership lease.
        // Keep the configure result authoritative until a health event reports
        // kind=4/id=11 as ready/active.
        _nativeStatus = providerPendingStatus ?? 'geometryProviderPending';
        _providerKind = providerPendingKind;
        _providerId = providerPendingId;
        _providerStatus = providerPendingState;
        _surfaceVisible = false;
      } else if (!calibrationActive) {
        _surfaceVisible = _activeCaptureLease == null && result.surfaceVisible;
      }
      notifyListeners();
      return true;
    } finally {
      if (_textPushOperation == operation) {
        _textPushFuture = null;
        _textPushTarget = null;
        _textPushSource = null;
        _textPushStagesProviderPending = false;
      }
    }
  }

  Future<void> detach() async {
    ++_unsafeRiskAcceptanceLifecycleRevision;
    final bool riskRequestRetired =
        _unsafeRiskAcceptanceRequestToken != null ||
        _unsafeRiskAcceptanceCommitToken != null;
    _unsafeRiskAcceptanceRequestToken = null;
    _unsafeRiskAcceptanceCommitToken = null;
    if (riskRequestRetired) notifyListeners();
    final GalAttachedSurfaceTarget? target = _target;
    if (target == null) {
      if (_status != GalAttachedTextStatus.disabled) {
        _resetLocalState();
        notifyListeners();
      }
      return;
    }
    ++_operationGeneration;
    await _surfacePort.detach(target);
    if (_isCurrentSurface(target)) {
      _resetLocalState();
      notifyListeners();
    }
  }

  void _clearDraft() {
    _draftBodyRect = null;
    _draftLayout = null;
    _calibrationSlot = null;
    _calibrationProbeMask = 0;
    _calibrationStatus = GalAttachedCalibrationStatus.idle;
    _probeStartObservedIndex = null;
    _probeMiddleObservedIndex = null;
    _probeEndObservedIndex = null;
  }

  void _resetLocalState() {
    _resetMeasuredState();
    _committedCalibrationGeneration = null;
    _target = null;
    _profile = null;
    _activeVariant = null;
    _activationVariantInFlight = null;
    _activationOperationInFlight = null;
    _currentClient = null;
    _awaitingClient = false;
    _awaitingClientInspectOnly = false;
    _targetRejected = false;
    _exePath = null;
    _exeSha256 = null;
    _launchExePath = null;
    _latestSourceText = '';
    _sentSourceText = '';
    _textGeneration = 0;
    _activeCaptureLease = null;
    _captureReleaseFuture = null;
    _captureReleaseGeneration = null;
    ++_textPushOperation;
    _textPushFuture = null;
    _textPushTarget = null;
    _textPushSource = null;
    _textPushStagesProviderPending = false;
    _retiredTargetHwnds.clear();
    _activationDeferred = false;
    _clearDraft();
    _surfaceVisible = false;
    _nativeStatus = null;
    _shieldStatus = const GalAttachedShieldStatus();
    _providerKind = null;
    _providerId = null;
    _providerStatus = null;
    _attachedProviderClaimed = false;
    _forceAttachedProvider = false;
    _unsafeRiskAcceptanceRequestToken = null;
    _unsafeRiskAcceptanceCommitToken = null;
    _probeStartObservedIndex = null;
    _probeMiddleObservedIndex = null;
    _probeEndObservedIndex = null;
    _statusReason = null;
    _status = GalAttachedTextStatus.disabled;
  }

  Future<bool> _claimAttachedProvider(
    int operation,
    GalAttachedSurfaceTarget target, {
    required GalLookupSurfaceMode profileMode,
    bool forceAttached = false,
    bool Function()? stillCurrent,
  }) async {
    if (stillCurrent != null && !stillCurrent()) return false;
    _setAttachedProviderClaim(true, forceAttached: forceAttached);
    final GalAttachedBeforeActivationCallback? callback =
        _onBeforeAttachedActivation;
    if (callback != null) {
      try {
        await callback(profileMode, forceAttached: forceAttached);
      } catch (_) {
        // BUG-2142：只有仍然当前的这一轮才有权撤回认领。被抢占的旧轮次去撤，撤掉的是
        // **新轮次刚发出的**那份认领。
        if (_isCurrent(operation, target)) {
          _setAttachedProviderClaim(false);
          _activationFailure('provider_handoff_failed');
        }
        return false;
      }
    }
    if (stillCurrent != null && !stillCurrent()) {
      // BUG-2142：被抢占时**不得**撤回认领。`_attachedProviderClaimed` 是跨轮次共享的
      // 单一状态，新一轮已经（或即将）自己认领；旧轮次在这里撤一次，注入侧 registry
      // 下一拍看到的就是 attachedReady=false，于是永远不会把 kind=4/id=11 判成 ready，
      // 而宿主又在等这个 ready 才进 activeAttached —— 两边互等成活锁，状态永久停在
      // geometryProviderPending。真机 WoH 上复现为「认领 40ms 后被撤回」。
      // 认领的释放由当前轮次的 detach / 失败分支负责，不由旧轮次代劳。
      return false;
    }
    return _isCurrent(operation, target);
  }

  void _clearActivationInFlight(int operation) {
    if (_activationOperationInFlight != operation) return;
    _activationOperationInFlight = null;
    _activationVariantInFlight = null;
  }

  void _setAttachedProviderClaim(bool claimed, {bool forceAttached = false}) {
    final bool normalizedForce = claimed && forceAttached;
    if (_attachedProviderClaimed == claimed &&
        _forceAttachedProvider == normalizedForce) {
      return;
    }
    _attachedProviderClaimed = claimed;
    _forceAttachedProvider = normalizedForce;
    notifyListeners();
  }

  bool _isCurrent(int operation, GalAttachedSurfaceTarget target) =>
      operation == _operationGeneration &&
      _target != null &&
      _sameLogicalSurface(_target!, target);

  bool _matches(GalAttachedSurfaceTarget target) =>
      _target?.matches(target) ?? false;

  bool _isCurrentSurface(GalAttachedSurfaceTarget target) =>
      _target != null && _sameLogicalSurface(_target!, target);

  bool _matchesUnsafeRiskAcceptanceRequest(
    GalAttachedUnsafeRiskAcceptanceRequest request,
  ) =>
      needsUnsafeRiskAcceptance &&
      _unsafeRiskAcceptanceRequestToken == request.token &&
      _target != null &&
      _sameLogicalSurface(_target!, request.target) &&
      _exePath == request.exePath &&
      _exeSha256 == request.exeSha256;

  bool _adoptLifecycleTarget(GalAttachedSurfaceTarget incoming) {
    final GalAttachedSurfaceTarget? current = _target;
    if (_targetRejected ||
        current == null ||
        !_sameLogicalSurface(current, incoming)) {
      return false;
    }
    if (current.targetHwnd == incoming.targetHwnd) return true;
    if (_retiredTargetHwnds.contains(incoming.targetHwnd)) return false;
    _retiredTargetHwnds.add(current.targetHwnd);
    _target = incoming;
    return true;
  }

  static bool _sameLogicalSurface(
    GalAttachedSurfaceTarget left,
    GalAttachedSurfaceTarget right,
  ) =>
      left.sessionEpoch == right.sessionEpoch &&
      left.surfaceEpoch == right.surfaceEpoch &&
      left.targetPid == right.targetPid;

  void _setStatus(GalAttachedTextStatus value, {String? reason}) {
    final int? previousRiskRequestToken = _unsafeRiskAcceptanceRequestToken;
    final int? previousRiskCommitToken = _unsafeRiskAcceptanceCommitToken;
    if (value == GalAttachedTextStatus.needsRiskAcceptance) {
      _unsafeRiskAcceptanceRequestToken ??=
          ++_nextUnsafeRiskAcceptanceRequestToken;
    } else if (value != GalAttachedTextStatus.suspended) {
      _unsafeRiskAcceptanceRequestToken = null;
      _unsafeRiskAcceptanceCommitToken = null;
    }
    final bool riskRequestChanged =
        previousRiskRequestToken != _unsafeRiskAcceptanceRequestToken ||
        previousRiskCommitToken != _unsafeRiskAcceptanceCommitToken;
    final bool changed =
        _status != value || _statusReason != reason || riskRequestChanged;
    _status = value;
    _statusReason = reason;
    if (changed) {
      if (riskRequestChanged) ++_unsafeRiskAcceptanceLifecycleRevision;
      notifyListeners();
    }
  }

  void _adoptNativeMetadata(GalAttachedCallResult result) {
    if (result.status != null) _nativeStatus = result.status;
    _shieldStatus = result.shield;
    if (result.providerKind != null) _providerKind = result.providerKind;
    if (result.providerId != null) _providerId = result.providerId;
    if (result.providerStatus != null) {
      _providerStatus = result.providerStatus;
    }
    if (result.probeStartObservedIndex != null) {
      _probeStartObservedIndex = result.probeStartObservedIndex;
    }
    if (result.probeMiddleObservedIndex != null) {
      _probeMiddleObservedIndex = result.probeMiddleObservedIndex;
    }
    if (result.probeEndObservedIndex != null) {
      _probeEndObservedIndex = result.probeEndObservedIndex;
    }
    if (calibrationActive) {
      if (result.bodyRect != null) _draftBodyRect = result.bodyRect;
      if (result.layout != null) _draftLayout = result.layout;
      _probeStartObservedIndex = result.probeStartObservedIndex;
      _probeMiddleObservedIndex = result.probeMiddleObservedIndex;
      _probeEndObservedIndex = result.probeEndObservedIndex;
      _calibrationProbeMask = result.calibrationProbeMask & 7;
      _setCalibrationState(
        status: result.status,
        reason: result.reason ?? result.error,
        visible: result.surfaceVisible,
        failed: !result.ok,
      );
    }
  }

  void _setCalibrationState({
    required String? status,
    required String? reason,
    required bool visible,
    bool failed = false,
  }) {
    final bool faulted =
        _shieldStatus.conclusion == GalAttachedShieldConclusion.faulted;
    _calibrationStatus = failed || faulted
        ? GalAttachedCalibrationStatus.failed
        : switch (status) {
            'calibrating' when visible => GalAttachedCalibrationStatus.ready,
            'targetBackground' ||
            'targetMinimized' ||
            'targetCloaked' ||
            'captureSuppressed' => GalAttachedCalibrationStatus.paused,
            'shieldFaulted' ||
            'inputShieldUnavailable' ||
            'mouseHookBusy' ||
            'hitSnapshotUnavailable' ||
            'targetUnavailable' ||
            'surfaceUnavailable' ||
            'invalidConfiguration' ||
            'exclusiveFullscreenUnavailable' ||
            'noGlyphClusters' ||
            'emptyText' => GalAttachedCalibrationStatus.failed,
            _ => GalAttachedCalibrationStatus.preparing,
          };
    _surfaceVisible = _calibrationStatus == GalAttachedCalibrationStatus.ready;
    _setStatus(
      _surfaceVisible
          ? GalAttachedTextStatus.calibrating
          : GalAttachedTextStatus.suspended,
      reason: reason ?? (faulted ? 'input_shield_faulted' : status),
    );
    _logCalibrationState();
  }

  void _logCalibrationState() {
    if (!calibrationActive || _calibrationLogCount >= 64) return;
    String token(String? value) {
      final String safe = (value ?? '-').replaceAll(
        RegExp(r'[^a-zA-Z0-9_.:-]'),
        '_',
      );
      return safe.length <= 128 ? safe : safe.substring(0, 128);
    }

    final GalAttachedShieldStatus shield = _shieldStatus;
    final String state =
        'session=${_target?.sessionEpoch} surface=${_target?.surfaceEpoch} '
        'phase=${_calibrationStatus.name} status=${token(_nativeStatus)} '
        'reason=${token(_statusReason)} surfaceVisible=$_surfaceVisible '
        'textGeneration=$_textGeneration '
        'probeIndices=$_probeStartObservedIndex,$_probeMiddleObservedIndex,'
        '$_probeEndObservedIndex probeMask=$_calibrationProbeMask '
        'shieldAvailable=${shield.available} request=${shield.requestSeq} '
        'applied=${shield.appliedSeq} owner=${shield.ownerKind} '
        'target=${shield.targetHwnd} transaction=${shield.transactionId} '
        'buttons=${shield.activeButtons} allowRisk=${shield.allowRisk} '
        'required=${shield.requiredMask} ready=${shield.readyMask} '
        'observed=${shield.observedMask} fault=${shield.faultMask} '
        'flags=${shield.statusFlags}';
    if (state == _lastCalibrationLog) return;
    _lastCalibrationLog = state;
    _calibrationLogCount++;
    _calibrationLog('gal-calibration: record=$_calibrationLogCount $state');
  }

  GalAttachedCalibrationProbes _onlyObservedConfirmations(
    GalAttachedCalibrationProbes probes,
  ) => GalAttachedCalibrationProbes(
    startIndex: probes.startIndex,
    middleIndex: probes.middleIndex,
    endIndex: probes.endIndex,
    startConfirmed:
        probes.startConfirmed && _probeStartObservedIndex == probes.startIndex,
    middleConfirmed:
        probes.middleConfirmed &&
        _probeMiddleObservedIndex == probes.middleIndex,
    endConfirmed:
        probes.endConfirmed && _probeEndObservedIndex == probes.endIndex,
  );

  bool _allProbeIndicesObserved(GalAttachedCalibrationProbes probes) =>
      _probeStartObservedIndex == probes.startIndex &&
      _probeMiddleObservedIndex == probes.middleIndex &&
      _probeEndObservedIndex == probes.endIndex;

  /// 恒 true：风险已恒定接受（见 _unsafeLeftClickAlwaysAccepted）。
  // ── 实测排版路线 ──────────────────────────────────────────────────────────

  /// inspect 之后的实测激活：不需要校准 profile。
  ///
  /// 顺序照 runner 契约：先认领 attached provider 并把几何准入切到 attachedOnly
  /// （[_claimAttachedProvider] → `_beforeAttachedActivation`，不发就会一直停在
  /// geometryProviderPending），再 configureMeasured，之后才订阅 DOM 帧推几何。
  Future<void> _evaluateAndActivateMeasured(
    int operation,
    GalAttachedSurfaceTarget target, {
    bool Function()? stillCurrent,
  }) async {
    final GalMeasuredTextFeed? feed = _measuredFeed;
    if (feed == null) return;
    final GalLookupSurfaceMode mode =
        _profile?.mode ?? GalLookupSurfaceMode.auto;
    // 用户对这个 exe 显式关掉了游戏内查词：实测路线同样尊重。
    if (mode == GalLookupSurfaceMode.off) {
      _setAttachedProviderClaim(false);
      _surfaceVisible = false;
      _setStatus(GalAttachedTextStatus.disabled);
      return;
    }
    if (_shieldStatus.conclusion == GalAttachedShieldConclusion.faulted) {
      _activationFailure('input_shield_faulted');
      return;
    }
    if (_measuredConfigured && _attachedProviderClaimed) {
      // 已配置且仍持有认领（例如用户切模式后重评）：只刷新状态并重发最新快照。
      // 认领被撤过（失败分支）就整条重走：重新认领 + configureMeasured（同源重配
      // 不清空 runner 侧当前行）。
      _refreshMeasuredStatus();
      _scheduleMeasuredPush(feed.latest, force: true);
      return;
    }
    final bool claimed = await _claimAttachedProvider(
      operation,
      target,
      profileMode: mode,
      // 实测几何本身就是 attached 几何：准入固定 attachedOnly，不让 native provider 抢。
      forceAttached: true,
      stillCurrent: stillCurrent,
    );
    if (!claimed) return;
    final GalAttachedCallResult result = await _surfacePort.configureMeasured(
      target: target,
      measuredSource: feed.measuredSource,
    );
    if (!_isCurrent(operation, target) ||
        (stillCurrent != null && !stillCurrent()) ||
        !identical(feed, _measuredFeed)) {
      return;
    }
    _adoptNativeMetadata(result);
    if (result.shield.conclusion == GalAttachedShieldConclusion.faulted) {
      _activationFailure('input_shield_faulted');
      return;
    }
    if (!result.ok) {
      final String reason =
          result.error ?? result.reason ?? 'measured_configure_failed';
      _measuredDiagnostic('configure_rejected reason=$reason');
      _activationFailure(reason);
      return;
    }
    _measuredConfigured = true;
    _surfaceVisible = false;
    _measuredFrameSubscription ??= feed.frames.listen((
      GalMeasuredTextFrame frame,
    ) {
      if (identical(feed, _measuredFeed)) _scheduleMeasuredPush(frame);
    }, onDone: () => unawaited(_onMeasuredFeedEnded(feed)));
    _refreshMeasuredStatus();
    _scheduleMeasuredPush(feed.latest);
  }

  /// 实测源断开（游戏退出 / CDP 断开 / 会话停源 / OCR 会话结束）：撤掉实测几何。
  ///
  /// 旧句的命中框绝不能比数据源活得久；之后由 central sync 按「没有 feed」重新接管
  /// （回到校准路线，没有 profile 时安静挂起）。
  Future<void> _onMeasuredFeedEnded(GalMeasuredTextFeed feed) async {
    if (!identical(feed, _measuredFeed) || _target == null) return;
    _measuredDiagnostic('feed_ended ${feed.diagnosticLabel}');
    await detach();
  }

  /// 按 provider 交接与最近一次发布结果得出公开状态。
  void _refreshMeasuredStatus({String? reason}) {
    if (!_attachedProviderClaimed ||
        !_attachedRegistryProviderReady(
          _providerKind,
          _providerId,
          _providerStatus,
        )) {
      _surfaceVisible = false;
      _setStatus(
        GalAttachedTextStatus.suspended,
        reason: _nativeStatus == 'shieldHandshakePending'
            ? 'shieldHandshakePending'
            : 'geometryProviderPending',
      );
      return;
    }
    final String? stale = _measuredStaleReason;
    if (stale != null) {
      _surfaceVisible = false;
      _setStatus(GalAttachedTextStatus.suspended, reason: stale);
      return;
    }
    if (_sentSourceText.isEmpty) {
      _setStatus(
        GalAttachedTextStatus.waitingForBodyThread,
        reason: 'measured_waiting_complete_line',
      );
      return;
    }
    _setStatus(GalAttachedTextStatus.activeAttached, reason: reason);
  }

  void _handleMeasuredSurfaceState(GalAttachedSurfaceStateEvent event) {
    if (_shieldStatus.conclusion == GalAttachedShieldConclusion.faulted) {
      _activationFailure(event.reason ?? 'input_shield_faulted');
      return;
    }
    switch (event.status) {
      case 'measuredLayoutStale':
        // runner 已撤掉旧框（缩放 / 测量尺寸与客户区不符）：拿 DOM 最新快照重测重发。
        // 同一份测量已被拒过就不重发，等观察脚本推来新快照（resize 本身会触发）。
        _surfaceVisible = false;
        _measuredStaleReason =
            _stateEventReason(event) ?? 'measuredLayoutStale';
        _setStatus(
          GalAttachedTextStatus.suspended,
          reason: _measuredStaleReason,
        );
        _scheduleMeasuredPush(_measuredFeed?.latest, force: true);
        break;
      case 'geometryProviderPending':
        _surfaceVisible = false;
        _setStatus(
          GalAttachedTextStatus.suspended,
          reason: 'geometryProviderPending',
        );
        break;
      case 'ready':
      case 'visible':
      case 'visibleRisky':
      case 'emptyText':
        if (!_attachedProviderClaimed && _target != null) {
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.suspended,
            reason: 'geometryProviderPending',
          );
          unawaited(_evaluateAndActivate(++_operationGeneration, event.target));
          break;
        }
        _refreshMeasuredStatus(reason: event.reason);
        break;
      case 'targetUnavailable':
      case 'surfaceUnavailable':
      case 'invalidConfiguration':
      case 'exclusiveFullscreenUnavailable':
        _activationFailure(event.reason);
        break;
      default:
        if (event.state == 'error' || event.state == 'unavailable') {
          _activationFailure(_stateEventReason(event));
        } else if (event.state == 'suspended') {
          _surfaceVisible = false;
          _setStatus(
            GalAttachedTextStatus.suspended,
            reason: _stateEventReason(event),
          );
        }
        break;
    }
  }

  /// 排队发布一帧；同一时刻只有一个 updateMeasuredText 在途，期间到达的帧只保留最新一帧。
  void _scheduleMeasuredPush(
    GalMeasuredTextFrame? frame, {
    bool force = false,
  }) {
    if (frame == null || !_measuredConfigured || _target == null) return;
    _measuredPendingFrame = frame;
    _measuredPendingForce = _measuredPendingForce || force;
    if (_measuredPushing) return;
    _measuredPushing = true;
    _measuredDrain = _drainMeasuredPushes();
  }

  Future<void> _drainMeasuredPushes() async {
    try {
      while (true) {
        final GalMeasuredTextFrame? frame = _measuredPendingFrame;
        if (frame == null) break;
        final bool force = _measuredPendingForce;
        _measuredPendingFrame = null;
        _measuredPendingForce = false;
        await _pushMeasuredFrame(frame, force: force);
      }
    } catch (error, stackTrace) {
      _measuredDiagnostic('push_exception $error\n$stackTrace');
    } finally {
      _measuredPushing = false;
    }
  }

  /// runner 在这些拒收之前就返回、不会接下本行身份（文本 + generation）。
  static const Set<String> _measuredRejectionsBeforeIdentity = <String>{
    'stale_epoch',
    'stale_text_generation',
    'invalid_text_generation',
    'measured_layout_not_configured',
    'source_text_too_large',
    'measured_glyphs_malformed',
    'invalid_target',
    'attached_surface_unavailable',
    'unsupported',
    'platform_error',
  };

  Future<void> _pushMeasuredFrame(
    GalMeasuredTextFrame frame, {
    required bool force,
  }) async {
    final GalAttachedSurfaceTarget? target = _target;
    if (target == null || !_measuredConfigured) return;
    final GalAttachedMeasuredPayload payload =
        galAttachedMeasuredPayloadForFrame(frame);
    final GalAttachedMeasuredPayload sent =
        _measuredLastPayload ?? const GalAttachedMeasuredPayload.clear();
    // 同一份测量在**同一客户区尺寸**下已经被拒：不管是不是重发请求，都等一份新的
    // DOM 快照或一次客户区尺寸变化（runner 的状态签名带实时客户区尺寸，尺寸一变就
    // 发状态事件，走 measuredLayoutStale 分支强制重发到这里）。
    if (payload == _measuredRejectedPayload &&
        _liveClientSize() == _measuredRejectedClientSize) {
      return;
    }
    if (!force && _measuredRejectedPayload == null && payload == sent) return;
    // 同一句重测（缩放 / 重排）沿用 generation——runner 只接受「同句同代或更新」。
    final bool sameLine =
        _textGeneration > 0 && payload.sourceText == _sentSourceText;
    final int generation = sameLine ? _textGeneration : _textGeneration + 1;
    // 清空不带几何，但 runner 仍校验客户区尺寸为正。
    final int clientWidth = payload.isClear
        ? (frame.clientWidth > 0 ? frame.clientWidth : 1)
        : payload.clientWidth;
    final int clientHeight = payload.isClear
        ? (frame.clientHeight > 0 ? frame.clientHeight : 1)
        : payload.clientHeight;
    final GalAttachedCallResult result = await _surfacePort.updateMeasuredText(
      target: target,
      sourceText: payload.sourceText,
      textGeneration: generation,
      glyphs: payload.glyphs,
      clientWidth: clientWidth,
      clientHeight: clientHeight,
      clientSizeTolerance: payload.isClear
          ? galAttachedMeasuredClientSizeTolerance(frame.devicePixelRatio)
          : payload.clientSizeTolerance,
    );
    if (!_isCurrentSurface(target) || !_measuredConfigured) return;
    _adoptNativeMetadata(result);
    if (result.ok) {
      _textGeneration = generation;
      _sentSourceText = payload.sourceText;
      _latestSourceText = payload.sourceText;
      _measuredLastPayload = payload;
      _measuredRejectedPayload = null;
      _measuredRejectedClientSize = null;
      _measuredStaleReason = null;
      _surfaceVisible = _activeCaptureLease == null && result.surfaceVisible;
      _refreshMeasuredStatus();
      notifyListeners();
      return;
    }
    final String reason =
        result.error ?? result.reason ?? 'measured_update_failed';
    if (!_measuredRejectionsBeforeIdentity.contains(reason)) {
      // runner 已接下本行身份并撤掉旧框（fail-closed）；之后同句同代的新测量可被接受。
      _textGeneration = generation;
      _sentSourceText = payload.sourceText;
      _latestSourceText = payload.sourceText;
    }
    _measuredLastPayload = null;
    _measuredRejectedPayload = payload;
    _measuredRejectedClientSize = _liveClientSize();
    _measuredStaleReason = reason;
    _surfaceVisible = false;
    // 视口尺寸与客户区不符（如 Electron 菜单栏占了客户区）只记诊断，不猜偏移。
    _measuredDiagnostic(
      'update_rejected reason=$reason '
      'measured=${clientWidth}x$clientHeight '
      'tolerance=${payload.clientSizeTolerance} glyphs=${payload.glyphs.length} '
      'gen=$generation',
    );
    _setStatus(GalAttachedTextStatus.suspended, reason: reason);
  }

  /// runner 最近一次报告的实时客户区尺寸（状态事件的 referenceClient）；未知为 null。
  ({int width, int height})? _liveClientSize() {
    final GalLookupReferenceClientV1? client = _currentClient;
    if (client == null) return null;
    return (width: client.widthPx, height: client.heightPx);
  }

  void _measuredDiagnostic(String message) {
    final String line = 'gal-attached-measured: $message';
    if (line == _lastMeasuredDiagnostic) return;
    _lastMeasuredDiagnostic = line;
    glog(line);
  }

  void _resetMeasuredState() {
    final Future<void>? cancelled = _measuredFrameSubscription?.cancel();
    _measuredFrameSubscription = null;
    if (cancelled != null) unawaited(cancelled);
    _measuredFeed = null;
    _measuredConfigured = false;
    _measuredLastPayload = null;
    _measuredRejectedPayload = null;
    _measuredRejectedClientSize = null;
    _measuredStaleReason = null;
    _measuredPendingFrame = null;
    _measuredPendingForce = false;
  }

  bool get _nativeRiskGateSatisfied => true;

  void _activateNativeOrRequestRisk({String? reason}) {
    _activeVariant = null;
    _surfaceVisible = false;
    if (!_nativeRiskGateSatisfied) {
      // BUG-2143：这里的 reason 是可选入参，之前调用方不传就报 null。
      _setStatus(
        GalAttachedTextStatus.needsRiskAcceptance,
        reason: reason ?? 'native_activation_risk_gate_unsatisfied',
      );
      return;
    }
    _setStatus(GalAttachedTextStatus.activeNative, reason: reason);
  }

  bool _suspendNativeActivationIfPending(
    GalLookupSurfaceMode mode,
    String? status,
  ) {
    if ((mode != GalLookupSurfaceMode.auto &&
            mode != GalLookupSurfaceMode.nativeOnly) ||
        (status != 'nativeProviderPendingNeutral' &&
            status != 'shieldHandshakePending' &&
            status != 'detached')) {
      return false;
    }
    // Geometry readiness is discovery, not permission to consume a game click.
    // BUG-2154: default risk acceptance does not acknowledge a pending probe.
    _activeVariant = null;
    _surfaceVisible = false;
    _setStatus(GalAttachedTextStatus.suspended, reason: status);
    return true;
  }

  static bool _attachedRegistryProviderReady(
    int? providerKind,
    int? providerId,
    int? providerStatus,
  ) =>
      providerKind == 4 &&
      providerId == 11 &&
      (providerStatus == 1 || providerStatus == 2);

  static bool _nativeProviderReady({
    required GalLookupSurfaceMode mode,
    required int? providerKind,
    required int? providerId,
    required int? providerStatus,
  }) {
    if (mode != GalLookupSurfaceMode.auto &&
        mode != GalLookupSurfaceMode.nativeOnly) {
      return false;
    }
    final bool productionPair =
        providerKind != null &&
        providerId != null &&
        isGalLookupProductionProviderPair(providerKind, providerId);
    final bool readyOrActive = providerStatus == 1 || providerStatus == 2;
    // This proves geometry availability only. Callers separately reject fault,
    // pending handshake and provider retirement before activating input. A
    // nativeOnly handoff re-inspects the target without configuring a layout.
    return productionPair && readyOrActive;
  }
}

@immutable
class GalAttachedMiningCaptureLease {
  const GalAttachedMiningCaptureLease({
    required this.target,
    required this.textGeneration,
    required this.captureGeneration,
  });

  final GalAttachedSurfaceTarget target;
  final int textGeneration;
  final int captureGeneration;
}
