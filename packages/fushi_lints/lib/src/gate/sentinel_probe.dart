import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../sentinel.dart';
import 'repo_checks.dart';

/// 拿一次 `dart analyze --format=machine` 的输出和 [probe] 对账；一致返回 null，
/// 否则返回一句话说明哪里不对。
///
/// [registered] 是门自己这份源码里的全部规则名：和哨兵报回来的注册表不一致，
/// 说明分析服务器里跑的不是当前这份插件源码（旧编译产物）。
String? sentinelMismatch(
  String analyzeOutput,
  MountProbe probe,
  List<String> registered,
) {
  final String codeField = '|${FushiLintsLoaded.ruleName.toUpperCase()}|';
  final List<SentinelReport> reports = <SentinelReport>[
    for (final String line in const LineSplitter().convert(analyzeOutput))
      if (line.contains(codeField))
        // machine 格式的最后一个字段是消息；哨兵消息里没有 `|`。
        ?SentinelReport.parse(line.substring(line.lastIndexOf('|') + 1)),
  ];
  final String where = '${probe.mount.dir}（探针 ${probe.file}）';
  if (reports.isEmpty) {
    return '$where: analyze 输出里没有 ${FushiLintsLoaded.ruleName}——插件没有加载，'
        '这个包里的全部 fushi_lints 规则都没在跑';
  }
  final SentinelReport report = reports.first;
  if (report.file != probe.file) {
    return '$where: 插件把这个文件换算成了 `${report.file}`，规则按仓库相对路径判'
        '作用域与豁免，换算不对就整条静默跳过';
  }
  final List<String> applies = report.applies.toList()..sort();
  if (applies.join(',') != probe.applies.join(',')) {
    return '$where: 插件里对它生效的规则是 [${applies.join(', ')}]，'
        '按当前源码应为 [${probe.applies.join(', ')}]';
  }
  final List<String> rules = report.rules.toList()..sort();
  final List<String> expected = registered.toList()..sort();
  if (rules.join(',') != expected.join(',')) {
    return '$where: 插件注册的规则是 [${rules.join(', ')}]，'
        '当前源码是 [${expected.join(', ')}]——分析服务器跑的不是这份源码';
  }
  return null;
}

/// 在 [probe] 的挂载点带着哨兵环境变量跑一次 `dart analyze`，对账；通过返回
/// null。跑不完（[timeout]）、起不来都算不通过：这道门存在的意义就是不让
/// 「没有诊断」被当成「没有问题」。
Future<String?> runSentinel(
  Directory repoRoot,
  MountProbe probe,
  List<String> registered, {
  Duration timeout = const Duration(minutes: 15),
}) async {
  final Process process = await Process.start(
    Platform.resolvedExecutable,
    <String>[
      'analyze',
      '--format=machine',
      p.joinAll(<String>[repoRoot.path, ...probe.file.split('/')]),
    ],
    workingDirectory: p.joinAll(<String>[
      repoRoot.path,
      ...probe.mount.dir.split('/'),
    ]),
    environment: <String, String>{FushiLintsLoaded.envVar: '1'},
  );
  final Future<String> out = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  final Future<String> err = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .join();
  final int? exit = await process.exitCode
      .then<int?>((int code) => code)
      .timeout(
        timeout,
        onTimeout: () {
          process.kill();
          return null;
        },
      );
  if (exit == null) {
    return '${probe.mount.dir}: dart analyze 在 ${timeout.inMinutes} 分钟内没有跑完'
        '（探针 ${probe.file}）';
  }
  final String output = '${await out}\n${await err}';
  final String? mismatch = sentinelMismatch(output, probe, registered);
  if (mismatch == null) return null;
  return '$mismatch\n--- dart analyze (exit $exit) ---\n${output.trim()}';
}
