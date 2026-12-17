import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';

import '../helpers/test_platform_services.dart';

/// 经 app 操作目录覆盖 URL 新建、复用与并发修改。只移除本次新增且未观看、未改动的条目，
/// 复用时只允许条件恢复已有条目的流规格。
class _TestAppModel extends AppModel {
  _TestAppModel(this._db, PreferencesRepository prefs)
    : super(testPlatformServices()) {
    wirePreferencesForTesting(prefs);
  }

  final FushiDatabase _db;

  @override
  FushiDatabase get database => _db;
}

class _Ref implements WidgetRef {
  _Ref(this.model);

  final AppModel model;

  @override
  T read<T>(ProviderListenable<T> provider) => model as T;

  @override
  void invalidate(ProviderOrFamily provider) {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不该用到 ${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late OpCatalog catalog;
  late OpInvoker invoker;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final OpContext context = OpContext(ref: _Ref(_TestAppModel(db, prefs)));
    catalog = buildAppOpCatalog(context, buildDomainOpRoutes(context));
    invoker = OpInvoker(catalog);
  });

  tearDown(() => db.close());

  Future<OpInvocation> run(String id, Map<String, Object?> args) {
    final FushiOp op = catalog[id]!;
    return invoker.invoke(
      id,
      args,
      caller: OpCaller.model,
      captureUndo: true,
      grantedGates: <String>{
        for (final OpParam g in op.spec.gateParams) g.name,
      },
    );
  }

  Future<OpUndoStatus> undo(OpInvocation invocation) async {
    final Map<String, Object?> payload =
        jsonDecode(jsonEncode(invocation.undo!.storagePayload))
            as Map<String, Object?>;
    return (await catalog[invocation.op.id]!.undo!.revert(payload)).status;
  }

  test('url 域两条路由都在目录里：probe 只读、import 可撤销且先确认', () {
    // probe 只对 YouTube 联网、只发往 YouTube（直链不联网，见 ctl_url_import_routes_test）。
    expect(catalog['url.probe']!.risk, OpRisk.read);
    expect(catalog['url.probe']!.spec.needsConfirmation, isFalse);
    expect(catalog['url.import']!.risk, OpRisk.write);
    expect(catalog['url.import']!.undo, isNotNull);
    // 导入直链会让 ffmpeg 请求模型给的地址抽封面帧，那一下出站撤销不了。
    expect(catalog['url.import']!.confirm, isTrue);
    expect(catalog['url.import']!.spec.needsConfirmation, isTrue);
  });

  test('新建 URL 撤销只移除本次新建、未观看且未改动的记录', () async {
    final OpInvocation earlier = await run('url.import', <String, Object?>{
      'url': 'https://cdn.example.com/show/ep00.mp4',
    });
    final OpInvocation imported = await run('url.import', <String, Object?>{
      'url': 'https://cdn.example.com/show/ep01.mp4',
    });
    final VideoBookRepository repo = VideoBookRepository(db);
    expect(await repo.listAll(), hasLength(2));
    expect((imported.result! as Map)['created'], isTrue);
    final String uid = (imported.result! as Map)['bookUid'] as String;
    final String earlierUid = (earlier.result! as Map)['bookUid'] as String;

    expect(await undo(imported), OpUndoStatus.done);
    expect(await repo.getByBookUid(uid), isNull);
    expect(await repo.getByBookUid(earlierUid), isNotNull);
  });

  test('同一地址再导入复用已有条目；撤销这次复用不删那一条', () async {
    const String url = 'https://cdn.example.com/show/ep01.mp4';
    final OpInvocation first = await run('url.import', <String, Object?>{
      'url': url,
    });
    final OpInvocation again = await run('url.import', <String, Object?>{
      'url': url,
    });
    final VideoBookRepository repo = VideoBookRepository(db);
    expect(await repo.listAll(), hasLength(1));
    final Map<Object?, Object?> firstResult = first.result! as Map;
    final Map<Object?, Object?> againResult = again.result! as Map;
    expect(againResult['bookUid'], firstResult['bookUid']);
    expect(againResult['title'], firstResult['title']);
    expect(firstResult['created'], isTrue);
    expect(againResult['created'], isFalse);

    expect(await undo(again), OpUndoStatus.done);
    expect(
      await repo.getByBookUid(firstResult['bookUid']! as String),
      isNotNull,
    );
    expect(await undo(first), OpUndoStatus.done);
    expect(await repo.listAll(), isEmpty);
  });

  test('复用时并进了 Referer：撤销还原成并之前的流规格；之后又被改过 → superseded', () async {
    const String url = 'https://cdn.example.com/show/ep02.mp4';
    final OpInvocation first = await run('url.import', <String, Object?>{
      'url': url,
    });
    final String uid = (first.result! as Map)['bookUid'] as String;
    final VideoBookRepository repo = VideoBookRepository(db);
    final String? original = (await repo.getByBookUid(uid))!.streamSpecJson;

    final OpInvocation merged = await run('url.import', <String, Object?>{
      'url': url,
      'referer': 'https://example.com/',
    });
    expect((merged.result! as Map)['specUpdated'], isTrue);
    expect((await repo.getByBookUid(uid))!.streamSpecJson, isNot(original));

    expect(await undo(merged), OpUndoStatus.done);
    expect((await repo.getByBookUid(uid))!.streamSpecJson, original);
    expect(await repo.listAll(), hasLength(1));

    // 再并一次，然后别处又改了流规格：撤销不覆盖后来的改动。
    final OpInvocation mergedAgain = await run('url.import', <String, Object?>{
      'url': url,
      'userAgent': 'FushiTest/1',
    });
    await repo.updateStreamSpec(uid, '{"referer":"https://later/"}');
    expect(await undo(mergedAgain), OpUndoStatus.superseded);
    expect(
      (await repo.getByBookUid(uid))!.streamSpecJson,
      '{"referer":"https://later/"}',
    );
  });

  Future<OpInvocation> createUrl() => run('url.import', <String, Object?>{
    'url': 'https://www.bilibili.com/video/BV1xx',
  });

  test('缺少凭据的旧账本、伪造游标或错配条目均不移除', () async {
    final OpInvocation created = await createUrl();
    final Map<String, Object?> receipt =
        created.undo!.payload['creation'] as Map<String, Object?>;
    final String key = created.undo!.payload['key'] as String;
    final OpUndo undoOp = created.op.undo!;
    for (final Map<String, Object?> payload in <Map<String, Object?>>[
      <String, Object?>{'key': key},
      <String, Object?>{
        'key': key,
        'creation': <String, Object?>{...receipt, 'epoch': -1},
      },
      <String, Object?>{
        'key': key,
        'creation': <String, Object?>{...receipt, 'seq': 9999999},
      },
      <String, Object?>{'key': 'video:other', 'creation': receipt},
    ]) {
      expect((await undoOp.revert(payload)).status, OpUndoStatus.superseded);
    }
    expect(await VideoBookRepository(db).listAll(), hasLength(1));
  });

  test('导入后开始观看或标记已看，不移除', () async {
    final OpInvocation created = await createUrl();
    final VideoBookRepository repo = VideoBookRepository(db);
    final String uid = (created.result! as Map)['bookUid'] as String;
    // 最后一次播放尚未写完时立即撤销，不能把在途的观看当成未播放。
    final Future<int?> saving = VideoProgressStore.of(db).record(
      VideoProgressKey(uid),
      1234,
      source: VideoProgressSource.localPlayback,
    );
    expect(await undo(created), OpUndoStatus.superseded);
    expect(await saving, isNotNull);
    expect((await repo.getByBookUid(uid))!.lastPositionMs, 1234);
    await repo.setWatched(<String>[uid], watched: true);
    expect(await undo(created), OpUndoStatus.superseded);
    expect((await repo.getByBookUid(uid))!.completedAt, isNotNull);
  });

  test('修改后写回相同内容、删除后重新登记都不能沿用旧凭据', () async {
    final OpInvocation created = await createUrl();
    final String uid = (created.result! as Map)['bookUid'] as String;
    final VideoBookRepository repo = VideoBookRepository(db);
    final String? previous = (await repo.getByBookUid(uid))!.streamSpecJson;
    await repo.updateStreamSpec(uid, '{"referer":"https://later/"}');
    await repo.updateStreamSpec(uid, previous);
    expect(await undo(created), OpUndoStatus.superseded);
    expect(await repo.getByBookUid(uid), isNotNull);
    await repo.deleteVideoBook(uid);
    final OpInvocation replacement = await createUrl();
    expect(await undo(created), OpUndoStatus.superseded);
    expect(await repo.getByBookUid(uid), isNotNull);
    expect(await undo(replacement), OpUndoStatus.done);
  });

  test('即使进度仍为零，已有观看学习段也不撤销登记', () async {
    final OpInvocation created = await createUrl();
    final String uid = (created.result! as Map)['bookUid'] as String;
    final int start = DateTime.utc(2026, 12, 12).millisecondsSinceEpoch;
    await db.upsertStudySegment(
      StudySegmentsCompanion.insert(
        uid: 'url-watch',
        deviceId: 'test',
        mediaKind: kActivityMediaVideo,
        mediaKey: uid,
        title: 'test video',
        startAt: start,
        endAt: start + 1000,
        dateKey: '2026-12-12',
        hour: 0,
        durationMs: const Value<int>(1000),
        updatedAt: start,
      ),
    );
    expect(await undo(created), OpUndoStatus.superseded);
    expect(await db.getVideoBookByBookUid(uid), isNotNull);
  });

  test('入库后新增标签，撤销不会清标签或条目', () async {
    final OpInvocation created = await createUrl();
    final String uid = (created.result! as Map)['bookUid'] as String;
    await db.addTagToVideoBook(uid, await db.createTag('保留', 0xff123456));
    expect(await undo(created), OpUndoStatus.superseded);
    expect(await db.getTagsForVideoBook(uid), hasLength(1));
    expect(await db.getVideoBookByBookUid(uid), isNotNull);
  });

  test('导入后修改请求头，旧凭据无法删除已编辑条目', () async {
    final OpInvocation imported = await run('url.import', <String, Object?>{
      'url': 'https://www.bilibili.com/video/BV1xx',
    });
    final String uid = (imported.result! as Map)['bookUid'] as String;
    final VideoBookRepository repo = VideoBookRepository(db);
    await repo.updateStreamSpec(uid, '{"referer":"https://later/"}');
    expect(await undo(imported), OpUndoStatus.superseded);
    expect(
      (await repo.getByBookUid(uid))!.streamSpecJson,
      '{"referer":"https://later/"}',
    );
  });

  test('导入后用户已经删了这条 → superseded', () async {
    final OpInvocation imported = await run('url.import', <String, Object?>{
      'url': 'https://www.bilibili.com/video/BV1xx',
    });
    final String uid = (imported.result! as Map)['bookUid'] as String;
    await VideoBookRepository(db).deleteVideoBook(uid);
    expect(await undo(imported), OpUndoStatus.superseded);
  });
}
