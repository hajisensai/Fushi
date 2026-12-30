import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

CtlCommandGroup _group() => kCtlCommandGroups.singleWhere(
  (CtlCommandGroup g) => g.name == 'voice-pack',
);

CtlRequestSpec _build(String command, List<String> args) {
  final CtlCommandSpec spec = _group().find(command)!;
  final ArgParser parser = ArgParser();
  spec.configure?.call(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

Matcher _usageError() => throwsA(isA<CtlUsageError>());

void main() {
  test('每条命令都引用 VoicePackOps 的声明', () {
    expect(
      <OpSpec?>[for (final CtlCommandSpec s in _group().commands) s.op],
      <OpSpec>[
        VoicePackOps.list,
        VoicePackOps.add,
        VoicePackOps.update,
        VoicePackOps.delete,
      ],
    );
  });

  test('add：同名组的文件按顺序合并，相对路径转绝对路径', () {
    final CtlRequestSpec spec = _build('add', <String>[
      '小鞠',
      '--group',
      '说出口=a,1.wav',
      '--group',
      '说出口=b.wav',
      '--group',
      '内心=c.wav',
      '--adapter',
      'lora',
      '--steps',
      '30',
      '--cfg-text',
      '2.5',
    ]);
    expect(spec.method, 'POST');
    expect(spec.path, VoicePackOps.root);
    expect(spec.body, <String, Object?>{
      'character': '小鞠',
      'groups': <String, Object?>{
        '说出口': <String>[p.absolute('a,1.wav'), p.absolute('b.wav')],
        '内心': <String>[p.absolute('c.wav')],
      },
      'adapter': p.absolute('lora'),
      'steps': 30,
      'cfgText': 2.5,
    });
  });

  test('add：没给参考音频 / 写法不对 / 数字不对 → 用法错误', () {
    expect(() => _build('add', <String>['小鞠']), _usageError());
    expect(
      () => _build('add', <String>['小鞠', '--group', 'a.wav']),
      _usageError(),
    );
    expect(
      () => _build('add', <String>['小鞠', '--group', 'x=a.wav', '--seed', '-1']),
      _usageError(),
    );
  });

  test('edit 只带给出的项；什么都没给 → 用法错误', () {
    final CtlRequestSpec spec = _build('edit', <String>[
      'p1',
      '--character',
      '新名',
      '--no-adapter',
    ]);
    expect(spec.method, 'PUT');
    expect(spec.path, '${VoicePackOps.root}/p1');
    expect(spec.body, <String, Object?>{
      'character': '新名',
      'clearAdapter': true,
    });
    expect(() => _build('edit', <String>['p1']), _usageError());
  });

  test('rm 可撤销，不要求 --yes', () {
    final CtlRequestSpec spec = _build('rm', <String>['p1']);
    expect(spec.method, 'DELETE');
    expect(spec.path, '${VoicePackOps.root}/p1');
  });
}
