// 「库已关」的接收方按类型认（BUG-5724）：内核经句柄号报 `CLOSED` 与 Dart 侧已关是同一个
// [SrsCoreClosedException]，原生浏览会话的注销（浏览页 / AnkiConnect 兼容层）据此静默返回，不按文案匹配。
import 'package:fushi_engine/srs/ankiconnect/srs_ankiconnect_handler.dart';
import 'package:fushi_engine/srs/srs_browse.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/srs_unavailable.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';

import 'support/srs_test_storage.dart';

const String _uid = '01928c3e-0000-7000-8000-0000000c1o5e';

void main() {
  test('拥有者关了库、借来的句柄还没察觉：命令报 SrsCoreClosedException，浏览页与兼容层注销都静默返回', () async {
    final SrsStorage storage = await openTestSrsStorage();
    // 借同一个句柄号（不拥有）：拥有者关库后它的 isClosed 仍是 false，命令由内核报「已关闭」——
    // 正是「检查过没关、命令到达时已关」那条竞态。
    final SrsCore borrowed = SrsCore.fromAddress(storage.core.address);
    final SrsDbStore store = await SrsDbStore.open(
      core: borrowed,
      profileUid: _uid,
      deviceId: 'dev',
      engine: FfiFsrsEngine.create(),
    );
    final SrsBrowseSession page = SrsBrowseSession(store);
    await page.query(query: '');
    final SrsAnkiConnectHandler ac = SrsAnkiConnectHandler(
      store: () async => store,
      instanceId: 'closed-test',
    );

    await storage.core.close();
    expect(store.isClosed, isFalse);
    await expectLater(
      store.browseCommand(SrsKernelOp.browseClose, <String, Object?>{
        'owner': SrsAnkiConnectHandler.browseOwner,
      }),
      throwsA(isA<SrsCoreClosedException>()),
    );

    await expectLater(page.close(), completes);
    await expectLater(ac.close(), completes);
  });

  test('Dart 侧已关（本对象关的）：注销同样静默返回', () async {
    final SrsStorage storage = await openTestSrsStorage();
    final SrsDbStore store = await SrsDbStore.open(
      core: storage.core,
      profileUid: _uid,
      deviceId: 'dev',
      engine: FfiFsrsEngine.create(),
    );
    final SrsBrowseSession page = SrsBrowseSession(store);
    await page.query(query: '');
    await storage.core.close();

    await expectLater(page.close(), completes);
    await expectLater(
      SrsAnkiConnectHandler(
        store: () async => store,
        instanceId: 'closed-test',
      ).close(),
      completes,
    );
  });

  test('宿主此刻没有复习库（store 取不到）：兼容层注销静默返回', () async {
    await expectLater(
      SrsAnkiConnectHandler(
        store: () async => throw const SrsUnavailableException.noStore(),
        instanceId: 'no-store',
      ).close(),
      completes,
    );
  });
}
