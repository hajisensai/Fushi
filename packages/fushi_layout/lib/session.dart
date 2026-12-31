import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'fushi_layout.dart';

/// 动作始终只是请求。应用须核对目标是否属于当前包，不能将它交给系统直接打开。
enum FlActionKind { sound, entry, pycmd }

typedef FlAction = ({FlActionKind kind, String target});

/// 同一会话按到达顺序发送命令，生产端与离线试验共用消息格式。
abstract interface class FlTransport {
  Future<Map<String, dynamic>> send(Map<String, dynamic> message);
  Future<void> close();
}

/// 仅限加载阶段。静态文档不运行脚本，scriptErrors 为 null。
final class FlDiagnostics {
  const FlDiagnostics._(
    this.unknownProperties,
    this.unsupportedValues,
    this.unknownAtRules,
    this.rejectedSelectors,
    this.resourceErrors,
    this.permissionDenied,
    this.scriptErrors,
    this.staticFallback,
  );
  final int unknownProperties,
      unsupportedValues,
      unknownAtRules,
      rejectedSelectors,
      resourceErrors,
      permissionDenied;
  final int? scriptErrors;
  final bool staticFallback;

  factory FlDiagnostics.fromJson(Object? value, {required bool scripts}) {
    if (value is! Map<String, dynamic> ||
        value.length != 8 ||
        !value.containsKey('script_errors')) {
      throw const FormatException('无效的加载诊断');
    }
    int count(String key) {
      final n = value[key];
      if (n is! int || n < 0) throw const FormatException('无效的诊断计数');
      return n;
    }

    final fallback = value['static_fallback'];
    final errors = scripts ? count('script_errors') : null;
    if (fallback is! bool ||
        fallback != ((errors ?? 0) > 0) ||
        (!scripts && value['script_errors'] != null)) {
      throw const FormatException('脚本诊断与加载模式不符');
    }
    return FlDiagnostics._(
      count('unknown_properties'),
      count('unsupported_values'),
      count('unknown_at_rules'),
      count('rejected_selectors'),
      count('resource_errors'),
      count('permission_denied'),
      errors,
      fallback,
    );
  }
}

final class FlInvalidSelection extends StateError {
  FlInvalidSelection() : super('当前端点不可选');
}

final class FlSession {
  FlSession(this._transport, {this.retainedBytes = 16 * 1024 * 1024});
  final FlTransport _transport;
  // 不同宿主进程的文档代号可能相同。页和选区还需匹配会话身份。
  final Object _owner = Object();
  Future<void> _tail = Future<void>.value();
  bool _closed = false;
  Future<T> _serial<T>(Future<T> Function() run) {
    if (_closed) return Future<T>.error(StateError('会话已关闭'));
    final Future<T> operation = _tail.then((_) => run());
    _tail = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return operation;
  }

  Future<Map<String, dynamic>> _send(Map<String, dynamic> request) async {
    final Map<String, dynamic> result = await _transport.send({
      'protocol': 1,
      'request': request,
    });
    if (result['protocol'] != 1) throw const FormatException('宿主协议不兼容');
    if (request['op'] == 'flow_select' &&
        (result['error'] == 'invalid_point' ||
            result['error'] == 'invalid_range'))
      throw FlInvalidSelection();
    if (result['error'] != null) throw StateError('宿主未完成请求：${result['error']}');
    return result;
  }

  static Map<String, int> _version(FlVersion v) => {
    'document': v.document,
    'revision': v.revision,
  };
  static FlVersion _readVersion(Map<String, dynamic> data) =>
      (document: data['document'] as int, revision: data['revision'] as int);

  // 只保留同一份排版的位图。调用者有独立图像句柄，释放显示帧不会提前销毁缓存。
  final int retainedBytes;
  final Map<ui.Offset, ui.Image> _frames = {};
  int? _document;
  ({int document, String key, int units, String mode})? _chapter;
  int? _generation;
  int _bytes = 0;

  void _clear() {
    for (final ui.Image image in _frames.values) {
      image.dispose();
    }
    _frames.clear();
    _bytes = 0;
    _generation = null;
    _document = null;
  }

  void _remember(FlRaster page, int? generation) {
    if (generation == null ||
        generation != _generation ||
        page.version.document != _document)
      _clear();
    final ui.Image image = page.image;
    final int cost = image.width * image.height * 4;
    if (generation == null || cost > retainedBytes) return;
    _generation = generation;
    _document = page.version.document;
    void drop(ui.Offset key) {
      final ui.Image? old = _frames.remove(key);
      if (old != null) {
        _bytes -= old.width * old.height * 4;
        old.dispose();
      }
    }

    drop(page.offset);
    while (_frames.isNotEmpty &&
        (_bytes + cost > retainedBytes || _frames.length >= 8)) {
      drop(_frames.keys.first);
    }
    _frames[page.offset] = image.clone();
    _bytes += cost;
  }

  static Future<ui.Image> _decode(String encoded) async {
    final Uint8List bytes = base64Decode(encoded);
    final ui.Codec codec = await ui.instantiateImageCodec(bytes);
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  Future<ui.Image> _compose(
    Map<String, dynamic> data,
    List<ui.Offset> sources,
  ) async {
    final Object? patch = data['reuse'];
    if (patch == null) return _decode(data['png'] as String);
    if (patch case {
      'index': int index,
      'delta': [num dx, num dy],
      'strip': [num x, num y, num w, num h],
    }) {
      if (data['document'] != _document ||
          data['generation'] != _generation ||
          index < 0 ||
          index >= sources.length ||
          ![
            dx,
            dy,
            x,
            y,
            w,
            h,
          ].every((num v) => v.isFinite && v == v.round()) ||
          (dx != 0 && dy != 0)) {
        throw const FormatException('视口复用参数无效');
      }
      final ui.Offset source = sources[index];
      final ui.Image previous = _frames[source]!;
      final double dpr = (data['dpr'] as num).toDouble();
      final List<dynamic> scroll = data['scroll'] as List<dynamic>;
      if ((source.dx - (scroll[0] as num)) * dpr != dx ||
          (source.dy - (scroll[1] as num)) * dpr != dy) {
        throw const FormatException('滚动量与复用源不匹配');
      }
      if (dx == 0 && dy == 0) return previous.clone();
      final int width = previous.width, height = previous.height;
      if (dx.abs() >= width ||
          dy.abs() >= height ||
          x != (dx < 0 ? width + dx : 0) ||
          y != (dy < 0 ? height + dy : 0) ||
          w != (dx == 0 ? width : dx.abs()) ||
          h != (dy == 0 ? height : dy.abs())) {
        throw const FormatException('视口补片越界');
      }
      final ui.Image stripe = await _decode(data['png'] as String);
      try {
        if (stripe.width != w || stripe.height != h)
          throw const FormatException('补片尺寸不符');
        final ui.PictureRecorder recorder = ui.PictureRecorder();
        final ui.Canvas canvas = ui.Canvas(recorder);
        final ui.Paint copy = ui.Paint()
          ..blendMode = ui.BlendMode.src
          ..filterQuality = ui.FilterQuality.none;
        canvas.drawImage(
          previous,
          ui.Offset(dx.toDouble(), dy.toDouble()),
          copy,
        );
        canvas.drawImage(stripe, ui.Offset(x.toDouble(), y.toDouble()), copy);
        final ui.Picture picture = recorder.endRecording();
        try {
          return await picture.toImage(width, height);
        } finally {
          picture.dispose();
        }
      } finally {
        stripe.dispose();
      }
    }
    throw const FormatException('无法解析视口复用指令');
  }

  Future<FlRaster> _render(
    Map<String, dynamic> request, {
    void Function(FlRaster, Map<String, dynamic>)? validate,
  }) => _serial(() async {
    final List<ui.Offset> sources = [];
    if (request['op'] == 'scroll' &&
        request['version']['document'] == _document &&
        _generation != null) {
      sources.addAll(_frames.keys.toList().reversed);
      request['retained'] = {
        'generation': _generation,
        'offsets': [
          for (final ui.Offset p in sources) [p.dx, p.dy],
        ],
      };
    }
    final Map<String, dynamic> data = await _send(request);
    final ui.Image image = await _compose(data, sources);
    try {
      final FlRaster page = FlRaster.fromFrame(_readVersion(data), image, data);
      validate?.call(page, data);
      _remember(page, data['generation'] as int?);
      if (_chapter?.document != page.version.document) _chapter = null;
      if (request['op'] == 'load_chapter') {
        _chapter = (
          document: page.version.document,
          key: request['chapter'] as String,
          units: request['units'] as int,
          mode: request['view']['writing_mode'] as String,
        );
      } else if (request['op'] == 'reflow' && _chapter != null) {
        final c = _chapter!;
        _chapter = (
          document: c.document,
          key: c.key,
          units: c.units,
          mode: request['view']['writing_mode'] as String,
        );
      }
      return page;
    } catch (_) {
      image.dispose();
      rethrow;
    }
  });

  /// 位图由调用者持有。应用只应在成功换帧后释放旧图。
  Future<FlRaster> load(String html, FlSettings view) =>
      _render({'op': 'load', 'html': html, 'view': view.toJson()});

  /// 仅加载静态正文。单位总数与净化后的章节不符时拒绝替换当前帧。
  Future<FlRaster> loadChapter(
    String html,
    FlSettings view, {
    required String chapter,
    required int units,
    String? entry,
  }) => _render(
    {
      'op': 'load_chapter',
      'html': html,
      'view': view.toJson(),
      'chapter': chapter,
      'units': units,
      if (entry != null) 'entry': entry,
    },
    validate: (page, data) {
      if (page.version.revision != 0 ||
          page.timeline != null ||
          data['units'] != units ||
          data.containsKey('action') ||
          page.size != view.size ||
          page.dpr != view.dpr) {
        throw const FormatException('章节首帧无效');
      }
    },
  );

  /// 单击返回光标、学习单位和句子。链接与图片地址仅作数据。
  Future<FlPagePick> pickPage(FlNativePage page, ui.Offset point) {
    if (!(ui.Offset.zero & page.size).contains(point))
      throw ArgumentError('点击超出当前页');
    return _pagePick(page, (page: page.index, point: point), null);
  }

  /// 以两次命中为端点。允许正反向跨页，矩形始终只投影到 page。
  Future<FlPagePick> selectPages(
    FlNativePage page,
    FlPagePick origin,
    FlPagePick focus,
  ) {
    if (origin._owner != _owner ||
        focus._owner != _owner ||
        origin.version != page.version ||
        focus.version != page.version ||
        origin.selection == null ||
        focus.selection == null ||
        origin.selection!.ruby != focus.selection!.ruby)
      throw StateError('选区端点失效或不在同一文本层');
    return _pagePick(page, origin.origin, focus.origin);
  }

  /// 把原来的点选句子或跨页范围投影到另一页，不重新解释为拖选。
  Future<FlPagePick> projectPagePick(FlNativePage page, FlPagePick pick) {
    if (pick._owner != _owner || pick.version != page.version)
      throw StateError('分页选区已失效');
    return _pagePick(page, pick.origin, pick.focus);
  }

  Future<FlPagePick> _pagePick(
    FlNativePage page,
    FlPageLocation origin,
    FlPageLocation? focus,
  ) => _serial(() async {
    final c = _chapter;
    if (page._owner != _owner ||
        c == null ||
        c.document != page.version.document)
      throw StateError('当前章节已失效');
    Map<String, dynamic> encode(FlPageLocation p) => {
      'page': p.page,
      'x': p.point.dx,
      'y': p.point.dy,
    };
    final data = await _send({
      'op': 'page_pick',
      'version': _version(page.version),
      'page': page.index,
      'origin': encode(origin),
      if (focus != null) 'focus': encode(focus),
    });
    if (_readVersion(data) != page.version ||
        data['chapter'] != c.key ||
        data['page'] != page.index)
      throw StateError('分页选区与页面不符');
    return FlPagePick._read(page, origin, focus, data, c.key, c.units);
  });

  /// 原生页号从 0 开始。查询不滚动连续视图，不改变当前版本。
  Future<FlNativePage> pageAt(FlVersion version, int index) {
    if (index < 0) throw ArgumentError.value(index);
    return _nativePage(version, {'kind': 'page', 'index': index});
  }

  /// 已由宿主解析并解码一次的文档内片段，不接受整条 URL。
  Future<FlNativePage> pageForFragment(
    FlVersion version, {
    required String chapter,
    required String fragment,
  }) => _nativePage(version, {
    'kind': 'fragment',
    'chapter': chapter,
    'fragment': fragment,
  });

  Future<FlNativePage> pageForAnchor(
    FlVersion version,
    FlChapterAnchor anchor,
  ) => _nativePage(version, {'kind': 'anchor', 'anchor': anchor.toJson()});

  int get loadedStudyUnits => _chapter?.units ?? 0;

  Future<FlNativePage> pageForBookmark(
    FlVersion version, {
    required String chapter,
    required int charOffset,
    required int normCharOffset,
  }) => _nativePage(version, {
    'kind': 'bookmark',
    'chapter': chapter,
    'char_offset': charOffset,
    'norm': normCharOffset.clamp(0, 10000),
  });

  Future<FlNativePage> _nativePage(
    FlVersion version,
    Map<String, dynamic> target,
  ) => _serial(() async {
    final c = _chapter;
    if (c == null || c.document != version.document)
      throw StateError('分页需要当前静态章节');
    final data = await _send({
      'op': 'native_page',
      'version': _version(version),
      'target': target,
    });
    if (_readVersion(data) != version ||
        data['chapter'] != c.key ||
        data['total'] != c.units)
      throw StateError('分页版本或章节不一致');
    final image = await _decode(data['png'] as String);
    try {
      return FlNativePage._read(_owner, version, image, data, target);
    } catch (_) {
      image.dispose();
      rethrow;
    }
  });

  /// 从字素到字素选择。跨章拖动时 null 起点或终点分别表示本章开头或结尾。
  Future<FlTextSelection?> selectChapter(
    FlRaster page, {
    required ui.Offset? origin,
    required ui.Offset? focus,
  }) => _serial(() async {
    final chapter = _chapter;
    if (chapter == null || chapter.document != page.version.document)
      throw StateError('当前章节已失效');
    Map<String, dynamic> endpoint(ui.Offset? p, String boundary) {
      if (p == null) return {'kind': boundary};
      if (!page.size.contains(p)) throw ArgumentError('端点不在视口内');
      return {'kind': 'point', 'x': p.dx, 'y': p.dy};
    }

    final data = await _send({
      'op': 'flow_select',
      'version': _version(page.version),
      'origin': endpoint(origin, 'head'),
      'focus': endpoint(focus, 'tail'),
    });
    if (_readVersion(data) != page.version ||
        data['chapter'] != chapter.key ||
        !data.containsKey('selection'))
      throw StateError('选区版本或章节不匹配');
    if (data['selection'] == null) {
      if (origin != null || focus != null)
        throw const FormatException('缺失文字端点');
      return null;
    }
    final selection = FlTextSelection._read(data['selection'], page.size);
    if ((origin == null || focus == null) &&
        (selection.ruby || selection.backward))
      throw const FormatException('跨章正文选区无效');
    return selection;
  });

  Future<List<FlReadingNode>> readingNodes(
    FlRaster raster,
    ({double start, double end}) visible,
  ) => _serial(() async {
    final c = _chapter;
    if (c == null || c.document != raster.version.document)
      throw StateError('连续阅读版本失效');
    final data = await _send({
      'op': 'reading_nodes',
      'version': _version(raster.version),
      'visible': [visible.start, visible.end],
    });
    if (_readVersion(data) != raster.version || data['chapter'] != c.key)
      throw StateError('语义回复已过期');
    return _readingNodes(data, raster.size);
  });

  /// 获取地址后仍须按宿主策略决定是否激活，不能直接打开外部地址。
  Future<String> pageLink(FlNativePage page, String path) {
    if (page._owner != _owner ||
        !page.semantics.any((n) => n.role == 'link' && n.path == path))
      throw StateError('目标不是当前页链接');
    return _readingLink(page.version, path, page: page.index);
  }

  Future<String> sliceLink(
    FlRaster raster,
    String path,
    ({double start, double end}) visible,
  ) => _readingLink(raster.version, path, visible: visible);

  Future<String> _readingLink(
    FlVersion version,
    String path, {
    int? page,
    ({double start, double end})? visible,
  }) => _serial(() async {
    final c = _chapter;
    if (c == null || c.document != version.document)
      throw StateError('语义链接已过期');
    final data = await _send({
      'op': 'reading_link',
      'version': _version(version),
      'path': path,
      if (page != null) 'page': page,
      if (visible != null) 'visible': [visible.start, visible.end],
    });
    if (_readVersion(data) != version ||
        data['path'] != path ||
        data['page'] != page ||
        data['chapter'] != c.key ||
        data['href'] is! String)
      throw StateError('语义链接无法解析');
    return data['href'] as String;
  });

  /// 章内逻辑块轴长度。短章可能小于视口。
  Future<double> chapterExtent(FlRaster page) => _serial(() async {
    final c = _chapter;
    if (c == null || c.document != page.version.document)
      throw StateError('当前帧不属于静态章节');
    final data = await _send({
      'op': 'chapter_extent',
      'version': _version(page.version),
    });
    final n = data['extent'];
    if (_readVersion(data) != page.version ||
        data['chapter'] != c.key ||
        n is! num ||
        !n.isFinite ||
        n <= 0)
      throw const FormatException('章节长度无效');
    return n.toDouble();
  });

  /// 精确位置、持久化进度和可见区间终点来自同一帧，彼此不能替代。
  /// visible 是当前位图沿阅读方向实际显示的半开区间。
  Future<FlReadingWindow> readingWindow(
    FlRaster page, {
    ({double start, double end})? visible,
  }) => _serial(() async {
    final chapter = _chapter;
    if (chapter == null || chapter.document != page.version.document)
      throw StateError('当前帧不属于静态章节');
    final data = await _send({
      'op': 'reading_window',
      'version': _version(page.version),
      if (visible != null) 'visible': [visible.start, visible.end],
    });
    if (_readVersion(data) != page.version || data['chapter'] != chapter.key)
      throw StateError('过期的阅读区间');
    if (data
        case {
          'total': int total,
          'read': int read,
          'end': int end,
          'at_end': bool atEnd,
          'point': final raw,
        }
        when total == chapter.units &&
            read >= 0 &&
            read <= total &&
            end >= 0 &&
            end <= total &&
            (!atEnd || (read == total && end == total))) {
      FlChapterPoint? point;
      if (raw != null) {
        if (raw case {'unit': int unit} when unit >= 0 && unit < total) {
          point = FlChapterPoint._read(chapter.key, unit, raw);
          if (!point.rect.overlaps(ui.Offset.zero & page.size))
            throw const FormatException('阅读位置超出视口');
        } else {
          throw const FormatException('阅读位置超出章节');
        }
      }
      return FlReadingWindow._(read, total, end, atEnd, point);
    }
    throw const FormatException('阅读区间无效');
  });

  /// 连续阅读退出时取正文顺序上第一个首字素中心可见的单位。
  /// 无正文时返回 null，调用方应保留上次可信记录。
  Future<FlChapterPoint?> firstVisibleUnit(FlRaster page) => _serial(() async {
    final current = _chapter;
    if (current == null || current.document != page.version.document) {
      throw StateError('当前帧不属于静态章节');
    }
    final data = await _send({
      'op': 'first_visible_unit',
      'version': _version(page.version),
    });
    if (_readVersion(data) != page.version ||
        data['chapter'] != current.key ||
        !data.containsKey('point'))
      throw const FormatException('退出定位回复无效');
    final raw = data['point'];
    if (raw == null) return null;
    if (raw case {'unit': int unit} when unit >= 0 && unit < current.units) {
      final point = FlChapterPoint._read(current.key, unit, raw);
      if ((ui.Offset.zero & page.size).contains(point.rect.center))
        return point;
    }
    throw const FormatException('退出定位越界');
  });

  Future<List<FlChapterPoint>> chapterPoints(
    FlVersion version,
    List<int> units,
  ) {
    final offsets = List<int>.of(units);
    if (offsets.isEmpty || offsets.length > 64 || offsets.any((n) => n < 0)) {
      throw ArgumentError('每批需提供 1 到 64 个非负学习单位序号');
    }
    return _serial(() async {
      final data = await _send({
        'op': 'chapter_points',
        'version': _version(version),
        'offsets': offsets,
      });
      if (_readVersion(data) != version) throw StateError('已过期的章节位置');
      final points = data['points'];
      final key = data['chapter'];
      if (key is! String || points is! List || points.length != offsets.length)
        throw const FormatException('章节位置回复不完整');
      return [
        for (var i = 0; i < points.length; i++)
          FlChapterPoint._read(key, offsets[i], points[i]),
      ];
    });
  }

  Future<({FlRaster page, FlChapterPoint point})> restoreAnchor(
    FlVersion version,
    FlChapterAnchor anchor,
  ) async {
    late final FlChapterPoint point;
    final page = await _render(
      {
        'op': 'restore_anchor',
        'version': _version(version),
        'anchor': anchor.toJson(),
      },
      validate: (page, data) {
        point = FlChapterPoint._read(
          anchor.chapter,
          anchor.unit,
          data['point'],
        );
        if (page.version.document != version.document ||
            (page.version.revision != version.revision &&
                page.version.revision != version.revision + 1) ||
            data['chapter'] != anchor.chapter ||
            point.anchor.codePoint != anchor.codePoint ||
            !point.rect.overlaps(ui.Offset.zero & page.size) ||
            page.timeline != null ||
            data.containsKey('action')) {
          throw const FormatException('恢复位置未落在当前章节视口');
        }
      },
    );
    return (page: page, point: point);
  }

  /// 旧书签不含首码点。调用方须先核对书籍和书脊，近似位置不能用于删除书签。
  Future<({FlRaster page, FlBookmarkLanding landing, FlChapterPoint? point})>
  restoreBookmark(
    FlRaster page, {
    required String chapter,
    required int charOffset,
    required int normCharOffset,
  }) async {
    final current = _chapter;
    if (current == null ||
        current.document != page.version.document ||
        current.key != chapter) {
      throw StateError('书签不属于当前章节');
    }
    final precise = charOffset >= 0;
    final progress = normCharOffset.clamp(0, 10000);
    final invalid = precise && charOffset > 0 && charOffset >= current.units;
    if (invalid || charOffset == 0 || (!precise && progress == 0)) {
      return (
        page: await scrollTo(page.version, ui.Offset.zero),
        landing: invalid
            ? FlBookmarkLanding.invalidStart
            : FlBookmarkLanding.start,
        point: null,
      );
    }
    if (!precise && progress >= 9900) {
      final edge = switch (current.mode) {
        'vertical-rl' => ui.Offset(page.limits.left, 0),
        'vertical-lr' => ui.Offset(page.limits.right, 0),
        _ => ui.Offset(0, page.limits.bottom),
      };
      return (
        page: await scrollTo(page.version, edge),
        landing: FlBookmarkLanding.end,
        point: null,
      );
    }
    if (!precise) {
      FlChapterPoint? point;
      final restored = await _render(
        {
          'op': 'restore_progress',
          'version': _version(page.version),
          'chapter': chapter,
          'norm': progress,
        },
        validate: (next, data) {
          final raw = data['point'];
          if (data['chapter'] != chapter ||
              !data.containsKey('point') ||
              next.version.document != page.version.document ||
              (next.version.revision != page.version.revision &&
                  next.version.revision != page.version.revision + 1) ||
              next.timeline != null ||
              data.containsKey('action')) {
            throw const FormatException('章节进度回复无效');
          }
          if (raw == null) {
            if (next.version != page.version || next.offset != page.offset) {
              throw const FormatException('无目标时不应移动视口');
            }
          } else if (raw case {
            'unit': int unit,
          } when unit >= 0 && unit < current.units) {
            point = FlChapterPoint._read(chapter, unit, raw);
          } else {
            throw const FormatException('旧进度目标越界');
          }
        },
      );
      return (
        page: restored,
        landing: point == null
            ? FlBookmarkLanding.unresolved
            : FlBookmarkLanding.approximate,
        point: point,
      );
    }
    final target = (await chapterPoints(page.version, [
      charOffset,
    ])).single.anchor;
    if (target.chapter != chapter) throw StateError('已切换章节');
    final restored = await restoreAnchor(page.version, target);
    return (
      page: restored.page,
      landing: FlBookmarkLanding.exact,
      point: restored.point,
    );
  }

  /// 脚本准备失败时用原文静态重排。脚本权限仍由宿主包决定。
  Future<({FlRaster page, FlDiagnostics diagnostics})> loadResilient(
    String html,
    FlSettings view, {
    bool scripts = false,
    String? frameDocument,
    List<String> scriptPreloads = const [],
  }) async {
    late final FlDiagnostics diagnostics;
    final page = await _render(
      {
        'op': 'load_resilient',
        'html': html,
        'view': view.toJson(),
        'scripts': scripts,
        if (frameDocument != null) 'frame_document': frameDocument,
        if (scriptPreloads.isNotEmpty)
          'script_preloads': List<String>.of(scriptPreloads),
      },
      validate: (page, data) {
        if (page.version.revision != 0 ||
            page.timeline != null ||
            data.containsKey('action')) {
          throw const FormatException('无效的容错首帧');
        }
        diagnostics = FlDiagnostics.fromJson(
          data['diagnostics'],
          scripts: scripts,
        );
      },
    );
    return (page: page, diagnostics: diagnostics);
  }

  /// 仅可用于显式允许交互脚本的包会话。
  Future<FlRaster> loadInteractive(
    String html,
    FlSettings view, {
    String? frameDocument,
    List<String> scriptPreloads = const [],
  }) => _render({
    'op': 'load_interactive',
    if (frameDocument != null) 'frame_document': frameDocument,
    'html': html,
    'view': view.toJson(),
    if (scriptPreloads.isNotEmpty)
      'script_preloads': List<String>.of(scriptPreloads),
  });

  /// 加载后在 0 毫秒绘制首帧，后续由宿主的单调时钟驱动。
  Future<FlRaster> loadRealtime(
    String html,
    FlSettings view, {
    List<String> scriptPreloads = const [],
  }) => _render(
    {
      'op': 'load_realtime',
      'html': html,
      'view': view.toJson(),
      if (scriptPreloads.isNotEmpty)
        'script_preloads': List<String>.of(scriptPreloads),
    },
    validate: (page, data) {
      if (page.version.revision != 0 ||
          page.timeline?.elapsed != Duration.zero ||
          data.containsKey('action')) {
        throw const FormatException('实时首帧无效');
      }
    },
  );

  /// 只推进当前文档。elapsed 从实时首帧开始累计，精确到毫秒。
  Future<FlRaster> tick(FlRaster current, Duration elapsed) {
    final clock = current.timeline;
    if (clock == null || elapsed.isNegative || elapsed < clock.elapsed) {
      throw ArgumentError('需要实时帧和单调时间');
    }
    final ms = elapsed.inMilliseconds;
    final version = current.version;
    final expected =
        version.revision + (ms == clock.elapsed.inMilliseconds ? 0 : 1);
    return _render(
      {'op': 'tick', 'version': _version(version), 'elapsed_ms': ms},
      validate: (page, data) {
        if (page.version.document != version.document ||
            page.version.revision != expected ||
            page.timeline?.elapsed.inMilliseconds != ms ||
            data.containsKey('action')) {
          throw const FormatException('实时帧版本或时间无效');
        }
      },
    );
  }

  /// 只传真实用户点击在当前帧里的 CSS 坐标。
  Future<({FlRaster page, FlAction? action})> activate(
    FlVersion version,
    ui.Offset point,
  ) async {
    FlAction? action;
    final page = await _render(
      {
        'op': 'activate',
        'version': _version(version),
        'x': point.dx,
        'y': point.dy,
      },
      validate: (page, data) {
        if (page.version.document != version.document ||
            page.version.revision != version.revision + 1) {
          throw const FormatException('动作回复已过期');
        }
        final raw = data['action'];
        if (raw == null) return;
        if (raw case {'kind': String kind, 'target': String target}) {
          if (target.isNotEmpty &&
              utf8.encode(target).length <= 4096 &&
              (kind == 'sound' || kind == 'entry' || kind == 'pycmd')) {
            action = (kind: FlActionKind.values.byName(kind), target: target);
            return;
          }
        }
        throw const FormatException('无效的宿主动作');
      },
    );
    return (page: page, action: action);
  }

  /// 在当前帧内的表单控件提交最终值。宿主负责输入法预编辑，不将预编辑文本发给页面。
  Future<FlRaster> setValue(FlVersion v, ui.Offset point, String value) =>
      _render(
        {
          'op': 'set_value',
          'version': _version(v),
          'x': point.dx,
          'y': point.dy,
          'value': value,
        },
        validate: (page, data) {
          if (page.version.document != v.document ||
              page.version.revision != v.revision + 1 ||
              data.containsKey('action')) {
            throw const FormatException('控件回复版本或动作无效');
          }
        },
      );

  /// 脚本响应视口变化后一次发布结果。相同设置可保留原修订号。
  Future<FlRaster> reflow(FlVersion v, FlSettings view) => _render(
    {'op': 'reflow', 'version': _version(v), 'view': view.toJson()},
    validate: (page, data) {
      if (page.version.document != v.document ||
          (page.version.revision != v.revision &&
              page.version.revision != v.revision + 1) ||
          page.size != view.size ||
          page.dpr != view.dpr ||
          data.containsKey('action')) {
        throw const FormatException('重排回复的版本、视口或动作无效');
      }
    },
  );

  Future<FlRaster> scrollTo(FlVersion v, ui.Offset offset) => _render({
    'op': 'scroll',
    'version': _version(v),
    'x': offset.dx,
    'y': offset.dy,
  });

  Future<FlMark> _mark(FlVersion version, Map<String, dynamic> request) =>
      _serial(() async {
        final Map<String, dynamic> data = await _send({
          ...request,
          'version': _version(version),
        });
        if (_readVersion(data) != version) throw StateError('已过期的宿主回复');
        return FlMark(
          FlOverlay.fromCommands(version, data['overlay'] as List<dynamic>),
          data['matches'] as int,
          data['caret']?['offset'] as int?,
          data['field'] as String?,
          data['anchor'] == null
              ? null
              : FlChapterAnchor.fromJson(data['anchor']),
        );
      });

  Future<FlMark> hit(FlVersion v, ui.Offset point) =>
      _mark(v, {'op': 'hit', 'x': point.dx, 'y': point.dy});
  Future<FlMark> search(FlVersion v, String query) =>
      _mark(v, {'op': 'search', 'query': query});
  Future<FlMark> highlight(FlVersion v, int start, int end, List<int> rgba) =>
      _mark(v, {
        'op': 'highlight',
        'start': start,
        'end': end,
        'color': List<int>.of(rgba),
      });

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _tail;
    try {
      await _send({'op': 'close'});
    } finally {
      _clear();
      await _transport.close();
    }
  }
}

typedef FlPageLocation = ({int page, ui.Offset point});
typedef FlDomPosition = ({String path, int nodeIndex, int offset});

typedef FlPageSelection = FlTextSelection;

/// 范围按本次排版的 UTF-16 正文或注音偏移计数，可能因不可选内容而分段。
final class FlTextSelection {
  const FlTextSelection._(
    this.text,
    this.ruby,
    this.backward,
    this.ranges,
    this.rects,
    this._path,
  );
  final String text;
  final bool ruby, backward;
  final List<({int start, int end})> ranges;
  final List<ui.Rect> rects;
  final ui.Path? _path;

  /// rects 只适合定位，实际着色需要使用经过变换和祖先裁剪的路径。
  ui.Path get path {
    if (_path != null) return ui.Path.from(_path);
    final p = ui.Path();
    for (final rect in rects) {
      p.addRect(rect);
    }
    return p;
  }

  static FlTextSelection _read(Object? value, ui.Size size) {
    const error = FormatException('选区回复无效');
    if (value case {
      'text': String text,
      'ruby': bool ruby,
      'backward': bool backward,
      'ranges': List parts,
      'rects': List boxes,
    }) {
      if (parts.isEmpty ||
          parts.length > 4096 ||
          boxes.length > 8192 ||
          utf8.encode(text).length > 65536)
        throw error;
      final ranges = <({int start, int end})>[];
      int length = 0;
      for (final part in parts) {
        if (part case [int start, int end]
            when start >= 0 &&
                start < end &&
                (ranges.isEmpty || start >= ranges.last.end)) {
          ranges.add((start: start, end: end));
          length += end - start;
        } else {
          throw error;
        }
      }
      if (length != text.length) throw error;
      final rects = <ui.Rect>[];
      for (final box in boxes) {
        if (box case {'x': num x, 'y': num y, 'width': num w, 'height': num h}
            when x >= 0 &&
                y >= 0 &&
                w > 0 &&
                h > 0 &&
                x + w <= size.width &&
                y + h <= size.height) {
          rects.add(
            ui.Rect.fromLTWH(
              x.toDouble(),
              y.toDouble(),
              w.toDouble(),
              h.toDouble(),
            ),
          );
        } else {
          throw error;
        }
      }
      ui.Path? path;
      if (value.containsKey('overlay')) {
        final overlay = value['overlay'];
        if (overlay is! List) throw error;
        path = ui.Path.combine(
          ui.PathOperation.intersect,
          FlOverlay.selectionPath(overlay),
          ui.Path()..addRect(ui.Offset.zero & size),
        );
      }
      return FlTextSelection._(
        text,
        ruby,
        backward,
        List.unmodifiable(ranges),
        List.unmodifiable(rects),
        path,
      );
    }
    throw error;
  }
}

final class FlPagePick {
  const FlPagePick._(
    this._owner,
    this.version,
    this.page,
    this.origin,
    this.focus,
    this.path,
    this.href,
    this.image,
    this.position,
    this.caret,
    this.anchor,
    this.selection,
  );
  final Object _owner;
  bool matches(FlNativePage p) =>
      _owner == p._owner && version == p.version && page == p.index;
  final FlVersion version;
  final int page;
  final FlPageLocation origin;
  final FlPageLocation? focus;
  final String? path, href, image;
  final FlDomPosition? position, caret;
  final FlChapterAnchor? anchor;
  final FlPageSelection? selection;

  static FlPagePick _read(
    FlNativePage page,
    FlPageLocation origin,
    FlPageLocation? focus,
    Map<String, dynamic> data,
    String chapter,
    int units,
  ) {
    const error = FormatException('分页命中回复无效');
    FlDomPosition? dom(dynamic p) {
      if (p == null) return null;
      if (p case {
        'path': String path,
        'node_index': int node,
        'offset': int offset,
      } when node >= 0 && offset >= 0) {
        return (path: path, nodeIndex: node, offset: offset);
      }
      throw error;
    }

    final pos = dom(data['position']), caret = dom(data['caret']);
    if ((pos == null) != (caret == null) ||
        pos?.path != caret?.path ||
        pos?.nodeIndex != caret?.nodeIndex)
      throw error;
    final anchor = data['anchor'] == null
        ? null
        : FlChapterAnchor.fromJson(data['anchor']);
    if (anchor != null && (anchor.chapter != chapter || anchor.unit >= units))
      throw error;
    if (!data.containsKey('selection')) throw error;
    final selection = data['selection'] == null
        ? null
        : FlTextSelection._read(data['selection'], page.size);
    if (selection == null) {
      if (focus != null || anchor != null) throw error;
    } else if (pos == null ||
        (selection.ruby && anchor != null) ||
        (selection.backward && focus == null)) {
      throw error;
    }
    return FlPagePick._(
      page._owner,
      page.version,
      page.index,
      origin,
      focus,
      data['path'] as String?,
      data['href'] as String?,
      data['image'] as String?,
      pos,
      caret,
      anchor,
      selection,
    );
  }
}

/// 静态分页的页内坐标。切回连续阅读时只携带 anchor。
typedef FlPagePoint = ({
  FlChapterAnchor anchor,
  String path,
  int nodeIndex,
  int offset,
  ui.Rect rect,
});

List<FlReadingNode> _readingNodes(Map<String, dynamic> data, ui.Size size) {
  final raw = data['semantics'];
  if (raw is! List) throw const FormatException('缺少可见阅读节点');
  final result = List<FlReadingNode>.unmodifiable(
    raw.map(FlReadingNode.fromJson),
  );
  if (result.any(
    (n) =>
        n.bounds.left < 0 ||
        n.bounds.top < 0 ||
        n.bounds.right > size.width ||
        n.bounds.bottom > size.height,
  )) {
    throw const FormatException('朗读范围越出页面');
  }
  return result;
}

/// 原生单页。image 由调用方释放。无正文的页面仍占用页号。
final class FlNativePage {
  const FlNativePage._(
    this._owner,
    this.version,
    this.image,
    this.size,
    this.dpr,
    this.area,
    this.index,
    this.pages,
    this.left,
    this.reverse,
    this.count,
    this.unplaced,
    this.ordered,
    this.first,
    this.last,
    this.selected,
    this.landing,
    this.semantics,
  );
  final List<FlReadingNode> semantics;
  final Object _owner;
  final FlVersion version;
  final ui.Image image;
  final ui.Size size;
  final double dpr;
  final ui.Rect area;
  final int index, pages, count, unplaced;
  final bool left, reverse, ordered;
  final FlPagePoint? first, last, selected;
  final FlBookmarkLanding? landing;

  static FlNativePage _read(
    Object owner,
    FlVersion version,
    ui.Image image,
    Map<String, dynamic> data,
    Map<String, dynamic> target,
  ) {
    const error = FormatException('分页回复无效');
    ui.Rect rect(dynamic raw) {
      if (raw case {'x': num x, 'y': num y, 'width': num w, 'height': num h}
          when w > 0 &&
              h > 0 &&
              [x, y, w, h, x + w, y + h].every((n) => n.isFinite)) {
        return ui.Rect.fromLTWH(
          x.toDouble(),
          y.toDouble(),
          w.toDouble(),
          h.toDouble(),
        );
      }
      throw error;
    }

    final size = ui.Size(
      (data['viewport'][0] as num).toDouble(),
      (data['viewport'][1] as num).toDouble(),
    );
    final dpr = (data['dpr'] as num).toDouble();
    final index = data['page'] as int,
        pages = data['pages'] as int,
        total = data['total'] as int,
        count = data['count'] as int,
        unplaced = data['unplaced'] as int;
    if (index < 0 ||
        index >= pages ||
        count < 0 ||
        unplaced < 0 ||
        count + unplaced > total ||
        !['left', 'right'].contains(data['side']) ||
        !size.isFinite ||
        size.isEmpty ||
        !dpr.isFinite ||
        dpr <= 0 ||
        (image.width - size.width * dpr).abs() >= 1 ||
        (image.height - size.height * dpr).abs() >= 1)
      throw error;
    FlPagePoint? point(String name) {
      if (!data.containsKey(name)) throw error;
      final value = data[name];
      if (value == null) return null;
      if (value case {
        'unit': int unit,
        'cp': int cp,
        'path': String path,
        'node_index': int node,
        'offset': int offset,
      } when unit >= 0 && unit < total && node >= 0 && offset >= 0) {
        final box = rect(value['rect']);
        if (!box.overlaps(ui.Offset.zero & size)) throw error;
        final anchor = FlChapterAnchor.fromJson({
          'chapter': data['chapter'],
          'unit': unit,
          'cp': cp,
        });
        return (
          anchor: anchor,
          path: path,
          nodeIndex: node,
          offset: offset,
          rect: box,
        );
      }
      throw error;
    }

    final first = point('first'),
        last = point('last'),
        selected = point('selected');
    final landing = switch (data['landing']) {
      'page' || 'fragment' => null,
      'exact' => FlBookmarkLanding.exact,
      'approximate' => FlBookmarkLanding.approximate,
      'start' => FlBookmarkLanding.start,
      'end' => FlBookmarkLanding.end,
      'invalid_start' => FlBookmarkLanding.invalidStart,
      _ => throw error,
    };
    if ((first == null) != (count == 0) ||
        (last == null) != (count == 0) ||
        (first != null &&
            last != null &&
            first.anchor.unit > last.anchor.unit) ||
        ((landing == FlBookmarkLanding.exact ||
                landing == FlBookmarkLanding.approximate) !=
            (selected != null)) ||
        (selected != null &&
            (first == null ||
                last == null ||
                selected.anchor.unit < first.anchor.unit ||
                selected.anchor.unit > last.anchor.unit)))
      throw error;
    switch (target['kind']) {
      case 'page':
        if (data['landing'] != 'page' || index != target['index']) throw error;
      case 'fragment':
        if (data['landing'] != 'fragment' ||
            target['chapter'] != data['chapter'])
          throw error;
      case 'anchor':
        final a = target['anchor'];
        if (landing != FlBookmarkLanding.exact ||
            selected?.anchor.chapter != a['chapter'] ||
            selected?.anchor.unit != a['unit'] ||
            selected?.anchor.codePoint != a['cp'])
          throw error;
      case 'bookmark':
        final offset = target['char_offset'] as int;
        final norm = target['norm'] as int;
        final expected = offset > 0
            ? (offset >= total
                  ? FlBookmarkLanding.invalidStart
                  : FlBookmarkLanding.exact)
            : (offset == 0 || norm == 0)
            ? FlBookmarkLanding.start
            : norm >= 9900
            ? FlBookmarkLanding.end
            : FlBookmarkLanding.approximate;
        if (landing != expected ||
            target['chapter'] != data['chapter'] ||
            (landing == FlBookmarkLanding.exact &&
                selected?.anchor.unit != offset) ||
            (landing == FlBookmarkLanding.end && index != pages - 1) ||
            ((landing == FlBookmarkLanding.start ||
                    landing == FlBookmarkLanding.invalidStart) &&
                index != 0))
          throw error;
    }
    return FlNativePage._(
      owner,
      version,
      image,
      size,
      dpr,
      rect(data['area']),
      index,
      pages,
      data['side'] == 'left',
      data['reverse'] as bool,
      count,
      unplaced,
      data['ordered'] as bool,
      first,
      last,
      selected,
      landing,
      _readingNodes(data, size),
    );
  }
}

final class FlReadingWindow {
  const FlReadingWindow._(
    this.read,
    this.total,
    this.end,
    this.atEnd,
    this.point,
  );
  final int read, total, end;
  final bool atEnd;
  final FlChapterPoint? point;
  double? get progress => total > 0
      ? read / total
      : atEnd
      ? 1.0
      : null;
  ({int start, int end})? get range {
    final start = point?.anchor.unit;
    return start == null || start >= end ? null : (start: start, end: end);
  }
}

enum FlBookmarkLanding {
  exact,
  approximate,
  start,
  end,
  invalidStart,
  unresolved,
}

/// 章节必须由宿主按书籍、书脊序号与内容版本分配稳定键。unit 是学习单位序号。
final class FlChapterAnchor {
  const FlChapterAnchor(this.chapter, this.unit, this.codePoint);
  final String chapter;
  final int unit, codePoint;
  Map<String, dynamic> toJson() => {
    'chapter': chapter,
    'unit': unit,
    'cp': codePoint,
  };

  factory FlChapterAnchor.fromJson(Object? data) {
    if (data case {'chapter': String key, 'unit': int unit, 'cp': int cp}) {
      if (key.trim().isNotEmpty &&
          utf8.encode(key).length <= 256 &&
          unit >= 0 &&
          cp >= 0 &&
          cp <= 0x10ffff &&
          (cp < 0xd800 || cp > 0xdfff)) {
        return FlChapterAnchor(key, unit, cp);
      }
    }
    throw const FormatException('章节定位数据无效');
  }
}

/// DOM 与正文偏移均为 UTF-16。正文范围只标记该学习单位的首个字素。
final class FlChapterPoint {
  const FlChapterPoint._(
    this.anchor,
    this.path,
    this.nodeIndex,
    this.offset,
    this.start,
    this.end,
    this.rect,
  );
  final FlChapterAnchor anchor;
  final String path;
  final int nodeIndex, offset, start, end;
  final ui.Rect rect;
  static FlChapterPoint _read(String key, int unit, Object? data) {
    if (data case {
      'unit': int index,
      'cp': int cp,
      'path': String path,
      'node_index': int node,
      'offset': int offset,
      'start': int start,
      'end': int end,
      'rect': {'x': num x, 'y': num y, 'width': num w, 'height': num h},
    }) {
      if (index == unit &&
          node >= 0 &&
          offset >= 0 &&
          start >= 0 &&
          end > start &&
          w > 0 &&
          h > 0 &&
          [x, y, w, h, x + w, y + h].every((n) => n.isFinite)) {
        final anchor = FlChapterAnchor.fromJson({
          'chapter': key,
          'unit': index,
          'cp': cp,
        });
        return FlChapterPoint._(
          anchor,
          path,
          node,
          offset,
          start,
          end,
          ui.Rect.fromLTWH(
            x.toDouble(),
            y.toDouble(),
            w.toDouble(),
            h.toDouble(),
          ),
        );
      }
    }
    throw const FormatException('章节字素位置无效');
  }
}

class FlMark {
  const FlMark(
    this.overlay,
    this.matches,
    this.offset, [
    this.field,
    this.anchor,
  ]);
  final FlChapterAnchor? anchor;
  final String? field;
  final FlOverlay overlay;
  final int matches;
  final int? offset;
}

/// 只发送精度和悬停能力。第一个为主指针，其他设备参与 any-pointer 和 any-hover。
enum FlPointer {
  fine('fine'),
  fineHover('fine_hover'),
  coarse('coarse'),
  coarseHover('coarse_hover');

  const FlPointer(this.wire);
  final String wire;
}

const Object _unset = Object();

/// 宿主视图与多语种排版增强参数。
///
/// 排版增强开关经低优先级零特指度宿主矩阵级联层注入，页面作者显式编写的 CSS 始终优先覆盖；
/// [punctuationStyle] 支持 `'normal'`、`'kaiming'` 或 `'fullwidth'`。
class FlSettings {
  const FlSettings({
    this.size = const ui.Size(360, 640),
    this.dpr = 1,
    this.fontSize = 16,
    this.mode = 'horizontal-tb',
    this.theme = 'light',
    this.pointers = const [],
    this.defaultLang,
    this.kihonHanmen = false,
    this.hangingPunctuation = false,
    this.harmonizeFonts = false,
    this.punctuationStyle,
  });
  final List<FlPointer> pointers;
  final ui.Size size;
  final double dpr, fontSize;
  final String mode, theme;

  /// 可选 BCP 47 文档级默认语种回退（如 `'ja'`、`'zh-Hans'`）。
  final String? defaultLang;

  /// 是否启用东亚基本版面网格（`line-grid: create kihon-hanmen; line-snap: baseline`）。
  final bool kihonHanmen;

  /// 是否启用段落首尾句读悬挂（`hanging-punctuation: first allow-end`）。
  final bool hangingPunctuation;

  /// 是否启用跨字体视觉字号协调（`-fl-font-harmonize: auto`）。
  final bool harmonizeFonts;

  /// 可选东亚标点宽度制度：`'normal'`、`'kaiming'` 或 `'fullwidth'`。
  final String? punctuationStyle;

  /// 返回按指定字段覆写后的新配置实例。
  ///
  /// 可空字段 [defaultLang] 与 [punctuationStyle] 省略时保留原值，显式传入 `null` 时清空为 `null`。
  FlSettings copyWith({
    ui.Size? size,
    double? dpr,
    double? fontSize,
    String? mode,
    String? theme,
    List<FlPointer>? pointers,
    Object? defaultLang = _unset,
    bool? kihonHanmen,
    bool? hangingPunctuation,
    bool? harmonizeFonts,
    Object? punctuationStyle = _unset,
  }) => FlSettings(
    size: size ?? this.size,
    dpr: dpr ?? this.dpr,
    fontSize: fontSize ?? this.fontSize,
    mode: mode ?? this.mode,
    theme: theme ?? this.theme,
    pointers: pointers ?? this.pointers,
    defaultLang: identical(defaultLang, _unset)
        ? this.defaultLang
        : defaultLang as String?,
    kihonHanmen: kihonHanmen ?? this.kihonHanmen,
    hangingPunctuation: hangingPunctuation ?? this.hangingPunctuation,
    harmonizeFonts: harmonizeFonts ?? this.harmonizeFonts,
    punctuationStyle: identical(punctuationStyle, _unset)
        ? this.punctuationStyle
        : punctuationStyle as String?,
  );

  static bool _pointersEqual(List<FlPointer> a, List<FlPointer> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FlSettings &&
          runtimeType == other.runtimeType &&
          size == other.size &&
          dpr == other.dpr &&
          fontSize == other.fontSize &&
          mode == other.mode &&
          theme == other.theme &&
          _pointersEqual(pointers, other.pointers) &&
          defaultLang == other.defaultLang &&
          kihonHanmen == other.kihonHanmen &&
          hangingPunctuation == other.hangingPunctuation &&
          harmonizeFonts == other.harmonizeFonts &&
          punctuationStyle == other.punctuationStyle;

  @override
  int get hashCode => Object.hash(
    size,
    dpr,
    fontSize,
    mode,
    theme,
    Object.hashAll(pointers),
    defaultLang,
    kihonHanmen,
    hangingPunctuation,
    harmonizeFonts,
    punctuationStyle,
  );

  Map<String, dynamic> toJson() => {
    'width': size.width,
    'height': size.height,
    'dpr': dpr,
    'font_size': fontSize,
    'writing_mode': mode,
    'theme': theme,
    if (pointers.isNotEmpty) 'pointers': [for (final p in pointers) p.wire],
    if (defaultLang != null) 'default_lang': defaultLang,
    if (kihonHanmen) 'kihon_hanmen': true,
    if (hangingPunctuation) 'hanging_punctuation': true,
    if (harmonizeFonts) 'harmonize_fonts': true,
    if (punctuationStyle != null) 'punctuation_style': punctuationStyle,
  };
}

/// 宿主保存的章内位置。有效字符优先；章节重排或缩短时按比例回落。
final class FlSavedPosition {
  const FlSavedPosition(this.charOffset, this.progress);
  final int charOffset;
  final double progress;
  int get normalized =>
      progress.isFinite ? (progress.clamp(0, 1) * 10000).round() : 0;
  bool get atStart => charOffset == 0 || (charOffset < 0 && normalized == 0);
  int unitIn(int total) {
    if (total <= 0) return 0;
    if (charOffset >= 0 && charOffset < total) return charOffset;
    return (normalized * total ~/ 10000).clamp(0, total - 1);
  }
}
