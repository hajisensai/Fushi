// 服务端遇到别的设备安全重建好的库（拍板 pr5320-ask2）：没有独有内容自动跟过去；有就停着报条数，等管理员经 ctl 确认；旧库保留，
// 只有带确认的删除才删。手机与服务端都用真的内核库、真的同步目录。
import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_library_rebuild.dart';
import 'package:fushi_engine/srs/srs_profile_link.dart';
import 'package:fushi_engine/srs/srs_rebuild_manifest.dart';
import 'package:fushi_engine/srs/srs_rebuild_service.dart';
import 'package:fushi_engine/srs/sync2/srs_host_directory.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_location_runner.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/sync/local_directory_asset_store.dart';
import 'package:fushi_server/src/admin/admin_srs_ctl.dart';
import 'package:fushi_server/src/config/server_srs_config.dart';
import 'package:fushi_server/src/server_srs.dart';
import 'package:fushi_srs/fushi_srs.dart' show FfiFsrsEngine, SrsKernelOp;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';

const String kJa = '01928c3e-0000-7000-8000-00000000a0a0';
const String kHostId = 'server-srs-rebuild-host';

void main() {
  late Directory tmp;
  late ServerSrsConfig config;
  late ServerSrs srs;
  late SrsDbStore phone;
  late List<CtlRoute> routes;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_server_rebuild_');
    config = const ServerSrsConfig();
    srs = ServerSrs(
      rwkvHttpClient: noNetworkHttpClient,
      support: Directory(p.join(tmp.path, 'support'))..createSync(),
      syncData: Directory(p.join(tmp.path, 'interconnect'))..createSync(),
      deviceId: 'server-device',
      hostId: kHostId,
      config: () => config,
      // 每一轮都由测试点名跑。
      writeDebounce: const Duration(hours: 1),
    );
    final SrsStorage storage = await SrsStorage.open(
      directory: (Directory(p.join(tmp.path, 'phone'))..createSync()).path,
    );
    addTearDown(storage.close);
    phone = await SrsDbStore.open(
      core: storage.core,
      profileUid: kJa,
      deviceId: 'phone',
      engine: FfiFsrsEngine.create(),
    );
    routes = srsCtlRoutes(serverSrsCtlHost(() => srs));
  });

  tearDown(() async {
    await srs.stop();
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // Windows 句柄晚释放：留给系统清理。
    }
  });

  Future<void> addNote(SrsDbStore s, String expression) => s.createNote(
    noteTypeId: s.lapisNoteTypeId,
    fieldsById: <String, String>{
      srsLapisFieldId(s.profileUid, 'Expression'): expression,
    },
  );

  Future<void> phoneSync() async {
    final r = await srsRunLocationRound(
      SrsLocationBackend(LocalDirectoryAssetStore(srs.syncRoot)),
      phone,
      srsInterconnectDirectoryKey(kHostId),
    );
    expect(r.error, isNull);
  }

  Future<SrsRebuildSwitched> rebuildInto(SrsDbStore store) async =>
      await SrsLibraryRebuild(
            store: store,
            locations: <SrsRebuildLocation>[
              SrsRebuildLocation(
                id: srsInterconnectDirectoryKey(kHostId),
                open: () async =>
                    SrsLocationBackend(LocalDirectoryAssetStore(srs.syncRoot)),
              ),
            ],
          ).rebuild()
          as SrsRebuildSwitched;

  /// 手机把库重建到服务端的目录里。
  Future<SrsRebuildSwitched> phoneRebuild() => rebuildInto(phone);

  Future<Map<String, Object?>> ctl(
    String method,
    String path, [
    Map<String, Object?> body = const <String, Object?>{},
  ]) async {
    final CtlReply r = await _call(routes, method, path, body);
    expect(r.status, 200, reason: '$path: ${r.body}');
    return (r.body! as Map<Object?, Object?>).cast<String, Object?>();
  }

  Future<ServerSrsProfile> serve() async {
    await addNote(phone, '食べる');
    await phoneSync();
    config = const ServerSrsConfig(profiles: <String>[kJa]);
    await srs.start();
    await srs.syncNow();
    return srs.profile(kJa)!;
  }

  test('没有独有内容：下一轮同步之后自动跟过去，旧库留着，带确认才删', () async {
    final ServerSrsProfile prof = await serve();
    final String old = prof.store!.sync2Collection!;
    final SrsRebuildSwitched done = await phoneRebuild();
    await prof.syncNow();
    await prof.rebuild.settled;
    expect(prof.store!.sync2Collection, done.manifest.collection);

    final Map<String, Object?> s = await ctl('GET', '/api/admin/srs/rebuild');
    expect((s['result']! as Map)['state'], 'switched', reason: '$s');
    expect(s['found'], isNull);
    expect(((s['retained']! as List).single as Map)['collection'], old);

    final CtlReply refused = await _call(
      routes,
      'POST',
      '/api/admin/srs/rebuild/discard',
      const <String, Object?>{},
    );
    expect(refused.status, 422);
    expect((await srsRebuildState(prof.store!)).retained, hasLength(1));
    final Map<String, Object?> gone = await ctl(
      'POST',
      '/api/admin/srs/rebuild/discard',
      <String, Object?>{'confirm': true},
    );
    expect(gone['discarded'], 1);
    expect((await srsRebuildState(prof.store!)).retained, isEmpty);
  });

  test('有独有内容：停着报条数、不自动重试；管理员确认后才换，内容留在旧库', () async {
    final ServerSrsProfile prof = await serve();
    final String old = prof.store!.sync2Collection!;
    final SrsRebuildSwitched done = await phoneRebuild();
    // 服务端在收到清单之前自己写了一条，旧目录里有、重建库里没有。
    await addNote(prof.store!, '飲む');
    await prof.syncNow();
    await prof.rebuild.settled;
    expect(prof.store!.sync2Collection, old);
    Map<String, Object?> s = await ctl('GET', '/api/admin/srs/rebuild');
    final Map<Object?, Object?> found = s['found']! as Map<Object?, Object?>;
    expect(found['collection'], done.manifest.collection);
    expect((found['missing']! as Map<Object?, Object?>)['notes'], 1);

    // 确认绑在看过的那一份上。
    for (final Map<String, Object?> bad in <Map<String, Object?>>[
      <String, Object?>{'collection': old, 'review': found['review']},
      <String, Object?>{'collection': found['collection'], 'review': '00'},
    ]) {
      final CtlReply r = await _call(
        routes,
        'POST',
        '/api/admin/srs/rebuild/follow',
        bad,
      );
      expect(r.status, 409, reason: '$bad: ${r.body}');
    }
    final SrsRebuildEnd? held = prof.rebuild.job.end;
    await prof.syncNow();
    await prof.rebuild.settled;
    expect(prof.rebuild.job.end, same(held), reason: '同一份、内容没变：不再自动试');

    await ctl('POST', '/api/admin/srs/rebuild/follow', <String, Object?>{
      'collection': found['collection'],
      'review': found['review'],
    });
    await prof.rebuild.settled;
    expect(prof.store!.sync2Collection, done.manifest.collection);
    s = await ctl('GET', '/api/admin/srs/rebuild');
    expect(((s['retained']! as List).single as Map)['notes'], 2);
    // 换回去：那条还在。
    await ctl('POST', '/api/admin/srs/rebuild/revert', <String, Object?>{
      'collection': old,
    });
    expect(prof.store!.sync2Collection, old);
    expect(await prof.store!.userNoteCount(), 2);
  });

  test('换回旧库之后不自动跟回去，删掉那份新库也一样', () async {
    final ServerSrsProfile prof = await serve();
    final String old = prof.store!.sync2Collection!;
    final SrsRebuildSwitched done = await phoneRebuild();
    await prof.syncNow();
    await prof.rebuild.settled;
    expect(prof.store!.sync2Collection, done.manifest.collection);
    await ctl('POST', '/api/admin/srs/rebuild/revert', <String, Object?>{
      'collection': old,
    });
    // 没有待处理的：状态里不列，清掉 0 条；点名的不是现在的库就是 409。
    final Map<String, Object?> s = await ctl('GET', '/api/admin/srs/rebuild');
    expect(s, isNot(contains('pending')));
    expect(
      (s['retained']! as List<Object?>).single,
      isNot(contains('pending')),
    );
    expect(
      await ctl('POST', '/api/admin/srs/rebuild/clear', <String, Object?>{
        'collection': old,
        'confirm': true,
      }),
      containsPair('cleared', 0),
    );
    expect(
      (await _call(
        routes,
        'POST',
        '/api/admin/srs/rebuild/clear',
        <String, Object?>{
          'collection': done.manifest.collection,
          'review': 'x',
          'confirm': true,
        },
      )).status,
      409,
    );
    await ctl('POST', '/api/admin/srs/rebuild/discard', <String, Object?>{
      'collection': done.manifest.collection,
      'confirm': true,
    });
    await prof.syncNow();
    await prof.rebuild.settled;
    expect(prof.store!.sync2Collection, old);
    expect(prof.rebuild.found, isNull);
    expect(prof.rebuild.job.end, isNull);
  });

  test('能写同步目录的陌生设备放一份「重建好的库」：只记为发现，不自动换；管理员看过才换', () async {
    final ServerSrsProfile prof = await serve();
    final String old = prof.store!.sync2Collection!;
    // 陌生设备：没在旧库里出现过，直接照着旧库的标识写清单。
    final SrsStorage storage = await SrsStorage.open(
      directory: (Directory(p.join(tmp.path, 'evil'))..createSync()).path,
    );
    addTearDown(storage.close);
    final SrsDbStore evil = await SrsDbStore.open(
      core: storage.core,
      profileUid: kJa,
      deviceId: 'evil',
      engine: FfiFsrsEngine.create(),
    );
    await addNote(evil, '食べる');
    await rebuildInto(evil);
    final String dir = evil.sync2Dir!;
    final String body = jsonEncode(
      SrsRebuildManifest(
        collection: evil.sync2Collection!,
        dir: dir,
        supersedes: <SrsCollectionRef>[
          (collection: old, dir: prof.store!.sync2Dir!),
        ],
        deviceName: 'Phone',
      ).toJson(),
    );
    final Map<String, Object?> signed = (await evil.sync2Command(
      SrsKernelOp.collectionRebuildSign,
      <String, Object?>{'body': body},
    )).map;
    File(
      p.join(
        srs.syncRoot.path,
        kSrsRebuiltNamespace,
        dir,
        kSrsRebuildManifestName,
      ),
    ).writeAsStringSync(
      jsonEncode(
        SrsRebuildManifest.fileJson((
          body: signed['body']! as String,
          key: signed['key']! as String,
          sig: signed['sig']! as String,
        )),
      ),
    );
    await prof.syncNow();
    await prof.rebuild.settled;
    expect(prof.store!.sync2Collection, old);
    expect(prof.rebuild.job.end, isNull, reason: '没有自动去收');
    Map<String, Object?> s = await ctl('GET', '/api/admin/srs/rebuild');
    Map<Object?, Object?> found = s['found']! as Map<Object?, Object?>;
    expect(found['trusted'], isFalse);

    await ctl('POST', '/api/admin/srs/rebuild/follow', <String, Object?>{
      'collection': found['collection'],
    });
    await prof.rebuild.settled;
    expect(prof.store!.sync2Collection, old);
    s = await ctl('GET', '/api/admin/srs/rebuild');
    found = s['found']! as Map<Object?, Object?>;
    expect(
      ((found['untrusted']! as List<Object?>).first! as Map)['trust'],
      'unknown',
      reason: '$s',
    );
  });

  test('服务端自己重建：命令立刻返回，进度与结果从状态读', () async {
    final ServerSrsProfile prof = await serve();
    final Map<String, Object?> started = await ctl(
      'POST',
      '/api/admin/srs/rebuild/start',
    );
    expect(started['running'], isTrue);
    final CtlReply again = await _call(
      routes,
      'POST',
      '/api/admin/srs/rebuild/start',
      const <String, Object?>{},
    );
    expect(again.status, 409);
    await prof.rebuild.settled;
    final Map<String, Object?> s = await ctl('GET', '/api/admin/srs/rebuild');
    expect((s['result']! as Map)['state'], 'switched', reason: '$s');
  });
}

Future<CtlReply> _call(
  List<CtlRoute> routes,
  String method,
  String path,
  Map<String, Object?> body,
) async {
  for (final CtlRoute r in routes) {
    final Map<String, String>? params = r.method == method
        ? r.match(path)
        : null;
    if (params == null) continue;
    try {
      return CtlReply(
        200,
        await r.invoke(
          CtlCall(method: method, path: path, params: params, body: body),
        ),
      );
    } on CtlFailure catch (e) {
      return CtlReply(e.status, e.message);
    }
  }
  fail('no route: $method $path');
}
