// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch12).
part of '../video_fushi_page.dart';

/// Playback-speed domain methods extracted via part-of (TODO-590 batch12);
/// shared private scope. Behaviour-preserving: bodies are verbatim except the
/// lone `if (mounted) setState(() {});` rebuild inside [_setSpeed] is routed
/// through the main shell's `_rebuild(...)` forwarder (the established part
/// paradigm — an extension cannot call the @protected `State.setState`
/// directly). Everything else is moved character-for-character; the one static
/// reference [VideoFushiPage.longPressDragSpeedFor] is already fully qualified
/// via the public widget class, so no extra qualification was needed (unlike
/// batch11's host-class statics).
///
/// Covers the optimistic speed setter ([_setSpeed]) + its trailing-debounce
/// persistence pair ([_queuePersistVideoSpeed] / [_flushPersistedVideoSpeed]),
/// and the long-press temporary-speed gesture trio ([_handleVideoLongPressStart]
/// / [_handleVideoLongPressMoveUpdate] / [_handleVideoLongPressEnd]) plus the
/// keyboard step adjuster ([_adjustSpeed]).
///
/// The instance fields (`_playbackSpeed`, `_pendingSpeedPersist`,
/// `_speedPersistDebounce`, `_longPressPreviousSpeed`, `_longPressDragBaseSpeed`),
/// the `_speedPrefKey` getter, `_asbConfig`, the controller (`_controller`), the
/// preferences repo (`appModel.prefsRepo`) and `_showOsd` all stay in the main
/// shell; the extension reads/calls instance members through the shared private
/// scope. The speed menu / side panel / popover UI ([_showSpeedMenu],
/// [_speedMenuPresets], [_buildSpeedSidePanel]) intentionally stays in the main
/// shell — those are interleaved with side-panel/popover concerns, not part of
/// this self-contained core block.
extension _VideoSpeed on _VideoFushiPageState {
  /// 设置播放倍速：先乐观刷新 UI，再下发 controller；只有持久化走 trailing debounce。
  ///
  /// [rebuild]（BUG-965）：是否为倍速变化触发全页 `setState`。默认 true（菜单/键盘步进
  /// 需刷新倍速按钮标签 / 侧栏勾选）。长按临时加速的横拖热路径传 false——拖动全程由
  /// 独立的跟随徽章（[_longPressSpeedBadge] + 其 `ValueListenableBuilder`）实时渲染当前
  /// 倍速，页面无需重建；每 0.1x 步进都全页重建 ~7300 行视频页会掉帧、拖不流畅（松手
  /// [_handleVideoLongPressEnd] 走默认 rebuild 一次性把标签对账回恢复速）。`_playbackSpeed`
  /// 字段与 `_controller.setSpeed` 仍照常更新，只是省掉高频全页 `setState`。
  Future<void> _setSpeed(
    double speed, {
    bool persist = true,
    bool rebuild = true,
  }) async {
    final double clamped = speed.clamp(0.25, 4.0).toDouble();
    final bool changed = (clamped - _playbackSpeed).abs() >= 0.001;
    if (!changed && !persist) return;
    if (changed) {
      _playbackSpeed = clamped;
      if (rebuild && mounted) _rebuild(() {});
      await _controller?.setSpeed(clamped);
    }
    if (persist) {
      _queuePersistVideoSpeed(clamped);
    }
  }

  void _queuePersistVideoSpeed(double speed) {
    _pendingSpeedPersist = speed.clamp(0.25, 4.0).toDouble();
    _speedPersistDebounce?.cancel();
    _speedPersistDebounce = Timer(const Duration(milliseconds: 350), () {
      unawaited(_flushPersistedVideoSpeed());
    });
  }

  Future<void> _flushPersistedVideoSpeed() async {
    final double? pending = _pendingSpeedPersist;
    if (pending == null) return;
    _speedPersistDebounce?.cancel();
    _speedPersistDebounce = null;
    _pendingSpeedPersist = null;
    // 作为播放列表合集某一集打开时写**系列**（全系列共享），单视频写本条目。
    await _playbackSettings.setSpeed(
      videoUid: _activeBookUid,
      collectionId: widget.playlistCollectionId,
      value: pending,
    );
  }

  void _handleVideoLongPressStart(LongPressStartDetails details) {
    if (_longPressPreviousSpeed != null) return;
    // 沉浸锁定态跟随「沉浸模式」档位（LVLfqlFLVA）：长按是指针发起的播放控制，只有
    // full 档放行。start 早退后 move / end 都是空操作（[_longPressDragBaseSpeed] 与
    // [_longPressPreviousSpeed] 都没被置上）。
    if (!videoImmersiveAllowsLongPressSpeed(
      immersiveLocked: _immersiveLocked.value,
      mode: _videoImmersiveMode,
    )) {
      return;
    }
    // 长按落在控件上（控制条空隙 / 只认单击的按钮 / 浮层面板）不是长按画面：外层长按
    // 手势是所有控件的祖先，不拦就会在按住按钮时顺手临时加速。判据与双击 / 滚轮同一个
    // （[videoPointerHitsChrome]，真实 hit-test）。start 早退后 move / end 都是空操作。
    if (videoPointerHitsChrome(
      globalPosition: details.globalPosition,
      viewId: View.of(context).viewId,
    )) {
      return;
    }
    _longPressPreviousSpeed = _playbackSpeed;
    final double speed = _asbConfig.longPressSpeed;
    // 长按拖动以固定加速速为基准（TODO-338）：拖动位移在此基础上连续加减。
    _longPressDragBaseSpeed = speed;
    // BUG-965：临时加速不触发全页重建——徽章即将成为唯一实时倍速指示，页面标签保持
    // 恒定的持久速（松手才对账），避免拖动期高频全页 setState 掉帧。
    unawaited(_setSpeed(speed, persist: false, rebuild: false));
    // TODO-1154：在长按落点上方弹出跟随指针的倍速徽章（B 站/YouTube 观感），
    // 取代钉死左上角的 _showOsd。localPosition 与 Stack 同坐标系，可直接用作 Positioned 锚点。
    _longPressSpeedBadge.value = (
      position: details.localPosition,
      speed: speed,
    );
  }

  /// 长按后横向拖动连续调速（TODO-338）：向右拖加速、向左减速，以长按固定加速速
  /// [_longPressDragBaseSpeed] 为基准，按 [_kLongPressDragSpeedPerPixel] 线性映射横向
  /// 位移，clamp 到 [_kLongPressDragMinSpeed]..[_kLongPressDragMaxSpeed]，松手恢复原速
  /// （[_handleVideoLongPressEnd]）。位移用相对长按起点的 [localOffsetFromOrigin]。
  void _handleVideoLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    final double? base = _longPressDragBaseSpeed;
    if (base == null) return;
    // 0.1x 步进（避免每像素抖动；_setSpeed 内另有 0.001 去重）。
    final double snapped = VideoFushiPage.longPressDragSpeedFor(
      base,
      details.localOffsetFromOrigin.dx,
    );
    // 徽章始终跟随指针移动（即使速度未越过 0.1x 步进也更新位置），保证「跟手」。
    _longPressSpeedBadge.value = (
      position: details.localPosition,
      speed: snapped,
    );
    if ((snapped - _playbackSpeed).abs() < 0.001) return;
    // BUG-965：拖动热路径每 0.1x 步进都调这里；rebuild: false 省掉全页 setState，
    // 让徽章（独立 ValueListenableBuilder）跟手渲染倍速，拖动才顺滑。
    unawaited(_setSpeed(snapped, persist: false, rebuild: false));
  }

  /// 长按会话收尾（[VideoLongPressSessionDetector] 保证每个已开始的会话恰好调一次：
  /// 正常松手、指针被系统取消、识别器重置、手势层卸载都汇到这里，3sDHeyPQ-I）。
  void _handleVideoLongPressEnd() {
    // 手势层随页面一起卸载时收尾被推迟到微任务，此刻页面已 dispose（徽章 notifier
    // 也已释放），没有可恢复的东西。
    if (!mounted) return;
    // 键盘/手柄的按住临时倍速正持有恢复位（手势 start 在 previous 非空时早退、
    // 从未接管），这次长按松手只清徽章、不动倍速——恢复权归 [_releaseHoldSpeed]。
    if (_holdSpeedActive) {
      _longPressDragBaseSpeed = null;
      _longPressSpeedBadge.value = null;
      return;
    }
    final double? previous = _longPressPreviousSpeed;
    _longPressPreviousSpeed = null;
    _longPressDragBaseSpeed = null;
    // 松手清空跟随徽章。
    _longPressSpeedBadge.value = null;
    if (previous == null) return;
    unawaited(_setSpeed(previous, persist: false));
  }

  /// 键盘按住/手柄翻转的「临时倍速」进入（用户请求：与手机长按画面同语义）。
  /// 与手势 [_handleVideoLongPressStart] 共用 [_longPressPreviousSpeed] 恢复位，
  /// 两条输入通道互斥、绝不叠加接管；键盘无指针位置，反馈走左上角 OSD 而非
  /// 跟随徽章。临时倍速一律 persist: false——松开恢复原速，绝不污染速度记忆。
  void _engageHoldSpeed() {
    if (_holdSpeedActive) return;
    if (_longPressPreviousSpeed != null) return; // 手势长按已占用临时倍速
    _holdSpeedActive = true;
    _longPressPreviousSpeed = _playbackSpeed;
    final double speed = _asbConfig.longPressSpeed;
    unawaited(_setSpeed(speed, persist: false));
    _showOsd('${speed}x', icon: Icons.speed);
  }

  /// 松开/再按恢复原速（[_engageHoldSpeed] 的逆操作）。未处于键盘/手柄按住态时
  /// no-op——手势通道自己的恢复走 [_handleVideoLongPressEnd]。
  void _releaseHoldSpeed() {
    if (!_holdSpeedActive) return;
    _holdSpeedActive = false;
    final double? previous = _longPressPreviousSpeed;
    _longPressPreviousSpeed = null;
    if (previous == null) return;
    unawaited(_setSpeed(previous, persist: false));
    _showOsd('${previous}x', icon: Icons.speed);
  }

  /// 没有松开沿的入口（鼠标侧键绑定、屏幕自定义按钮）的翻转语义：按一下进入
  /// 临时倍速、再按恢复。键盘与手柄有松开沿，走按住语义（BUG-3330）。三者共用
  /// 同一状态，混用也不会叠加。
  void _toggleHoldSpeed() {
    if (_holdSpeedActive) {
      _releaseHoldSpeed();
    } else {
      _engageHoldSpeed();
    }
  }

  Future<void> _adjustSpeed(double delta) async {
    final double next = ((_playbackSpeed + delta) * 10).round() / 10;
    await _setShortcutSpeed(next);
  }

  Future<void> _setShortcutSpeed(double speed) async {
    await _setSpeed(speed);
    if (mounted) _showOsd('${_playbackSpeed}×');
  }
}
