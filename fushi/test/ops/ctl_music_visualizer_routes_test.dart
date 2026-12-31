// 歌词动画素材包的操作（BUG-5123 第三批）：真目录，经进程内调用器调用。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_assets.dart';
import 'package:fushi/src/ops/ctl_music_visualizer_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';

const String _import = 'music.visualizer.import';
const String _list = 'music.visualizer.assets';

/// 路由数完张数、开始复制之前，别处先动了这个包。
class _RacingStore extends LyricVisualizerAssetStore {
  _RacingStore(super.root, {required this.beforeImport});

  final Future<void> Function() beforeImport;

  @override
  Future<List<File>> importFiles(
    String style,
    String pack,
    List<String> sources, {
    int maxFiles = 64,
  }) async {
    await beforeImport();
    return super.importFiles(style, pack, sources, maxFiles: maxFiles);
  }
}

void main() {
  late Directory tmp;
  late LyricVisualizerAssetStore store;
  late List<FushiOp> ops;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('viz_ops_');
    store = LyricVisualizerAssetStore(Directory(p.join(tmp.path, 'root')));
    ops = buildMusicVisualizerOpsFor(
      store: () async => store,
      gates: OpGates.fake(moduleOn: (_) => true, readonly: () => false),
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  FushiOp opOf(String id) => ops.singleWhere((FushiOp o) => o.id == id);

  Future<({Map<Object?, Object?> value, OpUndoRecord? undo})> run(
    String id,
    Map<String, Object?> args,
  ) async {
    final OpInvocation r = await OpInvoker(
      OpCatalog(ops),
    ).invoke(id, args, captureUndo: opOf(id).undo != null);
    return (value: r.result! as Map<Object?, Object?>, undo: r.undo);
  }

  Future<OpUndoStatus> revert(OpUndoRecord record) async =>
      (await opOf(_import).undo!.revert(record.storagePayload)).status;

  String src(String name, [List<int> bytes = const <int>[1, 2, 3]]) {
    final File f = File(p.join(tmp.path, name))..writeAsBytesSync(bytes);
    return f.path;
  }

  Future<List<String>> names(String pack) async => <String>[
    for (final File f in await store.list('monet', pack)) p.basename(f.path),
  ];

  Future<OpUndoRecord> importInto(String pack, List<String> paths) async =>
      (await run(_import, <String, Object?>{
        'style': 'monet',
        'pack': pack,
        'paths': paths,
      })).undo!;

  Matcher fails(int status) => throwsA(
    isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', status),
  );

  test('列出：收素材的样式与上限从样式声明派生；给了包列图片', () async {
    await importInto('mine', <String>[src('a.png')]);
    final List<Object?> styles =
        (await run(_list, <String, Object?>{})).value['styles']!
            as List<Object?>;
    expect(
      styles,
      contains(
        equals(<String, Object?>{
          'style': 'monet',
          'maxFiles': 16,
          'packs': <String>['mine'],
        }),
      ),
    );
    expect(
      styles.map((Object? s) => (s! as Map<Object?, Object?>)['style']),
      containsAll(<String>['cappella', 'monet', 'tempera']),
    );
    expect(
      (await run(_list, <String, Object?>{
        'style': 'monet',
        'pack': 'mine',
      })).value['images'],
      <Object?>[
        <String, Object?>{'name': '0000_a.png', 'bytes': 3},
      ],
    );
    await expectLater(
      run(_list, <String, Object?>{'pack': 'mine'}),
      fails(400),
    );
  });

  test('同名图片不覆盖；撤销只删这次的', () async {
    await importInto('mine', <String>[src('a.png')]);
    final OpUndoRecord undo = await importInto('mine', <String>[
      src('a.png', <int>[9]),
    ]);
    expect(await names('mine'), <String>['0000_a.png', '0001_a.png']);
    expect(
      File(
        p.join(store.packDir('monet', 'mine').path, '0000_a.png'),
      ).readAsBytesSync(),
      <int>[1, 2, 3],
    );
    expect(await revert(undo), OpUndoStatus.done);
    expect(await names('mine'), <String>['0000_a.png']);
  });

  test('两批同时导入同名图片：各得各的名字', () async {
    final String a = src('a.png');
    await Future.wait(<Future<void>>[
      importInto('mine', <String>[a, a]),
      importInto('mine', <String>[a, a]),
    ]);
    expect(await names('mine'), hasLength(4));
  });

  test('查过张数之后包被别处填满：一张都不留，409', () async {
    // 声明上限 16：路由数的时候还空着，复制的时候只剩一格。
    final _RacingStore racing = _RacingStore(
      Directory(p.join(tmp.path, 'root')),
      beforeImport: () async {
        await store.importFiles('monet', 'mine', <String>[
          for (int i = 0; i < 15; i++) src('ui$i.png'),
        ]);
      },
    );
    ops = buildMusicVisualizerOpsFor(
      store: () async => racing,
      gates: OpGates.fake(moduleOn: (_) => true, readonly: () => false),
    );
    await expectLater(
      importInto('mine', <String>[src('a.png'), src('b.png')]),
      fails(409),
    );
    expect(await names('mine'), hasLength(15));
    expect(
      (await names('mine')).where((String n) => n.contains('_a')),
      isEmpty,
    );
  });

  test('撤销把这次新建的包一起去掉', () async {
    final OpUndoRecord undo = await importInto('fresh', <String>[src('a.png')]);
    expect(await revert(undo), OpUndoStatus.done);
    expect(await store.listPacks('monet'), isEmpty);
  });

  test('之后改过内容 / 设过摆放的留着：部分为 partial，全部为 superseded', () async {
    final OpUndoRecord undo = await importInto('mine', <String>[
      src('a.png'),
      src('b.png'),
      src('c.png'),
    ]);
    final List<File> files = await store.list('monet', 'mine');
    files[0].writeAsBytesSync(<int>[7, 7]);
    await store.savePlacement(
      'monet',
      'mine',
      files[1],
      LyricVisualizerAssetPlacement.defaults,
    );
    expect(await revert(undo), OpUndoStatus.partial);
    expect(await names('mine'), <String>['0000_a.png', '0001_b.png']);
    expect(await revert(undo), OpUndoStatus.superseded);
    expect(await names('mine'), <String>['0000_a.png', '0001_b.png']);
  });

  test('失败码：样式 / 包名 / 路径 / 格式 / 上限，都不留文件', () async {
    final String ok = src('a.png');
    Future<void> refused(
      String style,
      String pack,
      List<String> paths,
      int status,
    ) => expectLater(
      run(_import, <String, Object?>{
        'style': style,
        'pack': pack,
        'paths': paths,
      }),
      fails(status),
      reason: '$style/$pack $paths',
    );
    await refused('nope', 'mine', <String>[ok], 404);
    await refused('../monet', 'mine', <String>[ok], 404);
    await refused('monet', '../../evil', <String>[ok], 400);
    await refused('monet', r'a\b', <String>[ok], 400);
    await refused('monet', '..', <String>[ok], 400);
    await refused('monet', 'mine', <String>[], 400);
    await refused('monet', 'mine', <String>['a.png'], 400);
    await refused('monet', 'mine', <String>[
      ok,
      p.join(tmp.path, 'gone.png'),
    ], 404);
    await refused('monet', 'mine', <String>[ok, src('notes.txt')], 422);
    await refused('monet', 'mine', List<String>.filled(17, ok), 409);
    expect(store.root.existsSync(), isFalse);
  });
}
