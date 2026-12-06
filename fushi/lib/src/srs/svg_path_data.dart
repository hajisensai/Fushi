/// SVG path data（`d` 属性）→ [Path]。只覆盖直线与贝塞尔类命令（M L H V C S Q T Z，
/// 绝对 / 相对），不支持弧线（A）：碰到不认识的命令就停在那里，返回已解析的部分。
///
/// 目前只给汉字笔顺（KanjiVG 的笔画路径只用 M / C / S / L 及其相对形）用。
library;

import 'dart:ui' show Offset, Path;

final RegExp _token = RegExp(
  r'[MmLlHhVvCcSsQqTtZzAa]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?',
);

/// 解析 [d]。
Path parseSvgPathData(String d) {
  final List<String> tokens = <String>[
    for (final Match m in _token.allMatches(d)) m.group(0)!,
  ];
  final Path path = Path();
  int i = 0;
  String? command;
  Offset current = Offset.zero;
  Offset start = Offset.zero;
  // 上一段的控制点（S / T 的反射用）；上一段不是同类曲线时为 null。
  Offset? lastCubic;
  Offset? lastQuad;

  bool isCommand(String t) => RegExp(r'^[A-Za-z]$').hasMatch(t);
  double next() => double.parse(tokens[i++]);
  Offset point(bool relative) {
    final double x = next();
    final double y = next();
    return relative ? current + Offset(x, y) : Offset(x, y);
  }

  while (i < tokens.length) {
    if (isCommand(tokens[i])) {
      command = tokens[i++];
    } else if (command == null) {
      break;
    }
    final String c = command!;
    final bool rel = c == c.toLowerCase();
    try {
      switch (c.toUpperCase()) {
        case 'M':
          current = point(rel);
          start = current;
          path.moveTo(current.dx, current.dy);
          lastCubic = lastQuad = null;
          // M 后面接着的坐标对按 L 处理。
          command = rel ? 'l' : 'L';
        case 'L':
          current = point(rel);
          path.lineTo(current.dx, current.dy);
          lastCubic = lastQuad = null;
        case 'H':
          final double x = next();
          current = Offset(rel ? current.dx + x : x, current.dy);
          path.lineTo(current.dx, current.dy);
          lastCubic = lastQuad = null;
        case 'V':
          final double y = next();
          current = Offset(current.dx, rel ? current.dy + y : y);
          path.lineTo(current.dx, current.dy);
          lastCubic = lastQuad = null;
        case 'C':
          final Offset c1 = point(rel);
          final Offset c2 = point(rel);
          final Offset end = point(rel);
          path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);
          lastCubic = c2;
          lastQuad = null;
          current = end;
        case 'S':
          final Offset c1 = lastCubic == null
              ? current
              : current * 2 - lastCubic!;
          final Offset c2 = point(rel);
          final Offset end = point(rel);
          path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);
          lastCubic = c2;
          lastQuad = null;
          current = end;
        case 'Q':
          final Offset c1 = point(rel);
          final Offset end = point(rel);
          path.quadraticBezierTo(c1.dx, c1.dy, end.dx, end.dy);
          lastQuad = c1;
          lastCubic = null;
          current = end;
        case 'T':
          final Offset c1 = lastQuad == null
              ? current
              : current * 2 - lastQuad!;
          final Offset end = point(rel);
          path.quadraticBezierTo(c1.dx, c1.dy, end.dx, end.dy);
          lastQuad = c1;
          lastCubic = null;
          current = end;
        case 'Z':
          path.close();
          current = start;
          lastCubic = lastQuad = null;
          command = null;
          continue;
        default:
          // 弧线等不支持的命令：到此为止。
          return path;
      }
    } on RangeError {
      // 坐标不够（数据截断）：保留已解析的部分。
      return path;
    } on FormatException {
      return path;
    }
  }
  return path;
}
