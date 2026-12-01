import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';

import '../helpers/test_platform_services.dart';

/// URL 导入的撤销往返（spec §11）：导入 → 撤销 = 删掉刚建的视频条目（走 library 域的
/// 条目删除路由）；同一地址再导入复用已有条目（`created: false`），撤销它不删那一条；
/// 条目已被用户删掉 → superseded。全程经整张 app 操作目录，与 AI 页同口径。

class _TestAppModel extends AppModel {
  _TestAppModel(this._db, this._prefs) : super(testPlatformServices());

  final FushiDatabase _db;
  final PreferencesRepository _prefs;

  @override
  FushiDatabase get database => _db;

  @override
  PreferencesRepository get prefsRepo => _prefs;

  @override
  bool get isMigrationReadonly => false;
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
        jsonDecode(jsonEncode(invocation.undo!.payload))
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

  test('导入 → 撤销删掉刚建的条目；之前已有的条目不受影响', () async {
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

  test('导入后用户已经删了这条 → superseded', () async {
    final OpInvocation imported = await run('url.import', <String, Object?>{
      'url': 'https://www.bilibili.com/video/BV1xx',
    });
    final String uid = (imported.result! as Map)['bookUid'] as String;
    await VideoBookRepository(db).deleteVideoBook(uid);
    expect(await undo(imported), OpUndoStatus.superseded);
  });
}
