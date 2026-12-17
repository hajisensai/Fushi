import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';

import 'book_metadata_test_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FushiDatabase db;
  late Directory temp;
  late OpCatalog catalog;
  late OpInvoker invoker;
  late File video;
  late Future<String?> Function(String path) ingest;

  Future<void> insertVideo(String id, {int? source}) => db.upsertVideoBook(
    VideoBooksCompanion.insert(
      bookUid: id,
      title: id,
      videoPath: rootRegistry.toStored(video.path),
      sourceId: Value<int?>(source),
    ),
  );

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    MediaSource.setDatabase(db);
    temp = await Directory.systemTemp.createTemp('fushi_import_undo_');
    video = File(p.join(temp.path, 'film.mkv'))..writeAsStringSync('original');
    ingest = (String path) async {
      await insertVideo('v');
      return 'v';
    };
    final OpContext context = OpContext(
      ref: BookMetaRef(BookMetaTestModel(db, prefs, temp)),
      ingestExternalVideo: (String path) => ingest(path),
    );
    catalog = buildAppOpCatalog(context, buildDomainOpRoutes(context));
    invoker = OpInvoker(catalog);
  });
  tearDown(() async {
    MediaSource.clearDatabase(db);
    await db.close();
    await temp.delete(recursive: true);
  });

  Future<OpUndoStatus> undo(OpInvocation invocation) async =>
      (await invocation.op.undo!.revert(
        jsonDecode(jsonEncode(invocation.undo!.storagePayload))
            as Map<String, Object?>,
      )).status;
  Future<OpInvocation> importVideo() =>
      invoker.invoke('library.item.import', <String, Object?>{
        'paths': <String>[video.path],
        'kind': 'video',
      }, captureUndo: true);
  Future<OpInvocation> addSource() async {
    final Directory root = await Directory(
      p.join(temp.path, 'source'),
    ).create();
    return invoker.invoke('library.source.add', <String, Object?>{
      'path': root.path,
      'kind': 'video',
    }, captureUndo: true);
  }

  test('空来源重扫新增的条目、来源元数据都不属于原撤销', () async {
    final OpInvocation added = await addSource();
    final int id = (added.result! as Map)['id']! as int;
    await insertVideo('later', source: id);
    await db.updateMediaSourceScanResult(
      id: id,
      mediaCount: 1,
      lastScannedAt: DateTime.utc(2031),
    );
    expect(await undo(added), OpUndoStatus.superseded);
    expect((await db.getVideoBookByBookUid('later'))!.sourceId, id);
    expect(await db.getMediaSourceById(id), isNotNull);
  });
  test('来源改名即使仍为空也不删除', () async {
    final OpInvocation added = await addSource();
    final int id = (added.result! as Map)['id']! as int;
    await db.updateMediaSourceLabel(id, '我改的');
    expect(await undo(added), OpUndoStatus.superseded);
    expect((await db.getMediaSourceById(id))!.label, '我改的');
  });
  test('同一路径复用旧行，即使 upsert 返回 imported 也不删除', () async {
    await insertVideo('v');
    final OpInvocation added = await importVideo();
    expect(await undo(added), OpUndoStatus.superseded);
    expect(await db.getVideoBookByBookUid('v'), isNotNull);
    expect(video.readAsStringSync(), 'original');
  });
  test('新视频可撤销且保留原文件，后来改名则保留条目', () async {
    expect(await undo(await importVideo()), OpUndoStatus.done);
    expect(await db.getVideoBookByBookUid('v'), isNull);
    expect(video.readAsStringSync(), 'original');
    final OpInvocation added = await importVideo();
    await db.updateVideoBookTitle('v', '我的标题');
    expect(await undo(added), OpUndoStatus.superseded);
    expect((await db.getVideoBookByBookUid('v'))!.title, '我的标题');
  });

  // 书籍与音频导入的载体解析交由各导入器测试。这里走实际 DAO 与目录撤销契约，
  // 允许精确编排“首次导入完成后、撤销之前”的重配与重新入库。
  Future<Map<String, Object?>> capture(
    List<String> keys,
    Future<void> Function() insert,
  ) async {
    final FushiOp op = catalog['library.item.import']!;
    final OpUndo undo = op.undo!;
    final OpArgs args = invoker.buildCall(op, <String, Object?>{
      'paths': <String>[video.path],
    });
    final Map<String, Object?> before = <String, Object?>{};
    final Object? result = await undo.aroundRun!(() async {
      await insert();
      return <String, Object?>{
        'results': <Object?>[
          <String, Object?>{'status': 'imported', 'keys': keys},
        ],
      };
    }, before);
    return jsonDecode(jsonEncode(undo.record(args, before, result).payload))
        as Map<String, Object?>;
  }

  Future<OpUndoStatus> revert(Map<String, Object?> payload) async =>
      (await catalog['library.item.import']!.undo!.revert(payload)).status;
  Future<void> srt({String bookKey = ''}) => db.upsertSrtBook(
    SrtBooksCompanion.insert(
      uid: 's',
      title: '字幕',
      srtPath: rootRegistry.toStored('/s.srt'),
      importedAt: 123,
      bookKey: Value<String>(bookKey),
    ),
  );

  test('只撤销没被编辑的新书，书名覆盖也属于后续编辑', () async {
    final Map<String, Object?> first = await capture(
      <String>['book:A'],
      () async {
        await seedBook(db, 'A');
      },
    );
    expect(await revert(first), OpUndoStatus.done);
    expect(await db.getEpubBook('A'), isNull);
    final Map<String, Object?> second = await capture(
      <String>['book:B'],
      () async {
        await seedBook(db, 'B');
      },
    );
    final ReaderFushiSource source = ReaderFushiSource.instance;
    await source.setOverrideTitleFromMediaItem(
      item: source.overrideTitleMediaItemForBookKey('B'),
      title: '用户改名',
    );
    expect(await revert(second), OpUndoStatus.superseded);
    expect(await db.getEpubBook('B'), isNotNull);
    expect(source.overrideTitleForBookKey('B'), '用户改名');
  });

  test('同 bookKey、同导入时间重新建书也不能冒充原条目', () async {
    final Map<String, Object?> proof = await capture(
      <String>['book:A'],
      () async {
        await seedBook(db, 'A');
      },
    );
    final String oldUid = (await db.getEpubBook('A'))!.uid;
    await db.deleteEpubBook('A');
    await seedBook(db, 'A');
    expect((await db.getEpubBook('A'))!.uid, isNot(oldUid));
    expect(await revert(proof), OpUndoStatus.superseded);
    expect(await db.getEpubBook('A'), isNotNull);
  });

  test('导入后才配对字幕，整批退回，已执行的首行也还在', () async {
    final Map<String, Object?> proof = await capture(
      <String>['book:A', 'book:B'],
      () async {
        await seedBook(db, 'A');
        await seedBook(db, 'B');
      },
    );
    await srt(bookKey: 'B');
    expect(await revert(proof), OpUndoStatus.superseded);
    expect(await db.getEpubBook('A'), isNotNull);
    expect(await db.getEpubBook('B'), isNotNull);
    expect((await db.getSrtBookByUid('s'))!.bookKey, 'B');
  });
  test('字幕书重配到已有正文不级联删除', () async {
    await seedBook(db, '保留');
    final Map<String, Object?> proof = await capture(<String>[
      'srt:s',
    ], () => srt());
    final SrtBookRow row = (await db.getSrtBookByUid('s'))!;
    await db.upsertSrtBook(
      row.toCompanion(false).copyWith(bookKey: const Value<String>('保留')),
    );
    expect(await revert(proof), OpUndoStatus.superseded);
    expect(await db.getEpubBook('保留'), isNotNull);
    expect((await db.getSrtBookByUid('s'))!.bookKey, '保留');
  });
  test('字幕书已经开始播放不能撤销', () async {
    final Map<String, Object?> proof = await capture(<String>[
      'srt:s',
    ], () => srt());
    await AudiobookRepository(
      db,
    ).updatePositionMs(bookKey: 's', positionMs: 1000);
    expect(await revert(proof), OpUndoStatus.superseded);
    expect(await db.getSrtBookByUid('s'), isNotNull);
  });
  test('有游玩记录的游戏和没有原始创建凭据的历史记录均不能撤销', () async {
    final Map<String, Object?> proof = await capture(
      <String>['game:g'],
      () async {
        await db.upsertGalgame(
          GalgamesCompanion.insert(
            id: 'g',
            name: '游戏',
            exePath: rootRegistry.toStored('/g/game.exe'),
            workdir: rootRegistry.toStored('/g'),
            addedAt: 1,
          ),
        );
      },
    );
    await db.insertGalgameSession(
      gameId: 'g',
      startMs: 1000,
      endMs: 2000,
      durationSeconds: 1,
    );
    expect(await revert(proof), OpUndoStatus.superseded);
    expect(
      await revert(<String, Object?>{
        'keys': <String>['game:g'],
      }),
      OpUndoStatus.superseded,
    );
    expect(await db.getGalgame('g'), isNotNull);
  });
}
