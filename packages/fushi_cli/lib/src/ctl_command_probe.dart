/// 命令表守卫用的探针：用合成的 argv 试拼 `build:` 写法的命令会发出的请求，再判断它
/// 是否命中某条已登记的 [OpSpec]。命中说明同一个端点被声明了两份（op 的路径 / 风险 /
/// 参数表一份，命令里的路径字面量一份），守卫据此判红。
library;

import 'package:args/args.dart';

import 'package:fushi_cli/src/commands/srs_commands.dart'
    show kSrsCardTypes, kSrsEntityKinds;
import 'package:fushi_cli/src/ctl_commands.dart';
import 'package:fushi_cli/src/ctl_routes.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// 位置参数的候选组合：覆盖「一个 id」「两个段」「id + JSON」「on|off」「枚举词」等形状。
final List<List<String>> _kProbePositionals = <List<String>>[
  <String>[],
  <String>['probe'],
  <String>['probe', 'probe'],
  <String>['probe', 'probe', 'probe'],
  <String>['probe', '{}'],
  <String>['{}'],
  <String>['on'],
  <String>['probe', 'on'],
  <String>['book', 'probe'],
  <String>[kSrsCardTypes.first],
  <String>[kSrsEntityKinds.first, 'probe', 'probe'],
];

/// 选项的候选值（只取 [ArgParser] 里真有的那些；限定了可选值的取第一个）。
const Map<String, String> _kProbeOptions = <String, String>{
  'keep': 'current',
  'note': 'probe',
  'query': 'probe',
  'q': 'probe',
  'provider': 'anidb',
  'external-id': '1',
  'episode-group': 'probe',
  'feature': 'probe',
  'value': 'probe',
  'user': 'probe',
};

/// 「带」与「不带」各试一遍的选项：有的命令必填（`anki delete --collection`），有的命令
/// 拿它代替位置参数、两个一起给就是用法错误（服务端 `scrape search --collection`）。
const Map<String, String> _kProbeEitherOptions = <String, String>{
  'collection': 'probe',
};

/// 按 [parser] 真有的选项把 [values] 拼成 argv；[_kProbeEitherOptions] 有命中时多给一份
/// 带上它们的。
List<List<String>> _probeOptionSets(
  ArgParser parser,
  Map<String, String> values,
) {
  List<String> argv(Map<String, String> values) => <String>[
    for (final MapEntry<String, String> e in values.entries)
      if (parser.options[e.key] case final Option option
          when !option.isFlag) ...<String>[
        '--${e.key}',
        option.allowed?.first ?? e.value,
      ],
  ];
  final List<String> base = argv(values);
  final List<String> either = argv(_kProbeEitherOptions);
  return <List<String>>[
    base,
    if (either.isNotEmpty) <String>[...base, ...either],
  ];
}

const Set<String> _kProbeFlags = <String>{'yes'};

/// 用合成 argv 拼 [spec] 的请求；所有候选都拼不出（用法错误）时返回 null。
/// [parser] 是这条命令实际使用的参数表。
CtlRequestSpec? probeCtlRequest(
  CtlCommandSpec spec,
  ArgParser parser, {
  CtlSurface surface = CtlSurface.desktop,
}) {
  final List<String> flags = <String>[
    for (final String flag in _kProbeFlags)
      if (parser.options[flag]?.isFlag ?? false) '--$flag',
  ];
  for (final List<String> options in _probeOptionSets(parser, _kProbeOptions)) {
    for (final List<String> positionals in _kProbePositionals) {
      final ArgResults args = parser.parse(<String>[...options, ...flags]);
      final CtlCommandContext context = CtlCommandContext(
        args,
        rest: positionals,
        surface: surface,
        err: StringBuffer(),
        readSecret: (String _) => 'probe',
      );
      try {
        return spec.request(context);
      } on CtlUsageError {
        continue;
      }
    }
  }
  return null;
}

/// 删除确认守卫多试的位置参数（多动词命令的删除动词、要特定形状的 id）。
const List<List<String>> _kDeleteProbePositionals = <List<String>>[
  <String>['1'],
  <String>['probe', '1'],
  <String>['probe', 'bgm'],
  <String>['asr', 'probe'],
  <String>['video', 'probe'],
  <String>['clear'],
  <String>['clear', 'book:probe'],
  <String>['book:probe'],
  <String>['rm', 'probe'],
  <String>['probe', 'rm', 'probe'],
  <String>['DELETE', '/api/admin/probe'],
];

/// 会改变删除性质的开关：逐个单独打开试。
const List<String> _kDeleteProbeFlags = <String>[
  'failed',
  'revoke',
  'purge',
  'discard-unsynced',
];

/// 合成 argv 逐个试 [spec]，回拼得出的全部请求；[confirmed] = 带不带 `--yes`。
/// [refusals] 收拼不出时的用法错误（守卫看它是不是要 `--yes`）。
List<CtlRequestSpec> probeAllCtlRequests(
  CtlCommandSpec spec,
  ArgParser parser, {
  required bool confirmed,
  CtlSurface surface = CtlSurface.desktop,
  List<CtlUsageError>? refusals,
}) {
  final List<List<String>> optionSets = <List<String>>[
    for (final List<String> options in _probeOptionSets(
      parser,
      <String, String>{
        ..._kProbeOptions,
        'kind': 'probe',
        'range': 'probe',
        // 没设的变量：让读密钥的命令回用法错误，不去等标准输入。
        'from-env': 'FUSHI_PROBE_UNSET',
      },
    ))
      <String>[
        ...options,
        if (confirmed && parser.options.containsKey('yes')) '--yes',
      ],
  ];
  final List<CtlRequestSpec> requests = <CtlRequestSpec>[];
  for (final List<String> flags in <List<String>>[
    for (final List<String> options in optionSets) ...<List<String>>[
      options,
      for (final String flag in _kDeleteProbeFlags)
        if (parser.options[flag]?.isFlag ?? false)
          <String>[...options, '--$flag'],
    ],
  ]) {
    for (final List<String> positionals in <List<String>>[
      ..._kProbePositionals,
      ..._kDeleteProbePositionals,
    ]) {
      try {
        requests.add(
          spec.request(
            CtlCommandContext(
              parser.parse(flags),
              rest: positionals,
              surface: surface,
              err: StringBuffer(),
              readSecret: (String _) => 'probe',
            ),
          ),
        );
      } on CtlUsageError catch (error) {
        refusals?.add(error);
      }
    }
  }
  return requests;
}

/// 桌面端的 [probeCtlRequest]：参数表就是命令自己的 `configure`（与 `fushi_cli` 按
/// 子命令挂选项同一份）。
CtlRequestSpec? probeDesktopCtlRequest(CtlCommandSpec spec) {
  final ArgParser parser = ArgParser();
  spec.configureParser(parser);
  return probeCtlRequest(spec, parser);
}

/// [request] 是否打在 [op] 声明的端点上（method 相同、路径能被它的模式匹配）。
/// 原始端点（[OpSpec.raw]，如互联代调的 `*rest`）不算：它们本来就是透传。
bool ctlRequestHitsOp(CtlRequestSpec request, OpSpec op) =>
    !op.raw &&
    ctlRequestHitsRoute(
      request,
      CtlRoute(op.method, op.pattern, _unusedHandler, paths: op.paths),
    );

/// [request] 是否打在 [route] 上（method 相同、路径能被它的模式匹配；原始路由不算）。
bool ctlRequestHitsRoute(CtlRequestSpec request, CtlRoute route) {
  if (route.isRaw || route.method != request.method) return false;
  try {
    return route.match(request.path) != null;
  } on ArgumentError {
    // 字面前缀对上、但段解码失败：仍是这条端点。
    return true;
  } on FormatException {
    return true;
  }
}

Future<Object?> _unusedHandler(CtlCall call) async => null;
