// tests-for-changes: packages/fushi_cli/lib/src/commands/**
// tests-for-changes: fushi/lib/src/ops/**
import 'package:args/args.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/op_catalog_assembly.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_routes.dart';
import 'package:fushi_cli/fushi_cli.dart';

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('构造操作目录时不应访问 ref');
}

/// [request] 真正落到的操作：能匹配的里取字面段最多的（`/pending/discard-failed` 先于
/// `/pending/:id`）。
FushiOp? _target(CtlRequestSpec request, List<FushiOp> ops) {
  FushiOp? best;
  int literals = -1;
  for (final FushiOp op in ops) {
    if (!ctlRequestHitsOp(request, op.decl)) continue;
    final int count = op.decl.pattern
        .split('/')
        .where((String s) => !s.startsWith(':'))
        .length;
    if (count > literals) {
      best = op;
      literals = count;
    }
  }
  return best;
}

/// 命令行里不可恢复的删除一律要 `--yes`（2026-12-22 拍板 pr5421a）。还没迁到 [OpSpec]
/// 的命令看不到路由声明的风险级，这里拿 app 操作目录核：新加的破坏性命令没要求 `--yes`、
/// 或把不可逆的删除标成 [CtlDeletion.recoverable]，就红。
void main() {
  final OpContext context = OpContext(
    ref: _UnusedRef(),
    focusMainWindow: () async {},
  );
  final List<FushiOp> ops = buildAppOpCatalog(
    context,
    buildDomainOpRoutes(context),
  ).ops.toList();

  test('不可恢复的删除：没有 --yes 发不出，带上能发，每一条都探得到', () {
    final List<String> unconfirmed = <String>[];
    final Set<String> reached = <String>{};
    for (final CtlCommandGroup group in kCtlCommandGroups) {
      for (final CtlCommandSpec spec in group.commands) {
        if (spec.run != null && spec.runWhen == null) continue;
        final ArgParser parser = ArgParser();
        spec.configure?.call(parser);
        for (final bool confirmed in <bool>[false, true]) {
          for (final CtlRequestSpec request in probeAllCtlRequests(
            spec,
            parser,
            confirmed: confirmed,
          )) {
            final FushiOp? op = _target(request, ops);
            if (op == null || !op.decl.irreversibleDelete) continue;
            if (confirmed) {
              reached.add(op.id);
            } else {
              unconfirmed.add('${group.name} ${spec.name} → ${op.id}');
            }
          }
        }
      }
    }
    expect(
      unconfirmed.toSet(),
      isEmpty,
      reason:
          '这些命令没给 --yes 就发出了不可恢复的删除：DELETE 去掉 CtlDeletion.recoverable，'
          'POST 标 CtlDeletion.irreversible，并在参数表里登记 --yes',
    );
    final Set<String> expected = <String>{
      for (final FushiOp op in ops)
        if (op.decl.irreversibleDelete && !op.inProcessOnly) op.id,
    };
    expect(
      expected.difference(reached),
      isEmpty,
      reason: '这些删除没有命令能探到（守卫等于没查）：给 ctl_command_probe.dart 补参数形状',
    );
  });
}
