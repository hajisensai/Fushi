import 'dart:io';

import 'package:fushi_cli/owner_only_file.dart';
import 'package:fushi_core/entity_write_gate.dart';

/// 同一个文件的写入排队：临时文件同名，交错写会互删对方的。
final EntityWriteGate<String> _writes = EntityWriteGate<String>();

/// 服务端写凭据文件的入口：[replaceOwnerOnlyFile]，同一个文件的并发写按调用顺序排队。
Future<void> writeOwnerOnlyFile(File target, String contents) => _writes.run(
  target.absolute.path,
  () => replaceOwnerOnlyFile(target, contents),
);
