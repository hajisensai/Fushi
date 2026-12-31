// 会变的数字：每一位是一只滚轮，变大往上翻、变小往下翻，翻得越快越糊。
//
// 几何与弹簧移植自 mochi-compose（Apache-2.0，https://github.com/feice11/mochi-compose）
// 的 effect/content/MochiDigitWheel.kt 与 MochiCounterText.kt。
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_spring_value.dart';
import 'package:material_ui/material_ui.dart';

/// 一行读数。[text] 里的数字逐位滚动，其余字符（小数点、单位）原样。[maxLines] 大于 1 时
/// 放不下可以折行；折了行就直接换字，不滚（滚轮按一行排）。
///
/// 树里始终有一份真正的 [Text]：量尺寸、给基线、给读屏，静止时画的也是它；滚动只是
/// 换数字那一小段里的画法。墨水屏与「减弱动态效果」下直接换字。
///
/// 三种设计系统同一份：它只画内容层的文字，没有控件外观。
class FushiCounterText extends StatefulWidget {
  const FushiCounterText(
    this.text, {
    super.key,
    this.style,
    this.unitStyle,
    this.direction,
    this.textKey,
    this.maxLines = 1,
  });

  final String text;
  final TextStyle? style;

  /// 数字以外的字（单位）另用的样式，叠在 [style] 上；与数字共一条基线。
  final TextStyle? unitStyle;

  /// 1 = 往上翻，-1 = 往下翻；null = 按新旧数值的大小自己判断。
  final int? direction;

  /// 挂在里面那份 [Text] 上的 key。
  final Key? textKey;

  final int maxLines;

  /// [from] 变到 [to] 该往哪边翻；看不出数值时为 0（各位走近路）。
  static int directionOf(String from, String to) {
    final double? a = _numberIn(from);
    final double? b = _numberIn(to);
    return a == null || b == null ? 0 : b.compareTo(a);
  }

  static final RegExp _number = RegExp(r'\d+(?:\.\d+)?');

  /// 取绝对值：滚的是看得见的那几位数字，-3 → -5 在眼里是变大。
  static double? _numberIn(String s) =>
      double.tryParse(_number.stringMatch(s.replaceAll(',', '')) ?? '');

  @override
  State<FushiCounterText> createState() => FushiCounterTextState();
}

class FushiCounterTextState extends State<FushiCounterText>
    with SingleTickerProviderStateMixin {
  final _CounterMotion _motion = _CounterMotion();
  // 大多数读数从不滚动：第一次变才建。
  Ticker? _ticker;
  Duration _elapsed = Duration.zero;

  /// 是否正在滚动，供测试看动效。
  @visibleForTesting
  bool get debugRolling => _motion.rolling;

  @override
  void didUpdateWidget(FushiCounterText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text == widget.text) return;
    if (!fushiMotionEnabled(context)) {
      _stop();
      return;
    }
    _motion.change(
      oldWidget.text,
      widget.text,
      widget.direction ??
          FushiCounterText.directionOf(oldWidget.text, widget.text),
    );
    final Ticker ticker = _ticker ??= createTicker(_tick);
    if (!ticker.isActive) {
      _elapsed = Duration.zero;
      ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final double dt = (elapsed - _elapsed).inMicroseconds / 1e6;
    _elapsed = elapsed;
    if (dt > 0 && !_motion.tick(dt)) _stop();
  }

  void _stop() {
    _ticker?.stop();
    _motion.clear();
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final TextStyle base = DefaultTextStyle.of(context).style;
    final TextStyle style = base
        .merge(widget.style)
        .copyWith(
          fontFeatures: <FontFeature>[
            ...?(widget.style?.fontFeatures ?? base.fontFeatures),
            const FontFeature.tabularFigures(),
          ],
        );
    final TextStyle? unit = widget.unitStyle == null
        ? null
        : style.merge(widget.unitStyle);
    return _CounterPaint(
      motion: _motion,
      style: style,
      unitStyle: unit,
      scaler: MediaQuery.textScalerOf(context),
      direction: Directionality.of(context),
      child: unit == null
          ? Text(
              widget.text,
              key: widget.textKey,
              style: style,
              maxLines: widget.maxLines,
              softWrap: widget.maxLines > 1,
              overflow: widget.maxLines > 1 ? TextOverflow.ellipsis : null,
            )
          : Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  for (final RegExpMatch m in _runs.allMatches(widget.text))
                    TextSpan(text: m[0], style: _isFigure(m[0]!) ? null : unit),
                ],
              ),
              key: widget.textKey,
              style: style,
              maxLines: widget.maxLines,
              softWrap: widget.maxLines > 1,
              overflow: widget.maxLines > 1 ? TextOverflow.ellipsis : null,
            ),
    );
  }
}

final RegExp _runs = RegExp(r'[0-9.,:%+\-−–—/]+|[^0-9.,:%+\-−–—/]+');

/// 与数字同号的字符（数字、小数点、冒号、百分号……）；其余算单位。
bool _isFigure(String c) =>
    _runs.matchAsPrefix(c)![0]!.startsWith(RegExp(r'[0-9.,:%+\-−–—/]'));

double _smoothstep(double a, double b, double x) {
  final double t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// 滚完一段 [remaining] 格该用的弹簧：滚一格和滚九格回弹一样大，连按时动量接着走。
({double omega, double damping}) _wheelSpring(
  double remaining,
  double velocity,
) {
  const double overshoot = 0.0948;
  final double distance = math.max(0.35, remaining.abs());
  final double c = math.log(distance / overshoot) / math.pi;
  final double z = (c / math.sqrt(1 + c * c)).clamp(0.4, 0.92);
  final double peak = 7.05 * math.pow(distance, 0.75);
  final double reach = math.exp(-z * math.acos(z) / math.sqrt(1 - z * z));
  final double omega = peak / (distance * reach);
  final double toward = remaining >= 0 ? velocity : -velocity;
  final double carry = math.max(1, toward / peak);
  return (omega: (omega * carry).clamp(2.83, 89.4), damping: z);
}

/// 读数里的一格：数字滚轮，或一个不滚的字符。
class _Cell {
  _Cell(this.char, {required bool born})
    : shift = FushiSpringValue(born ? 1 : 0),
      presence = FushiSpringValue(born ? 0 : 1) {
    if (born) shiftSpring = _wheelSpring(-1, 0);
  }

  String char;

  /// 滚到第几格（可以是负数）与目标格。
  final FushiSpringValue roll = FushiSpringValue();
  int index = 0;
  int approach = 1;
  ({double omega, double damping}) rollSpring = _wheelSpring(1, 0);

  /// 整格的纵向偏移（新来的从下面升上来，多余的往下沉）与占宽的比例。
  final FushiSpringValue shift;
  final FushiSpringValue presence;
  ({double omega, double damping}) shiftSpring = _wheelSpring(1, 0);
  bool leaving = false;

  static bool isDigit(String c) =>
      c.length == 1 && c.codeUnitAt(0) >= 0x30 && c.codeUnitAt(0) <= 0x39;

  bool get digit => isDigit(char);

  void push(String next, int direction) {
    if (leaving) {
      leaving = false;
      shiftSpring = _wheelSpring(-shift.value, shift.velocity);
    }
    if (next == char) return;
    final int from = int.parse(char);
    final int to = int.parse(next);
    index += switch (direction) {
      > 0 => (to - from + 10) % 10,
      < 0 => -((from - to + 10) % 10),
      _ => (to - from + 15) % 10 - 5,
    };
    char = next;
    final double remaining = index - roll.value;
    approach = remaining >= 0 ? 1 : -1;
    rollSpring = _wheelSpring(remaining, roll.velocity);
  }

  void leave() {
    if (leaving) return;
    leaving = true;
    shiftSpring = _wheelSpring(2 - shift.value, shift.velocity);
  }

  int digitAt(int turn) => (int.parse(char) + turn - index) % 10;

  double get speed => roll.velocity.abs() + shift.velocity.abs();

  bool tick(double dt) {
    final double down = leaving ? 2 : 0;
    final double here = leaving ? 0 : 1;
    roll.stepOmega(
      index.toDouble(),
      dt,
      omega: rollSpring.omega,
      damping: rollSpring.damping,
    );
    shift.stepOmega(
      down,
      dt,
      omega: shiftSpring.omega,
      damping: shiftSpring.damping,
    );
    presence.step(here, dt, response: 0.38, damping: 1);
    final bool a = roll.settle(index.toDouble(), 0.002);
    final bool b = shift.settle(down, 0.002);
    final bool c = presence.settle(here, 0.004);
    return !(a && b && c);
  }
}

class _CounterMotion extends ChangeNotifier {
  /// 从右往左的各格；空 = 没在滚。
  final List<_Cell> cells = <_Cell>[];

  bool get rolling => cells.isNotEmpty;

  void change(String from, String to, int direction) {
    if (cells.isEmpty) {
      for (final String c in from.characters.toList().reversed) {
        cells.add(_Cell(c, born: false));
      }
    }
    final List<String> next = to.characters.toList().reversed.toList();
    // 正在沉下去的格不再占位置，按还在的格从个位对齐。
    int slot = 0;
    for (int i = 0; i < next.length; i++) {
      final String c = next[i];
      while (slot < cells.length && cells[slot].leaving && !_fits(slot, c)) {
        slot++;
      }
      if (slot >= cells.length) {
        cells.add(_Cell(c, born: true));
      } else if (_fits(slot, c)) {
        final _Cell cell = cells[slot];
        cell.digit ? cell.push(c, direction) : cell.leaving = false;
      } else {
        // 这一位从数字变成别的字符（或反过来）：旧的沉下去，新的升上来。
        cells[slot].leave();
        cells.insert(slot, _Cell(c, born: true));
      }
      slot++;
    }
    for (; slot < cells.length; slot++) {
      cells[slot].leave();
    }
    notifyListeners();
  }

  bool _fits(int slot, String c) =>
      cells[slot].digit ? _Cell.isDigit(c) : cells[slot].char == c;

  bool tick(double dt) {
    bool moving = false;
    for (final _Cell cell in cells) {
      if (cell.tick(dt)) moving = true;
    }
    notifyListeners();
    return moving;
  }

  void clear() {
    if (cells.isEmpty) return;
    cells.clear();
    notifyListeners();
  }
}

class _CounterPaint extends SingleChildRenderObjectWidget {
  const _CounterPaint({
    required this.motion,
    required this.style,
    required this.unitStyle,
    required this.scaler,
    required this.direction,
    required super.child,
  });

  final _CounterMotion motion;
  final TextStyle style;
  final TextStyle? unitStyle;
  final TextScaler scaler;
  final TextDirection direction;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCounter(motion, style, unitStyle, scaler, direction);

  @override
  void updateRenderObject(BuildContext context, _RenderCounter renderObject) =>
      renderObject.update(style, unitStyle, scaler, direction);
}

class _RenderCounter extends RenderProxyBox {
  _RenderCounter(
    this._motion,
    this._style,
    this._unitStyle,
    this._scaler,
    this._direction,
  );

  final _CounterMotion _motion;
  TextStyle _style;
  TextStyle? _unitStyle;
  TextScaler _scaler;
  TextDirection _direction;

  /// 用过的字符（静止的读数一个都不建）。
  final Map<String, TextPainter> _glyphs = <String, TextPainter>{};
  double? _digitWidth;

  void update(
    TextStyle style,
    TextStyle? unitStyle,
    TextScaler scaler,
    TextDirection direction,
  ) {
    if (style == _style &&
        unitStyle == _unitStyle &&
        scaler == _scaler &&
        direction == _direction) {
      return;
    }
    _style = style;
    _unitStyle = unitStyle;
    _scaler = scaler;
    _direction = direction;
    _dropGlyphs();
    markNeedsLayout();
  }

  void _dropGlyphs() {
    for (final TextPainter p in _glyphs.values) {
      p.dispose();
    }
    _glyphs.clear();
    _digitWidth = null;
  }

  TextPainter _glyph(String c) => _glyphs[c] ??= TextPainter(
    text: TextSpan(
      text: c,
      style: _unitStyle == null || _isFigure(c) ? _style : _unitStyle,
    ),
    textDirection: TextDirection.ltr,
    textScaler: _scaler,
    maxLines: 1,
  )..layout();

  double get _digitSlot => _digitWidth ??= <double>[
    for (int d = 0; d < 10; d++) _glyph('$d').width,
  ].reduce(math.max);

  double _slotOf(_Cell cell) =>
      (cell.digit ? _digitSlot : _glyph(cell.char).width) *
      math.max(0, cell.presence.value);

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _motion.addListener(markNeedsLayout);
  }

  @override
  void detach() {
    _motion.removeListener(markNeedsLayout);
    super.detach();
  }

  @override
  void dispose() {
    _dropGlyphs();
    super.dispose();
  }

  /// 正文折成了几行：滚轮按一行排，这时照画正文。
  bool _wrapped = false;

  bool get _rolls => _motion.rolling && !_wrapped;

  double get _rollingWidth =>
      _motion.cells.fold(0, (double w, _Cell c) => w + _slotOf(c));

  @override
  void performLayout() {
    final RenderBox child = this.child!
      ..layout(constraints.loosen(), parentUsesSize: true);
    _wrapped = _motion.rolling && child.size.height > _glyph('0').height * 1.5;
    size = constraints.constrain(
      _rolls ? Size(_rollingWidth, child.size.height) : child.size,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_rolls) {
      super.paint(context, offset);
      return;
    }
    // 数字在从右到左的语言里也从左往右读。
    double right =
        offset.dx +
        (_direction == TextDirection.rtl ? _rollingWidth : size.width);
    for (final _Cell cell in _motion.cells) {
      final double slot = _slotOf(cell);
      _paintCell(context.canvas, cell, Offset(right - slot / 2, offset.dy));
      right -= slot;
    }
  }

  void _paintCell(Canvas canvas, _Cell cell, Offset topCenter) {
    final double speed = cell.speed;
    final double shift = cell.shift.value;
    final double shiftFade = 1 - _smoothstep(0.5, 0.85, shift.abs());
    if (shiftFade <= 0.01) return;
    final TextPainter ref = _glyph(cell.digit ? '0' : cell.char);
    final TextPainter line = _unitStyle == null ? ref : _glyph('0');
    final double em = _scaler.scale(_style.fontSize ?? 14);
    // 数字高约 0.73em；轮盘相邻两格隔字高的 0.8。
    final double pitch = em * 0.73 * 0.8;
    final double ink =
        line.computeDistanceToActualBaseline(TextBaseline.alphabetic) -
        em * 0.365;
    final double blur =
        math.min(_smoothstep(0, 12, speed), _smoothstep(0, 12, 7)) *
        ref.width /
        4 *
        0.57;
    final bool layered = blur > 0.15;
    if (layered) {
      canvas.saveLayer(
        Rect.fromCenter(
          center: topCenter + Offset(0, ink),
          width: ref.width * 2,
          height: pitch * 4 + em,
        ),
        Paint()
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: blur,
            sigmaY: blur,
            tileMode: TileMode.decal,
          ),
      );
    }
    void glyph(String c, double cells, double sx, double sy, double alpha) {
      final TextPainter p = _glyph(c);
      canvas
        ..save()
        ..translate(topCenter.dx, topCenter.dy + ink + cells * pitch)
        ..scale(sx, sy);
      // 单位字号小：按基线对齐到数字那一行，不按行盒顶。
      final double drop = _unitStyle == null
          ? 0
          : _glyph(
                  '0',
                ).computeDistanceToActualBaseline(TextBaseline.alphabetic) -
                p.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      final Offset at = Offset(-p.width / 2, drop - ink);
      if (alpha < 0.995) {
        canvas.saveLayer(
          at & p.size,
          Paint()..color = Color.fromRGBO(0, 0, 0, alpha),
        );
        p.paint(canvas, at);
        canvas.restore();
      } else {
        p.paint(canvas, at);
      }
      canvas.restore();
    }

    if (!cell.digit) {
      glyph(cell.char, shift, 1, 1, shiftFade);
    } else {
      const double perCell = math.pi / 4;
      final double at = cell.roll.value;
      final double zoom = 1 - 0.4 * (speed / 30).clamp(0.0, 1.0);
      final double fade = shiftFade * (1 - 0.45 * _smoothstep(0, 12, speed));
      final bool passed = (at - cell.index) * cell.approach > 0;
      final int base = at.floor();
      for (int turn = base - 2; turn <= base + 3; turn++) {
        // 弹过头时不露出目标背后的那个数字。
        if (passed &&
            !cell.leaving &&
            (turn - cell.index) * cell.approach > 0) {
          continue;
        }
        final double u = turn - at;
        final double angle = u * perCell * zoom;
        if (angle.abs() >= math.pi / 2) continue;
        final double arc = math.sin(angle) / perCell;
        final double alpha = (1 - _smoothstep(0.5, 0.85, arc.abs())) * fade;
        if (alpha <= 0.01) continue;
        final double sink = zoom * (1 - 0.5 * _smoothstep(0, 1, u.abs()));
        glyph(
          '${cell.digitAt(turn)}',
          arc + shift,
          sink,
          sink * math.cos(angle),
          alpha,
        );
      }
    }
    if (layered) canvas.restore();
  }
}
