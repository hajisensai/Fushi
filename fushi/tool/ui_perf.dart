// UI 性能全自动检测（Windows，profile 构建，窗口在屏外、不抢焦点）。在 fushi/ 下跑：
//
//   dart tool/ui_perf.dart run [--runs=3]
//       量当前工作树，出总表（最卡的场景排最前）。
//   dart tool/ui_perf.dart check [--base=origin/develop] [--runs=3]
//       当前工作树对比基线：两份构建交替启动，自动判定变好 / 变差 / 噪声内。
//       基线默认取与 origin/develop 的合并基点；没有现成构建时自己建。
//   dart tool/ui_perf.dart compare <基线.json> <现在.json>
//       只对比两份已有结果（不同时刻量的，机器负载可能不同，结论弱于 check）。
//
//   [--data-root=<目录>] [--refresh-library]
//       真实书库从哪抽（默认：安装版设置里的「数据存储位置」，只读；没改过位置的安装
//       数据库与书库不在同一个根下，抽不了）。抽一次存成固定数据集反复用；
//       --refresh-library 重新抽。
//   [--cores=4] [--mem-mb=4096]
//       被测 app 固定用几个物理核、多少内存（撞到额度按没量成处理）。
//
// 退出码：0 没有变差；1 有变差或有场景量不到；2 没量成（构建 / 启动失败）；64 用法错。
//
// 场景与指标的定义在 integration_test/ui_perf_suite_itest.dart，判定规则在
// ui_perf/ui_perf_compare.dart，说明见 docs/agent/ui-perf.md。
//
// 构建经 heavy.dart 排队；测量直接启动 exe——heavy 的 Job 把整棵进程树压成低于正常
// 优先级，量出来的就不是用户看到的帧时间。
import 'dart:convert';
import 'dart:io';

import 'test_flow/heavy_budget.dart'
    show MemorySnapshot, heavyCapHit, heavyLeaseSkipReason;
import 'test_flow/heavy_job.dart' show readMemorySnapshot;
import 'test_flow/step_processes.dart';
import 'ui_perf/ui_perf_compare.dart';
import 'ui_perf/ui_perf_pin.dart';

const String _suite = 'integration_test/ui_perf_suite_itest.dart';
const String _libraryHelper =
    'integration_test/helpers/real_library_fixture.dart';
const int _keepBuilds = 6;

/// 交替跑完 [_Options.runs] 对之后若有任何变化，再补这么多对确认。
const int _confirmRuns = 2;

/// 等空闲内存够 [_memMb] 最多等多久。
const Duration _memoryWait = Duration(minutes: 30);

int _cores = 4;
int _memMb = 4096;
String? _dataRoot;
bool _refreshLibrary = false;

class _Failure implements Exception {
  _Failure(this.message);
  final String message;
}

Future<void> main(List<String> args) async {
  if (!Platform.isWindows) {
    stderr.writeln('ui_perf: 目前只支持 Windows');
    exit(64);
  }
  if (!File(_suite).existsSync()) {
    stderr.writeln('ui_perf: 要在 fushi/ 目录下运行');
    exit(64);
  }
  int runs = kUiPerfMinLaunches;
  String? base;
  final List<String> rest = <String>[];
  for (final String a in args) {
    if (a.startsWith('--runs=')) {
      runs = int.tryParse(a.substring(7)) ?? 0;
    } else if (a.startsWith('--base=')) {
      base = a.substring(7);
    } else if (a.startsWith('--data-root=')) {
      _dataRoot = a.substring(12);
    } else if (a == '--refresh-library') {
      _refreshLibrary = true;
    } else if (a.startsWith('--cores=')) {
      _cores = int.tryParse(a.substring(8)) ?? 0;
    } else if (a.startsWith('--mem-mb=')) {
      _memMb = int.tryParse(a.substring(9)) ?? 0;
    } else {
      rest.add(a);
    }
  }
  if (_cores < 1 || _memMb < 1) {
    stderr.writeln('ui_perf: --cores / --mem-mb 要是正整数');
    exit(64);
  }
  final String? uncapped = heavyLeaseSkipReason(Platform.environment);
  if (uncapped == 'CI' || uncapped == 'FUSHI_HEAVY=off') {
    // 这两种环境下 Job Object 不执行内存额度，测量条件就固定不住。
    stderr.writeln('ui_perf: $uncapped 时内存额度不生效，拒绝运行');
    exit(64);
  }
  try {
    switch (rest) {
      case <String>['run'] when runs >= 1 && base == null:
        await _run(runs);
      case <String>['check'] when runs >= kUiPerfMinLaunches:
        await _check(base, runs);
      case <String>['compare', final String b, final String h]:
        if (_conditions(b) != _conditions(h)) {
          throw _Failure(
            '两份结果的测量条件不同，不能比：${_conditions(b)} / ${_conditions(h)}',
          );
        }
        _finish(compareUiPerf(_load(b), _load(h)), null);
      default:
        stderr.writeln(
          'usage: dart tool/ui_perf.dart run [--runs=N] | '
          'check [--base=<ref>] [--runs=N>=$kUiPerfMinLaunches] | '
          'compare <base.json> <head.json>  (--cores=N --mem-mb=N)',
        );
        exit(64);
    }
  } on _Failure catch (e) {
    stderr.writeln('ui_perf: ${e.message}');
    exit(2);
  }
}

Future<void> _run(int runs) async {
  final Directory build = await _buildCurrent();
  final _Session session = _Session.start(await _ensureDataset(build));
  final _Variant head = await _Variant.prepare(session, 'head', build);
  for (int i = 0; i < runs; i++) {
    await head.measure();
  }
  head.save();
  final String table =
      '${uiPerfTable(head.launches)}\n${uiPerfIdleSources(head.idleSources)}';
  stdout.writeln('\n$table');
  File('${session.dir.path}/report.md').writeAsStringSync(table);
  stdout.writeln('结果目录：${session.dir.path}');
}

Future<void> _check(String? baseRef, int runs) async {
  final String ref =
      baseRef ?? _git(<String>['merge-base', 'HEAD', 'origin/develop']);
  final Directory headBuild = await _buildCurrent();
  final Directory baseBuild = await _buildRef(ref);
  final _Session session = _Session.start(await _ensureDataset(headBuild));
  final _Variant base = await _Variant.prepare(session, 'base', baseBuild);
  final _Variant head = await _Variant.prepare(session, 'head', headBuild);
  Future<void> pairs(int count) async {
    for (int i = 0; i < count; i++) {
      // 每对换一次先后，抵消「后跑的总是更热」。
      final bool baseFirst = base.launches.length.isEven;
      await (baseFirst ? base : head).measure();
      await (baseFirst ? head : base).measure();
    }
  }

  await pairs(runs);
  UiPerfComparison result = compareUiPerf(base.launches, head.launches);
  if (result.deltas.length != result.of(UiPerfVerdict.noise).length) {
    stdout.writeln('有指标变化，再补 $_confirmRuns 对确认…');
    await pairs(_confirmRuns);
    result = compareUiPerf(base.launches, head.launches);
  }
  base.save();
  head.save();
  _finish(result, session);
}

Never _finish(UiPerfComparison result, _Session? session) {
  final String report = uiPerfComparisonReport(result);
  stdout.writeln('\n$report');
  if (session != null) {
    File('${session.dir.path}/report.md').writeAsStringSync(report);
    stdout.writeln('结果目录：${session.dir.path}');
  }
  exit(result.hasRegression ? 1 : 0);
}

String _conditions(String path) => jsonEncode(
  (jsonDecode(File(path).readAsStringSync())
      as Map<String, Object?>)['conditions'],
);

List<UiPerfLaunch> _load(String path) {
  final Object? json = jsonDecode(File(path).readAsStringSync());
  return <UiPerfLaunch>[
    for (final Object? l
        in (json! as Map<String, Object?>)['launches']! as List<Object?>)
      _launchOf(l),
  ];
}

UiPerfLaunch _launchOf(Object? json) => <String, Map<String, double>>{
  for (final MapEntry<String, Object?> s
      in (json! as Map<String, Object?>).entries)
    s.key: <String, double>{
      for (final MapEntry<String, Object?> m
          in (s.value! as Map<String, Object?>).entries)
        m.key: (m.value! as num).toDouble(),
    },
};

// ------------------------------------------------------------------ 目录

/// 主 checkout（各 worktree 共用构建存档与素材，worktree 清掉也不丢基线）。
final Directory _mainCheckout = Directory(
  _git(<String>['rev-parse', '--path-format=absolute', '--git-common-dir']),
).parent;

final Directory _store = Directory(
  '${_mainCheckout.path}/fushi/.codex-test/ui-perf',
);

String _stamp() => DateTime.now()
    .toIso8601String()
    .substring(0, 19)
    .replaceAll(RegExp('[-:]'), '')
    .replaceAll('T', '-');

class _Session {
  _Session._(this.dir, this.mask, this.dataset);

  factory _Session.start(Directory dataset) {
    final Directory dir = Directory('${_store.path}/results/${_stamp()}-$pid')
      ..createSync(recursive: true);
    // 构建都已做完才钉核：钉早了构建也只剩这几个核。
    final int mask = uiPerfAffinityMask(
      cores: _cores,
      physicalCores: uiPerfPhysicalCores(),
      logicalProcessors: Platform.numberOfProcessors,
    );
    pinThisProcess(mask);
    stdout.writeln(
      '测量条件：$_cores 个物理核（掩码 0x${mask.toRadixString(16)}），'
      '内存额度 $_memMb MB',
    );
    return _Session._(dir, mask, dataset);
  }

  final int mask;
  final Directory dataset;

  final Directory dir;
}

// ------------------------------------------------------------------ 构建

String _git(List<String> args, {String? cwd, Map<String, String>? env}) {
  final ProcessResult r = Process.runSync(
    'git',
    args,
    workingDirectory: cwd,
    environment: env,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  if (r.exitCode != 0) {
    throw _Failure('git ${args.join(' ')}: ${r.stderr}');
  }
  return (r.stdout as String).trim();
}

/// 不进 app 二进制的路径：只改它们不该重建。
const List<String> _notBuilt = <String>[
  '.claude/',
  '.github/',
  'docs/',
  'CLAUDE.md',
  'fushi/test/',
  'fushi/tool/ui_perf',
  'fushi/$_suite',
  'fushi/$_libraryHelper',
];

/// 构建存档的键：[tree] 里会进二进制的源码 + 场景套件内容。同内容不重建。
Directory _archiveOf(String tree, {String? root}) {
  final Iterable<String> entries =
      _git(<String>[
        'ls-tree',
        '-r',
        '--full-tree',
        tree,
      ], cwd: root).split('\n').where((String line) {
        final String path = line.substring(line.indexOf('\t') + 1);
        return !_notBuilt.any(path.startsWith);
      });
  final Directory tmp = Directory.systemTemp.createTempSync('ui_perf_key');
  try {
    final File list = File('${tmp.path}/inputs')
      ..writeAsStringSync(entries.join('\n'));
    final String source = _git(<String>['hash-object', list.path]);
    final String suite = _git(<String>[
      'hash-object',
      _suite,
      _libraryHelper,
    ]).split('\n').map((String h) => h.substring(0, 6)).join();
    return Directory(
      '${_store.path}/builds/'
      '${source.substring(0, 12)}-$suite',
    );
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

/// 工作树内容（含未提交改动）的 git tree。
String _currentTree() {
  final String root = _git(<String>['rev-parse', '--show-toplevel']);
  String tree = _git(<String>['rev-parse', 'HEAD^{tree}']);
  if (_git(<String>['status', '--porcelain']).isNotEmpty) {
    // 未提交改动也进键：用临时 index 算工作树的 tree，不碰真正的 index。
    final Directory tmp = Directory.systemTemp.createTempSync('ui_perf_index');
    try {
      final Map<String, String> env = <String, String>{
        'GIT_INDEX_FILE': '${tmp.path}/index',
      };
      _git(<String>['read-tree', 'HEAD'], cwd: root, env: env);
      _git(<String>['add', '-A'], cwd: root, env: env);
      tree = _git(<String>['write-tree'], cwd: root, env: env);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }
  return tree;
}

/// 当前工作树的构建。构建期间源码变了就作废：存档的键对不上内容。
Future<Directory> _buildCurrent() async {
  final Directory archive = _archiveOf(_currentTree());
  return _buildInto(
    archive,
    Directory.current.path,
    unchanged: () => _archiveOf(_currentTree()).path == archive.path,
  );
}

/// 在仓库外的专用 worktree 里构建 [ref]；场景套件换成当前这份，两边量的是同一套。
Future<Directory> _buildRef(String ref) async {
  final String commit = _git(<String>['rev-parse', '$ref^{commit}']);
  final Directory archive = _archiveOf(
    _git(<String>['rev-parse', '$commit^{tree}']),
  );
  if (_isComplete(archive)) return archive;
  final String wt = '${_mainCheckout.parent.path}/fushi-wt/ui-perf-base';
  if (Directory(wt).existsSync()) {
    _git(<String>['checkout', '--force', '--detach', commit], cwd: wt);
  } else {
    _git(<String>['worktree', 'add', '--detach', wt, commit]);
  }
  await _step(
    'powershell',
    <String>['-ExecutionPolicy', 'Bypass', '-File', 'tool/setup_worktree.ps1'],
    cwd: wt,
    what: '准备基线 worktree',
  );
  for (final String f in <String>[_suite, _libraryHelper]) {
    File(f).copySync('$wt/fushi/$f');
  }
  return _buildInto(archive, '$wt/fushi');
}

/// profile 构建必须带内置下载引擎的 DLL，它们不入库、`setup_worktree.ps1` 也不带；
/// 新 worktree 从主 checkout 拿（docs/agent 的既定做法）。UI 场景不碰下载引擎。
void _ensureTorrentRuntime(String appDir) {
  const String dir = 'native/fushi_torrent/prebuilt/windows-x64';
  final Directory from = Directory('${_mainCheckout.path}/$dir');
  final Directory to = Directory('$appDir/../$dir');
  if (to.existsSync()) return;
  if (!from.existsSync()) {
    throw _Failure(
      '缺内置下载引擎：先在主 checkout 跑 native/fushi_torrent/build_windows_dll.ps1',
    );
  }
  to.createSync(recursive: true);
  for (final File f in from.listSync().whereType<File>()) {
    f.copySync('${to.path}/${f.uri.pathSegments.last}');
  }
}

const String _completeMarker = 'ui_perf_build.json';

bool _isComplete(Directory archive) =>
    File('${archive.path}/$_completeMarker').existsSync();

Future<Directory> _buildInto(
  Directory archive,
  String appDir, {
  bool Function()? unchanged,
}) async {
  if (_isComplete(archive)) {
    stdout.writeln('构建：复用 ${archive.path}');
    return archive;
  }
  _ensureTorrentRuntime(appDir);
  await _step(
    Platform.resolvedExecutable,
    <String>[
      'tool/heavy.dart',
      '--here',
      '--',
      'flutter',
      'build',
      'windows',
      '--profile',
      '--no-pub',
      '--target=$_suite',
    ],
    cwd: appDir,
    what: '构建',
  );
  if (unchanged != null && !unchanged()) {
    throw _Failure('构建期间源码被改动，这份构建作废，请重跑');
  }
  if (archive.existsSync()) archive.deleteSync(recursive: true);
  final Directory output = Directory(
    '$appDir/build/windows/x64/runner/Profile',
  );
  for (final FileSystemEntity e in output.listSync(recursive: true)) {
    if (e is! File) continue;
    final File to = File(
      '${archive.path}${e.path.substring(output.path.length)}',
    );
    to.parent.createSync(recursive: true);
    e.copySync(to.path);
  }
  File(
    '${archive.path}/$_completeMarker',
  ).writeAsStringSync(jsonEncode(<String, String>{'from': appDir}));
  _pruneBuilds();
  return archive;
}

/// 只留最近 [_keepBuilds] 份存档；没有完成标记的目录不是本工具存的成品，不碰。
void _pruneBuilds() {
  final List<Directory> builds =
      Directory(
        '${_store.path}/builds',
      ).listSync().whereType<Directory>().where(_isComplete).toList()..sort(
        (Directory a, Directory b) => _builtAt(b).compareTo(_builtAt(a)),
      );
  for (final Directory d in builds.skip(_keepBuilds)) {
    d.deleteSync(recursive: true);
  }
}

DateTime _builtAt(Directory d) =>
    File('${d.path}/$_completeMarker').lastModifiedSync();

Future<void> _step(
  String exe,
  List<String> args, {
  required String cwd,
  required String what,
}) async {
  stdout.writeln('$what…');
  final int code = await inStepProcesses((StepProcesses steps) async {
    final Process p = await steps.start(
      exe,
      args,
      workingDirectory: cwd,
      mode: ProcessStartMode.inheritStdio,
    );
    return p.exitCode;
  });
  if (code != 0) throw _Failure('$what失败（退出码 $code）');
}

// ------------------------------------------------------------------ 测量

/// 空闲内存不够额度时自动等，免得量到换页；等不到就明确失败。
Future<void> _waitForMemory() async {
  final Stopwatch waited = Stopwatch()..start();
  while (true) {
    final MemorySnapshot? m = readMemorySnapshot();
    if (m == null) throw _Failure('读不到本机空闲内存');
    if (m.availPhysMb >= _memMb) return;
    if (waited.elapsed > _memoryWait) {
      throw _Failure('空闲内存 ${m.availPhysMb} MB，不够额度 $_memMb MB');
    }
    if (waited.elapsed < const Duration(seconds: 1)) {
      stdout.writeln('空闲内存 ${m.availPhysMb} MB，等到 $_memMb MB 再测…');
    }
    await Future<void>.delayed(const Duration(seconds: 5));
  }
}

/// 固定数据集：没有（或要求重抽）就用 [build] 从真实库抽一份。返回数据集目录。
Future<Directory> _ensureDataset(Directory build) async {
  final File current = File('${_store.path}/library/current');
  if (current.existsSync() && !_refreshLibrary) {
    final Directory d = Directory(
      '${_store.path}/library/${current.readAsStringSync().trim()}',
    );
    if (File('${d.path}/library.db').existsSync()) return d;
  }
  final String root = _dataRoot ?? _installedDataRoot();
  if (!File('$root/support/fushi.db').existsSync()) {
    throw _Failure('$root 下没有 support/fushi.db，用 --data-root 指定数据根');
  }
  final String id = _stamp();
  final Directory out = Directory('${_store.path}/library/$id')
    ..createSync(recursive: true);
  stdout.writeln('从真实书库只读抽取数据集…');
  final Map<String, Object?> r = await _launchApp(
    build: build,
    root: Directory('${out.path}/extract-root'),
    out: File('${out.path}/extract.json'),
    log: File('${out.path}/extract.log'),
    limit: const Duration(minutes: 20),
    environment: <String, String>{
      'FUSHI_PERF_PHASE': 'extract',
      'FUSHI_PERF_DATA_ROOT': Directory(root).absolute.path,
      'FUSHI_PERF_DATASET': out.absolute.path,
    },
  );
  stdout.writeln('数据集：${r['extracted']}');
  current.writeAsStringSync(id);
  return out;
}

/// 安装版的自定义数据根（平台偏好里的 `data_root`，下有 `support/` 与 `documents/`）。
///
/// 没改过数据位置的安装没有这个键，数据库在 `%APPDATA%`、书库在「文档」下，不是同一个根，抽取
/// 不支持，直接报错。
String _installedDataRoot() {
  final String base = '${Platform.environment['APPDATA']}/Fushi/Fushi';
  final File prefs = File('$base/shared_preferences.json');
  if (prefs.existsSync()) {
    final Object? v =
        (jsonDecode(prefs.readAsStringSync())
            as Map<String, Object?>)['flutter.data_root'];
    if (v is String && v.isNotEmpty) return v;
  }
  throw _Failure(
    '安装版没有改过「数据存储位置」，数据库与书库不在同一个根下，抽不了；'
    '用 --data-root 指定一个含 support/fushi.db 与 documents/ 的目录',
  );
}

/// 一份构建 + 它自己的数据根（两份构建的数据库版本可能不同，不共用库）。
class _Variant {
  _Variant._(this.session, this.name, this.build);

  static Future<_Variant> prepare(
    _Session session,
    String name,
    Directory build,
  ) async {
    final _Variant v = _Variant._(session, name, build);
    stdout.writeln('$name：灌库…');
    await v._launch('seed', const Duration(minutes: 6));
    return v;
  }

  final _Session session;
  final String name;
  final Directory build;
  final List<UiPerfLaunch> launches = <UiPerfLaunch>[];
  int _lastPeakMb = 0;

  /// 最近一次启动里静止时要帧的来源。
  Map<String, Map<String, int>> idleSources = <String, Map<String, int>>{};

  Future<void> measure() async {
    final Stopwatch sw = Stopwatch()..start();
    final Map<String, Object?> r = await _launch(
      'measure',
      const Duration(minutes: 5),
    );
    if (r['profile'] != true) throw _Failure('$name 不是 profile 构建');
    launches.add(<String, Map<String, double>>{
      ..._launchOf(r['scenarios']),
      'memory': <String, double>{'peakMb': _lastPeakMb.toDouble()},
    });
    idleSources = <String, Map<String, int>>{
      for (final MapEntry<String, Object?> e
          in (r['idleFrameSources']! as Map<String, Object?>).entries)
        e.key: (e.value! as Map<String, Object?>).cast<String, int>(),
    };
    stdout.writeln(
      '$name #${launches.length}：${sw.elapsed.inSeconds} 秒，'
      '${r['physicalWidth']}x${r['physicalHeight']} @${r['refreshRate']}Hz，'
      '峰值内存 $_lastPeakMb MB',
    );
  }

  void save() {
    File('${session.dir.path}/$name.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'build': build.uri.pathSegments.where((String s) => s.isNotEmpty).last,
        'conditions': <String, Object?>{
          'cores': _cores,
          'affinityMask': session.mask,
          'memMb': _memMb,
          'dataset': session.dataset.uri.pathSegments
              .where((String s) => s.isNotEmpty)
              .last,
        },
        'launches': launches,
      }),
    );
  }

  Future<Map<String, Object?>> _launch(String phase, Duration limit) {
    final String tag = '$name-$phase${launches.length + 1}';
    return _launchApp(
      build: build,
      root: Directory('${session.dir.path}/$name-root'),
      out: File('${session.dir.path}/$tag.raw.json'),
      log: File('${session.dir.path}/$tag.log'),
      limit: limit,
      affinityMask: session.mask,
      onPeakMb: (int mb) => _lastPeakMb = mb,
      environment: <String, String>{
        'FUSHI_PERF_PHASE': phase,
        'FUSHI_PERF_DATASET': session.dataset.absolute.path,
      },
    );
  }
}

/// 起一次测试 app，等它写出 [out]，结束整棵进程树，返回结果。[affinityMask] 非空时
/// 核对它真的钉在这些核上。
Future<Map<String, Object?>> _launchApp({
  required Directory build,
  required Directory root,
  required File out,
  required File log,
  required Duration limit,
  required Map<String, String> environment,
  int? affinityMask,
  void Function(int mb)? onPeakMb,
}) async {
  await _waitForMemory();
  String dir(String leaf) {
    final Directory d = Directory('${root.path}/$leaf')
      ..createSync(recursive: true);
    return d.absolute.path.replaceAll('/', r'\');
  }

  dir('userprofile/Documents');
  final StepProcesses steps = StepProcesses(capMb: _memMb);
  final Process p = await steps.start(
    '${build.path}/fushi.exe',
    const <String>[],
    workingDirectory: build.path,
    environment: <String, String>{
      'FUSHI_TEST_HIDDEN': '1',
      'FUSHI_TEST_ONSCREEN': '1',
      'FUSHI_TEST_WINDOW_RECT': '-32000,-32000,2400,1500',
      'FUSHI_TEST_ROOT': dir('.'),
      'FUSHI_WEBVIEW2_USER_DATA_FOLDER': dir('webview2'),
      // 与 USERPROFILE 下的默认位置一致：系统按 USERPROFILE 求已知目录，目录不在就取不到。
      'APPDATA': dir('userprofile/AppData/Roaming'),
      'LOCALAPPDATA': dir('userprofile/AppData/Local'),
      'TEMP': dir('temp'),
      'TMP': dir('temp'),
      'USERPROFILE': dir('userprofile'),
      'FUSHI_PERF_OUT': out.absolute.path,
      'FUSHI_PERF_SPAWNED_AT': '${DateTime.now().millisecondsSinceEpoch}',
      ...environment,
    },
  );
  final IOSink sink = log.openWrite();
  final Future<void> drained = Future.wait<void>(<Future<void>>[
    p.stdout.forEach(sink.add),
    p.stderr.forEach(sink.add),
  ]);
  int? exited;
  p.exitCode.then((int code) => exited = code);
  try {
    if (affinityMask != null) {
      raisePriority(p.pid);
      if (affinityOf(p.pid) != affinityMask) {
        throw _Failure('测试 app 没有钉在指定的核上');
      }
    }
    final Stopwatch waited = Stopwatch()..start();
    while (!out.existsSync() && exited == null && waited.elapsed < limit) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  } finally {
    // 测试 app 跑完不会自己退出；只结束自己起的这棵进程树。
    final int? exitedBySelf = exited;
    await steps.close();
    await p.exitCode;
    await Future.any<void>(<Future<void>>[
      drained,
      Future<void>.delayed(const Duration(seconds: 5)),
    ]);
    await sink.close();
    exited = exitedBySelf;
  }
  final int peak = steps.peakMb() ?? 0;
  onPeakMb?.call(peak);
  if (heavyCapHit(peak, _memMb)) {
    throw _Failure('测试 app 撞到内存额度 $_memMb MB，数字不可用（${log.path}）');
  }
  if (!out.existsSync()) {
    throw _Failure(
      '测试 app 没有结果（${exited == null ? '超时' : '退出码 $exited'}），'
      '日志 ${log.path}',
    );
  }
  final Map<String, Object?> r =
      jsonDecode(out.readAsStringSync()) as Map<String, Object?>;
  if (r['error'] != null) throw _Failure('测试 app 报错：${r['error']}');
  return r;
}
