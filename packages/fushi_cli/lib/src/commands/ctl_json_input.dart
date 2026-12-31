/// 命令行给一份 JSON 的统一写法：`--set-json` 直接给，或 `--set-file` 从文件读。
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';

import 'package:fushi_cli/src/cli_output.dart' show tr;
import 'package:fushi_cli/src/ctl_commands.dart';

void addJsonInputOptions(
  ArgParser parser, {
  required String fileHelp,
  required String jsonHelp,
}) {
  parser
    ..addOption('set-file', help: fileHelp)
    ..addOption('set-json', help: jsonHelp);
}

/// 解出来的 JSON；两个选项都没给返回 null。都给、读不了、不是合法 JSON 抛 [CtlUsageError]。
({Object? value})? readJsonInput(CtlCommandContext context) {
  final String? file = context.option('set-file');
  final String? json = context.option('set-json');
  if (file == null && json == null) return null;
  if (file != null && json != null) {
    throw CtlUsageError(
      tr('--set-file 与 --set-json 二选一', 'Give --set-file or --set-json'),
    );
  }
  final String text;
  try {
    text = json ?? File(ctlAbsolutePath(file!)).readAsStringSync();
  } on FileSystemException catch (e) {
    throw CtlUsageError(
      tr('读不了 $file：${e.message}', 'Cannot read $file: ${e.message}'),
    );
  }
  try {
    return (value: jsonDecode(text));
  } on FormatException catch (e) {
    throw CtlUsageError(
      tr('不是合法 JSON：${e.message}', 'Not valid JSON: ${e.message}'),
    );
  }
}
