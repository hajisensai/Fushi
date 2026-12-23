/// 同步命令回包的取值（内核 `ffsrs_store_sync2` 的应答）：全部经 [parseContract]。
///
/// 回包的形状由同一仓库里的两侧代码约定，对不上是编程错误（`InvariantError`），这一轮就此中断、什么都不再写；它不是
/// 「位置上的数据坏了」。回包里原样带着位置上内容的字段（例如加密参数 `kdf`）不可信，不走这里：由它自己的解析抛
/// [FormatException]（`SrsKdf.fromJson`、`SrsLocationSeal`）。
library;

import 'package:fushi_core/fushi_core.dart' show parseContract;

/// 回包里的一个值，类型必须是 [T]（可空的写 `T?`）；[what] = 哪条命令的哪个字段。
T srsReply<T>(String what, Object? value) =>
    parseContract(what, value, (Object? v) => v as T);

/// 回包里的一个列表；没有这个字段为空。
List<Object?> srsReplyList(String what, Object? value) => parseContract(
  what,
  value,
  (Object? v) => (v as List<Object?>?) ?? const <Object?>[],
);

/// 回包里的一个字符串列表（路径、文件名）；没有这个字段为空。
List<String> srsReplyStrings(String what, Object? value) => parseContract(
  what,
  value,
  (Object? v) => <String>[
    for (final Object? e in (v as List<Object?>?) ?? const <Object?>[])
      e! as String,
  ],
);
