import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';

/// 拉过屏高的这个比例松手就打开 / 收起（拍板设计图 4-a）。
const double kSubtitleBrowserCommitFraction = 0.15;

/// 快速一甩（逻辑像素 / 秒）：不看拉了多远，按甩的方向定。
const double kSubtitleBrowserFlingVelocity = 700;

/// 全屏字幕浏览器的开合状态。手势（画面中间上滑、竖屏列表往上拉、页头往下拉）与按钮、
/// 快捷键、系统返回都改同一份；画面层 [VideoSubtitleBrowserHost] 照它摆页面。
class VideoSubtitleBrowserController extends ChangeNotifier {
  VideoSubtitleBrowserController({required this.onEnter, required this.onExit});

  /// 开始拉起 / 打开的那一刻（暂停视频）。
  final VoidCallback onEnter;

  /// 决定收起的那一刻（按进入前的状态续播）；拉到一半退回去也算。
  final VoidCallback onExit;

  bool _open = false;
  bool _dragging = false;
  double _dragProgress = 0;

  /// 手指按着时页面拉起了多少（0 = 全在屏外，1 = 占满）；没有拖动时为 null。
  double? get dragProgress => _dragging ? _dragProgress : null;

  /// 打开着（含正被往下拉）。逐级返回与画面快捷键都看它。
  bool get isOpen => _open;

  /// 页面在画面上（打开着或正被拉起）。
  bool get isShown => _open || _dragging;

  /// 松手就会打开。
  bool get willOpen =>
      _dragging && _dragProgress >= kSubtitleBrowserCommitFraction;

  void open() {
    if (_open && !_dragging) return;
    final bool wasShown = isShown;
    _open = true;
    _dragging = false;
    if (!wasShown) onEnter();
    notifyListeners();
  }

  void close() {
    if (!isShown) return;
    _open = false;
    _dragging = false;
    onExit();
    notifyListeners();
  }

  void dragStart() {
    if (_dragging) return;
    final bool wasOpen = _open;
    _dragging = true;
    _dragProgress = wasOpen ? 1 : 0;
    if (!wasOpen) onEnter();
    notifyListeners();
  }

  /// 手指往上走了 [fraction] 个屏高（往下为负）。
  void dragBy(double fraction) {
    if (!_dragging) return;
    _dragProgress = (_dragProgress + fraction).clamp(0.0, 1.0);
    notifyListeners();
  }

  /// 松手；[upwardVelocity] 是往上的速度（逻辑像素 / 秒，往下为负）。
  void dragEnd(double upwardVelocity) {
    if (!_dragging) return;
    final bool open = switch (upwardVelocity) {
      >= kSubtitleBrowserFlingVelocity => _dragProgress > 0,
      <= -kSubtitleBrowserFlingVelocity => false,
      _ when _open => _dragProgress > 1 - kSubtitleBrowserCommitFraction,
      _ => willOpen,
    };
    _dragging = false;
    _open = open;
    if (!open) onExit();
    notifyListeners();
  }
}

/// 把字幕浏览器叠在播放区 [child] 上：拖动时页面跟手，松手滑到头或滑回去。收着时不建
/// 页面。与设计系统无关（只有位移，页面外观由 [builder] 决定）。
class VideoSubtitleBrowserHost extends StatefulWidget {
  const VideoSubtitleBrowserHost({
    required this.controller,
    required this.builder,
    required this.child,
    this.enabled = _always,
    this.overlay,
    super.key,
  });

  final VideoSubtitleBrowserController controller;
  final WidgetBuilder builder;
  final Widget child;

  /// 本宿主此刻负责画页面。桌面全屏路由压在窗口页上时两处都挂着，只让看得见的那处画；
  /// 进出全屏不保证重建两处宿主，所以每次重画现问。
  final bool Function() enabled;

  static bool _always() => true;

  /// 页面之上的提示层（制卡结果）：页面盖住了画面上原来那一份。
  final WidgetBuilder? overlay;

  @override
  State<VideoSubtitleBrowserHost> createState() =>
      _VideoSubtitleBrowserHostState();
}

class _VideoSubtitleBrowserHostState extends State<VideoSubtitleBrowserHost>
    with SingleTickerProviderStateMixin, StateResourceScope {
  late final AnimationController _reveal = AnimationController(
    vsync: this,
    value: widget.controller.isOpen ? 1 : 0,
  );

  @override
  void initState() {
    super.initState();
    listenTo(widget.controller, _sync, slot: #controller);
    _reveal.addStatusListener(_onRevealStatus);
  }

  @override
  void didUpdateWidget(VideoSubtitleBrowserHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      listenTo(widget.controller, _sync, slot: #controller);
      _reveal.value = widget.controller.isOpen ? 1 : 0;
    }
  }

  @override
  void dispose() {
    _reveal.dispose();
    super.dispose();
  }

  void _onRevealStatus(AnimationStatus status) {
    // 收到底：把页面整棵拆掉。
    if (status == AnimationStatus.dismissed && mounted) setState(() {});
  }

  void _sync() {
    if (!mounted) return;
    final VideoSubtitleBrowserController controller = widget.controller;
    final double? drag = controller.dragProgress;
    if (drag != null) {
      _reveal.value = drag;
    } else {
      final double rest = _reveal.value;
      if (controller.isOpen && rest < 1) {
        _reveal.animateTo(
          1,
          duration:
              fushiMotionDuration(context, FushiMotion.medium) * (1 - rest),
          curve: FushiMotion.standard,
        );
      } else if (!controller.isOpen && rest > 0) {
        // 往回走（不是 animateTo(0)）：到底时状态才是 dismissed，页面据此拆掉。
        _reveal.animateBack(
          0,
          duration: fushiMotionDuration(context, FushiMotion.short) * rest,
          curve: FushiMotion.standard,
        );
      }
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final bool present =
        widget.enabled() && (widget.controller.isShown || !_reveal.isDismissed);
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        widget.child,
        if (present) ...<Widget>[
          AnimatedBuilder(
            animation: _reveal,
            builder: (BuildContext _, Widget? page) => FractionalTranslation(
              translation: Offset(0, 1 - _reveal.value),
              child: page,
            ),
            // 滑走的那一段不再收点击：视频已经在续播，点到的该是画面。
            child: IgnorePointer(
              ignoring: !widget.controller.isShown,
              child: Builder(builder: widget.builder),
            ),
          ),
          if (widget.controller.dragProgress != null &&
              !widget.controller.isOpen)
            _ReleaseHint(visible: widget.controller.willOpen),
          if (widget.overlay != null) Builder(builder: widget.overlay!),
        ],
      ],
    );
  }
}

/// 拉过线后浮在画面上的「松手打开字幕浏览器」。颜色取主题反色表面，三套外观同形。
class _ReleaseHint extends StatelessWidget {
  const _ReleaseHint({required this.visible});

  final bool visible;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return IgnorePointer(
      child: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: AnimatedOpacity(
            opacity: visible ? 1 : 0,
            duration: fushiMotionDuration(context, FushiMotion.short),
            curve: FushiMotion.standard,
            child: Container(
              margin: const EdgeInsets.only(top: 24),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.inverseSurface,
                borderRadius: BorderRadius.circular(
                  FushiDesignTokens.of(context).radii.control,
                ),
              ),
              child: Text(
                t.video_subtitle_browser_release,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.onInverseSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
