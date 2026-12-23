/// 一个位置上**别的集合**有没有加密。
///
/// 本机按集合记「这个位置加密过」（[srsLocationSealed]），判不出别的集合：重建出来的库在独立命名空间里从一个空目录开始，
/// 位置上旧库是加密的而本机恰好没见过（别的设备开的、那时这个位置在本机是关着的）时，本机会给它建一份明文 meta，等于把加密
/// 内容明着再放一份。所以重建库第一次在一个位置上立根之前先看这里（[srsRebuiltPlainGate]；重建任务的准备也看）。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:fushi_engine/srs/sync2/srs_v1_fence.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';

/// 一个集合根（`v2/` / `v3/` / `v4/`）此刻加不加密。
enum SrsRootSeal {
  /// 看得清，是明文。
  plain,

  /// 声明了加密（`meta.json` 的 `kdf`）、有密封媒体，或段是密封的（`kdf` 可能被旧版本整份重写丢了）。
  sealed,

  /// 有内容却说不清：`meta.json` 没有 / 读不出，段列得到却读不到或认不出。一律当不能写明文。
  unknown,
}

/// 段文件（原生段 / 转发件 / 重切件 / 承袭段，协议 3 与 4）的魔数：都是 `魔数[4] | 版本 | flags` 开头，flags 的 bit0 = 对
/// 它所在的位置密封（内核 `sealed_at_location`）。
const Set<String> _kSrsSegmentMagics = <String>{
  'FSG4',
  'FRL4',
  'FRX4',
  'FSH4',
  'FSG2',
  'FSRL',
};

/// 媒体清单（`mf-*.bin`，内核 `gen4/manifest.rs`）：按协议在加密位置上也不加密，说明不了什么。
const String _kSrsMediaManifestMagic = 'FMF4';

/// 集合根 [root] 加不加密；[what] = 说得清楚的依据 / 说不清的那个文件，`kdf` = 能用的加密参数。
///
/// 段只看每台设备每一类（`seg-` / `rly-` / `hrt-`…）名字最大的那个：开加密之后写的段都是密封的。
Future<({SrsRootSeal seal, SrsKdf? kdf, String what})> srsRootSeal(
  SrsLocationStore root,
) async {
  ({SrsRootSeal seal, SrsKdf? kdf, String what}) answer(
    SrsRootSeal seal,
    String what, [
    SrsKdf? kdf,
  ]) => (seal: seal, kdf: kdf, what: what);
  final Uint8List? bytes = await root.get('meta.json');
  Map<String, Object?>? meta;
  if (bytes != null) {
    try {
      final Object? j = jsonDecode(utf8.decode(bytes));
      if (j is Map) meta = j.cast<String, Object?>();
    } on FormatException {
      // 当读不出处理。
    }
  }
  final Object? kdf = meta?['kdf'];
  if (kdf != null) {
    SrsKdf? usable;
    try {
      if (kdf is Map) usable = SrsKdf.fromJson(kdf.cast<String, Object?>());
    } on FormatException {
      // 认不出参数也是加密的。
    }
    return answer(SrsRootSeal.sealed, 'meta.json', usable);
  }
  if ((await root.list(kSrsSealedMediaFolder)).isNotEmpty) {
    return answer(SrsRootSeal.sealed, kSrsSealedMediaFolder);
  }
  String? unknown = meta == null ? 'meta.json' : null;
  for (final SrsLocationEntry d in await root.list('devices')) {
    if (!d.isFolder) continue;
    final Map<String, String> last = <String, String>{};
    for (final SrsLocationEntry f in await root.list('devices/${d.name}')) {
      if (f.isFolder || !f.name.endsWith('.bin')) continue;
      final String kind = f.name.split('-').first;
      if (f.name.compareTo(last[kind] ?? '') > 0) last[kind] = f.name;
    }
    for (final String name in last.values) {
      final String path = 'devices/${d.name}/$name';
      final Uint8List? head = await root.get(path);
      final String magic = head == null || head.length < 6
          ? ''
          : latin1.decode(head.sublist(0, 4));
      if (magic == _kSrsMediaManifestMagic) continue;
      if (head == null || !_kSrsSegmentMagics.contains(magic)) {
        unknown ??= path;
      } else if (head[5] & 1 != 0) {
        return answer(SrsRootSeal.sealed, path);
      }
    }
  }
  return unknown == null
      ? answer(SrsRootSeal.plain, 'meta.json')
      : answer(SrsRootSeal.unknown, unknown);
}

/// 位置 [s] 上任何一个集合目录有没有加密的（[srsRootSeal]）。`kdf` = 找到的第一份能用的加密参数（问用户口令时要）；
/// `unreadable` = 说不清的那份（路径）。
Future<({bool sealed, SrsKdf? kdf, String? unreadable})> srsSiblingSeal(
  SyncAssetStore s,
) async {
  bool sealed = false;
  String? unreadable;
  for (final String ns in kSrsNamespaces) {
    final Set<String> dirs = <String>{
      for (final AssetEntry e in await s.listChildren(
        await s.ensureNamespace(ns),
      ))
        if (e.isFolder && srsNamespaceOfDir(e.name) == ns) e.name,
    };
    for (final String dir in dirs) {
      SrsLocationStore at(String folder) => SrsAssetLocationStore(
        store: s,
        profileUid: dir,
        locationDir: dir,
        folder: folder,
      );
      for (final String folder in const <String>[
        kSrs4Root,
        kSrsSync2Folder,
        kSrsSync2V1Folder,
      ]) {
        final SrsLocationStore root = at(folder);
        if ((await root.list('')).isEmpty) continue;
        if (folder != kSrs4Root) {
          // 换代之后旧根只剩围栏：加不加密看新根；新根不见了就说不清。
          final Uint8List? meta = await root.get('meta.json');
          if (folder == kSrsSync2Folder
              ? srsIsOldRootFence(meta)
              : meta != null && srsDecodeV1Fence(meta) != null) {
            final String next = folder == kSrsSync2Folder
                ? kSrs4Root
                : kSrsSync2Folder;
            if ((await at(next).list('')).isEmpty) unreadable ??= '$dir/$next';
            continue;
          }
        }
        final ({SrsRootSeal seal, SrsKdf? kdf, String what}) r =
            await srsRootSeal(root);
        switch (r.seal) {
          case SrsRootSeal.plain:
            break;
          case SrsRootSeal.unknown:
            unreadable ??= '$dir/$folder/${r.what}';
          case SrsRootSeal.sealed:
            if (r.kdf != null) {
              return (sealed: true, kdf: r.kdf, unreadable: null);
            }
            sealed = true;
        }
      }
    }
  }
  return (sealed: sealed, kdf: null, unreadable: unreadable);
}

/// 平时一轮同步开头：重建库（目录 [dir]，新根 [root]）还没在这个位置上立根、本机又没有密钥时，先看这里别的集合。不能写就
/// 返回带错误的报告（[kSrsSync2NeedsKey] / [kSrsSync2MetaUnavailable]），可以照常跑返回 null。
Future<SrsSync2Report?> srsRebuiltPlainGate(
  SyncAssetStore store,
  String dir,
  SrsLocationStore root, {
  required SrsLocationKey? key,
}) async {
  if (key != null || !srsIsRebuiltDir(dir)) return null;
  if (await root.get('meta.json') != null) return null;
  final ({bool sealed, SrsKdf? kdf, String? unreadable}) s =
      await srsSiblingSeal(store);
  if (!s.sealed && s.unreadable == null) return null;
  return SrsSync2Report()
    ..locationDir = dir
    ..kdf = s.kdf
    ..error = s.sealed ? kSrsSync2NeedsKey : kSrsSync2MetaUnavailable;
}
