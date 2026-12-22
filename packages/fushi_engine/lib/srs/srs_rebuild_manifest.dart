/// 复习库安全重建的恢复发现协议（拍板 pr5320-ask2）：一台设备重建并切换完之后，别的设备怎么知道、该不该跟。
///
/// 重建出来的集合在独立的命名空间 [kSrsRebuiltNamespace] 里（旧客户端看不见）。它的目录里有一份清单
/// `rebuild.json`：「集合 `collection`（目录 `dir`）取代了 `supersedes` 里的这些集合」。清单**只在有设备已经切换过去之后**
/// 才写，所以有清单 = 库是完整的；没有清单的目录是别人正在建的，谁都不该用。
///
/// 清单从持久状态派生（内核 `collection_rebuild_state` 的 `superseded` 里 `by` 是本机现在这个集合的那些），每轮同步成功后缺了就补
/// （[srsPublishRebuildManifest]）：切换之后、写清单之前进程没了，下一轮照样补上；后来才加的位置也会有。
///
/// 清单没有签名、内容不可信：它只能让设备**问一次用户**（[srsPickRebuild]），收下来的内容由内核核对，旧库总是保留着。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';

/// 清单文件名（`<命名空间>/<目录>/rebuild.json`，不在 `v4/` 里：同步一轮只读写 `v4/` 之类的集合根）。
const String kSrsRebuildManifestName = 'rebuild.json';

/// 一个集合：标识与位置目录名。
typedef SrsCollectionRef = ({String collection, String dir});

/// 一份重建清单。
class SrsRebuildManifest {
  const SrsRebuildManifest({
    required this.collection,
    required this.dir,
    required this.supersedes,
    this.profileName = '',
    this.deviceName = '',
    this.notes = 0,
    this.reviews = 0,
    this.at = 0,
  });

  final String collection;
  final String dir;

  /// 它取代的集合（含再上一代的）。
  final List<SrsCollectionRef> supersedes;

  /// 给用户看的：哪份 profile、哪台设备重建的、切换那一刻的规模与时刻。
  final String profileName;
  final String deviceName;
  final int notes;
  final int reviews;
  final int at;

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 1,
    'collection': collection,
    'dir': dir,
    'supersedes': srsCollectionRefsJson(supersedes),
    'profile': profileName,
    'device': deviceName,
    'notes': notes,
    'reviews': reviews,
    'at': at,
  };

  /// 解析放在目录 [dir] 里的一份；形状不对、写的目录名与实际所在的对不上都抛 [FormatException]。
  static SrsRebuildManifest parse(Object? json, String dir) {
    if (json is! Map) throw const FormatException('rebuild manifest');
    final Object? collection = json['collection'];
    final Object? supersedes = json['supersedes'];
    if (collection is! String ||
        json['dir'] != dir ||
        dir != '$kSrsRebuiltDirPrefix$collection' ||
        supersedes is! List ||
        supersedes.isEmpty) {
      throw const FormatException('rebuild manifest');
    }
    String text(Object? v) =>
        v is! String ? '' : (v.length > 200 ? v.substring(0, 200) : v);
    int count(Object? v) => v is int && v > 0 ? v : 0;
    return SrsRebuildManifest(
      collection: collection,
      dir: dir,
      supersedes: <SrsCollectionRef>[
        for (final Object? s in supersedes)
          if (s case {
            'collection': final String c,
            'dir': final String d,
          } when c != collection)
            (collection: c, dir: d)
          else
            throw const FormatException('rebuild manifest'),
      ],
      profileName: text(json['profile']),
      deviceName: text(json['device']),
      notes: count(json['notes']),
      reviews: count(json['reviews']),
      at: count(json['at']),
    );
  }
}

/// [refs] 的线上形状（清单与内核命令同一种）。
List<Map<String, Object?>> srsCollectionRefsJson(List<SrsCollectionRef> refs) =>
    <Map<String, Object?>>[
      for (final SrsCollectionRef r in refs)
        <String, Object?>{'collection': r.collection, 'dir': r.dir},
    ];

/// 读重建目录 [folder]（名字是 [dir]）里的清单；没有、坏的、半截的、过大的为 null。读失败原样抛。
Future<SrsRebuildManifest?> srsReadRebuildManifest(
  SyncAssetStore store,
  String folder,
  String dir,
) async {
  final AssetEntry? a = await store.findAsset(folder, kSrsRebuildManifestName);
  final Uint8List? bytes = a == null ? null : await srsReadSmallAsset(store, a);
  if (bytes == null) return null;
  try {
    return parseRemoteJson(
      kSrsRebuildManifestName,
      jsonDecode(utf8.decode(bytes)),
      (Object? json) => SrsRebuildManifest.parse(json, dir),
    );
  } on FormatException {
    return null;
  }
}

/// [store] 这个位置上全部有清单的重建库。
Future<List<SrsRebuildManifest>> srsListRebuilds(SyncAssetStore store) async {
  final String ns = await store.ensureNamespace(kSrsRebuiltNamespace);
  final List<SrsRebuildManifest> out = <SrsRebuildManifest>[];
  for (final AssetEntry e in await store.listChildren(ns)) {
    if (!e.isFolder || !srsIsRebuiltDir(e.name)) continue;
    final SrsRebuildManifest? m = await srsReadRebuildManifest(
      store,
      e.id,
      e.name,
    );
    if (m != null) out.add(m);
  }
  return out;
}

/// 本机绑在 [own] 上时该问用户要不要跟到 [found] 里的哪一份；没有为 null（纯函数）。[ownReplaced] = 本机记着被取代的集合
/// （`by` = 取代它的那个），也就是本机已经离开过的那些。
///
/// - 取代了 [own] 的才算；另有清单说它自己也被取代了的不算（跟最新一代）；
/// - 两台设备同时重建、都切换完了才看到对方：两份清单取代的是同一个库，目录名大的一边跟到小的那边（与内核
///   `collection_rebuild_receive` 同一条规则，两边不会互相跟）；
/// - 有几份时取目录名最小的，各设备选的相同。
SrsRebuildManifest? srsPickRebuild(
  List<SrsRebuildManifest> found, {
  required SrsCollectionRef own,
  required Map<String, String> ownReplaced,
}) {
  final Set<String> stale = <String>{
    ...ownReplaced.keys,
    for (final SrsRebuildManifest m in found)
      for (final SrsCollectionRef r in m.supersedes) r.collection,
  };
  bool replaces(SrsRebuildManifest m) {
    if (m.supersedes.any(
      (SrsCollectionRef r) => r.collection == own.collection,
    )) {
      return true;
    }
    return srsIsRebuiltDir(own.dir) &&
        m.dir.compareTo(own.dir) < 0 &&
        m.supersedes.any(
          (SrsCollectionRef r) => ownReplaced[r.collection] == own.collection,
        );
  }

  SrsRebuildManifest? best;
  for (final SrsRebuildManifest m in found) {
    if (m.collection == own.collection ||
        stale.contains(m.collection) ||
        !replaces(m)) {
      continue;
    }
    if (best == null || m.dir.compareTo(best.dir) < 0) best = m;
  }
  return best;
}

/// 位置上重建目录 [dir] 里缺清单就把 [build] 给的写上；已有（哪台设备写的无所谓）返回 false、不调 [build]。调用方保证本机
/// 已经切换到它。
Future<bool> srsPublishRebuildManifest(
  SyncAssetStore store,
  String dir,
  Future<SrsRebuildManifest> Function() build,
) async {
  final String folder = await store.ensureFolder(
    await store.ensureNamespace(kSrsRebuiltNamespace),
    dir,
  );
  if (await srsReadRebuildManifest(store, folder, dir) != null) return false;
  final SrsRebuildManifest manifest = await build();
  // 允许同名多文件的后端（Google Drive）：坏的那份先删。
  final AssetEntry? bad = await store.findAsset(
    folder,
    kSrsRebuildManifestName,
  );
  if (bad != null) await store.deleteAsset(bad.id);
  await store.putJsonAsset(folder, kSrsRebuildManifestName, manifest.toJson());
  return true;
}
