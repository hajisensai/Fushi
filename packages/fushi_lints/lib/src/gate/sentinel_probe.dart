import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../ratchet.dart';
import '../sentinel.dart';
import 'repo_checks.dart';

/// 插件在一个文件上报回来的实况。
final class ProbeReport {
  /// 哨兵 `fushi_lints_loaded`；没有 = 插件没在这个文件上跑。
  SentinelReport? loaded;

  /// 报了 `<规则名>_active` 的规则：真的在这个文件上执行了的规则。
  final Set<String> active = <String>{};
}

/// 从 `dart analyze --format=machine` 的输出里取出哨兵与各规则的「在跑」诊断：
/// 被分析文件的绝对路径（已规范化）→ 插件报回的实况。
///
/// machine 格式一行是 `严重度|类型|CODE|路径|行|列|长度|消息`，字段里的 `\` 与 `|`
/// 用反斜杠转义；哨兵消息本身不含这两个字符。
Map<String, ProbeReport> parseSentinels(String analyzeOutput) =>
    _reportsOf(<({String code, String file, String message})>[
      for (final String line in const LineSplitter().convert(analyzeOutput))
        if (_machineFields(line) case final List<String> f when f.length >= 8)
          (code: f[2].toLowerCase(), file: f[3], message: f[7]),
    ]);

/// 同一件事，从 `tool/run_rules.dart` 写的 JSON（`lib/src/host/host_report.dart`）里取。
Map<String, ProbeReport> parseHostSentinels(String hostReport) {
  final Map<String, Object?> json =
      jsonDecode(hostReport) as Map<String, Object?>;
  return _reportsOf(<({String code, String file, String message})>[
    for (final Map<String, Object?> issue
        in (json['issues']! as List<Object?>).cast<Map<String, Object?>>())
      (
        code: (issue['code']! as String).toLowerCase(),
        file: issue['file']! as String,
        message: issue['message']! as String,
      ),
  ]);
}

Map<String, ProbeReport> _reportsOf(
  List<({String code, String file, String message})> diagnostics,
) {
  final Map<String, ProbeReport> reports = <String, ProbeReport>{};
  for (final (:String code, :String file, :String message) in diagnostics) {
    ProbeReport report() =>
        reports.putIfAbsent(_canonical(file), ProbeReport.new);
    if (code == FushiLintsLoaded.ruleName) {
      final SentinelReport? sentinel = SentinelReport.parse(message);
      if (sentinel != null) report().loaded = sentinel;
    } else if (code.endsWith(activeCodeSuffix)) {
      report().active.add(
        code.substring(0, code.length - activeCodeSuffix.length),
      );
    }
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
  Map<String, ProbeReport> reports,
  MountProbe probe,
  String probeFile,
  List<String> registered,
) {
  final String where = '${probe.mount.dir}（探针 ${probe.file}）';
  final ProbeReport? found = reports[_canonical(probeFile)];
  final SentinelReport? report = found?.loaded;
  if (found == null || report == null) {
    return '$where: analyze 输出里没有它的 ${FushiLintsLoaded.ruleName}——插件没有'
        '加载，这个包里的全部 fushi_lints 规则都没在跑';
  }
  if (report.file != probe.file) {
    return '$where: 插件把这个文件换算成了 `${report.file}`，规则按仓库相对路径判'
        '作用域与豁免，换算不对就整条静默跳过';
  }
  final List<String> active = found.active.toList()..sort();
  if (active.join(',') != probe.applies.join(',')) {
    return '$where: 真的在它上面跑的规则是 [${active.join(', ')}]，按账本的作用域'
        '应为 [${probe.applies.join(', ')}]——规则被配置关掉了，或没有执行到';
  }
  final List<String> rules = report.rules.toList()..sort();
  final List<String> expected = registered.toList()..sort();
  if (rules.join(',') != expected.join(',')) {
    return '$where: 插件注册的规则是 [${rules.join(', ')}]，'
        '当前源码是 [${expected.join(', ')}]——分析服务器跑的不是这份源码';
  }
  return null;
}

/// 带着哨兵环境变量把插件在两条路上各跑一次，逐个对账，返回不通过的说明：
///
/// - 独立进程（`tool/run_rules.dart`，heavy / dist / CI 的 analyze 第二步，
///   `fushi/tool/analyze.dart`）：跑 [probes] 的全部探针。「analyze 零诊断」是它给的，
///   每个挂载点、每条该生效的规则都在这里证明。每个文件按它所在包的
///   `analysis_options.yaml` 决定挂不挂插件，和分别进各包跑等价。
/// - 分析服务器（`dart analyze`，IDE 与直接敲的 analyze 走它）：跑一个探针，证明它装得上、
///   跑的是当前源码。各挂载点的配置写得对不对由 `surveyMounts` 静态查；服务器给每个
///   点名的路径各生成、编译一份插件，一份约 40 秒，全部探针都过一遍太慢。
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

  Future<List<String>> probe(
    String what,
    List<MountProbe> probes,
    String executable,
    List<String> args,
    Map<String, ProbeReport> Function(String output) parse,
  ) async {
    final ({int? exit, String output}) run = await _run(
      repoRoot,
      executable,
      args,
      timeout,
    );
    if (run.exit == null) {
      return <String>[
        '$what 在 ${timeout.inMinutes} 分钟内没有跑完，哨兵无法确认'
            '（探针：${probes.map((MountProbe probe) => probe.file).join(', ')}）',
      ];
    }
    final Map<String, ProbeReport> reports = parse(run.output);
    final List<String> failures = <String>[
      for (final MountProbe probe in probes)
        if (sentinelMismatch(reports, probe, absolute(probe), registered)
            case final String problem)
          '$what：$problem',
    ];
    if (failures.isNotEmpty) {
      failures.add('--- $what (exit ${run.exit}) ---\n${run.output.trim()}');
    }
    return failures;
  }

  final Directory scratch = Directory.systemTemp.createTempSync(
    'fushi-lints-sentinel-',
  );
  try {
    final File report = File(p.join(scratch.path, 'rules.json'));
    // 不拿 app 的文件：它把整个应用的依赖都带进来，服务器里还要算两份。
    final MountProbe one = probes.firstWhere(
      (MountProbe probe) => probe.mount.dir != 'fushi',
      orElse: () => probes.first,
    );
    // 编出来再跑：十几个包的分析，直接从源码跑要慢几倍。
    final String host = p.join(scratch.path, 'run_rules.exe');
    final ({int? exit, String output}) compiled = await _run(
      repoRoot,
      Platform.resolvedExecutable,
      <String>[
        'compile',
        'exe',
        p.join(repoRoot.path, 'packages', pluginName, 'tool/run_rules.dart'),
        '-o',
        host,
      ],
      timeout,
    );
    if (compiled.exit != 0) {
      return <String>['tool/run_rules.dart 编不出来：${compiled.output.trim()}'];
    }
    return <String>[
      ...await probe(
        'run_rules.dart',
        probes,
        host,
        <String>[
          '--sdk=${p.dirname(p.dirname(Platform.resolvedExecutable))}',
          '--out=${report.path}',
          ...probes.map(absolute),
        ],
        (String _) => report.existsSync()
            ? parseHostSentinels(report.readAsStringSync())
            : <String, ProbeReport>{},
      ),
      ...await probe(
        'dart analyze',
        <MountProbe>[one],
        Platform.resolvedExecutable,
        <String>['analyze', '--format=machine', absolute(one)],
        parseSentinels,
      ),
    ];
  } finally {
    scratch.deleteSync(recursive: true);
  }
}

/// 带哨兵环境变量跑一条命令；超时杀掉，[exit] 为 null。
Future<({int? exit, String output})> _run(
  Directory repoRoot,
  String executable,
  List<String> args,
  Duration timeout,
) async {
  final Process process = await Process.start(
    executable,
    args,
    workingDirectory: repoRoot.path,
    environment: <String, String>{sentinelEnvVar: '1'},
  );
  final Future<List<String>> output = Future.wait(<Future<String>>[
    for (final Stream<List<int>> from in <Stream<List<int>>>[
      process.stdout,
      process.stderr,
    ])
      from.transform(const Utf8Decoder(allowMalformed: true)).join(),
  ]);
  final int? exit = await process.exitCode
      .then<int?>((int code) => code)
      .timeout(
        timeout,
        onTimeout: () {
          process.kill();
          return null;
        },
      );
  return (exit: exit, output: exit == null ? '' : (await output).join('\n'));
}
