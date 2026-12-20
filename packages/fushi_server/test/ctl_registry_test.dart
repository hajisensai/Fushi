import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_server/src/cli.dart';
import 'package:fushi_server/src/ctl/ctl_commands.dart';
import 'package:test/test.dart';

void main() {
  final String previousLanguage = outputLanguage;
  tearDown(() => outputLanguage = previousLanguage);

  test('每个动作和别名唯一、可达，默认动作必须已登记', () {
    final Set<String> groups = <String>{};
    for (final CtlCommandGroup group in kServerCtlGroups) {
      for (final String name in <String>[group.name, ...group.aliases]) {
        expect(groups.add(name), isTrue, reason: name);
        expect(findCtlGroup(kServerCtlGroups, name), same(group));
      }
      final Set<String> verbs = <String>{};
      expect(group.commands, isNotEmpty);
      if (group.defaultCommand case final String name) {
        final CtlCommandSpec? spec = group.find(name);
        expect(spec, isNotNull, reason: group.name);
        expect(group.resolve(const <String>[])?.spec, same(spec));
      }
      for (final CtlCommandSpec spec in group.commands) {
        for (final String name in <String>[spec.name, ...spec.aliases]) {
          final String label = '${group.name} $name';
          expect(verbs.add(name), isTrue, reason: label);
          final resolved = group.resolve(<String>[
            if (name.isNotEmpty) ...name.split(' '),
            'a/b',
          ]);
          expect(resolved?.spec, same(spec), reason: label);
          expect(resolved?.rest, <String>['a/b'], reason: label);
        }
      }
    }
  });

  test('双语帮助覆盖所有可执行动作，列出的选项都能在原单层参数表解析', () {
    final ArgParser parser = buildCtlParser();
    for (final String language in <String>['zh', 'en']) {
      outputLanguage = language;
      final String help = kCtlUsage;
      final RegExp flagPattern = RegExp(r'--([a-z][a-z-]*)');
      for (final CtlCommandGroup group in kServerCtlGroups) {
        expect(group.summary, isNotEmpty);
        expect(group.summaryEn, isNotEmpty, reason: group.name);
        for (final CtlCommandSpec spec in group.commands) {
          final String label = '${group.name} ${spec.name}';
          expect(spec.summary, isNotEmpty, reason: label);
          expect(spec.summaryEn, isNotEmpty, reason: label);
          expect(help, contains(spec.localizedSummary), reason: label);
          expect(help, contains(spec.localizedUsage), reason: label);
          for (final RegExpMatch match in flagPattern.allMatches(
            spec.localizedUsage,
          )) {
            final String flag = match[1]!;
            final bool negated = flag.startsWith('no-');
            final Option? option =
                parser.options[negated ? flag.substring(3) : flag];
            expect(option, isNotNull, reason: '$label --$flag');
            if (negated) {
              expect(option!.negatable, isTrue, reason: '$label --$flag');
            }
          }
        }
      }
      expect(help, contains('--srs-profile'));
      expect(help, contains('backups=backup'));
      expect(help, contains('jobs submit video_subtitle'));
      expect(help, contains('videos subtitle clear'));
      expect(help, contains('srs migration start'));
      expect(help, contains('libraries contents rm'));
      expect(help, contains('progress-only rm'));
      expect(help, contains('downloads add'));
      expect(help, contains('srs find-replace'));
    }
  });

  test('主解析器接受 ctl 局部帮助，不读配置、凭据和 host，保留 srs help 的 64 与 JSON 输出', () async {
    final File config = File('unused-ctl-config');
    final StringBuffer out = StringBuffer();
    final StringBuffer err = StringBuffer();
    Future<ExitCode> run(List<String> args) {
      out.clear();
      err.clear();
      final ArgResults command = buildFushiServerCliParser().parse(<String>[
        'ctl',
        ...args,
      ]).command!;
      return runCtl(
        config,
        command,
        io: CommandIo.forCommand(command, out: out, err: err),
        environment: const <String, String>{'FUSHI_HOST_URL': 'invalid'},
      );
    }

    outputLanguage = 'en';
    expect(await run(<String>['--help']), 0);
    expect('$out', contains('Run status'));
    expect('$out', contains('lib=libraries'));
    expect(await run(<String>['lib', '-h']), 0);
    expect('$out', contains('libraries contents rm'));
    expect('$out', isNot(contains('jobs submit')));
    outputLanguage = 'zh';
    expect(await run(<String>['srs', 'help', '--json']), 64);
    expect('$err', contains('find-replace <查找> <替换为>'));
    expect('$err', contains('--srs-profile'));
    expect(jsonDecode('$out'), containsPair('exitCode', 64));
  });

  test('BUG-6249：每条不可逆删除命令都在中英文用法里写明 --yes', () {
    for (final String language in <String>['zh', 'en']) {
      outputLanguage = language;
      for (final CtlCommandGroup group in kServerCtlGroups) {
        for (final CtlCommandSpec spec in group.commands) {
          final bool isIrreversibleDelete =
              spec.irreversible ||
              (spec.op?.method == 'DELETE' &&
                  spec.op?.risk == OpRisk.irreversible);
          if (!isIrreversibleDelete) continue;
          expect(
            spec.localizedUsage,
            contains('--yes'),
            reason: '${group.name} ${spec.name} ($language) 必须在 usage 写明 --yes',
          );
        }
      }
    }
  });
}
