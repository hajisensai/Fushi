import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

ArgParser _parserOf(CtlCommandSpec spec) {
  final ArgParser parser = ArgParser();
  spec.configure?.call(parser);
  return parser;
}

OpSpec _spec({
  String id = 'demo.item.get',
  String method = 'POST',
  OpRisk risk = OpRisk.irreversible,
  bool deletes = false,
}) => OpSpec(
  id: id,
  method: method,
  pattern: '/api/admin/demo',
  summary: 'demo',
  risk: risk,
  deletes: deletes,
);

/// 命令行里不可恢复的删除一律要 `--yes`（2026-12-22 拍板 pr5421a）。哪些算，由
/// [OpSpec.irreversibleDelete]（风险级）派生，`CtlCommandSpec.request` 一处判；还在自己
/// 拼请求的命令按 HTTP `DELETE` 判，`fushi/test/ops/ctl_delete_confirmation_guard_test.dart`
/// 再拿 app 路由声明的风险级核一遍。
void main() {
  final String refusal = irreversibleDeleteRefusal((String zh, String _) => zh);

  test('派生规则：不可逆 + DELETE / 删除形状的 id / deletes', () {
    expect(_spec(method: 'DELETE').irreversibleDelete, isTrue);
    expect(_spec(deletes: true).irreversibleDelete, isTrue);
    expect(_spec(id: 'demo.queue.discard-failed').irreversibleDelete, isTrue);
    expect(_spec(id: 'demo.history.clear').irreversibleDelete, isTrue);
    expect(_spec().irreversibleDelete, isFalse);
    expect(
      _spec(method: 'DELETE', risk: OpRisk.write).irreversibleDelete,
      isFalse,
    );
    expect(LibraryArchiveOps.archive.irreversibleDelete, isTrue);
    expect(RestorePointOps.receivedDelete.irreversibleDelete, isTrue);
  });

  test('删除形状的操作漏标风险级、deletes 标在可撤销的操作上：登记即炸', () {
    expect(
      () => validateOpSpec(
        _spec(id: 'demo.item.delete', method: 'DELETE', risk: OpRisk.read),
      ),
      throwsArgumentError,
    );
    expect(
      () => validateOpSpec(_spec(risk: OpRisk.write, deletes: true)),
      throwsArgumentError,
    );
  });

  test('桌面命令：没有 --yes 就发不出不可恢复的删除，要求了的都登记了 --yes', () {
    int confirmedDeletes = 0;
    for (final CtlCommandGroup group in kCtlCommandGroups) {
      for (final CtlCommandSpec spec in group.commands) {
        if (spec.run != null && spec.runWhen == null) continue;
        final String label = '${group.name} ${spec.name}';
        final ArgParser parser = _parserOf(spec);
        final List<CtlUsageError> refusals = <CtlUsageError>[];
        final List<CtlRequestSpec> open = probeAllCtlRequests(
          spec,
          parser,
          confirmed: false,
          refusals: refusals,
        );
        final OpSpec? op = spec.op;
        for (final CtlRequestSpec request in open) {
          final bool destructive = op == null
              ? spec.deletion == CtlDeletion.irreversible ||
                    spec.deletion == CtlDeletion.derived &&
                        request.method == 'DELETE'
              : op.irreversibleDelete && ctlRequestHitsOp(request, op);
          expect(destructive, isFalse, reason: '$label 没给 --yes 就发出了删除');
        }
        if (!refusals.any((CtlUsageError e) => e.message == refusal)) continue;
        expect(
          parser.options.containsKey('yes'),
          isTrue,
          reason: '$label 要求 --yes，参数表里却没有',
        );
        expect(
          probeAllCtlRequests(spec, parser, confirmed: true),
          isNotEmpty,
          reason: '$label 给了 --yes 仍发不出',
        );
        confirmedDeletes++;
      }
    }
    expect(confirmedDeletes, greaterThan(30), reason: '探针没探到删除命令');
  });

  test('多请求命令（run / follow）不自己发 DELETE：那里没有统一的 --yes 判定', () {
    final RegExp direct = RegExp(r"\.(call|send)\(\s*'DELETE'");
    for (final FileSystemEntity file in Directory(
      'lib/src/commands',
    ).listSync()) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      expect(
        direct.hasMatch(file.readAsStringSync()),
        isFalse,
        reason: file.path,
      );
    }
  });

  test('--yes 替声明里的表态参数作答；参数错先于 --yes 报', () {
    final CtlCommandSpec rm = findCtlGroup(
      kCtlCommandGroups,
      'dl',
    )!.find('rm')!;
    CtlRequestSpec build(List<String> args) =>
        rm.request(CtlCommandContext(_parserOf(rm).parse(args)));
    expect(
      build(<String>['j1', '--yes']).query,
      containsPair('confirm', 'true'),
    );
    expect(
      () => build(<String>['j1']),
      throwsA(
        isA<CtlUsageError>().having(
          (CtlUsageError e) => e.message,
          'message',
          refusal,
        ),
      ),
    );
    expect(
      () => build(<String>[]),
      throwsA(
        isA<CtlUsageError>().having(
          (CtlUsageError e) => e.message,
          'message',
          isNot(refusal),
        ),
      ),
    );
  });

  test('op call：不可恢复的删除没有 yes 回 400，不进实现', () async {
    int runs = 0;
    final FushiOp op = _spec(
      id: 'demo.item.delete',
      method: 'DELETE',
    ).bind(handler: (OpArgs _) async => ++runs);
    final CtlRoute route = buildOpCatalogRoutes(
      () => OpInvoker(OpCatalog(<FushiOp>[op])),
    ).firstWhere((CtlRoute r) => r.pattern == kCtlOpsCallPath);
    Future<Object?> call(Map<String, Object?> body) => route.invoke(
      CtlCall(
        method: 'POST',
        path: kCtlOpsCallPath,
        params: const <String, String>{},
        body: <String, Object?>{'id': op.id, ...body},
      ),
      ready: true,
    );
    await expectLater(
      call(const <String, Object?>{}),
      throwsA(
        isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', 400),
      ),
    );
    expect(runs, 0);
    await call(const <String, Object?>{'yes': true});
    expect(runs, 1);
  });
}
