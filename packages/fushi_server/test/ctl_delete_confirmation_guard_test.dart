import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_server/src/cli.dart' show buildFushiServerCliParser;
import 'package:fushi_server/src/commands/cli_module.dart';
import 'package:fushi_server/src/commands/cli_modules.dart';
import 'package:fushi_server/src/commands/cli_positionals.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:test/test.dart';

/// `fushi_server` 命令行里不可恢复的删除一律要 `--yes`（2026-12-22 拍板 pr5421a）。
/// 在线命令（ctl）由端点声明的风险级派生（`OpSpec.irreversibleDelete`，判定在
/// `CtlCommandSpec.request`）；离线命令没有声明可派生，按用法里的删除动词卡。
void main() {
  final String previousLanguage = outputLanguage;
  setUp(() => outputLanguage = 'zh');
  tearDown(() => outputLanguage = previousLanguage);

  test('ctl：没有 --yes 就发不出不可恢复的删除，用法里都写了 --yes', () {
    final ArgParser parser = buildCtlParser();
    final String refusal = irreversibleDeleteRefusal(tr);
    final Set<String> guarded = <String>{};
    for (final CtlCommandGroup group in kServerCtlGroups) {
      for (final CtlCommandSpec spec in group.commands) {
        if (spec.run != null && spec.runWhen == null) continue;
        final String label = '${group.name} ${spec.name}'.trim();
        final List<CtlUsageError> refusals = <CtlUsageError>[];
        final List<CtlRequestSpec> open = probeAllCtlRequests(
          spec,
          parser,
          confirmed: false,
          surface: CtlSurface.server,
          refusals: refusals,
        );
        final OpSpec? op = spec.op;
        for (final CtlRequestSpec request in open) {
          expect(
            op == null
                ? spec.deletion == CtlDeletion.irreversible ||
                      spec.deletion == CtlDeletion.derived &&
                          request.method == 'DELETE'
                : op.irreversibleDelete,
            isFalse,
            reason: '$label 没给 --yes 就发出了 ${request.method} ${request.path}',
          );
        }
        if (!refusals.any((CtlUsageError e) => e.message == refusal)) continue;
        guarded.add(label);
        for (final String language in <String>['zh', 'en']) {
          outputLanguage = language;
          expect(spec.localizedUsage, contains('--yes'), reason: label);
        }
        outputLanguage = 'zh';
      }
    }
    expect(
      guarded,
      containsAll(<String>{
        'libraries rm',
        'libraries contents rm',
        'backup rm',
        'profiles rm',
        'pairing revoke',
        'pairing extensions revoke',
        'device-backups rm',
        'progress-only rm',
        'jobs rm',
        'downloads rm',
        'subscriptions rm',
        'videos rm',
        'anki logout',
        'srs retained delete',
        'raw',
        'host',
      }),
    );
  });

  test('libraries rm：不带 --purge 能加回来，不要 --yes', () {
    final CtlCommandSpec rm = findCtlGroup(
      kServerCtlGroups,
      'libraries',
    )!.find('rm')!;
    CtlRequestSpec build(List<String> args) => rm.request(
      CtlCommandContext(
        buildCtlParser().parse(args),
        rest: const <String>['lib1'],
        surface: CtlSurface.server,
      ),
    );
    expect(build(const <String>[]).query, isNull);
    expect(
      () => build(const <String>['--purge']),
      throwsA(isA<CtlUsageError>()),
    );
    expect(build(const <String>['--purge', '--yes']).query, <String, String>{
      'purge': 'true',
    });
  });

  test('离线命令：用法里带删除动词的每一条都写着 --yes', () {
    final RegExp verb = RegExp(
      r'(?<![\w-])(rm|remove|delete|forget|revoke|purge|clear)(?= <)'
      r'|(?<=leaderboard )logout',
    );
    final List<String> found = <String>[];
    for (final String language in <String>['zh', 'en']) {
      outputLanguage = language;
      for (final CliModule module in kCliModules) {
        for (final String line in module.usage.split('\n')) {
          for (final String form in line.split(' | ')) {
            if (!verb.hasMatch(form)) continue;
            found.add(form.trim());
            expect(form, contains('--yes'), reason: '${module.runtimeType}');
          }
        }
      }
    }
    expect(found, hasLength(greaterThanOrEqualTo(6)), reason: '$found');
  });

  test('离线的删除 / 吊销都登记成 CliPositionals.deletes，参数表里有 --yes', () {
    final Set<String> deletes = <String>{
      for (final MapEntry<String, CliPositionals> e in kCliPositionals.entries)
        if (e.value.deletes) e.key,
    };
    expect(deletes, <String>{
      'dict rm',
      'leaderboard logout',
      'pair revoke',
      'sync forget',
    });
    final ArgParser root = buildFushiServerCliParser();
    for (final String label in deletes) {
      ArgParser parser = root;
      for (final String word in label.split(' ')) {
        parser = parser.commands[word] ?? parser;
      }
      expect(parser.options, contains('yes'), reason: label);
    }
    // 用法里的删除动词都要在上面那份里。
    final RegExp verb = RegExp(
      r'(\S+) (rm|remove|delete|forget|revoke|purge|clear) <',
    );
    for (final CliModule module in kCliModules) {
      for (final RegExpMatch m in verb.allMatches(module.usage)) {
        expect(deletes, contains('${m[1]} ${m[2]}'));
      }
    }
  });
}
