// 生产启动用的 binding：在 [SchedulerBinding] 的两个要帧入口上给 [UiActivityProbe] 记账（BUG-4075）。
//
// 内存采样里 `build=` 只看得见经 BuildOwner 的重建要帧、`tick=` 只看得见元素树里 State 持有的
// ticker；#w-MhvbxSFc 停在牌组列表 120 fps 出帧时两者都是空的。剩下的要帧来源（State 已 dispose
// 却被异步回调重新启动的孤儿 ticker、非 State 的帧回调、render object 在帧外弄脏）全都经
// [scheduleFrameCallback] / [scheduleFrame]，这里是唯一能在 release 包里把它们点名的位置。
//
// 要帧入口只记账、不改行为：两个覆写都原样调 super。调度策略换成
// [ambientAwareSchedulingStrategy]（BUG-4387），见 [ensureInitialized]；被策略推迟的任务
// 按帧节拍重查、不零延迟空转（[FramePacedTaskScheduler]，BUG-4725）。副引擎入口用只带
// 调度修复的 [FushiSecondaryWidgetsFlutterBinding]。
//
// 另挂 [AxTreeDesyncSentinel]（BUG-4073）：桌面端逐帧复核发往引擎 AXTree 的语义更新，
// 让引擎失步的帧记进错误日志（引擎自己的报错只进 stderr）。只诊断、不改下发内容。
// 卡顿黑匣子的深度归因（[SlowTaskTracer]，默认关）也挂在这里：帧的动画 / 构建 / 帧后回调分段、
// 根 PipelineOwner 的布局 / 绘制分段、指针分发计时。关着时每个覆写只多一次布尔判断。
//
// [FushiHeldFingerBinding]：按住按钮打开的菜单要接着用那根手指滑选，push 期间不取消它。
// 一个进程只能有一个 binding，所以要帧归因、语义哨兵与深度归因都收在这一个类里。

import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show PipelineOwner;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/diagnostics/slow_task_tracer.dart';
import 'package:fushi/src/diagnostics/ui_activity_probe.dart';
import 'package:fushi/src/utils/components/glass/fushi_menu_finger.dart';
import 'package:fushi/src/utils/misc/semantics_ax_tree_contract.dart';
import 'package:fushi/src/utils/scheduling/ambient_ticker.dart';
import 'package:fushi/src/utils/scheduling/frame_paced_task_scheduler.dart';

/// 给任意 [SchedulerBinding]（生产 [FushiWidgetsFlutterBinding] 或集成测试
/// binding）混入要帧归因：在 [scheduleFrameCallback] 与 [scheduleFrame] 处向
/// [UiActivityProbe] 记账，只观察、不改帧调度行为（BUG-4075 / BUG-5583）。
mixin FushiFrameAttribution on SchedulerBinding {
  @override
  int scheduleFrameCallback(
    FrameCallback callback, {
    bool rescheduling = false,
    bool scheduleNewFrame = true,
  }) {
    UiActivityProbe.beginFrameCallbackRegistration(
      callback,
      rescheduling: rescheduling,
    );
    try {
      return super.scheduleFrameCallback(
        SlowTaskTracer.enabled ? _timedFrameCallback(callback) : callback,
        rescheduling: rescheduling,
        scheduleNewFrame: scheduleNewFrame,
      );
    } finally {
      UiActivityProbe.endFrameCallbackRegistration();
    }
  }

  /// 动画（瞬时帧回调）逐个计时；调用点沿用要帧归因已记下的注册点。
  static FrameCallback _timedFrameCallback(FrameCallback callback) =>
      (Duration timeStamp) {
        final int t0 = SlowTaskTracer.nowMicros;
        try {
          callback(timeStamp);
        } finally {
          SlowTaskTracer.noteFrameCallback(
            'anim',
            SlowTaskTracer.nowMicros - t0,
            UiActivityProbe.frameCallbackSiteOf(callback) ?? '?',
          );
        }
      };

  @override
  void scheduleFrame() {
    if (!hasScheduledFrame && framesEnabled) {
      UiActivityProbe.recordFrameRequest();
    }
    super.scheduleFrame();
  }
}

/// [WidgetsFlutterBinding] + 要帧归因 + AXTree 失步哨兵。仍是 [WidgetsFlutterBinding] 子类（`is WidgetsFlutterBinding`
/// 的判断不变）。
class FushiWidgetsFlutterBinding extends WidgetsFlutterBinding
    with
        FramePacedTaskScheduler,
        FushiFrameAttribution,
        FushiHeldFingerBinding {
  /// 还没有 binding 时建一个本类；已有（integration_test / flutter_test 先建了自己的 binding 再调
  /// `main()`）时原样返回已有的，不另建。
  ///
  /// 无论 binding 是谁建的，都把调度策略换成 [ambientAwareSchedulingStrategy]：常驻装饰
  /// 动画不算「忙」，否则 [Priority.idle] 任务让调度器零延迟定时器无限空转、Windows
  /// 主线程被 WM_NULL 唤醒淹没、输入全丢（BUG-4387）。集成测试走同一条入口，行为与生产一致。
  static WidgetsBinding ensureInitialized() =>
      _ensureSchedulingBinding(FushiWidgetsFlutterBinding.new);

  // ---- 深度归因的帧分段（SlowTaskTracer 关着时都只多一次判断）----

  @override
  void addPostFrameCallback(
    FrameCallback callback, {
    String debugLabel = 'callback',
  }) {
    if (!SlowTaskTracer.enabled) {
      super.addPostFrameCallback(callback, debugLabel: debugLabel);
      return;
    }
    final StackTrace origin = StackTrace.current;
    super.addPostFrameCallback((Duration timeStamp) {
      final int t0 = SlowTaskTracer.nowMicros;
      try {
        callback(timeStamp);
      } finally {
        final int micros = SlowTaskTracer.nowMicros - t0;
        if (micros >= kSlowFrameCallbackThreshold.inMicroseconds) {
          SlowTaskTracer.noteFrameCallback(
            'post',
            micros,
            describeStackOrigin(origin),
          );
        }
      }
    }, debugLabel: debugLabel);
  }

  @override
  void handleBeginFrame(Duration? rawTimeStamp) {
    if (!SlowTaskTracer.enabled) {
      super.handleBeginFrame(rawTimeStamp);
      return;
    }
    final int t0 = SlowTaskTracer.beginFrameStart();
    try {
      super.handleBeginFrame(rawTimeStamp);
    } finally {
      SlowTaskTracer.beginFrameEnd(t0);
    }
  }

  @override
  void handleDrawFrame() {
    if (!SlowTaskTracer.enabled) {
      super.handleDrawFrame();
      return;
    }
    final int t0 = SlowTaskTracer.drawStart();
    try {
      super.handleDrawFrame();
    } finally {
      SlowTaskTracer.drawEnd(t0);
    }
  }

  @override
  void drawFrame() {
    if (!SlowTaskTracer.enabled) {
      super.drawFrame();
      return;
    }
    final int t0 = SlowTaskTracer.nowMicros;
    try {
      super.drawFrame();
    } finally {
      SlowTaskTracer.drawFrameDone(t0);
    }
  }

  @override
  PipelineOwner createRootPipelineOwner() => PhaseTimedRootPipelineOwner();

  @override
  void handlePointerEvent(PointerEvent event) {
    if (!SlowTaskTracer.enabled) {
      super.handlePointerEvent(event);
      return;
    }
    final int t0 = SlowTaskTracer.nowMicros;
    try {
      super.handlePointerEvent(event);
    } finally {
      SlowTaskTracer.noteInputDispatch(t0, event.runtimeType.toString());
    }
  }

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() =>
      AxTreeDesyncSentinel.wrap(super.createSemanticsUpdateBuilder());
}

/// 副引擎入口（弹窗 `popupMain`、副屏 `secondScreenMain`）
/// 用的 binding：只带调度修复（[FramePacedTaskScheduler] + [ambientAwareSchedulingStrategy]）
/// 与菜单滑选（[FushiHeldFingerBinding]），不带主引擎的要帧归因与 AXTree 哨兵。
///
/// 副引擎各有自己的 isolate 与 binding；用裸 [WidgetsFlutterBinding] 的话，框架或三方包在
/// 那里排的低优先级任务碰上常驻动画照样零延迟空转（BUG-4725 / BUG-4893）。`lib` 下不许再调
/// `WidgetsFlutterBinding.ensureInitialized()`（守卫 `test/build/ui_idle_wait_guard_test.dart`）。
class FushiSecondaryWidgetsFlutterBinding extends WidgetsFlutterBinding
    with FramePacedTaskScheduler, FushiHeldFingerBinding {
  /// 同 [FushiWidgetsFlutterBinding.ensureInitialized]：没有 binding 时建一个本类，
  /// 已有时原样返回；都装上 [ambientAwareSchedulingStrategy]。
  static WidgetsBinding ensureInitialized() =>
      _ensureSchedulingBinding(FushiSecondaryWidgetsFlutterBinding.new);
}

/// 还没有 binding 时用 [create] 建一个；无论 binding 是谁建的，都把调度策略换成
/// [ambientAwareSchedulingStrategy]。
WidgetsBinding _ensureSchedulingBinding(WidgetsBinding Function() create) {
  if (!_bindingExists()) create();
  final WidgetsBinding binding = WidgetsBinding.instance;
  binding.schedulingStrategy = ambientAwareSchedulingStrategy;
  return binding;
}

/// [WidgetsBinding.instance] 在没有 binding 时 debug 抛 [FlutterError]、release 抛空值
/// [TypeError]（框架判空用的私有字段读不到，这是唯一的公开探法）。
bool _bindingExists() {
  try {
    WidgetsBinding.instance;
    return true;
  } on Error {
    return false;
  }
}
