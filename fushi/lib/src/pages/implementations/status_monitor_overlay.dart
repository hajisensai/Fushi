import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/diagnostics/jank_black_box.dart';
import 'package:fushi/src/diagnostics/status_monitor.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';

/// 全局状态悬浮小窗（设置 › 诊断 › 状态监测 › 显示悬浮小窗）：盖在所有页面之上的一小块
/// 读数。只有读数小块本身接点击——点一下＝卡顿黑匣子「标记刚才卡了」（手机上没有快捷键，
/// 卡了顺手点一下）；小块之外整层透传，不抢页面的点击 / 拖动。单独一层 [RepaintBoundary]，
/// 每秒刷新只重绘自己，不连带页面。
///
/// 必须作为 [Stack] 的直接子节点（返回 [Positioned.fill]）。
class StatusMonitorOverlayHost extends StatefulWidget {
  const StatusMonitorOverlayHost({super.key, this.monitor, this.onMark});

  /// 测试注入；默认 [StatusMonitor.instance]。
  final StatusMonitor? monitor;

  /// 测试注入；默认 [markJankFromUser]。
  final VoidCallback? onMark;

  @override
  State<StatusMonitorOverlayHost> createState() =>
      _StatusMonitorOverlayHostState();
}

class _StatusMonitorOverlayHostState extends State<StatusMonitorOverlayHost>
    with StateResourceScope<StatusMonitorOverlayHost> {
  static const Object _monitorSlot = Object();

  late StatusMonitor _monitor;
  late bool _wasEnabled;

  @override
  void initState() {
    super.initState();
    _monitor = widget.monitor ?? StatusMonitor.instance;
    _wasEnabled = _monitor.overlayEnabled;
    listenTo(_monitor, _onMonitorChanged, slot: _monitorSlot);
  }

  @override
  void didUpdateWidget(StatusMonitorOverlayHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    final StatusMonitor next = widget.monitor ?? StatusMonitor.instance;
    if (!identical(next, _monitor)) {
      _monitor = next;
      _wasEnabled = _monitor.overlayEnabled;
      listenTo(_monitor, _onMonitorChanged, slot: _monitorSlot);
    }
  }

  void _onMonitorChanged() {
    // 悬浮小窗关着时本层恒返回 SizedBox.shrink()；屏蔽状态监测在轻量档或
    // 仅状态页打开时的周期通知，避免静止页被无意义重建（BUG-5583 / #5589）。
    final bool enabled = _monitor.overlayEnabled;
    if (!enabled && !_wasEnabled) return;
    _wasEnabled = enabled;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final StatusMonitor m = _monitor;
    _wasEnabled = m.overlayEnabled;
    // Align / SafeArea 只在子节点范围内命中：小块之外的点击原样落到下层页面。
    return Positioned.fill(
      child: !m.overlayEnabled
          ? const SizedBox.shrink()
          : SafeArea(
              child: Align(
                alignment: switch (m.overlayCorner) {
                  StatusMonitorOverlayCorner.topLeft => Alignment.topLeft,
                  StatusMonitorOverlayCorner.topRight => Alignment.topRight,
                  StatusMonitorOverlayCorner.bottomLeft => Alignment.bottomLeft,
                  StatusMonitorOverlayCorner.bottomRight =>
                    Alignment.bottomRight,
                },
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Semantics(
                    button: true,
                    label: t.status_monitor_mark_jank_hint,
                    child: FushiPressScale(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onMark ?? markJankFromUser,
                        child: RepaintBoundary(
                          child: StatusMonitorReadout(sample: m.latest),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// 悬浮小窗本体：深色半透明底 + 等宽数字，三行（CPU / 内存 / 帧与 UI 延迟）。
@visibleForTesting
class StatusMonitorReadout extends StatelessWidget {
  const StatusMonitorReadout({required this.sample, super.key});

  final StatusSample? sample;

  @override
  Widget build(BuildContext context) {
    final StatusSample? s = sample;
    const Color normal = Color(0xFFFFFFFF);
    const Color alert = Color(0xFFFF8A80);
    // 字号取排版令牌 labelSmall；颜色固定白字（底是固定的深色半透明，不随主题）。
    final TextStyle base = context.fushiType.labelSmall.copyWith(
      height: 1.3,
      color: normal,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      decoration: TextDecoration.none,
    );
    final List<InlineSpan> lines;
    if (s == null) {
      lines = const <InlineSpan>[TextSpan(text: 'CPU —\nRAM —\nFPS —')];
    } else {
      final String cpu = s.cpuPercent == null
          ? '—'
          : '${s.cpuPercent!.toStringAsFixed(0)}%';
      final bool jank = s.frames.jankFrames > 0;
      final bool lag = s.uiLagMs >= 100;
      lines = <InlineSpan>[
        TextSpan(text: 'CPU $cpu\n'),
        TextSpan(text: 'RAM ${s.rssBytes >> 20} MB\n'),
        TextSpan(
          text: 'FPS ${s.frames.frames}',
          children: <InlineSpan>[
            if (jank)
              TextSpan(
                text: ' ✕${s.frames.jankFrames}',
                style: const TextStyle(color: alert),
              ),
          ],
        ),
        TextSpan(
          text: '  ${s.uiLagMs}ms',
          style: lag ? const TextStyle(color: alert) : null,
        ),
        // 最忙的线程组（单核口径）：一眼看出是 UI 线程、光栅还是后台在占。
        if (s.threads.isNotEmpty)
          TextSpan(text: '\nTOP ${describeThreadGroups(s.threads, max: 1)}'),
      ];
    }
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Color(0xB3000000),
        borderRadius: FushiBorderRadius.chip,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Text.rich(
          TextSpan(style: base, children: lines),
          textScaler: TextScaler.noScaling,
        ),
      ),
    );
  }
}
