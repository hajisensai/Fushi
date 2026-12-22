/// 复习库安全重建的恢复发现协议（拍板 pr5320-ask2）：一台设备重建并切换完之后，别的设备怎么知道、该不该跟。
///
/// 重建出来的集合在独立的命名空间 [kSrsRebuiltNamespace] 里（旧客户端看不见）。它的目录里有一份清单
/// `rebuild.json`：「集合 `collection`（目录 `dir`）取代了 `supersedes` 里的这些集合」。清单**只在有设备已经切换过去之后**
/// 才写，所以有清单 = 库是完整的；没有清单的目录是别人正在建的，谁都不该用。
///
/// 清单从持久状态派生（内核 `collection_rebuild_state` 的 `superseded` 里 `by` 是本机现在这个集合的那些），每轮同步成功后缺了就补
/// （[srsPublishRebuildManifest]）：切换之后、写清单之前进程没了，下一轮照样补上；后来才加的位置也会有。
///
/// 同步位置不可信，谁都可能放一份：清单由写它的设备用自己的钥匙签名，验签、签它的人本机信不信都由内核判
/// （`collection_rebuild_offer`）。验不过的当没有；验过了也只是一份**提议**：收下来的内容里每个作者都要是本机信任的设备、本机没有
/// 它缺的东西，才不用再问（`collection_rebuild_check`）。旧库总是保留着。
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

/// 清单的签名：[body] = 签过的正文（JSON 文本，逐字节），[key] = 签它的设备的公钥，[sig] = 签名（十六进制）。
typedef SrsRebuildSignature = ({String body, String key, String sig});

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
    this.signature,
    this.authorTrusted = false,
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

  /// 从位置上读来的有；本机刚切换过去、自己拼的为 null。
  final SrsRebuildSignature? signature;

  /// 签它的是本机现在的库里信任的设备（内核判的，不来自清单）。
  final bool authorTrusted;

  SrsRebuildManifest withTrust(bool trusted) => SrsRebuildManifest(
    collection: collection,
    dir: dir,
    supersedes: supersedes,
    profileName: profileName,
    deviceName: deviceName,
    notes: notes,
    reviews: reviews,
    at: at,
    signature: signature,
    authorTrusted: trusted,
  );

  /// 要签的正文。
  Map<String, Object?> toJson() => <String, Object?>{
    'collection': collection,
    'dir': dir,
    'supersedes': srsCollectionRefsJson(supersedes),
    'profile': profileName,
    'device': deviceName,
    'notes': notes,
    'reviews': reviews,
    'at': at,
  };

  /// 清单文件的内容。
  static Map<String, Object?> fileJson(SrsRebuildSignature s) =>
      <String, Object?>{'v': 1, 'body': s.body, 'key': s.key, 'sig': s.sig};

  /// 内核记着的一份（`{body, key, sig}`，验过签）。
  static SrsRebuildManifest fromSigned(Object file) {
    final Object? body = jsonDecode(
      (file as Map<Object?, Object?>)['body']! as String,
    );
    return parse(file, (body! as Map<Object?, Object?>)['dir']! as String);
  }

  /// 解析放在目录 [dir] 里的一份；形状不对、写的目录名与实际所在的对不上都抛 [FormatException]。签名还没验（[signature]）。
  static SrsRebuildManifest parse(Object? file, String dir) {
    if (file is! Map) throw const FormatException('rebuild manifest');
    final (Object? body, Object? key, Object? sig) = (
      file['body'],
      file['key'],
      file['sig'],
    );
    if (body is! String || key is! String || sig is! String) {
      throw const FormatException('rebuild manifest');
    }
    final Object? json = jsonDecode(body);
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
      profileName: srsRebuildText(json['profile']),
      deviceName: srsRebuildText(json['device']),
      notes: count(json['notes']),
      reviews: count(json['reviews']),
      at: count(json['at']),
      signature: (body: body, key: key, sig: sig),
    );
  }
}

/// 别的设备自报的名字：不可信，截到能显示的长度。
String srsRebuildText(Object? v) =>
    v is! String ? '' : (v.length > 200 ? v.substring(0, 200) : v);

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
    return parseRemoteJson<SrsRebuildManifest>(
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

/// 位置上重建目录 [dir] 里缺清单就把 [build] 给的写上；已有一份算数的（[accept]：验得过、签它的是信任的设备）返回 false、不调
/// [build]，不算数的换掉。调用方保证本机已经切换到它。
Future<bool> srsPublishRebuildManifest(
  SyncAssetStore store,
  String dir,
  Future<SrsRebuildSignature> Function() build, {
  required Future<bool> Function(SrsRebuildManifest manifest) accept,
}) async {
  final String folder = await store.ensureFolder(
    await store.ensureNamespace(kSrsRebuiltNamespace),
    dir,
  );
  final SrsRebuildManifest? have = await srsReadRebuildManifest(
    store,
    folder,
    dir,
  );
  if (have != null && await accept(have)) return false;
  final SrsRebuildSignature signed = await build();
  // 允许同名多文件的后端（Google Drive）：坏的那份先删。
  final AssetEntry? bad = await store.findAsset(
    folder,
    kSrsRebuildManifestName,
  );
  if (bad != null) await store.deleteAsset(bad.id);
  await store.putJsonAsset(
    folder,
    kSrsRebuildManifestName,
    SrsRebuildManifest.fileJson(signed),
  );
  return true;
}
