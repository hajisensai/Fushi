// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';

import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('构造操作目录时不应访问 ref');
}

/// 还没迁到 [OpSpec] 的旧写法的全部存量——只许减不许增（架构重构 C1）。基线按**身份**
/// 记，不只记个数：迁走一条、再新写一条旧写法的等量互换也会红。
///
/// - `legacyRoutes`：app 的手写路由（[CtlRoute.op] 为 null：手写 [CtlRoute] + 另写
///   一份 [OpDescription]、靠 `METHOD pattern` 字符串配对），逐条列出；
/// - `legacyCliCommands`：`fushi_cli` 里自己拼请求路径的命令（`CtlCommandSpec(build:)`，
///   没有 `op`），逐条列出；
/// - `legacyOpConstructions`：全仓 `lib/` 里 `OpDescription(` / `FushiOp(` 的构造处数，
///   按文件记（app、`fushi_server` 的 `server.*` 目录、`fushi_engine` 的复习操作都在内）；
/// - `stringRouteRefs`：按 `METHOD pattern` 字符串引用别的路由的调用处数
///   （`callRoute` / `readBackUndo` / `readListField` / `kit.route`），按文件记。按文件
///   记数挡不住同一个文件里迁一处、加一处的互换——那种改动在这个文件的 diff 里一眼可见。
///
/// 结构约束（id 形状、read 不带撤销、写操作可撤销或 irreversible、inPath 与模式一致、
/// 地址类参数必须选语义角色、remoteUrl 参数 / 装扩展必须先确认、longRunning 必须带
/// taskStatus、OpSpec 来路的表态参数必须有 OpGateRule）在 [FushiOp] 构造时检查，组
/// 目录即炸，不在这里；服务端目录（`server.*`）是同一条规则。
///
/// 迁走一批后缩小基线：
/// `FUSHI_OP_LEGACY_SURFACE_WRITE=1 dart tool/heavy.dart -- flutter test test/ops/op_catalog_ratchet_guard_test.dart --no-pub`
/// 重写只会缩小：实际存量有任何一项超出现有基线时拒绝写。
const String _baselinePath = 'test/ops/goldens/op_legacy_surface.json';

/// 有意不进操作目录的路由前缀，值写明理由。
const Map<String, String> kRoutePrefixesNotForAi = <String, String>{
  '/api/admin/ai/agent/': 'AI 助手自己的会话 / 操作记录接口：AI 不能调 AI，终端版 AI 用',
};

/// 源码扫描的范围：app 与各包的 `lib/`（cwd 是 `fushi/`）。
List<SourceFile> _libSources() => productDartSources();

/// 仓库根相对的 posix 路径（`fushi/lib/…`、`packages/…`）。
String _repoPath(SourceFile file) {
  final String path = file.path;
  return path.startsWith('../') ? path.substring(3) : 'fushi/$path';
}

/// 每个文件里 [pattern] 的命中数（0 的不记）；[skip] 是定义这些 API 的文件。
Map<String, int> _countPerFile(
  List<SourceFile> sources,
  RegExp pattern,
  Set<String> skip,
) {
  final Map<String, int> out = <String, int>{};
  for (final SourceFile file in sources) {
    final String path = _repoPath(file);
    if (skip.contains(path)) continue;
    final int count = pattern.allMatches(file.text).length;
    if (count > 0) out[path] = count;
  }
  return Map<String, int>.fromEntries(
    out.entries.toList()..sort(
      (MapEntry<String, int> a, MapEntry<String, int> b) =>
          a.key.compareTo(b.key),
    ),
  );
}

final RegExp _legacyOpConstruction = RegExp(
  r'\b(?:OpDescription|FushiOp)\s*\(',
);
final RegExp _stringRouteRef = RegExp(
  r'\b(?:callRoute|readBackUndo|readListField)\s*\(|\bkit\.route\s*\(',
);

/// [actual] 超出 [baseline] 的项（新增的身份，或某个文件的数涨了）。
List<String> _growth(Object? actual, Object? baseline) {
  if (actual is List) {
    final Set<Object?> known = (baseline as List? ?? const <Object?>[]).toSet();
    return <String>[
      for (final Object? item in actual)
        if (!known.contains(item)) '$item',
    ];
  }
  final Map<String, Object?> counts = actual! as Map<String, Object?>;
  final Map<Object?, Object?> known = baseline as Map? ?? const <String, int>{};
  return <String>[
    for (final MapEntry<String, Object?> e in counts.entries)
      if ((e.value! as int) > (known[e.key] as int? ?? 0))
        '${e.key}: ${known[e.key] ?? 0} → ${e.value}',
  ];
}

/// [wanted] 里以 `'…'` 或 `"…"` 出现在 [source] 中的那些。只扫一遍 [source]：[wanted] 都不含
/// 引号，所以它被引号包着出现时，两侧正是同一种引号里相邻的两个。几百个模式各在几千个文件里
/// `contains` 一遍要两分多钟，占掉这份守卫几乎全部时间。
Set<String> _quotedIn(String source, Set<String> wanted) {
  final Set<String> found = <String>{};
  for (final String quote in const <String>["'", '"']) {
    int from = source.indexOf(quote);
    while (from >= 0) {
      final int to = source.indexOf(quote, from + 1);
      if (to < 0) break;
      final String inside = source.substring(from + 1, to);
      if (wanted.contains(inside)) found.add(inside);
      from = to;
    }
  }
  return found;
}

void main() {
  final OpContext context = OpContext(ref: _UnusedRef());
  final List<CtlRoute> domain = buildDomainOpRoutes(context);
  final OpCatalog catalog = buildAppOpCatalog(context, domain);
  final Set<CtlRoute> described = <CtlRoute>{
    for (final FushiOp op in catalog.ops) op.route,
  };
  final List<SourceFile> sources = _libSources();

  test('每个可撤销操作必须绑定字段和后端，不得重建读回路由撤销', () {
    final List<FushiOp> writes = catalog.ops
        .where((FushiOp op) => op.risk == OpRisk.write)
        .toList();
    expect(writes, isNotEmpty);
    for (final FushiOp op in writes) {
      final OpUndo undo = op.undo!;
      expect(undo.ownedFields, isNotEmpty, reason: op.id);
      expect(undo.ownedFields, isNot(contains('*')), reason: op.id);
      expect(undo.restore, isA<ConditionalRestore>(), reason: op.id);
    }
    final RegExp oldKit = RegExp(r'\b(?:readBackUndo|inverseRouteUndo)\s*\(');
    expect(<String>[
      for (final SourceFile source in sources)
        if (oldKit.hasMatch(source.text)) _repoPath(source),
    ], isEmpty);
  });

  test('所有可撤销操作在访问存储前拒绝超出声明范围的撤销记录', () async {
    for (final FushiOp op in catalog.ops) {
      final OpUndo? undo = op.undo;
      if (undo == null) continue;
      final OpUndoOutcome outcome = await undo.revert(const <String, Object?>{
        '_fushiUndoFields': <String>['*'],
      });
      expect(outcome.status, OpUndoStatus.superseded, reason: op.id);
    }
  });

  test('委托给组合操作的固定后端也拒绝不完整的字段范围', () async {
    for (final String id in <String>[
      'video.episode.pin',
      'video.work.regroup',
      'video.file.move',
    ]) {
      final OpUndo undo = catalog[id]!.undo!;
      final Set<String> partial = undo.ownedFields.skip(1).toSet();
      expect(partial, isNotEmpty, reason: id);
      final OpUndoOutcome outcome = await undo.restore.restoreIfCurrent(
        const <String, Object?>{},
        partial,
      );
      expect(outcome.status, OpUndoStatus.superseded, reason: id);
    }
  });

  test('旧写法的存量只许减不许增（手写路由 / 自拼路径的 CLI 命令 / OpDescription 构造处 / '
      '字符串路由引用）', () {
    final Map<String, Object?> actual = <String, Object?>{
      'legacyRoutes': <String>[
        for (final CtlRoute route in domain)
          if (route.op == null) '${route.method} ${route.pattern}',
      ]..sort(),
      'legacyCliCommands': <String>[
        for (final CtlCommandGroup group in kCtlCommandGroups)
          for (final CtlCommandSpec command in group.commands)
            if (command.op == null) '${group.name} ${command.name}',
      ]..sort(),
      'legacyOpConstructions': _countPerFile(
        sources,
        _legacyOpConstruction,
        const <String>{'packages/fushi_cli/lib/src/ops/fushi_op.dart'},
      ),
      'stringRouteRefs': _countPerFile(sources, _stringRouteRef, const <String>{
        'fushi/lib/src/ops/op_describe_kit.dart',
      }),
    };
    final File file = File(_baselinePath);
    final Map<String, Object?> baseline = file.existsSync()
        ? jsonDecode(file.readAsStringSync()) as Map<String, Object?>
        : const <String, Object?>{};
    final List<String> grown = <String>[
      if (file.existsSync())
        for (final String key in actual.keys)
          for (final String item in _growth(actual[key], baseline[key]))
            '$key  $item',
    ];
    expect(
      grown,
      isEmpty,
      reason:
          '旧写法只减不增。新操作写 OpSpec（packages/fushi_cli/lib/src/ops/specs/）并 '
          'bind；CLI 命令用 CtlCommandSpec(op:, call:)；调已迁操作用 kit.invoke。'
          '基线不能靠重写放行。\n${grown.join('\n')}',
    );
    final String rendered =
        '${const JsonEncoder.withIndent('  ').convert(actual)}\n';
    if (Platform.environment['FUSHI_OP_LEGACY_SURFACE_WRITE'] == '1') {
      file
        ..createSync(recursive: true)
        ..writeAsStringSync(rendered);
      return;
    }
    expect(file.existsSync(), isTrue, reason: '缺基线 $_baselinePath（见本文件头的重写命令）');
    expect(
      rendered,
      file.readAsStringSync().replaceAll('\r\n', '\n'),
      reason: '又迁走了一批：按本文件头的命令把基线缩小到现在的实际存量',
    );
  });

  test('自拼请求的 CLI 命令不许打到已迁到 OpSpec 的路由上（同一端点不声明两份）', () {
    // 已迁的路由，路径 / method / 风险 / 参数表只在 OpSpec 里写一次；CLI 命令用
    // CtlCommandSpec(op:, call:) 引用它。这里用合成 argv 试拼每条 build 写法的命令
    // （probeCtlRequest），打到 app 上已迁的路由就红。拼不出请求的命令由上面的
    // legacyCliCommands 存量兜住（只减不增）。服务端命令表的同一条守卫在
    // packages/fushi_server/test/admin_route_table_guard_test.dart。
    final List<CtlRoute> migrated = <CtlRoute>[
      for (final CtlRoute route in domain)
        if (route.op != null) route,
    ];
    expect(migrated, isNotEmpty);
    final List<String> duplicated = <String>[];
    int probed = 0;
    for (final CtlCommandGroup group in kCtlCommandGroups) {
      for (final CtlCommandSpec command in group.commands) {
        if (command.op != null) continue;
        if (command.run != null && command.runWhen == null) continue;
        final CtlRequestSpec? request = probeDesktopCtlRequest(command);
        if (request == null) continue;
        probed++;
        for (final CtlRoute route in migrated) {
          if (ctlRequestHitsRoute(request, route)) {
            duplicated.add(
              '${group.name} ${command.name} → ${request.method} '
              '${request.path} 已由 ${route.method} ${route.pattern} 的 OpSpec 声明',
            );
          }
        }
      }
    }
    expect(probed, greaterThan(0));
    expect(
      duplicated,
      isEmpty,
      reason: '改成 CtlCommandSpec(op:, call:) 引用声明，删掉手写路径',
    );
  });

  test('已迁到 OpSpec 的操作不再被字符串引用（路由模式只写在声明里）', () {
    // 字符串引用（kit.callRoute 等）指向已迁路由要到执行撤销那一刻才抛错；这里在
    // 源码层面挡住：app 源码里不出现已迁操作的路由模式字面量，也不从声明对象上取
    // pattern / method / root 去拼字符串引用。
    final Set<String> migrated = <String>{
      for (final CtlRoute route in domain)
        if (route.op != null) route.pattern,
    };
    expect(migrated, isNotEmpty);
    expect(
      migrated.where((String p) => p.contains("'") || p.contains('"')),
      isEmpty,
      reason: '模式里有引号时 _quotedIn 按相邻引号取段就认不出它',
    );
    final RegExp viaDecl = RegExp(
      r'\b[A-Z]\w*Ops\.(?:\w+\.(?:pattern|method)|root)\b',
    );
    final List<String> offenders = <String>[];
    for (final SourceFile file in sources) {
      final String path = _repoPath(file);
      if (!path.startsWith('fushi/lib/')) continue;
      final String source = file.text;
      for (final String pattern in _quotedIn(source, migrated)) {
        offenders.add('$path: $pattern');
      }
      for (final RegExpMatch m in viaDecl.allMatches(source)) {
        offenders.add('$path: ${m.group(0)}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: '已迁操作按声明对象调（kit.invoke / OpSpec.bind），不写路径字符串',
    );
  });

  test('判据自检：引号里的路由模式都认得出，差一个字、不成对的引号不算', () {
    const Set<String> wanted = <String>{'/api/a', '/api/a/{id}', '/api/b'};
    expect(
      _quotedIn(
        "it's kit.callRoute('/api/a'); f(\"/api/a/{id}\", '/api/b/x', '/api/');",
        wanted,
      ),
      <String>{'/api/a', '/api/a/{id}'},
    );
    expect(_quotedIn("'/api/a''/api/b'", wanted), <String>{'/api/a', '/api/b'});
    expect(_quotedIn("/api/a '/api/b", wanted), isEmpty);
  });

  test('旧路径的手写路由都有描述（豁免前缀除外）', () {
    final List<String> undescribed = <String>[
      for (final CtlRoute route in domain)
        if (route.op == null &&
            !described.contains(route) &&
            !kRoutePrefixesNotForAi.keys.any(route.pattern.startsWith))
          '${route.method} ${route.pattern}',
    ];
    expect(
      undescribed,
      isEmpty,
      reason: '给它写 OpSpec（或迁之前在 op_descriptions_<域>.dart 补描述）',
    );
  });

  test('豁免前缀下没有被描述的路由（描述了就不该豁免）', () {
    for (final FushiOp op in catalog.ops) {
      expect(
        kRoutePrefixesNotForAi.keys.any(op.route.pattern.startsWith),
        isFalse,
        reason: op.id,
      );
    }
  });

  test('旧路径：表态参数真被路由读取', () {
    // OpSpec 来路的操作不在这里查：表态参数实现读不到，绑定时必须给 OpGateRule，
    // FushiOp.run 在调实现之前判（见 fushi_cli 的 op_spec_test.dart）。
    final String routeSources = <String>[
      for (final FileSystemEntity f in Directory('lib/src/ops').listSync())
        if (f is File &&
            f.path.endsWith('.dart') &&
            f.uri.pathSegments.last.startsWith('ctl_'))
          f.readAsStringSync(),
      // 复习的路由本体在 engine（app 的 ctl_srs_routes.dart 只是装配），表态参数的读取点在那里。
      File(
        '../packages/fushi_engine/lib/srs/srs_ctl_routes.dart',
      ).readAsStringSync(),
    ].join('\n');
    for (final FushiOp op in catalog.ops) {
      if (op.route.op != null) continue;
      for (final OpParam gate in op.params.where((OpParam p) => p.userGate)) {
        expect(
          routeSources.contains("'${gate.name}'"),
          isTrue,
          reason: '${op.id}：表态参数 ${gate.name} 在路由源码里找不到读取点',
        );
      }
    }
  });
}
