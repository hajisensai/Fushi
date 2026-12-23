import 'package:flutter/rendering.dart' show PipelineOwner, RenderAnimatedSize;
import 'package:flutter/scheduler.dart' show TickerProvider;
import 'package:flutter/widgets.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

/// Size animation that also accepts motion tokens reduced to [Duration.zero].
///
/// Flutter's zero-duration AnimatedSize can synchronously mark itself dirty
/// during layout. A disabled transition therefore uses ordinary layout. The
/// keyed child keeps its Element and State when the motion preference changes,
/// including while an animation is running.
///
/// Flutter's AnimatedSize also freezes at an intermediate size when it is
/// detached mid-animation and reattached without a relayout (a GlobalKey move,
/// a tab parked and shown again). [_RenderResumingAnimatedSize] resumes it.
class FushiAnimatedSize extends StatefulWidget {
  const FushiAnimatedSize({
    super.key,
    required this.duration,
    required this.curve,
    this.alignment = Alignment.center,
    this.clipBehavior = Clip.hardEdge,
    this.onEnd,
    required this.child,
  });

  final Duration duration;
  final Curve curve;
  final AlignmentGeometry alignment;
  final Clip clipBehavior;

  /// Called when an animated transition completes. Immediate layout while
  /// motion is disabled does not start an animation or invoke this callback.
  final VoidCallback? onEnd;
  final Widget child;

  @override
  State<FushiAnimatedSize> createState() => _FushiAnimatedSizeState();
}

class _FushiAnimatedSizeState extends State<FushiAnimatedSize> {
  final GlobalKey _childKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final Widget child = KeyedSubtree(key: _childKey, child: widget.child);
    final Duration duration = fushiMotionDuration(context, widget.duration);
    if (duration == Duration.zero) {
      // AnimatedSize forwards its incoming constraints unchanged. Returning
      // the child also preserves tight constraints; Align would loosen them.
      return child;
    }
    return _ResumingAnimatedSize(
      duration: duration,
      curve: widget.curve,
      alignment: widget.alignment,
      clipBehavior: widget.clipBehavior,
      onEnd: widget.onEnd,
      child: child,
    );
  }
}

/// Owns the ticker for exactly as long as its render object lives: turning
/// motion off and on again builds a new render object (and controller), so the
/// ticker cannot belong to [_FushiAnimatedSizeState], which outlives both.
class _ResumingAnimatedSize extends StatefulWidget {
  const _ResumingAnimatedSize({
    required this.duration,
    required this.curve,
    required this.alignment,
    required this.clipBehavior,
    required this.onEnd,
    required this.child,
  });

  final Duration duration;
  final Curve curve;
  final AlignmentGeometry alignment;
  final Clip clipBehavior;
  final VoidCallback? onEnd;
  final Widget child;

  @override
  State<_ResumingAnimatedSize> createState() => _ResumingAnimatedSizeState();
}

class _ResumingAnimatedSizeState extends State<_ResumingAnimatedSize>
    with SingleTickerProviderStateMixin {
  @override
  Widget build(BuildContext context) => _ResumingAnimatedSizeBox(
    vsync: this,
    duration: fushiMotionDuration(context, widget.duration),
    curve: widget.curve,
    alignment: widget.alignment,
    clipBehavior: widget.clipBehavior,
    onEnd: widget.onEnd,
    child: widget.child,
  );
}

class _ResumingAnimatedSizeBox extends SingleChildRenderObjectWidget {
  const _ResumingAnimatedSizeBox({
    required this.vsync,
    required this.duration,
    required this.curve,
    required this.alignment,
    required this.clipBehavior,
    required this.onEnd,
    required super.child,
  });

  final TickerProvider vsync;
  final Duration duration;
  final Curve curve;
  final AlignmentGeometry alignment;
  final Clip clipBehavior;
  final VoidCallback? onEnd;

  @override
  RenderAnimatedSize createRenderObject(BuildContext context) =>
      _RenderResumingAnimatedSize(
        vsync: vsync,
        duration: fushiMotionDuration(context, duration),
        curve: curve,
        alignment: alignment,
        textDirection: Directionality.maybeOf(context),
        clipBehavior: clipBehavior,
        onEnd: onEnd,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderAnimatedSize renderObject,
  ) {
    renderObject
      ..vsync = vsync
      ..duration = fushiMotionDuration(context, duration)
      ..curve = curve
      ..alignment = alignment
      ..textDirection = Directionality.maybeOf(context)
      ..clipBehavior = clipBehavior
      ..onEnd = onEnd;
  }
}

/// The framework stops the controller on detach, but on attach only relayouts
/// in its changed / unstable states; in the stable state the "resume" branch of
/// its layout is never reached.
class _RenderResumingAnimatedSize extends RenderAnimatedSize {
  _RenderResumingAnimatedSize({
    required super.vsync,
    required super.duration,
    required super.curve,
    required super.alignment,
    required super.textDirection,
    required super.clipBehavior,
    required super.onEnd,
  });

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    markNeedsLayout();
  }
}
