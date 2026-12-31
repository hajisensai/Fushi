import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/src/ctl_commands.dart';

/// 读 `--<option>` 指的 JSON 文件：带 [listKey] 数组（及可选的 [keys]）的对象，或直接就是
/// 那个数组。多余的键照报错，免得写错键名的内容被悄悄丢掉。
Map<String, Object?> readJsonFileInput(
  String? path, {
  required String option,
  required String listKey,
  Set<String> keys = const <String>{},
}) {
  if (path == null || path.trim().isEmpty) {
    throw CtlUsageError('缺少 --$option <json 文件>');
  }
  final File file = File(ctlAbsolutePath(path));
  if (!file.existsSync()) throw CtlUsageError('文件不存在：$path');
  final Object? decoded;
  try {
    decoded = jsonDecode(file.readAsStringSync());
  } on FormatException catch (e) {
    throw CtlUsageError('不是合法的 JSON：$path（${e.message}）');
  }
  final Map<String, Object?> input = switch (decoded) {
    final List<Object?> list => <String, Object?>{listKey: list},
    final Map<String, Object?> map => map,
    _ => throw CtlUsageError('JSON 必须是对象或数组：$path'),
  };
  final Set<String> unknown = input.keys.toSet()
    ..removeAll(<String>{listKey, ...keys});
  if (unknown.isNotEmpty) {
    throw CtlUsageError(
      '不认识的键 ${unknown.join(', ')}（只认 ${<String>[listKey, ...keys].join(' / ')}）：$path',
    );
  }
  final Object? list = input[listKey];
  if (list != null && (list is! List || list.any((Object? e) => e is! Map))) {
    throw CtlUsageError('$listKey 必须是对象数组：$path');
  }
  if (input.isEmpty) throw CtlUsageError('文件里没有内容：$path');
  return input;
}
