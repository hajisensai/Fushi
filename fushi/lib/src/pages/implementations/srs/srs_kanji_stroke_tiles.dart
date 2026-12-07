/// 原生卡面词条旁的汉字笔顺格（拍板台 MrB2IVwbj_）。
///
/// 每个汉字一格（取字规则 [kanjiStrokeChars]，与模板笔顺脚本同一条），格里淡淡的十字
/// 辅助线，笔画逐笔画出、每笔带序号；复合词按字依次播（前一个字写完再写下一个）；点哪格
/// 只重播那一格。数据来自本机笔顺库（[KanjiStrokeLibrary]）：还没下好时起一次按需下载、
/// 这里先不画，下好后自动出现。格下固定显示 KanjiVG 署名（CC BY-SA 3.0 的署名义务）。
///
/// 外观随当前设计系统：格底色 / 圆角取卡面令牌（[SrsCardTokens]，MD3 = M3E 表面容器与
/// 形状，Apple = 分组背景与内嵌块圆角），按压回弹走 [FushiPressScale]，时长只取
/// [FushiMotion]（系统减弱动态效果时直接画全）。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/kanji_stroke_library.dart';
import 'package:fushi/src/srs/kanji_strokes.dart';
import 'package:fushi/src/srs/svg_path_data.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 固定显示的署名（许可要求注明 KanjiVG 并链接其网站；许可名不翻译）。
const String kKanjiVgAttribution = 'KanjiVG · CC BY-SA 3.0';

/// 笔顺数字的字号，单位是 KanjiVG 画布坐标（[kKanjiVgCanvas] 见方，画时整体按格宽缩放），
/// 不是逻辑像素：KanjiVG 原图的笔顺数字就是 8。它是字形图的一部分（随格子缩放），不走 UI 字阶。
const double _kKanjiVgStrokeNumberSize = 8;

/// 笔顺格的配色与尺寸（由卡面按当前外观 / 设计系统给出）。
@immutable
class SrsKanjiStrokeStyle {
  const SrsKanjiStrokeStyle({
    required this.size,
    required this.ink,
    required this.activeInk,
    required this.number,
    required this.guide,
    required this.tile,
    required this.radius,
    required this.credit,
  });

  /// 格边长（随词条字号）。
  final double size;

  /// 写完的笔画。
  final Color ink;

  /// 正在写的那一笔。
  final Color activeInk;

  /// 笔画序号。
  final Color number;

  /// 十字辅助线。
  final Color guide;

  /// 格底色。
  final Color tile;
  final double radius;

  /// 署名文字样式。
  final TextStyle credit;
}

/// 见文件头。[text] 是词条的显示文字（不含注音）。
class SrsKanjiStrokeTiles extends ConsumerStatefulWidget {
  const SrsKanjiStrokeTiles({
    super.key,
    required this.text,
    required this.style,
  });

  final String text;
  final SrsKanjiStrokeStyle style;

  @override
  ConsumerState<SrsKanjiStrokeTiles> createState() =>
      _SrsKanjiStrokeTilesState();
}

/// 一格：字、解析好的笔画路径与序号。
class _Tile {
  _Tile(this.strokes)
    : paths = <ui.Path>[
        for (final String d in strokes.paths) parseSvgPathData(d),
      ];

  final KanjiStrokes strokes;
  final List<ui.Path> paths;
}

class _SrsKanjiStrokeTilesState extends ConsumerState<SrsKanjiStrokeTiles>
    with TickerProviderStateMixin, StateResourceScope<SrsKanjiStrokeTiles> {
  late KanjiStrokeLibrary _library;
  List<_Tile> _tiles = const <_Tile>[];
  List<AnimationController> _controllers = const <AnimationController>[];

  /// 每次重新载入 / 重播递增：旧的依次播放链看到代号变了就停。
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _library = ref.read(kanjiStrokeLibraryProvider);
    listenTo(_library, _onLibrary);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(SrsKanjiStrokeTiles old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) unawaited(_load());
  }

  @override
  void dispose() {
    _generation++;
    releaseResources();
    for (final AnimationController c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  /// 数据装好 / 被删：已经画出来的不动，没画出来的重新载入。
  void _onLibrary() {
    if (!mounted) return;
    final bool? ready = _library.readyHint;
    if (ready == true && _tiles.isEmpty) unawaited(_load());
    if (ready == false && _tiles.isNotEmpty) unawaited(_load());
  }

  Future<void> _load() async {
    final int gen = ++_generation;
    final List<String> chars = kanjiStrokeChars(widget.text);
    List<_Tile> tiles = const <_Tile>[];
    if (chars.isNotEmpty) {
      if (await _library.isReady()) {
        tiles = <_Tile>[
          for (final String c in chars)
            if (await _library.strokesFor(c) case final KanjiStrokes s)
              _Tile(s),
        ];
      } else {
        // 按需下载：装好后经 [_onLibrary] 重新载入。
        _library.ensureInBackground();
      }
    }
    if (!mounted || gen != _generation) return;
    for (final AnimationController c in _controllers) {
      c.dispose();
    }
    setState(() {
      _tiles = tiles;
      _controllers = <AnimationController>[
        for (final _Tile t in tiles)
          AnimationController(vsync: this, duration: _durationOf(t)),
      ];
    });
    unawaited(_playAll(gen));
  }

  /// 一格的总时长：每笔 [FushiMotion.long]、笔与笔之间 [FushiMotion.micro]；系统减弱
  /// 动态效果时为 0（直接画全）。
  Duration _durationOf(_Tile t) {
    final Duration stroke = fushiMotionDuration(context, FushiMotion.long);
    final Duration gap = fushiMotionDuration(context, FushiMotion.micro);
    return (stroke + gap) * t.paths.length;
  }

  /// 依次播：前一格写完才写下一格。
  Future<void> _playAll(int gen) async {
    for (final AnimationController c in _controllers) {
      c.value = 0;
    }
    for (final AnimationController c in _controllers) {
      if (!mounted || gen != _generation) return;
      await _run(c);
    }
  }

  Future<void> _run(AnimationController c) async {
    if (c.duration == Duration.zero) {
      c.value = 1;
      return;
    }
    try {
      await c.forward(from: 0).orCancel;
    } on TickerCanceled {
      // 换卡 / 重播打断：由新的播放链接手。
    }
  }

  /// 点格重播：只重播这一格；依次播放链还没轮到的格直接画全，不再接着播。
  void _replay(int index) {
    _generation++;
    for (int i = 0; i < _controllers.length; i++) {
      if (i == index) continue;
      final AnimationController c = _controllers[i];
      c.stop();
      c.value = 1;
    }
    unawaited(_run(_controllers[index]));
  }

  @override
  Widget build(BuildContext context) {
    if (_tiles.isEmpty) return const SizedBox.shrink();
    final SrsKanjiStrokeStyle s = widget.style;
    return Column(
      key: const ValueKey<String>('srs-kanji-strokes'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Wrap(
          spacing: s.size * 0.12,
          runSpacing: s.size * 0.12,
          children: <Widget>[
            for (int i = 0; i < _tiles.length; i++)
              _TileButton(
                key: ValueKey<String>('srs-kanji-stroke-tile-$i'),
                label: t.srs_kanji_strokes_replay(
                  kanji: _tiles[i].strokes.char,
                ),
                onActivate: () => _replay(i),
                child: AnimatedBuilder(
                  key: ValueKey<String>('srs-kanji-stroke-anim-$i'),
                  animation: _controllers[i],
                  builder: (BuildContext context, Widget? _) => CustomPaint(
                    size: Size.square(s.size),
                    painter: _KanjiStrokePainter(
                      tile: _tiles[i],
                      progress: _controllers[i].value,
                      style: s,
                    ),
                  ),
                ),
              ),
          ],
        ),
        Padding(
          padding: EdgeInsets.only(top: s.size * 0.08),
          child: Text(
            kKanjiVgAttribution,
            key: const ValueKey<String>('srs-kanji-strokes-credit'),
            style: s.credit,
          ),
        ),
      ],
    );
  }
}

/// 一格的点按 / 键盘重播入口（Enter / 空格触发），带按压回弹。
class _TileButton extends StatelessWidget {
  const _TileButton({
    super.key,
    required this.label,
    required this.onActivate,
    required this.child,
  });

  final String label;
  final VoidCallback onActivate;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (ActivateIntent _) {
            onActivate();
            return null;
          },
        ),
      },
      child: FushiPressScale(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onActivate,
          child: child,
        ),
      ),
    ),
  );
}

/// 画一格：底色 + 十字辅助线 + 按 [progress]（整格 0..1）逐笔画出的笔画与序号。
class _KanjiStrokePainter extends CustomPainter {
  _KanjiStrokePainter({
    required this.tile,
    required this.progress,
    required this.style,
  });

  final _Tile tile;
  final double progress;
  final SrsKanjiStrokeStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    final double scale = size.width / kKanjiVgCanvas;
    final RRect box = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(style.radius),
    );
    canvas.drawRRect(box, Paint()..color = style.tile);
    final Paint guide = Paint()
      ..color = style.guide
      ..strokeWidth = 1;
    _dashed(
      canvas,
      Offset(size.width / 2, 0),
      Offset(size.width / 2, size.height),
      guide,
    );
    _dashed(
      canvas,
      Offset(0, size.height / 2),
      Offset(size.width, size.height / 2),
      guide,
    );

    canvas.save();
    canvas.scale(scale);
    final int n = tile.paths.length;
    final double at = progress * n;
    final Paint ink = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 3.4;
    for (int k = 0; k < n; k++) {
      // 每笔占 1 个单位：前一段画笔画、末尾一小段是笔间停顿。
      final double f = ((at - k) * 1.25).clamp(0.0, 1.0);
      if (f <= 0) break;
      final bool active = f < 1;
      ink.color = active ? style.activeInk : style.ink;
      if (f >= 1) {
        canvas.drawPath(tile.paths[k], ink);
      } else {
        for (final ui.PathMetric m in tile.paths[k].computeMetrics()) {
          canvas.drawPath(m.extractPath(0, m.length * f), ink);
        }
      }
      if (k < tile.strokes.numbers.length) {
        final KanjiStrokeNumber num = tile.strokes.numbers[k];
        final TextPainter tp = TextPainter(
          text: TextSpan(
            text: '${num.number}',
            style: TextStyle(
              fontSize: _kKanjiVgStrokeNumberSize,
              color: style.number.withValues(
                alpha: style.number.a * (f * 4).clamp(0.0, 1.0),
              ),
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        // KanjiVG 的坐标是文字基线起点。
        tp.paint(
          canvas,
          Offset(
            num.x,
            num.y - tp.computeDistanceToActualBaseline(TextBaseline.alphabetic),
          ),
        );
        tp.dispose();
      }
    }
    canvas.restore();
  }

  void _dashed(Canvas canvas, Offset a, Offset b, Paint paint) {
    const int segments = 12;
    final Offset step = (b - a) / segments.toDouble();
    for (int i = 0; i < segments; i += 2) {
      canvas.drawLine(
        a + step * i.toDouble(),
        a + step * (i + 1).toDouble(),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_KanjiStrokePainter old) =>
      old.progress != progress || old.tile != tile || old.style != style;
}
