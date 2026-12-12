import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:fushi_srs/fushi_srs.dart' show FfiFsrsEngine;

import 'srs_test_storage.dart';

/// 测试里的「设备间同步」：每台设备依次对同一个位置跑 [rounds] 轮同步 v2（设计 §6.2）。
Future<void> srsSyncPeers(
  List<SrsDbStore> stores,
  SrsLocationStore location, {
  int rounds = 2,
  int Function()? nowMs,
  String locationId = 'test',
}) async {
  for (int r = 0; r < rounds; r++) {
    for (final SrsDbStore s in stores) {
      await srsSync2Round(
        host: s,
        location: location,
        locationId: locationId,
        nowMs: nowMs ?? () => s.now().$1,
      );
    }
  }
}

/// 一台设备对 [location] 跑一轮同步 v2。
Future<SrsSync2Report> srsSyncOnce(SrsDbStore s, SrsLocationStore location) =>
    srsSync2Round(
      host: s,
      location: location,
      locationId: 'test',
      nowMs: () => s.now().$1,
    );

/// 在 [store] 的集合里加一台「另一台设备」：[build] 在这台新设备上离线建东西（建之前它没见过 [store] 的任何
/// 内容），然后两边同步并互相确认信任，[build] 建的笔记就作为与 [store] 上已有笔记**并发创建**的笔记出现在 [store] 上。返回
/// [build] 的结果。
///
/// 重复笔记的合并建议（`duplicateNoteGroups`）只认并发创建的同键笔记（BUG-6135）：同一台设备上先后建的两条
/// 同词笔记不算，要造一组建议就得这样从两台设备各建一条。
Future<T> srsOnPeerDevice<T>(
  SrsDbStore store,
  Future<T> Function(SrsDbStore peer) build,
) async {
  final SrsStorage st = await openTestSrsStorage();
  final SrsDbStore peer = await SrsDbStore.open(
    core: st.core,
    profileUid: store.profileUid,
    deviceId: 'peer',
    engine: FfiFsrsEngine.create(),
  );
  final T out = await build(peer);
  final SrsLocationStore location = SrsMemoryLocationStore();
  await srsSyncPeers(<SrsDbStore>[store, peer], location);
  // 两边互相确认（真实场景里用户自己的两台设备早已互信）：不留「待确认的设备」这类与重复无关的冲突项。
  await store.sync2Trust(peer.sync2Device!, trust: true);
  await peer.sync2Trust(store.sync2Device!, trust: true);
  await srsSyncPeers(<SrsDbStore>[store, peer], location);
  return out;
}
