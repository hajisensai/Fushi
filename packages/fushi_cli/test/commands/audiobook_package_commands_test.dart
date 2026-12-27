import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

CtlCommandGroup _group() => kCtlCommandGroups.singleWhere(
  (CtlCommandGroup g) => g.name == 'audiobook-package',
);

CtlRequestSpec _build(String command, List<String> args) {
  final CtlCommandSpec spec = _group().find(command)!;
  final ArgParser parser = ArgParser();
  spec.configure?.call(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

Matcher _usageError() => throwsA(isA<CtlUsageError>());

void main() {
  const String root = '/api/admin/audiobook-packages';
  final String file = p.normalize(p.absolute('a.fushi-audiobook'));

  test('每条命令都引用 AudiobookPackageOps 的声明', () {
    expect(
      <OpSpec?>[for (final CtlCommandSpec s in _group().commands) s.op],
      <OpSpec>[
        AudiobookPackageOps.export,
        AudiobookPackageOps.plan,
        AudiobookPackageOps.importPackage,
        AudiobookPackageOps.task,
        AudiobookPackageOps.cancel,
      ],
    );
  });

  test('export：相对路径按当前目录转绝对，默认等结束；没给 --out 是用法错误', () {
    final CtlRequestSpec r = _build('export', const <String>[
      'book:b1',
      '--out',
      'a.fushi-audiobook',
    ]);
    expect((r.method, r.path), ('POST', '$root/export'));
    expect(r.body?['key'], 'book:b1');
    expect(r.body?['out'], file);
    expect(r.body?['wait'], isTrue);
    expect(() => _build('export', const <String>['book:b1']), _usageError());
  });

  test('show / import：只带给出的开关', () {
    final CtlRequestSpec show = _build('show', const <String>[
      'a.fushi-audiobook',
    ]);
    expect((show.method, show.path), ('GET', '$root/plan'));
    expect(show.query, <String, String>{'file': file});
    expect(
      _build('import', const <String>['a.fushi-audiobook', '--no-wait']).body,
      <String, Object?>{'file': file},
    );
    expect(
      _build('import', const <String>[
        'a.fushi-audiobook',
        '--as-new',
        '--replace',
        '--add-rules',
      ]).body,
      <String, Object?>{
        'file': file,
        'asNew': true,
        'replace': true,
        'addRules': true,
        'wait': true,
      },
    );
    expect(() => _build('import', const <String>[]), _usageError());
  });

  test('task / cancel：任务 id 进路径', () {
    expect(_build('task', const <String>['t1']).path, '$root/tasks/t1');
    final CtlRequestSpec cancel = _build('cancel', const <String>['t1']);
    expect((cancel.method, cancel.path), ('POST', '$root/tasks/t1/cancel'));
  });
}
