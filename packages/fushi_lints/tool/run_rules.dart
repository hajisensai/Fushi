// 在自己的进程里跑 fushi_lints 的全部规则，不起分析服务器（lib/src/host/plugin_host.dart）。
//
//   dart packages/fushi_lints/tool/run_rules.dart --sdk=<Dart SDK> --out=<文件> [路径...]
//
// 平时由 fushi/tool/analyze.dart 调用，它把这里的诊断和分析器自己的合成一份结果；路径不给
// 就是当前目录。[--out] 写一份 JSON（见 [encodeHostResult]）。退出码只说跑没跑成：0 = 每个
// 该跑的文件都跑过规则（有没有诊断都是 0），70 = 没有结论，原因在 stderr。
import 'dart:io';

import 'package:analysis_server_plugin/plugin.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:fushi_lints/main.dart';
import 'package:fushi_lints/src/gate/repo_checks.dart' show pluginName;
import 'package:fushi_lints/src/host/host_report.dart';
import 'package:fushi_lints/src/host/plugin_host.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  String? option(String name) => args
      .where((String a) => a.startsWith('$name='))
      .map((String a) => a.substring(name.length + 1))
      .firstOrNull;
  final String? sdk = option('--sdk');
  final String? out = option('--out');
  final List<String> paths = <String>[
    for (final String a in args)
      if (!a.startsWith('--')) a,
  ];
  if (sdk == null || out == null) {
    stderr.writeln('run_rules: --sdk=<Dart SDK> 与 --out=<文件> 必须给');
    exit(64);
  }
  try {
    final PluginHostResult result = await runPluginRules(
      resourceProvider: PhysicalResourceProvider.INSTANCE,
      sdkPath: p.normalize(p.absolute(sdk)),
      plugins: <String, Plugin>{pluginName: plugin},
      included: <String>[
        for (final String path in paths.isEmpty ? <String>['.'] : paths)
          p.normalize(p.absolute(path)),
      ],
    );
    File(out).writeAsStringSync(encodeHostResult(result));
  } on PluginHostFailure catch (e) {
    stderr.writeln('fushi_lints: 规则没有跑完，这次没有结论\n$e');
    exit(70);
  }
  // 分析驱动还挂着定时器，不等它们。
  exit(0);
}
