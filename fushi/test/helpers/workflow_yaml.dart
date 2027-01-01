// tests-for-changes: .github/workflows/**
// tests-for-changes: .github/actions/**
import 'dart:io';

import 'package:yaml/yaml.dart';

import '../../tool/test_flow/ci_workflows.dart'
    show ciModeSelected, ciYamlSourcePaths;

export 'package:yaml/yaml.dart' show YamlMap, YamlList, loadYaml;

Directory _repositoryRoot() {
  Directory dir = Directory.current.absolute;
  while (!Directory('${dir.path}/.github/workflows').existsSync()) {
    if (dir.parent.path == dir.path) throw StateError('找不到 .github/workflows');
    dir = dir.parent;
  }
  return dir;
}

final Directory _root = _repositoryRoot();

/// 仓库根的绝对路径。测试要调 `tool/test_flow/ci_workflows.dart` 的读取函数
/// （`readCiWorkflows` 等，按形参拼根）时从这里拿根：根写出在本文件，扫描面声明
/// （本文件头的 `.github/workflows/**`、`.github/actions/**`）就只写这一处，
/// 调用方不再各自声明。
String get ciRepoRoot => _root.path;

/// CI 实际执行的全部 YAML（workflows + composite actions）的仓库相对路径，
/// 唯一枚举入口见 `ciYamlSourcePaths`。扫步骤正文（shell / pwsh /
/// `powershell -File` / sed / apt / 退出码）的守卫一律从这里枚举，步骤搬进
/// composite action 也逃不出守卫。
List<String> ciYamlFiles() => ciYamlSourcePaths(_root.path);

/// [ciYamlFiles] 里一条路径对应的文件。
File ciYamlFile(String path) => File('${_root.path}/$path');
final Map<String, YamlMap> _documents = <String, YamlMap>{};

YamlMap _read(String path) => _documents.putIfAbsent(path, () {
  if (!path.endsWith('.yml') && !path.endsWith('.yaml')) {
    throw FormatException('不是 YAML 文件：$path');
  }
  final File source = File('${_root.path}/$path');
  return loadYaml(source.readAsStringSync(), sourceUrl: source.uri) as YamlMap;
});

/// 入口的触发器、并发、权限、needs 和 job 级条件均读原始节点。
YamlMap workflowYaml(String file) => _read('.github/workflows/$file');

YamlMap _caller(String file, String job) =>
    workflowYaml(file)['jobs'][job] as YamlMap;

/// 本地构建 workflow 单 job。拒绝静默漏检拆分出的第二个 job。
///
/// 被调用的那个自己也是入口（release.yml 为 push 调用 release-desktop.yml）时返回调用处本身：它没有步骤，
/// 那些 job 由守卫按那个文件自己的名字逐个查。
YamlMap workflowJob(String file, String job) {
  final YamlMap caller = _caller(file, job);
  final String? uses = caller['uses'] as String?;
  if (uses == null) return caller;
  if (!uses.startsWith('./.github/workflows/')) {
    throw FormatException('$file/$job: 无法解析外部 workflow $uses');
  }
  final YamlMap called = _read(uses.substring(2));
  if (!(called['on'] as YamlMap).containsKey('workflow_call')) {
    throw FormatException('$file/$job: $uses 未声明 workflow_call');
  }
  if ((called['on'] as YamlMap).length > 1) return caller;
  return (called['jobs'] as YamlMap).values.single as YamlMap;
}

/// 只求值独立的 inputs.mode 比较，保留事件、凭据、缓存命中等运行时条件。
bool _selected(YamlMap step, String? mode) {
  final String condition = step['if']?.toString() ?? '';
  return mode == null || ciModeSelected(condition, mode);
}

YamlMap actionYaml(String uses) => _read('${uses.substring(2)}/action.yml');
List<YamlMap> actionDirectSteps(String uses, String? mode) =>
    (actionYaml(uses)['runs']['steps'] as YamlList)
        .cast<YamlMap>()
        .where((YamlMap step) => _selected(step, mode))
        .toList();

Iterable<YamlMap> _expand(
  YamlList steps,
  String? mode,
  Set<String> stack,
) sync* {
  for (final YamlMap step in steps.cast<YamlMap>()) {
    if (!_selected(step, mode)) continue;
    yield step;
    final String? uses = step['uses'] as String?;
    if (uses == null || !uses.startsWith('./.github/actions/')) continue;
    if (stack.contains(uses)) throw FormatException('循环调用 $uses');
    final YamlMap action = actionYaml(uses);
    final String? input =
        (step['with']?['mode'] ?? action['inputs']?['mode']?['default'])
            as String?;
    final String? inner = input == r'${{ inputs.mode }}' ? mode : input;
    yield* _expand(action['runs']['steps'] as YamlList, inner, <String>{
      ...stack,
      uses,
    });
  }
}

YamlList _stepsOf(String file, String job) =>
    workflowJob(file, job)['steps'] as YamlList? ?? YamlList();

/// 保留动作边界。适用于相邻步骤、action 输出或作用域内的 id。
List<YamlMap> workflowDirectSteps(String file, String job) {
  final String? mode = _caller(file, job)['with']?['mode'] as String?;
  return _stepsOf(
    file,
    job,
  ).cast<YamlMap>().where((YamlMap s) => _selected(s, mode)).toList();
}

/// 复用构建文件按调用处展开，避免把同一步计为第三个入口。
bool isBuildWorkflow(String file) =>
    file.startsWith('_build-') &&
    (workflowYaml(file)['on'] as YamlMap).keys.single == 'workflow_call';

/// 让 [file] 开跑的触发器：它自己的 `on:`，加上把它当另一个入口调用的 workflow 的（release.yml 为 push
/// 调用 release-desktop.yml）。
List<YamlMap> workflowTriggers(String file) => <YamlMap>[
  if (workflowYaml(file)['on'] case final YamlMap on) on,
  if (!isBuildWorkflow(file))
    for (final String path in ciYamlFiles())
      if (path.startsWith('.github/workflows/') &&
          workflowYaml(path.split('/').last)['on'] is YamlMap &&
          ((_read(path)['jobs'] as YamlMap?)?.values ?? const <Object?>[]).any(
            (Object? job) =>
                (job! as YamlMap)['uses'] == './.github/workflows/$file',
          ))
        _read(path)['on'] as YamlMap,
];

/// 展开本地 composite，同时保留调用步骤本身，以便检查传参和执行顺序。
List<YamlMap> workflowSteps(String file, String job) => _expand(
  _stepsOf(file, job),
  _caller(file, job)['with']?['mode'] as String?,
  <String>{},
).toList();

List<YamlMap> allWorkflowSteps(String file) => <YamlMap>[
  for (final String job
      in (workflowYaml(file)['jobs'] as YamlMap).keys.cast<String>())
    ...workflowSteps(file, job),
];

/// 只合并 run 脚本。步骤归属、先后和参数用 [workflowSteps] 检查。
String workflowRuns(String file, [String? job]) =>
    (job == null ? allWorkflowSteps(file) : workflowSteps(file, job))
        .map((YamlMap s) => s['run'])
        .whereType<String>()
        .join('\n');

extension WorkflowStepLookup on List<YamlMap> {
  YamlMap namedStep(String name) => singleWhere(
    (YamlMap s) => s['name'] == name,
    orElse: () => throw StateError('缺少步骤「$name」'),
  );

  int stepIndex(String name) => indexOf(namedStep(name));
  String stepRun(String name) => namedStep(name)['run'] as String;
}
