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
import 'package:fushi_engine/sync/sync_asset_store.dart';

/// 位置 [s] 上任何一个集合目录声明了加密（任一代的 `meta.json` 带 `kdf`）或有密封媒体。`kdf` = 找到的第一份能用的加密
/// 参数（问用户口令时要）；`unreadable` = 有 meta 读不出来的那份（路径），这时说不清加不加密。
Future<({bool sealed, SrsKdf? kdf, String? unreadable})> srsSiblingSeal(
  SyncAssetStore s,
) async {
  bool sealed = false;
  String? unreadable;
  for (final String ns in kSrsNamespaces) {
    for (final AssetEntry dir in await s.listChildren(
      await s.ensureNamespace(ns),
    )) {
      if (!dir.isFolder) continue;
      for (final AssetEntry root in await s.listChildren(dir.id)) {
        if (!root.isFolder ||
            (root.name != kSrs4Root && root.name != kSrsSync2Folder)) {
          continue;
        }
        for (final AssetEntry e in await s.listChildren(root.id)) {
          if (e.isFolder) {
            sealed = sealed || e.name == kSrsSealedMediaFolder;
            continue;
          }
          if (e.name != 'meta.json') continue;
          final Uint8List? bytes = await srsReadSmallAsset(s, e);
          try {
            final Object? meta = bytes == null
                ? null
                : jsonDecode(utf8.decode(bytes));
            if (meta is! Map) throw const FormatException('not an object');
            final Object? kdf = meta['kdf'];
            if (kdf == null) continue;
            sealed = true;
            if (kdf is Map) {
              return (
                sealed: true,
                kdf: SrsKdf.fromJson(kdf.cast<String, Object?>()),
                unreadable: null,
              );
            }
          } on FormatException {
            if (!sealed) unreadable ??= '${dir.name}/${root.name}/meta.json';
          }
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
