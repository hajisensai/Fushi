import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:fushi_engine/sync/fushi_remote_lookup_service.dart'
    show kRemoteLookupDictionaryConfigAppliedField;

/// `/api/lookup/dictionary` 的一份回包，已经解码并成形（结果文档已由词条反建）。
///
/// 回包的**唯一**解码点是 [decodeRemoteDictionaryLookupReply]：整段响应字节进去，
/// 成品出来。UI isolate 上不再对这个端点的回包 `jsonDecode`。
class RemoteDictionaryLookupReply {
  const RemoteDictionaryLookupReply({
    required this.result,
    required this.dictionaryConfigApplied,
    required this.stylesRevision,
    required this.styles,
  });

  /// 查词结果；host 回了「没有结果」（`type` 不是 `dictionaryResult`、没有 `result`）
  /// 时为 null。
  final DictionarySearchResult? result;

  /// host 是否按请求方的词典选择查的（[kRemoteLookupDictionaryConfigAppliedField]）。
  final bool dictionaryConfigApplied;

  /// host 词典样式的指纹（BUG-3425）；老 host 不回时为 null。
  final String? stylesRevision;

  /// host 随回包附上的词典样式正文（只在指纹变了时才有）；没有时为 null。
  final Map<String, String>? styles;
}

/// 回包字节数达到这个值时在后台 isolate 里解码成形（取值与理由见
/// [kDictionarySearchResultIsolateThreshold]）；更小的回包 isolate 往返比解码本身贵，
/// 就地做。
const int kRemoteLookupReplyIsolateThreshold =
    kDictionarySearchResultIsolateThreshold;

/// 把 `/api/lookup/dictionary` 的响应字节解码成 [RemoteDictionaryLookupReply]：
/// UTF-8 → JSON → 结果对象（词条反序列化 + 文档反建）一步做完。字节数达到
/// [isolateThreshold] 时整段字节以 [TransferableTypedData] 交给后台 isolate，回来的
/// 是成品。
///
/// 响应体不是 JSON 对象、或结构不对（对端回了坏数据）时返回 null——由传输层当作
/// 「这个候选的回包不可用」换下一个候选。
Future<RemoteDictionaryLookupReply?> decodeRemoteDictionaryLookupReply(
  Uint8List body, {
  int isolateThreshold = kRemoteLookupReplyIsolateThreshold,
}) {
  if (body.length < isolateThreshold) {
    return Future<RemoteDictionaryLookupReply?>.value(
      remoteDictionaryLookupReplyFromBytes(body),
    );
  }
  final TransferableTypedData bytes = TransferableTypedData.fromList(
    <Uint8List>[body],
  );
  return runIsolateWithRoots<RemoteDictionaryLookupReply?>(
    _decodeEntry(bytes),
    debugName: 'decodeRemoteDictionaryLookupReply',
  );
}

/// 入口闭包单独造：只捕获这一份可发送的字节。
RemoteDictionaryLookupReply? Function() _decodeEntry(
  TransferableTypedData bytes,
) =>
    () =>
        remoteDictionaryLookupReplyFromBytes(bytes.materialize().asUint8List());

/// [decodeRemoteDictionaryLookupReply] 的同步本体（后台 isolate 里跑的就是它）。
RemoteDictionaryLookupReply? remoteDictionaryLookupReplyFromBytes(
  Uint8List body,
) {
  final Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(body));
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final Map<String, dynamic> json = Map<String, dynamic>.from(decoded);
  final Object? revision = json['dictionaryStylesRevision'];
  final Object? styles = json['dictionaryStyles'];
  final Object? resultJson = json['result'];
  DictionarySearchResult? result;
  if (json['type'] == 'dictionaryResult' && resultJson is Map) {
    try {
      // 与查词历史、伴屏同一个反序列化入口。
      result = DictionarySearchResult.fromMap(
        Map<String, dynamic>.from(resultJson),
      );
    } on FormatException {
      // 结构不对（对端坏数据）：这份回包不可用。
      return null;
    }
  }
  return RemoteDictionaryLookupReply(
    result: result,
    dictionaryConfigApplied:
        json[kRemoteLookupDictionaryConfigAppliedField] == true,
    stylesRevision: revision is String ? revision : null,
    styles: styles is Map
        ? <String, String>{
            for (final MapEntry<Object?, Object?> e in styles.entries)
              if (e.key is String && e.value is String)
                e.key! as String: e.value! as String,
          }
        : null,
  );
}
