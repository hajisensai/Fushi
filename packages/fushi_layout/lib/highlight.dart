part of 'fushi_layout.dart';

/// 仅接收 fl_host 的覆盖层命令。先合并同层路径，再一次性应用颜色和透明度。
final class FlOverlay {
  FlOverlay._(this.version, this._layers);
  final FlVersion version;
  final List<({Color color, Path path})> _layers;

  factory FlOverlay.fromCommands(FlVersion version, List<dynamic> commands) =>
      FlOverlay._(version, _readHighlights(commands));

  /// 两侧切片共享同一份已验证的几何。保留调用者设置的选区颜色。
  factory FlOverlay.fromPath(FlVersion version, Path path, Color color) =>
      FlOverlay._(version, [(path: Path.from(path), color: color)]);

  static Path selectionPath(List<dynamic> commands) {
    final layers = _readHighlights(commands);
    if (layers.length > 1) throw const FormatException('选区只能有一个高亮层');
    return layers.isEmpty ? Path() : layers.single.path;
  }
}

const _invalidHighlight = FormatException('高亮命令序列无效');

Rect _box(dynamic data) {
  if (data case {'x': num x, 'y': num y, 'width': num w, 'height': num h}
      when w >= 0 &&
          h >= 0 &&
          [x, y, w, h, x + w, y + h].every((v) => v.isFinite)) {
    return Rect.fromLTWH(
      x.toDouble(),
      y.toDouble(),
      w.toDouble(),
      h.toDouble(),
    );
  }
  throw _invalidHighlight;
}

List<double> _vector(dynamic data, int size) {
  if (data is! List ||
      data.length != size ||
      data.any((v) => v is! num || !v.isFinite)) {
    throw _invalidHighlight;
  }
  return [for (final num n in data) n.toDouble()];
}

// fl-display 采用行主序 3×3，Flutter 采用列主序 4×4。保留透视分母。
Matrix4 _project(dynamic data) {
  final m = _vector(data, 9);
  final matrix = Matrix4.fromList([
    m[0],
    m[3],
    0,
    m[6],
    m[1],
    m[4],
    0,
    m[7],
    0,
    0,
    1,
    0,
    m[2],
    m[5],
    0,
    m[8],
  ]);
  final det = matrix.determinant();
  if (!det.isFinite || det == 0) throw _invalidHighlight;
  return matrix;
}

Radius _radius(dynamic data) {
  final r = _vector(data, 2);
  if (r[0] < 0 || r[1] < 0) throw _invalidHighlight;
  return Radius.elliptical(r[0], r[1]);
}

_Group _clipGroup(dynamic clip) {
  if (clip == null) return _Group();
  if (clip case {
    'rect': final rect,
    'radii': [final a, final b, final c, final d],
  }) {
    final r = RRect.fromRectAndCorners(
      _box(rect),
      topLeft: _radius(a),
      topRight: _radius(b),
      bottomRight: _radius(c),
      bottomLeft: _radius(d),
    );
    final path = Path()..addRRect(r);
    if (clip['transform'] == null)
      return _Group(clip: path, bounds: r.isRect ? r.outerRect : null);
    final m = _vector(clip['transform'], 6);
    return _Group(
      clip: path.transform(
        _project([m[0], m[2], m[4], m[1], m[3], m[5], 0, 0, 1]).storage,
      ),
    );
  }
  throw _invalidHighlight;
}

Path _contour(String fill, List<dynamic> verbs) {
  final path = Path()
    ..fillType = switch (fill) {
      'nonzero' => PathFillType.nonZero,
      'evenodd' => PathFillType.evenOdd,
      _ => throw _invalidHighlight,
    };
  bool start = false;
  for (final op in verbs) {
    if (op case {'verb': 'close'} when start) {
      path.close();
      continue;
    }
    if (op is! Map) throw _invalidHighlight;
    final to = _vector(op['to'], 2);
    switch (op) {
      case {'verb': 'move'}:
        path.moveTo(to[0], to[1]);
        start = true;
      case {'verb': 'line'} when start:
        path.lineTo(to[0], to[1]);
      case {'verb': 'quad', 'ctrl': final control} when start:
        final a = _vector(control, 2);
        path.quadraticBezierTo(a[0], a[1], to[0], to[1]);
      case {'verb': 'cubic', 'ctrl': [final first, final second]} when start:
        final a = _vector(first, 2), b = _vector(second, 2);
        path.cubicTo(a[0], a[1], b[0], b[1], to[0], to[1]);
      default:
        throw _invalidHighlight;
    }
  }
  return path;
}

final class _Group {
  _Group({this.clip, this.transform, this.bounds});
  final Path? clip;
  final Matrix4? transform;
  final Rect? bounds;
  Path? boxes, nested;

  void add(Rect r) {
    // 已知是矩形裁剪时逐框相交，避免路径布尔运算改写相邻文字的分数边缘。
    final box = bounds == null ? r : r.intersect(bounds!);
    boxes ??= Path();
    if (!box.isEmpty) boxes!.addRect(box);
  }

  Path finish() {
    var result = nested;
    if (result != null && bounds != null)
      result = Path.combine(PathOperation.intersect, result, clip!);
    if (boxes != null)
      result = result == null
          ? boxes
          : Path.combine(PathOperation.union, result, boxes!);
    if (result == null) throw _invalidHighlight;
    if (clip != null && bounds == null)
      result = Path.combine(PathOperation.intersect, result, clip!);
    if (transform != null) result = result.transform(transform!.storage);
    if (!result.getBounds().isFinite) throw _invalidHighlight;
    return result;
  }

  void merge(Path path) {
    // 镜像改变轮廓方向，不能直接按非零绕数拼接正反两块路径。
    nested = nested == null
        ? path
        : Path.combine(PathOperation.union, nested!, path);
  }
}

List<({Color color, Path path})> _readHighlights(List<dynamic> commands) {
  final List<({Color color, Path path})> layers = [];
  final stack = <_Group>[];
  Color? color;
  int alpha = 0;
  for (final op in commands) {
    switch (op) {
      case {'op': 'push', 'opacity': num opacity}
          when opacity >= 0 && opacity <= 1:
        final clip = op['clip'];
        if (stack.isEmpty) {
          alpha = (255 * opacity).round();
        } else if (opacity != 1 || clip == null) {
          throw _invalidHighlight;
        }
        stack.add(_clipGroup(clip));
      case {'op': 'push_transform', 'matrix': final matrix}
          when stack.isNotEmpty:
        stack.add(_Group(transform: _project(matrix)));
      case {'op': 'push_path', 'fill_rule': String rule, 'path': List verbs}
          when stack.isNotEmpty:
        stack.add(_Group(clip: _contour(rule, verbs)));
      case {
            'op': 'box',
            'rect': final rect,
            'color': [int r, int g, int b, 255],
          }
          when stack.isNotEmpty:
        if ([r, g, b].any((n) => n < 0 || n > 255)) throw _invalidHighlight;
        final next = Color.fromARGB(alpha, r, g, b);
        if (color != null && next != color) throw _invalidHighlight;
        color = next;
        stack.last.add(_box(rect));
      case {'op': 'pop'} when stack.isNotEmpty && color != null:
        final path = stack.removeLast().finish();
        if (stack.isEmpty) {
          layers.add((color: color, path: path));
          color = null;
        } else {
          stack.last.merge(path);
        }
      default:
        throw _invalidHighlight;
    }
  }
  if (stack.isNotEmpty) throw _invalidHighlight;
  return layers;
}
