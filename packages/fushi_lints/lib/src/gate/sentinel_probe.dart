import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../sentinel.dart';
import 'repo_checks.dart';

/// 从 `dart analyze --format=machine` 的输出里取出哨兵诊断：
/// 被分析文件的绝对路径（已规范化）→ 插件报回的实况。
///
/// machine 格式一行是 `严重度|类型|CODE|路径|行|列|长度|消息`，字段里的 `\` 与 `|`
/// 用反斜杠转义；哨兵消息本身不含这两个字符。
Map<String, SentinelReport> parseSentinels(String analyzeOutput) {
  final String code = FushiLintsLoaded.ruleName.toUpperCase();
  final Map<String, SentinelReport> reports = <String, SentinelReport>{};
  for (final String line in const LineSplitter().convert(analyzeOutput)) {
    final List<String> fields = _machineFields(line);
    if (fields.length < 8 || fields[2] != code) continue;
    final SentinelReport? report = SentinelReport.parse(fields[7]);
    if (report != null) reports[_canonical(fields[3])] = report;
  }
  return reports;
}

List<String> _machineFields(String line) {
  final List<String> fields = <String>[];
  final StringBuffer current = StringBuffer();
  for (int i = 0; i < line.length; i++) {
    final String c = line[i];
    if (c == r'\' && i + 1 < line.length) {
      current.write(line[++i]);
    } else if (c == '|') {
      fields.add(current.toString());
      current.clear();
    } else {
      current.write(c);
    }
  }
  return fields..add(current.toString());
}

String _canonical(String path) {
  final String normalized = p.normalize(p.absolute(path));
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

/// 拿 [reports] 和 [probe] 对账；一致返回 null，否则返回一句话说明哪里不对。
///
/// [probeFile] 是探针文件的绝对路径。[registered] 是门自己这份源码里的全部规则
/// 名：和哨兵报回来的注册表不一致，说明分析服务器里跑的不是当前这份插件源码
/// （旧编译产物）。
String? sentinelMismatch(
  Map<String, SentinelReport> reports,
  MountProbe probe,
  String probeFile,
  List<String> registered,
) {
  final String where = '${probe.mount.dir}（探针 ${probe.file}）';
  final SentinelReport? report = reports[_canonical(probeFile)];
  if (report == null) {
    return '$where: analyze 输出里没有它的 ${FushiLintsLoaded.ruleName}——插件没有'
        '加载，这个包里的全部 fushi_lints 规则都没在跑';
  }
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

/// 带着哨兵环境变量对 [probes] 的探针文件跑一次 `dart analyze`（一个分析服务器
/// 进程分析全部探针：每个文件按它所在包的 `analysis_options.yaml` 决定挂不挂
/// 插件，和分别进各包跑等价，只起一次服务器），逐个对账，返回不通过的说明。
///
/// 跑不完（[timeout]）也算不通过：这道门存在的意义就是不让「没有诊断」被当成
/// 「没有问题」。
Future<List<String>> runSentinel(
  Directory repoRoot,
  List<MountProbe> probes,
  List<String> registered, {
  Duration timeout = const Duration(minutes: 20),
}) async {
  if (probes.isEmpty) return <String>[];
  String absolute(MountProbe probe) =>
      p.joinAll(<String>[repoRoot.path, ...probe.file.split('/')]);
  final Process process = await Process.start(
    Platform.resolvedExecutable,
    <String>['analyze', '--format=machine', ...probes.map(absolute)],
    workingDirectory: repoRoot.path,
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
    return <String>[
      'dart analyze 在 ${timeout.inMinutes} 分钟内没有跑完，哨兵无法确认'
          '（探针：${probes.map((MountProbe probe) => probe.file).join(', ')}）',
    ];
  }
  final String output = '${await out}\n${await err}';
  final Map<String, SentinelReport> reports = parseSentinels(output);
  final List<String> failures = <String>[
    for (final MountProbe probe in probes)
      ?sentinelMismatch(reports, probe, absolute(probe), registered),
  ];
  if (failures.isNotEmpty) {
    failures.add('--- dart analyze (exit $exit) ---\n${output.trim()}');
  }
  return failures;
}
