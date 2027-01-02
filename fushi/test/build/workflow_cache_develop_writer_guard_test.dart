// tests-for-changes: .github/workflows/**
// tests-for-changes: .github/actions/**

import 'package:flutter_test/flutter_test.dart';

import '../../tool/test_flow/ci_workflows.dart'
    show ciConditionConjuncts, ciModeSelected;
import '../helpers/workflow_yaml.dart';

/// 守卫（BUG-6904）：每个只读缓存的 key 都要有一个在 develop 上自动跑的写入者。
///
/// GitHub 的 Actions 缓存按 ref 分桶：一条 PR 只读得到自己的桶与基线 / 默认分支
/// （develop）的桶。所以 `actions/cache/restore` 的写入者若只在 pull_request 上跑，
/// 那条 key 对别的 PR 永远不存在，「读缓存」就成了每次都现下载 / 现编，而且看不出来：
/// 步骤是绿的，只多一行 `Cache not found`。RWKV 权重就是这样，直到
/// raw.githubusercontent.com 返回 503 把包测试弄红。
///
/// 认的写入者：所在 workflow 有 `push` 到 develop 或 `schedule`（定时任务跑在默认分支
/// develop 上），步骤是 `actions/cache` / `actions/cache/save` / 允许回存的 rust-cache，
/// 且 path、key 与读方一致。key 按写法比较：composite 的输出、`cache-primary-key`、
/// `inputs.*`、`env.*` 先换成真正的来源。
void main() {
  test('每个只读缓存的 key 都有一个在 develop 上自动跑的写入者', () {
    final List<_CacheUse> uses = _allCacheUses();
    final List<_CacheUse> readers = uses
        .where((_CacheUse u) => u.readOnly)
        .toList();
    final Set<String> written = <String>{
      for (final _CacheUse u in uses)
        if (u.writesOnDevelop) u.identity,
    };
    // 展开漏了一层（composite / 复用构建）时读方会骤减，断言就在跑空。
    expect(
      readers.map((_CacheUse u) => u.identity).toSet(),
      hasLength(greaterThanOrEqualTo(20)),
    );
    final Map<String, Set<String>> orphans = <String, Set<String>>{};
    for (final _CacheUse u in readers) {
      if (written.contains(u.identity)) continue;
      orphans.putIfAbsent(u.identity, () => <String>{}).add(u.where);
    }
    expect(
      orphans.entries
          .map(
            (MapEntry<String, Set<String>> e) => '${e.key}\n    读方：${e.value}',
          )
          .toList(),
      isEmpty,
      reason:
          '这些 key 只有人读、develop 上没有人写，读方每次都 miss。给它在 develop push 或 '
          'schedule 会跑的 workflow 里补一个写入者（小件放 actions-cache-warm.yml）。',
    );

    // 写入者全在能被仓库变量关掉的 job 里、读方却照跑：调试版一暂停（可能好几天）就等于没人写。
    final Set<String> alwaysWritten = <String>{
      for (final _CacheUse u in uses)
        if (u.writesOnDevelop && !u.pausable) u.identity,
    };
    expect(
      <String>{
        for (final _CacheUse u in readers)
          if (!u.pausable && !alwaysWritten.contains(u.identity)) u.step,
      },
      // 存量，只减不增：Gradle 的下载物 1.9 GB、读一次就续一次命，还有前缀回退；译文现生成只要几秒。
      <String>{'Cache Gradle caches', 'Restore generated translations'},
      reason:
          '这些 key 只有能被仓库变量关掉的 job 在写（FUSHI_PAUSE_DEBUG_RELEASE），暂停期间 PR 每次都 '
          'miss。写入者放到不受它管的 workflow（actions-cache-warm.yml）。',
    );
  });

  test('RWKV 权重缓存只有一份定义，key 由 fetch_model.sh 的内容得出', () {
    const String action = '.github/actions/rwkv-weights-cache/action.yml';
    // 去掉整行注释：说明文字可以提到脚本，步骤不行。
    String code(String path) => ciYamlFile(path)
        .readAsLinesSync()
        .where((String l) => !l.trimLeft().startsWith('#'))
        .join('\n');
    expect(
      <String>[
        for (final String path in ciYamlFiles())
          if (RegExp(
            r'fushi-rwkv-model-|path: native/fushi_rwkv/model',
          ).hasMatch(code(path)))
            path,
      ],
      <String>[action],
      reason: '读写这份缓存一律 uses ./.github/actions/rwkv-weights-cache，不在别处另写 key',
    );
    final Iterable<YamlMap> caches = actionDirectSteps(
      './.github/actions/rwkv-weights-cache',
      null,
    ).where((YamlMap s) => '${s['uses']}'.startsWith('actions/cache'));
    expect(caches, hasLength(2));
    for (final YamlMap cache in caches) {
      expect(
        cache['with']['key'],
        r"fushi-rwkv-model-${{ hashFiles('native/fushi_rwkv/fetch_model.sh') }}",
      );
    }
  });

  test('RWKV 权重缓存每次 develop push 与每小时各补一次，权重不进 artifact', () {
    const String file = 'actions-cache-warm.yml';
    final YamlMap on = workflowYaml(file)['on'] as YamlMap;
    final YamlMap push = on['push'] as YamlMap;
    expect(push['branches'], <String>['develop']);
    // 配额约一小时换一轮：被驱逐与这次 push 改了什么无关，不能按路径过滤。
    expect(push.keys, <String>['branches']);
    final String cron = (on['schedule'] as YamlList).single['cron'] as String;
    expect(cron, matches(RegExp(r'^\d+ \* \* \* \*$')));
    final YamlMap warm = workflowDirectSteps(file, 'rwkv-weights').singleWhere(
      (YamlMap s) => s['uses'] == './.github/actions/rwkv-weights-cache',
    );
    expect(warm['with']['seed'], 'true');
    // 许可不允许再分发（native/fushi_rwkv/UPSTREAM.md）：预热只写 Actions 缓存。
    for (final YamlMap step in allWorkflowSteps(file)) {
      expect('${step['uses']}', isNot(contains('upload-artifact')));
      expect('${step['uses']}', isNot(contains('release')));
    }
    for (final (String workflow, String job) in <(String, String)>[
      ('main.yml', 'package-tests'),
      ('release.yml', 'tests'),
      ('native-rwkv-gate.yml', 'rust-tests'),
    ]) {
      final YamlMap use = workflowDirectSteps(workflow, job).singleWhere(
        (YamlMap s) => s['uses'] == './.github/actions/rwkv-weights-cache',
      );
      expect(use['with'], isNull, reason: '$workflow 只读');
    }
  });
}

/// 某个 workflow job 里的一处缓存使用。
class _CacheUse {
  const _CacheUse({
    required this.where,
    required this.step,
    required this.pausable,
    required this.identity,
    required this.readOnly,
    required this.writesOnDevelop,
  });

  final String where;

  /// 步骤名。
  final String step;

  /// 所在 job 能被仓库变量关掉（[_pausable]）。
  final bool pausable;

  /// 同一条缓存记录：动作 + 平台 + path + key（rust-cache 另含它自动拼进 key 的 job id）。
  final String identity;
  final bool readOnly;
  final bool writesOnDevelop;
}

/// 一个步骤列表的求值环境：workflow job，或被某次调用展开的 composite。
class _Scope {
  const _Scope(this.name, this.steps, this.inputs, this.env);

  /// composite 的名字；workflow job 为空串。
  final String name;
  final List<YamlMap> steps;
  final Map<String, String> inputs;
  final Map<String, String> env;
}

/// 生成 key 的步骤读到、但不改变 key 的 composite 输入。产生 key 的步骤读到的其他输入都
/// 算进 key 的来源：读写两边传得不一样就不是同一条缓存。
const Map<String, Set<String>> _inputsOutsideKey = <String, Set<String>>{
  // 只决定写不写。
  'gen-i18n': <String>{'seed'},
  // cache_manifest.py plan / stage 的 key 只由平台、登记表、工具链算出；这些输入管编哪一半、
  // 传不传 artifact。
  'host-test-libs': <String>{
    'server',
    'build-part',
    'restore-only',
    'fetch-parts',
    'upload-artifact',
    'from-artifact',
  },
};

final RegExp _expression = RegExp(r'\$\{\{.*?\}\}', dotAll: true);
final RegExp _inputRef = RegExp(r'\binputs\.[\w-]+');

/// `steps.<id>.outputs.<name>` 拆成两段；不是这种写法为 null。
(String, String)? _stepOutput(String expression) {
  final List<String> parts = expression.split('.');
  if (parts.length != 4 || parts[0] != 'steps' || parts[2] != 'outputs') {
    return null;
  }
  return RegExp(r'^[\w-]+$').hasMatch(parts[3]) ? (parts[1], parts[3]) : null;
}

Map<String, String> _strings(Object? map) => <String, String>{
  if (map is YamlMap)
    for (final MapEntry<dynamic, dynamic> e in map.entries)
      '${e.key}': '${e.value}',
};

bool _runsOnDevelopByItself(YamlMap on) {
  if (on.containsKey('schedule')) return true;
  if (!on.containsKey('push')) return false;
  final Object? branches = (on['push'] as YamlMap?)?['branches'];
  return branches == null || (branches as YamlList).contains('develop');
}

List<_CacheUse> _allCacheUses() {
  final List<_CacheUse> out = <_CacheUse>[];
  for (final String path in ciYamlFiles()) {
    if (!path.startsWith('.github/workflows/')) continue;
    final String file = path.split('/').last;
    if (isBuildWorkflow(file)) continue;
    final YamlMap workflow = workflowYaml(file);
    final Object? on = workflow['on'];
    final bool develop = on is YamlMap && _runsOnDevelopByItself(on);
    final YamlMap jobs = workflow['jobs'] as YamlMap;
    for (final String id in jobs.keys.cast<String>()) {
      final YamlMap caller = jobs[id] as YamlMap;
      final YamlMap job = workflowJob(file, id);
      final String? called = caller['uses'] as String?;
      // rust-cache 拼的是 github.job：复用构建里是被调文件里的 job 名。
      final String innerId = called == null
          ? id
          : (workflowYaml(called.split('/').last)['jobs'] as YamlMap)
                    .keys
                    .single
                as String;
      final _Scope scope = _Scope(
        '',
        (job['steps'] as YamlList).cast<YamlMap>().toList(),
        _strings(caller['with']),
        <String, String>{..._strings(workflow['env']), ..._strings(job['env'])},
      );
      final bool jobRuns =
          !_otherEventOnly(caller['if']) && !_otherEventOnly(job['if']);
      final bool pausable = _pausable(caller['if']) || _pausable(job['if']);
      for (final String os in _platforms(job)) {
        _walk(scope, (YamlMap step, _Scope at, bool runs) {
          final _CacheUse? use = _useOf(
            step,
            at,
            os: os,
            job: innerId,
            where: '$file/$id',
            develop: develop && jobRuns && runs,
            pausable: pausable,
          );
          if (use != null) out.add(use);
        });
      }
    }
  }
  return out;
}

/// `runs-on` 对应的平台；矩阵 runner 取矩阵里出现的全部平台。
Set<String> _platforms(YamlMap job) {
  final String runsOn = '${job['runs-on']}';
  final String text = runsOn.contains('matrix.')
      ? '${job['strategy']}'
      : runsOn;
  final Set<String> found = <String>{
    if (text.contains('ubuntu') || text.contains('linux')) 'Linux',
    if (text.contains('macos') || text.contains('xcode')) 'macOS',
    if (text.contains('windows')) 'Windows',
  };
  if (found.isEmpty) throw FormatException('认不出平台：runs-on: $runsOn');
  return found;
}

void _walk(
  _Scope scope,
  void Function(YamlMap step, _Scope scope, bool runs) visit, [
  bool runs = true,
]) {
  final String? mode = scope.inputs['mode'];
  for (final YamlMap step in scope.steps) {
    final String condition = '${step['if'] ?? ''}';
    if (mode != null && !ciModeSelected(condition, mode)) continue;
    if (_switchedOff(step, scope)) continue;
    final bool here = runs && !_otherEventOnly(condition);
    visit(step, scope, here);
    if ('${step['uses']}'.startsWith('./.github/actions/')) {
      _walk(_enter(step, scope), visit, here);
    }
  }
}

/// 展开 [step] 对 composite 的调用：输入取调用方传的值，没传取默认值。
_Scope _enter(YamlMap step, _Scope caller) {
  final String uses = step['uses'] as String;
  final YamlMap action = actionYaml(uses);
  final Map<String, String> passed = _strings(step['with']);
  return _Scope(
    uses.split('/').last,
    (action['runs']['steps'] as YamlList).cast<YamlMap>().toList(),
    <String, String>{
      for (final MapEntry<dynamic, dynamic> e
          in (action['inputs'] as YamlMap? ?? YamlMap()).entries)
        '${e.key}': passed.containsKey(e.key)
            ? _resolve(passed['${e.key}']!, caller)
            : '${(e.value as YamlMap?)?['default'] ?? ''}',
    },
    const <String, String>{},
  );
}

/// 条件只放行 push / schedule 以外的事件：develop 上不会自己跑到。
bool _otherEventOnly(Object? condition) =>
    ciConditionConjuncts('${condition ?? ''}').any((String term) {
      final List<String> sides = term.split(' == ');
      return sides.length == 2 &&
          sides.first == 'github.event_name' &&
          sides.last != "'push'" &&
          sides.last != "'schedule'";
    });

/// 条件看仓库变量（`vars.*`）：主人一关（调试版暂停就是 FUSHI_PAUSE_DEBUG_RELEASE）它就不跑，
/// 可能连着好几天，那时它写的缓存等于没有写入者。
bool _pausable(Object? condition) =>
    '${condition ?? ''}'.contains(RegExp(r'\bvars\.'));

/// 条件要求某个输入为 'true'（直接写，或经一个同名的步骤输出），而调用方没有打开它。
bool _switchedOff(YamlMap step, _Scope scope) {
  for (final String term in ciConditionConjuncts('${step['if'] ?? ''}')) {
    final List<String> sides = term.split(' == ');
    if (sides.length != 2 || sides.last != "'true'") continue;
    final String name = sides.first.startsWith('inputs.')
        ? sides.first.substring('inputs.'.length)
        : _stepOutput(sides.first)?.$2 ?? '';
    final String? value = scope.inputs[name];
    if (value == null) continue;
    if (value.isEmpty || value == 'false') return true;
    // 传进来的是比较式（`inputs.mode == 'release'`，输入已代入成字面量）。
    final List<String> compared = _body(value).split(' == ');
    if (compared.length == 2 &&
        compared.every((String c) => c.startsWith("'") && c.endsWith("'")) &&
        compared.first != compared.last) {
      return true;
    }
  }
  return false;
}

_CacheUse? _useOf(
  YamlMap step,
  _Scope scope, {
  required String os,
  required String job,
  required String where,
  required bool develop,
  required bool pausable,
}) {
  final String action = '${step['uses']}'.split('@').first;
  final Map<String, String> inputs = _strings(step['with']);
  final String at = '$where「${step['name'] ?? action}」';
  if (action == 'Swatinem/rust-cache') {
    final String? saveIf = inputs['save-if'];
    return _CacheUse(
      where: at,
      step: '${step['name'] ?? action}',
      pausable: pausable,
      identity: <String>[
        'rust-cache',
        os,
        inputs.containsKey('shared-key') ? '' : job,
        _resolve(inputs['workspaces'] ?? '', scope),
        _resolve(inputs['shared-key'] ?? inputs['key'] ?? '', scope),
      ].join(' | '),
      readOnly: saveIf != null && saveIf != 'true',
      writesOnDevelop: develop && saveIf != 'false' && !_otherEventOnly(saveIf),
    );
  }
  if (!action.startsWith('actions/cache')) return null;
  final String key = _resolve(inputs['key']!, scope);
  final String cachePath = _resolve(inputs['path']!, scope);
  // 缓存版本把 Windows 与其余平台分开；Linux 与 macOS 只在 key / path 自己带平台、或 key
  // 是脚本算出来的（看不出带没带）时才分开。
  final bool perPlatform = RegExp(r'runner\.|<').hasMatch('$key$cachePath');
  return _CacheUse(
    where: at,
    step: '${step['name'] ?? action}',
    pausable: pausable,
    identity: <String>[
      'actions/cache',
      os == 'Windows' || perPlatform ? os : 'Linux / macOS',
      cachePath.trim().split(RegExp(r'\s*\n\s*')).join(' + '),
      key,
    ].join(' | '),
    readOnly: action == 'actions/cache/restore',
    writesOnDevelop: develop && action != 'actions/cache/restore',
  );
}

/// 去掉表达式外面的 `${{ }}`；没有就原样返回。
String _body(String expression) =>
    expression.startsWith(r'${{') && expression.endsWith('}}')
    ? expression.substring(3, expression.length - 2).trim()
    : expression;

/// 把 [value] 里的表达式换成它真正的来源，让读方与写方的写法可以直接比较。
String _resolve(String value, _Scope scope) =>
    value.replaceAllMapped(_expression, (Match m) {
      String e = _body(m[0]!);
      // `<条件> && steps.x.outputs.y || ''`：命中条件时就是那个输出。
      if (e.endsWith(" || ''")) {
        final String chosen = e
            .substring(0, e.length - " || ''".length)
            .split(' && ')
            .last;
        if (_stepOutput(chosen) != null) e = chosen;
      }
      final (String, String)? output = _stepOutput(e);
      if (output != null) return _output(output.$1, output.$2, scope);
      final int dot = e.indexOf('.');
      if (dot > 0) {
        final String name = e.substring(dot + 1);
        final String? plain = switch (e.substring(0, dot)) {
          'inputs' => scope.inputs[name],
          'env' => scope.env[name],
          _ => null,
        };
        if (plain != null) return plain;
      }
      e = e.replaceAllMapped(_inputRef, (Match i) {
        final String? passed = scope.inputs[i[0]!.substring('inputs.'.length)];
        return passed == null ? i[0]! : "'$passed'";
      });
      return '\${{ $e }}';
    });

String _output(String id, String name, _Scope scope) {
  final YamlMap step = scope.steps.singleWhere(
    (YamlMap s) => s['id'] == id,
    orElse: () => throw FormatException('${scope.name}: 没有步骤 $id'),
  );
  final String uses = '${step['uses'] ?? ''}';
  if (uses.startsWith('actions/cache') && name == 'cache-primary-key') {
    return _resolve(step['with']['key'] as String, scope);
  }
  if (uses.startsWith('./.github/actions/')) {
    final YamlMap outputs = actionYaml(uses)['outputs'] as YamlMap;
    return _resolve(outputs[name]['value'] as String, _enter(step, scope));
  }
  // 脚本算出来的值：用「哪个 composite 的哪个输出 + 它读到的输入」代表。
  final Set<String> ignored = _inputsOutsideKey[scope.name] ?? const <String>{};
  final Set<String> read = <String>{
    for (final RegExpMatch m in _inputRef.allMatches(
      '${step['env']} ${step['run']}',
    ))
      m[0]!.substring('inputs.'.length),
  }.difference(ignored);
  return '<${<String>[if (scope.name.isNotEmpty) scope.name, name, for (final String input in read.toList()..sort()) '$input=${scope.inputs[input]}'].join(' ')}>';
}
