import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'package:fushi_ui/src/foundation/fushi_palette.dart';
import 'package:fushi_ui/src/foundation/fushi_ui_theme.dart';
import 'package:fushi_ui/src/motion/spring_driver.dart';
import 'package:fushi_ui/src/soft/soft_body.dart';

/// 软体着色器的加载器。app 启动时等一次 [ensureLoaded]，第一帧就是软体；
/// 没等到之前先画不融合的圆角块，加载完自动重画。
class SoftBodyProgram extends ChangeNotifier {
  SoftBodyProgram._();

  static final SoftBodyProgram instance = SoftBodyProgram._();

  static const String asset = 'packages/fushi_ui/shaders/soft_body.frag';

  ui.FragmentProgram? _program;
  Future<void>? _loading;

  ui.FragmentProgram? get program => _program;

  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    _program = await ui.FragmentProgram.fromAsset(asset);
    notifyListeners();
  }
}

/// 在 [child] 底下画身体。[bodies] 每帧按弹簧当前的值现算，不触发重建。
class SoftSurface extends StatefulWidget {
  const SoftSurface({
    super.key,
    required this.driver,
    required this.bodies,
    this.child,
  });

  final SpringDriver driver;
  final List<SoftBody> Function(Size size, FushiPalette palette) bodies;
  final Widget? child;

  @override
  State<SoftSurface> createState() => _SoftSurfaceState();
}

class _SoftSurfaceState extends State<SoftSurface> {
  final _ShaderSlot _slot = _ShaderSlot();

  @override
  void initState() {
    super.initState();
    unawaited(SoftBodyProgram.instance.ensureLoaded());
  }

  @override
  void dispose() {
    _slot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _SoftPainter(
      driver: widget.driver,
      bodies: widget.bodies,
      palette: FushiUiTheme.paletteOf(context),
      flat: FushiUiTheme.flatOf(context),
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
      slot: _slot,
    ),
    child: widget.child,
  );
}

class _ShaderSlot {
  ui.FragmentShader? _shader;

  ui.FragmentShader? get shader =>
      _shader ??= SoftBodyProgram.instance.program?.fragmentShader();

  void dispose() => _shader?.dispose();
}

class _SoftPainter extends CustomPainter {
  _SoftPainter({
    required this.driver,
    required this.bodies,
    required this.palette,
    required this.flat,
    required this.pixelRatio,
    required this.slot,
  }) : super(
         repaint: Listenable.merge(<Listenable>[
           driver,
           SoftBodyProgram.instance,
         ]),
       );

  final SpringDriver driver;
  final List<SoftBody> Function(Size size, FushiPalette palette) bodies;
  final FushiPalette palette;
  final bool flat;
  final double pixelRatio;
  final _ShaderSlot slot;

  @override
  void paint(Canvas canvas, Size size) {
    for (final SoftBody body in bodies(size, palette)) {
      if (body.opacity <= 0.01 || body.bounds.isEmpty) continue;
      final ui.FragmentShader? shader = slot.shader;
      if (shader == null) {
        _paintPlain(canvas, body);
      } else {
        _paintSoft(canvas, body, shader);
      }
      _paintCores(canvas, body);
      for (final SoftSpot s in body.spots) {
        if (s.radius <= 0) continue;
        canvas.drawCircle(
          s.center,
          s.radius,
          Paint()..color = _fade(s.color, body.opacity),
        );
      }
      _paintFocus(canvas, body);
    }
  }

  void _paintSoft(Canvas canvas, SoftBody body, ui.FragmentShader shader) {
    final List<SoftBlob> blobs = body.blobs
        .where((SoftBlob b) => !b.isEmpty)
        .toList(growable: false);
    assert(
      blobs.length <= SoftBody.maxBlobs,
      'a soft body can fuse at most ${SoftBody.maxBlobs} blobs',
    );
    int i = 0;
    void put(double a, double b, double c, double d) {
      shader
        ..setFloat(i++, a)
        ..setFloat(i++, b)
        ..setFloat(i++, c)
        ..setFloat(i++, d);
    }

    void putColor(Color c, double w) => put(c.r, c.g, c.b, w);

    final double spread = 14 + body.lift * 2.4;
    put(pixelRatio, math.max(body.goo, 0.5), flat ? 1 : 0, body.opacity);
    put(body.dentAt.dx, body.dentAt.dy, body.dentDepth, body.dentRadius);
    put(flat ? 0 : body.ripple, body.ripplePhase, body.lift, spread);
    putColor(palette.bodyShade, 0);
    putColor(
      palette.bodyRim,
      palette.brightness == ui.Brightness.dark ? 0.4 : 0.3,
    );
    putColor(palette.shadow, palette.shadow.a);
    putColor(palette.ink, 1.5);
    for (int n = 0; n < SoftBody.maxBlobs; n++) {
      final SoftBlob? b = n < blobs.length ? blobs[n] : null;
      b == null
          ? put(0, 0, 0, 0)
          : put(b.center.dx, b.center.dy, b.halfWidth, b.halfHeight);
    }
    for (int n = 0; n < SoftBody.maxBlobs; n++) {
      final SoftBlob? b = n < blobs.length ? blobs[n] : null;
      b == null
          ? put(0, 1, 0, 0)
          : put(b.radius, math.cos(b.rotation), math.sin(b.rotation), 0);
    }
    for (int n = 0; n < SoftBody.maxBlobs; n++) {
      n < blobs.length ? putColor(blobs[n].color, 0) : put(0, 0, 0, 0);
    }
    canvas.drawRect(
      body.bounds.inflate(body.goo * 0.25 + spread + body.lift + 8),
      Paint()..shader = shader,
    );
  }

  void _paintPlain(Canvas canvas, SoftBody body) {
    for (final SoftBlob b in body.blobs) {
      if (b.isEmpty) continue;
      final double r = math.min(b.radius, math.min(b.halfWidth, b.halfHeight));
      canvas
        ..save()
        ..translate(b.center.dx, b.center.dy)
        ..rotate(b.rotation)
        ..drawRSuperellipse(
          RSuperellipse.fromRectXY(
            Rect.fromCenter(
              center: Offset.zero,
              width: b.halfWidth * 2,
              height: b.halfHeight * 2,
            ),
            r,
            r,
          ),
          Paint()..color = _fade(b.color, body.opacity),
        )
        ..restore();
    }
  }

  void _paintCores(Canvas canvas, SoftBody body) {
    for (final SoftCore core in body.cores) {
      final double alpha = core.opacity.clamp(0.0, 1.0) * body.opacity;
      if (alpha <= 0.01 || core.rect.isEmpty) continue;
      final Paint paint = Paint()..isAntiAlias = true;
      if (flat) {
        paint.color = _fade(core.color, alpha);
      } else {
        // 顶上受光、底下压暗一点，和身体是同一束光。
        paint.shader = ui.Gradient.linear(
          core.rect.topCenter,
          core.rect.bottomCenter,
          <Color>[
            _fade(Color.lerp(core.color, palette.bodyRim, 0.07)!, alpha),
            _fade(core.color, alpha),
            _fade(Color.lerp(core.color, palette.shadow, 0.10)!, alpha),
          ],
          const <double>[0, 0.35, 1],
        );
      }
      canvas.drawPath(core.toPath(), paint);
    }
  }

  void _paintFocus(Canvas canvas, SoftBody body) {
    final double f = body.focus.clamp(0.0, 1.0);
    if (f <= 0.01) return;
    final Rect r = (body.focusRect ?? body.bounds).inflate(4);
    final double radius = math.min(
      r.shortestSide / 2,
      (body.blobs.first.radius) + 4,
    );
    canvas.drawRSuperellipse(
      RSuperellipse.fromRectXY(r, radius, radius),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = _fade(palette.accent, f * body.opacity),
    );
  }

  static Color _fade(Color c, double alpha) => c.withValues(alpha: c.a * alpha);

  /// 只负责画。身体常常铺满整层，事件由控件自己接，不能挡住底下的页面。
  @override
  bool? hitTest(Offset position) => false;

  @override
  bool shouldRepaint(_SoftPainter old) =>
      old.driver != driver ||
      old.palette != palette ||
      old.flat != flat ||
      old.pixelRatio != pixelRatio ||
      old.bodies != bodies;
}
