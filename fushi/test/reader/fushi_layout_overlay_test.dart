import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_layout/fushi_layout.dart';
import 'package:fushi_layout/session.dart';

// 80×24 视口向下滚一行后命中 B。内层 overflow:hidden 的裁剪随正文上移。
const _glyph = {'x': 0, 'y': 4, 'width': 16, 'height': 16};
const _flat = {
  'op': 'box',
  'rect': _glyph,
  'color': [241, 177, 37, 255],
};
const _radii = [
  [0, 0],
  [0, 0],
  [0, 0],
  [0, 0],
];
const _commands = [
  {
    'op': 'push',
    'opacity': 92 / 255,
    'clip': {
      'rect': {'x': 0, 'y': 0, 'width': 80, 'height': 24},
      'radii': _radii,
    },
  },
  {
    'op': 'push',
    'opacity': 1,
    'clip': {
      'rect': {'x': 0, 'y': -24, 'width': 80, 'height': 72},
      'radii': _radii,
    },
  },
  _flat,
  {'op': 'pop'},
  {'op': 'pop'},
];

class _Replies implements FlTransport {
  _Replies(this.png);
  final String png;
  List<dynamic>? selection;
  int revision = 0;

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> message) async {
    final request = message['request'] as Map<String, dynamic>;
    final common = <String, dynamic>{
      'protocol': 1,
      'document': 1,
      'revision': revision,
    };
    switch (request['op']) {
      case 'load_chapter':
        return {
          ...common,
          'schema': 'fl-display/2',
          'units': 3,
          'viewport': [80, 24],
          'dpr': 1,
          'png': png,
        };
      case 'flow_select':
        return {
          ...common,
          'chapter': 'chapter',
          'selection': {
            'text': 'B',
            'ruby': false,
            'backward': false,
            'ranges': [
              [2, 3],
            ],
            'rects': [_glyph],
            if (selection != null) 'overlay': selection,
          },
        };
      case 'hit':
      case 'highlight':
      case 'search':
        return {
          ...common,
          'matches': 1,
          'caret': {'offset': 2},
          'overlay': _commands,
        };
      case 'close':
        return {...common, 'closed': true};
      default:
        throw StateError('测试不应发出未预期的请求');
    }
  }

  @override
  Future<void> close() async {}
}

Future<String> _blankFrame() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xfffefefe), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = await picture.toImage(80, 24);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return base64Encode(data!.buffer.asUint8List());
  } finally {
    image.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('真实高亮组件只在裁剪内着色，同层交叠不重复加深', (tester) async {
    final session = FlSession(_Replies((await tester.runAsync(_blankFrame))!));
    addTearDown(session.close);
    final page = (await tester.runAsync(
      () => session.loadChapter(
        'A<br>B<br>C',
        const FlSettings(size: ui.Size(80, 24)),
        chapter: 'chapter',
        units: 3,
      ),
    ))!;
    final overlay = FlOverlay.fromCommands(page.version, [
      _commands.first,
      {
        'op': 'push',
        'opacity': 1,
        'clip': {
          'rect': {'x': 4, 'y': 6, 'width': 15, 'height': 8},
          'radii': _radii,
        },
      },
      _flat,
      {
        'op': 'push_transform',
        'matrix': [1, 0, 8, 0, 1, 0, 0, 0, 1],
      },
      _flat,
      {'op': 'pop'},
      {'op': 'pop'},
      {'op': 'pop'},
    ]);
    const key = ValueKey<String>('paint');
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RepaintBoundary(
            key: key,
            child: FlRasterSurface(raster: page, overlay: overlay),
          ),
        ),
      ),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        int pixel(int x, int y) => data.getUint32((y * image.width + x) * 4);
        final background = pixel(0, 0);
        expect(pixel(3, 9), background);
        expect(pixel(20, 9), background);
        expect(pixel(7, 15), background);
        expect(pixel(6, 9), isNot(background));
        expect(pixel(12, 9), pixel(6, 9));
        expect(pixel(18, 9), pixel(6, 9));
      } finally {
        image.dispose();
      }
    });
    await tester.pumpWidget(const SizedBox.shrink());
    page.image.dispose();
  });
  test('真实嵌套裁剪报文能用于点词、搜索和高亮，旧版本回复仍会被拒绝', () async {
    final replies = _Replies('')..revision = 1;
    final session = FlSession(replies);
    addTearDown(session.close);
    const version = (document: 1, revision: 1);
    for (final mark in [
      await session.hit(version, const Offset(8, 12)),
      await session.search(version, 'B'),
      await session.highlight(version, 2, 3, [241, 177, 37, 92]),
    ]) {
      expect(mark.matches, 1);
      expect(mark.offset, 2);
      expect(mark.overlay.version, version);
    }
    final path = FlOverlay.selectionPath(_commands);
    expect(path.getBounds(), const ui.Rect.fromLTWH(0, 4, 16, 16));
    replies.revision = 2;
    await expectLater(
      session.hit(version, const Offset(8, 12)),
      throwsStateError,
    );
  });
  test('旧帧从矩形取色，新帧只用实际可见路径，损坏的路径不能退回外接框', () async {
    final replies = _Replies(await _blankFrame());
    final session = FlSession(replies);
    addTearDown(session.close);
    final page = await session.loadChapter(
      'A<br>B<br>C',
      const FlSettings(size: ui.Size(80, 24)),
      chapter: 'chapter',
      units: 3,
    );
    addTearDown(page.image.dispose);
    Future<FlTextSelection> select() async =>
        (await session.selectChapter(page, origin: null, focus: null))!;
    final legacy = await select();
    expect(legacy.path.getBounds(), legacy.rects.single);
    replies.selection = [
      _commands.first,
      {
        'op': 'push',
        'opacity': 1,
        'clip': {
          'rect': {'x': 3, 'y': 9, 'width': 10, 'height': 14},
          'radii': _radii,
        },
      },
      ..._commands.skip(2),
    ];
    final clipped = await select();
    expect(clipped.rects, legacy.rects);
    expect(clipped.path.getBounds(), const ui.Rect.fromLTRB(3, 9, 13, 20));
    clipped.path.reset();
    expect(clipped.path.contains(const Offset(6, 12)), isTrue);
    replies.selection = [];
    expect((await select()).path.getBounds().isEmpty, isTrue);
    replies.selection = _commands.sublist(1);
    await expectLater(select(), throwsFormatException);
  });
  const outer = {'op': 'push', 'opacity': 0.5};
  const box = {
    'op': 'box',
    'rect': {'x': 0, 'y': 0, 'width': 40, 'height': 40},
    'color': [255, 90, 40, 255],
  };
  const pop = {'op': 'pop'};
  Map<String, dynamic> transform(List<num> matrix) => {
    'op': 'push_transform',
    'matrix': matrix,
  };
  Map<String, dynamic> clip(String rule, List<dynamic> verbs) => {
    'op': 'push_path',
    'fill_rule': rule,
    'path': verbs,
  };
  List<dynamic> square(int a, int b) => [
    {
      'verb': 'move',
      'to': [a, a],
    },
    {
      'verb': 'line',
      'to': [b, a],
    },
    {
      'verb': 'line',
      'to': [b, b],
    },
    {
      'verb': 'line',
      'to': [a, b],
    },
    {'verb': 'close'},
  ];
  test('镜像与普通高亮重叠后保持并集', () {
    final path = FlOverlay.selectionPath([
      outer,
      transform([-1, 0, 60, 0, 1, 0, 0, 0, 1]),
      box,
      pop,
      box,
      pop,
    ]);
    for (final x in [5.0, 30.0, 55.0]) {
      expect(path.contains(Offset(x, 20)), isTrue);
    }
    expect(path.contains(const Offset(65, 20)), isFalse);
  });
  test('偶奇与非零绕数、二次和三次曲线裁剪', () {
    for (final rule in ['evenodd', 'nonzero']) {
      final p = FlOverlay.selectionPath([
        outer,
        clip(rule, [...square(0, 40), ...square(10, 30)]),
        box,
        pop,
        pop,
      ]);
      expect(p.contains(const Offset(20, 20)), rule == 'nonzero');
      expect(p.contains(const Offset(5, 5)), isTrue);
    }
    final q = FlOverlay.selectionPath([
      outer,
      clip('nonzero', [
        {
          'verb': 'move',
          'to': [0, 20],
        },
        {
          'verb': 'quad',
          'ctrl': [20, -20],
          'to': [40, 20],
        },
        {
          'verb': 'cubic',
          'ctrl': [
            [40, 46],
            [0, 46],
          ],
          'to': [0, 20],
        },
        {'verb': 'close'},
      ]),
      box,
      pop,
      pop,
    ]);
    expect(q.contains(const Offset(2, 2)), isFalse);
    expect(q.contains(const Offset(20, 15)), isTrue);
    expect(q.contains(const Offset(3, 37)), isFalse);
    expect(q.contains(const Offset(20, 35)), isTrue);
  });
  test('保留透视分母并限制输出坐标', () {
    final p = FlOverlay.selectionPath([
      outer,
      transform([1, 0, 0, 0, 1, 0, 0.025, 0, 1]),
      box,
      pop,
      pop,
    ]);
    expect(p.contains(const Offset(15, 15)), isTrue);
    expect(p.contains(const Offset(25, 15)), isFalse);
    expect(p.contains(const Offset(17, 30)), isFalse);
  });
  test('拒绝非法裁剪、退化矩阵、未知路径和不配对的栈操作', () {
    for (final op in [
      transform([1, 0, 0, 0, 0, 0, 0, 0, 1]),
      transform([1, 0, double.infinity, 0, 1, 0, 0, 0, 1]),
      transform([1, 0]),
      clip('invalid', square(0, 40)),
      clip('evenodd', [
        {
          'verb': 'line',
          'to': [10, 20],
        },
      ]),
      clip('nonzero', [
        {
          'verb': 'move',
          'to': [10, double.nan],
        },
      ]),
      {
        'op': 'push',
        'opacity': 1,
        'clip': {'radii': []},
      },
      {'op': 'push', 'opacity': 0.5},
      pop,
    ]) {
      expect(
        () => FlOverlay.selectionPath([outer, op, box, pop, pop]),
        throwsFormatException,
      );
    }
    expect(
      () => FlOverlay.selectionPath([outer, box, pop, outer, box, pop]),
      throwsFormatException,
    );
  });
}
