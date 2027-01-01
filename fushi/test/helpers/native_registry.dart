// tests-for-changes: .github/actions/**
// tests-for-changes: .github/scripts/**
// tests-for-changes: fushi/ios/**
// tests-for-changes: fushi/linux/**
// tests-for-changes: fushi/macos/**
// tests-for-changes: fushi/tool/**
// tests-for-changes: fushi/windows/**
// tests-for-changes: packages/fushi_server/docker/**
// tests-for-changes: packages/fushi_server/tool/**
// tests-for-changes: native/**
// tests-for-changes: tool/**

import 'dart:io';

import 'package:path/path.dart' as p;

import 'source_mask.dart';
import 'workflow_yaml.dart';

/// 原生库登记表（`native/crates.json`）相关守卫共用的工具：调 `tool/native_crates.py`（登记表的
/// 唯一读取实现，不在 Dart 里再解析一遍规则）、解析 workflow 的 job 与 `paths:` 过滤、找出
/// 「读登记表的文件」的传递闭包。与设计系统无关，纯工具。

/// 登记表的实现文件：改其中任何一个都可能改变「哪些库随包 / 缺库怎么办 / 产物库名」。
const List<String> nativeRegistryFiles = <String>[
  'native/crates.json',
  'tool/native_crates.py',
];

/// Windows / Linux runner 的 CMake 读登记表的那一份实现（`flutter build windows|linux` 的输入）。
const String nativeRegistryCmakeModule = 'native/fushi_native_libs.cmake';

List<String>? _python;

/// 本机可用的 Python 3 命令（含前缀参数）。Windows 上 `py -3` 不一定有（dist worker 只装了
/// python.org 的 `python`），所以逐个试，不写死一种；一个都没有就抛错（不静默跳过）。
List<String> resolvePython3() {
  final List<String>? cached = _python;
  if (cached != null) return cached;
  final List<List<String>> candidates = <List<String>>[
    if (Platform.isWindows) <String>['py', '-3'],
    <String>['python3'],
    <String>['python'],
  ];
  for (final List<String> c in candidates) {
    try {
      final ProcessResult r = Process.runSync(c.first, <String>[
        ...c.skip(1),
        '-c',
        'import sys; sys.exit(0 if sys.version_info[0] == 3 else 1)',
      ]);
      if (r.exitCode == 0) return _python = c;
    } on ProcessException {
      // 这个候选不存在，试下一个。
    }
  }
  throw StateError(
    '找不到 Python 3（试过 ${candidates.map((List<String> c) => c.join(' ')).join(' / ')}）',
  );
}

/// 在仓库根 [repo] 跑一个 Python 脚本。
ProcessResult runPython(String repo, List<String> args) {
  final List<String> python = resolvePython3();
  return Process.runSync(python.first, <String>[
    ...python.skip(1),
    ...args,
  ], workingDirectory: repo);
}

/// `tool/native_crates.py <args>` 的 stdout 各行（非零退出直接抛）。
List<String> nativeCrates(String repo, List<String> args) {
  final ProcessResult r = runPython(repo, <String>[
    p.join(repo, 'tool', 'native_crates.py'),
    ...args,
  ]);
  if (r.exitCode != 0) {
    throw StateError('native_crates.py ${args.join(' ')}: ${r.stderr}');
  }
  return '${r.stdout}'
      .split('\n')
      .map((String s) => s.trimRight())
      .where((String s) => s.isNotEmpty)
      .toList();
}

/// 按入口 job 确定运行模式。构建命令取自该模式可执行的步骤（含本地复合动作），
/// 路径与环境变量名还要看调用参数、工作目录和 job 级配置。
class NativeWorkflowJob {
  NativeWorkflowJob(this.file, this.id);

  final String file;
  final String id;
  late final YamlMap caller = workflowYaml(file)['jobs'][id] as YamlMap;
  late final YamlMap job = workflowJob(file, id);
  late final List<YamlMap> steps = workflowSteps(file, id);
  late final String runs = maskHashComments(
    steps.map((YamlMap step) => step['run']).whereType<String>().join('\n'),
  );

  late final String references = maskHashComments(
    <String>[
      ..._inputs(caller),
      if (!identical(job, caller)) ..._inputs(job),
      for (final YamlMap step in steps) ..._inputs(step),
    ].join('\n'),
  );

  static Iterable<String> _inputs(YamlMap map) sync* {
    for (final Object? key in map.keys) {
      if (key == 'steps' || key == 'name') continue;
      final Object? value = map[key];
      if (key == 'env' && value is YamlMap) yield* value.keys.cast<String>();
      yield* _values(value);
    }
  }

  static Iterable<String> _values(Object? value) sync* {
    if (value is String) {
      yield value;
    } else if (value is YamlMap) {
      for (final Object? item in value.values) {
        yield* _values(item);
      }
    } else if (value is YamlList) {
      for (final Object? item in value) {
        yield* _values(item);
      }
    }
  }

  /// 共用动作遍历登记表，正文不再逐个写 crate。按调用方平台跑同一条查询。
  Set<String> registryBuilds(String repo) => <String>{
    for (final YamlMap setup in uses('setup-fushi-native'))
      ...nativeCrates(repo, <String>[
        'list',
        '--host-build',
        setup['with']['platform'] as String,
      ]),
    if (uses('android-native-libs').isNotEmpty)
      ...nativeCrates(repo, <String>['list', '--android-local']),
  };

  Iterable<YamlMap> uses(String action) => steps.where(
    (YamlMap step) => step['uses'] == './.github/actions/$action',
  );
}

Map<String, NativeWorkflowJob> nativeWorkflowJobs(String file) =>
    <String, NativeWorkflowJob>{
      for (final String id
          in (workflowYaml(file)['jobs'] as YamlMap).keys.cast<String>())
        id: NativeWorkflowJob(file, id),
    };

/// 解析实际生效的 YAML（含 paths 锚点），另取必过检查移进 job 的粗门。
List<List<String>> workflowPathFilters(String file) {
  final YamlMap workflow = workflowYaml(file);
  final Object? events = workflow['on'];
  return <List<String>>[
    if (events is YamlMap)
      for (final YamlMap trigger in events.values.whereType<YamlMap>())
        if (trigger.containsKey('paths'))
          (trigger['paths'] as YamlList).cast<String>(),
    if (file == 'release-desktop.yml') desktopReleasePaths(),
    ..._envPathFilters(workflow['jobs']),
  ];
}

/// 传入原始 YAML 的使用方与登记表守卫共用 env 解析规则。
List<List<String>> workflowInJobPathFilters(String workflow) =>
    _envPathFilters((loadYaml(workflow) as YamlMap)['jobs']).toList();

Iterable<List<String>> _envPathFilters(Object? node) sync* {
  if (node is YamlMap) {
    final String? value = node['FUSHI_PATH_FILTER'] as String?;
    if (value != null) {
      yield <String>[
        for (final String line in value.split('\n').map((String s) => s.trim()))
          if (line.isNotEmpty && !line.startsWith('#')) line,
      ];
    }
    for (final Object? item in node.values) {
      yield* _envPathFilters(item);
    }
  } else if (node is YamlList) {
    for (final Object? item in node) {
      yield* _envPathFilters(item);
    }
  }
}

/// GitHub paths 过滤语义的最小实现：按顺序求值，后出现的匹配覆盖先出现的，`!` 取反。
/// 只支持本仓用到的 `**` / `*`。
bool githubPathFilterMatches(List<String> patterns, String path) {
  bool included = false;
  for (final String raw in patterns) {
    final bool negate = raw.startsWith('!');
    final String glob = negate ? raw.substring(1) : raw;
    final StringBuffer re = StringBuffer('^');
    for (int i = 0; i < glob.length; i++) {
      final String c = glob[i];
      if (c == '*' && i + 1 < glob.length && glob[i + 1] == '*') {
        re.write('.*');
        i++;
      } else if (c == '*') {
        re.write('[^/]*');
      } else {
        re.write(RegExp.escape(c));
      }
    }
    re.write(r'$');
    if (RegExp(re.toString()).hasMatch(path)) included = !negate;
  }
  return included;
}

/// 一个原生 crate 的全部派生输入（仓库相对路径，目录原样、文件原样）：改其中任何一个都会改变
/// 这个 crate 的产物或它的 ABI 核对结果，所以编 / 测 / 核对它的 CI job（native-<crate>-gate、
/// build-multiplatform 的平台 job）的路径门都必须放行全部这些输入。两处来源，都不手抄：
///
/// - 源码键 `tool/native_crates.py paths <crate>`（crate 目录、`#[path]` 外部源码、Cargo path
///   依赖如 `native/fushi_ffi_core`；names.sh 的产物键用的同一个实现）；
/// - [verifyAbi] 为真时（job 跑 `native/<crate>/verify_abi.sh`），再加 [nativeVerifyAbiInputs]。
List<String> nativeCrateInputs(
  String repo,
  String crate, {
  required bool verifyAbi,
}) => <String>[
  ...nativeCrates(repo, <String>['paths', crate]),
  if (verifyAbi) ...nativeVerifyAbiInputs(repo, crate),
];

/// 一段 CI 正文（一个 job，或 workflow `jobs:` 以下的全部）用到的登记 crate → 是否跑它的
/// `native/<crate>/verify_abi.sh`。
///
/// 去 `#` 注释、`\` 换成 `/` 后，正文里每处 `native/<crate>`（后面不再接标识符字符，所以
/// `working-directory: native/fushi_ios_umbrella` 这种不带尾斜杠的也算）都算用到：编 / 测 / 核对 /
/// restore / 进它的目录 `cargo check`，都让这个 job 的结论随该 crate 的派生输入（[nativeCrateInputs]）
/// 变。build-multiplatform 的平台 job 守卫与 native-<crate>-gate 守卫共用这一个判据，不各写一套
/// （#4722 复审：门守卫只看门自己的 crate，web-core 门对伞形库的 cargo check 编进了全部成员，成员
/// 源码却不在它的 paths 里）。[registered] 是 `native_crates.py list`。
Map<String, bool> nativeCratesUsedBy(String body, Set<String> registered) {
  final String code = maskHashComments(
    body.replaceAll('\r\n', '\n'),
  ).replaceAll(r'\', '/');
  return <String, bool>{
    for (final String crate in registered)
      if (RegExp('native/${RegExp.escape(crate)}(?![a-z0-9_])').hasMatch(code))
        crate: code.contains('native/$crate/verify_abi.sh'),
  };
}

/// `native/<crate>/verify_abi.sh` 的判定读到的 crate 目录之外的文件。
///
/// 期望集只由 `tool/native_crates.py abi-verify <crate>` 派生（`native_crates.py check` 守着：脚本不许自己
/// 读 Dart 绑定、不许自己求差），所以输入 = 登记表本身（[nativeRegistryFiles]）+ 它派生期望集读的文件
/// （`native_crates.py abi-inputs <crate>`：绑定包 lib/、NativeCalls.commonSymbolsOf 所在文件、
/// linked_symbols 文件）+ 脚本经 `$SCRIPT_DIR/../…` 另外引用的文件（及被引用的 .sh 再引用的）。
///
/// 后一项按行扫：去注释后每一行带 `../` 的都必须解析成一条引用，解析不出来直接抛错（换了写法就红，
/// 不会把输入悄悄漏掉）；解析出来的路径必须存在。脚本不经 `tool/native_crates.py` 核对也抛错（那就
/// 不知道它的期望集从哪来）。
List<String> nativeVerifyAbiInputs(String repo, String crate) {
  final String verifyRel = 'native/$crate/verify_abi.sh';
  final List<String> out = <String>[];
  final Set<String> scanned = <String>{};
  void scan(String rel, RegExp ref) {
    if (!scanned.add(rel)) return;
    final File file = File(p.join(repo, rel));
    if (!file.existsSync()) throw StateError('$rel 不存在');
    final String dir = p.posix.dirname(rel);
    final List<String> lines = maskHashComments(
      file.readAsStringSync().replaceAll('\r\n', '\n'),
    ).split('\n');
    for (int i = 0; i < lines.length; i++) {
      if (!lines[i].contains('../')) continue;
      final List<RegExpMatch> ms = ref.allMatches(lines[i]).toList();
      if (ms.isEmpty) {
        throw StateError(
          '$rel:${i + 1} 引用了 crate 目录之外的路径，但写法解析不了'
          '（守卫因此看不见这个输入）：${lines[i].trim()}',
        );
      }
      for (final RegExpMatch m in ms) {
        final String target = p.posix.normalize(
          p.posix.join(
            dir,
            m.group(1)!.substring(1),
            m.groupCount > 1 ? m.group(2) : null,
          ),
        );
        if (FileSystemEntity.typeSync(p.join(repo, target)) ==
            FileSystemEntityType.notFound) {
          throw StateError('$rel:${i + 1} 引用的 $target 不存在');
        }
        if (target.startsWith('native/$crate/')) continue;
        out.add(target);
        if (target.endsWith('.sh')) scan(target, _scriptRelativeRef);
      }
    }
  }

  scan(verifyRel, _verifyRelativeRef);
  if (!out.contains('tool/native_crates.py')) {
    throw StateError(
      '$verifyRel 没经 tool/native_crates.py abi-verify 核对产物，守卫不知道它的期望集读哪些文件',
    );
  }
  final List<String> derived = nativeCrates(repo, <String>[
    'abi-inputs',
    crate,
  ]);
  if (derived.isEmpty) {
    throw StateError(
      'native_crates.py abi-inputs $crate 为空，但 $verifyRel 在核对 ABI',
    );
  }
  return <String>{...out, ...nativeRegistryFiles, ...derived}.toList();
}

/// verify_abi.sh 里 `$SCRIPT_DIR/..`（或 `${SCRIPT_DIR}/..`）起头、到引号为止的引用；group(1)
/// 以 `/` 开头、相对 verify_abi.sh 所在目录。
final RegExp _verifyRelativeRef = RegExp(r'\$\{?SCRIPT_DIR\}?(/\.\./[^"\s]+)');

/// 被 source 的公共脚本里 `$(dirname "${BASH_SOURCE[0]}")/../…" && pwd)/<文件>` 的引用；group(1)
/// 是相对脚本所在目录的 `/../…`，group(2) 是文件名。
final RegExp _scriptRelativeRef = RegExp(
  r'dirname "\$\{BASH_SOURCE\[0\]\}"\)(/\.\./[^"]+)" && pwd\)/([A-Za-z0-9_.]+)',
);

/// 路径门（GitHub paths 过滤 / changes job 的正则都按文件匹配）用的探针：目录给目录下一个文件，
/// 文件原样。
String pathFilterProbe(String repo, String rel) =>
    FileSystemEntity.isDirectorySync(p.join(repo, rel))
    ? '$rel/probe.dart'
    : rel;

String _stripHashComments(String text) => text
    .replaceAll('\r\n', '\n')
    .split('\n')
    .map((String l) => l.replaceFirst(RegExp(r'(^|\s)#.*$'), ''))
    .join('\n');

/// 读登记表的脚本 / action / 构建文件（仓库相对路径）：直接提到 `tool/native_crates.py` 或
/// `crates.json` 的，加上引用了它们的（传递闭包）。workflow 自己不在返回值里，用
/// [readsNativeRegistry] 判断一段 workflow / job 文本。
Set<String> nativeRegistryReaders(String repo) {
  final Map<String, String> corpus = <String, String>{};
  void addDir(
    String rel,
    bool Function(String name) keep, {
    bool recursive = true,
  }) {
    final Directory d = Directory(p.join(repo, rel));
    if (!d.existsSync()) return;
    for (final File f
        in d
            .listSync(recursive: recursive, followLinks: false)
            .whereType<File>()) {
      if (!keep(p.basename(f.path))) continue;
      final String key = p.posix.joinAll(
        p.split(p.relative(f.path, from: repo)),
      );
      corpus[key] = _stripHashComments(f.readAsStringSync());
    }
  }

  bool script(String n) =>
      n.endsWith('.sh') ||
      n.endsWith('.ps1') ||
      n.endsWith('.py') ||
      n.endsWith('.yml') ||
      n.endsWith('.cmake') ||
      n == 'CMakeLists.txt' ||
      n.startsWith('Dockerfile');
  addDir('.github/actions', script);
  addDir('.github/scripts', script);
  addDir('tool', script);
  addDir('fushi/tool', script);
  addDir('packages/fushi_server/tool', script);
  addDir('packages/fushi_server/docker', script, recursive: false);
  addDir('native', script, recursive: false);
  for (final String platform in <String>['windows', 'linux', 'macos', 'ios']) {
    addDir('fushi/$platform', script, recursive: false);
  }
  corpus.removeWhere(
    (String k, String _) =>
        nativeRegistryFiles.contains(k) || k == 'tool/native_crates_test.py',
  );

  final Set<String> readers = <String>{
    for (final MapEntry<String, String> e in corpus.entries)
      if (e.value.contains('native_crates.py') ||
          e.value.contains('crates.json'))
        e.key,
  };
  bool grew = true;
  while (grew) {
    grew = false;
    for (final MapEntry<String, String> e in corpus.entries) {
      if (readers.contains(e.key)) continue;
      if (_references(e.value, readers)) {
        readers.add(e.key);
        grew = true;
      }
    }
  }
  return readers;
}

bool _references(String text, Set<String> readers) {
  for (final String r in readers) {
    if (text.contains(r)) return true;
    // 本地 action 以目录引用：`uses: ./.github/actions/<name>`。
    if (r.startsWith('.github/actions/')) {
      final String dir = r.split('/').take(3).join('/');
      if (RegExp('${RegExp.escape(dir)}(?![A-Za-z0-9_-])').hasMatch(text)) {
        return true;
      }
    }
  }
  return false;
}

/// 一段 workflow / job 文本（已去注释）读不读登记表：引用了某个读登记表的文件，或者跑
/// 平台 app 构建（Windows / Linux 的 CMake、macOS / iOS 的 Xcode 构建阶段都读登记表）。
bool readsNativeRegistry(String text, Set<String> readers) =>
    _references(text, readers) || nativeAppBuildPlatforms(text).isNotEmpty;

/// 文本里 `flutter build <平台>` 涉及的、由登记表驱动随包的平台。
Set<String> nativeAppBuildPlatforms(String text) => <String>{
  for (final String platform in <String>[
    'windows',
    'linux',
    'macos',
    'ios',
    'ipa',
  ])
    if (RegExp(
      r'\bflutter(?:\.bat)?\s+build\s+' + platform + r'\b',
    ).hasMatch(text))
      platform == 'ipa' ? 'ios' : platform,
};
