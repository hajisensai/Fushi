import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_cli/src/commands/reader_commands.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('audiobook attach --audio：路径里的逗号不拆开，多个文件重复写（BUG-6850）', () {
    final CtlCommandSpec spec = readerCommandGroups
        .singleWhere((CtlCommandGroup g) => g.name == 'audiobook')
        .find('attach')!;
    final ArgParser parser = ArgParser();
    spec.configure!(parser);
    final List<String> audio = <String>[
      p.absolute('Smith, John', 'Vol 1.m4b'),
      p.absolute('Smith, John', 'Vol 2.m4b'),
    ];
    final CtlRequestSpec request = spec.build(
      CtlCommandContext(
        parser.parse(<String>[
          'book:x',
          for (final String path in audio) ...<String>['--audio', path],
        ]),
      ),
    );
    expect(request.body!['audio'], audio);
  });

  test('audiobook attach --append：带上 append；缺新增音频或字幕就报用法错误', () {
    final CtlCommandSpec spec = readerCommandGroups
        .singleWhere((CtlCommandGroup g) => g.name == 'audiobook')
        .find('attach')!;
    final ArgParser parser = ArgParser();
    spec.configure!(parser);
    CtlRequestSpec build(List<String> args) =>
        spec.build(CtlCommandContext(parser.parse(args)));
    final String audio = p.absolute('two.mp3');
    final String subtitle = p.absolute('two.srt');
    expect(
      build(<String>[
        'srt:u',
        '--append',
        '--audio',
        audio,
        '--subtitle',
        subtitle,
      ]).body,
      <String, Object?>{
        'audio': <String>[audio],
        'subtitle': <String>[subtitle],
        'append': true,
      },
    );
    expect(
      () => build(<String>['srt:u', '--append', '--audio', audio]),
      throwsA(isA<CtlUsageError>()),
    );
  });
}
