/// 内核 `entity_views` 的视图（native/fushi_fsrs/src/store/gen4/cmd/views.rs 文件头）：每个实体（一个别名类）的
/// 身份记录、按类判定活着的修改记录、与一个随内容变的版本标签。本机 [SrsDbStore.entityViews] 交出它。
///
/// 远程复习的主机用它两样东西：`tag` 当实体视图的版本标签（笔记类型引用、牌组树标签——客户端据此判断缓存还新不新），
/// `edits` 答「某个实体的修改记录」。实体的视图本身不经它搬：搬内核读命令算好的 `SrsKernelView`
/// （fushi_srs 的 register_kernel.dart），客户端不再拿这里的原料重新物化。
///
/// 不依赖 Flutter：app 与无头服务端共用。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_srs/fushi_srs.dart' show SrsEditItem;

/// `entity_views` 一次最多点名的 ID 数（内核 `cmd/identity.rs` `LOOKUP_MAX`，与 `canonical_ids` 同一上限）：多了由
/// 调用方分批。
const int kSrsEntityViewsBatchMax = 4096;

/// 一个实体（一个别名类）的视图：[id] 是规范 ID，[tag] 是视图字节的 blake3 前 16 字节（hex，视图一变它必变），
/// [json] 是视图的规范 JSON 文本（原样搬，不再编码）。
class SrsEntityView {
  const SrsEntityView(this.id, this.tag, this.json);

  final String id;
  final String tag;
  final String json;

  @override
  bool operator ==(Object other) =>
      other is SrsEntityView &&
      other.id == id &&
      other.tag == tag &&
      other.json == json;

  @override
  int get hashCode => Object.hash(id, tag, json);

  @override
  String toString() => 'SrsEntityView($id, $tag)';
}

/// 视图 JSON 解开后的对象；不是对象、`id` 与 [view] 的不一致一律 [FormatException]。
Map<String, Object?> _decoded(SrsEntityView view) {
  final Object? decoded = jsonDecode(view.json);
  if (decoded is! Map<String, Object?>) {
    throw const FormatException('entity view: not an object');
  }
  if (decoded['id'] != view.id) {
    throw FormatException('entity view: id ${decoded['id']} != ${view.id}');
  }
  return decoded;
}

/// 视图里的修改记录（`[[行 JSON, 服务器时刻 | null], …]`），与本机读 `read edits` 的同一份原文。不合形一律
/// [FormatException]。
List<SrsEditItem> srsEntityViewEdits(SrsEntityView view) =>
    _editsOf(_decoded(view)['edits']);

List<SrsEditItem> _editsOf(Object? edits) {
  if (edits is! List<Object?>) {
    throw const FormatException('entity view: edits is not a list');
  }
  return <SrsEditItem>[
    for (final Object? e in edits)
      if (e case [final String row, final int? serverTime])
        SrsEditItem.stored(Uint8List.fromList(utf8.encode(row)), serverTime)
      else
        throw const FormatException('entity view: bad edit row'),
  ];
}
