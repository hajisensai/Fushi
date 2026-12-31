import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

CtlCommandSpec _spec(String command) => kCtlCommandGroups
    .singleWhere((CtlCommandGroup g) => g.name == 'video')
    .find(command)!;

CtlRequestSpec _build(String command, List<String> args) {
  final CtlCommandSpec spec = _spec(command);
  final ArgParser parser = ArgParser();
  spec.configure?.call(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

Matcher _usageError() => throwsA(isA<CtlUsageError>());

void main() {
  test('iptv-import：http(s) 进 url，其余当本机路径并变绝对', () {
    final CtlRequestSpec remote = _build('iptv-import', <String>[
      'https://tv.example/a.m3u',
    ]);
    expect(remote.method, 'POST');
    expect(remote.path, '/api/admin/video/iptv-import');
    expect(remote.body, <String, Object?>{'url': 'https://tv.example/a.m3u'});
    expect(
      _build('iptv-import', <String>['lists/tv.m3u']).body,
      <String, Object?>{'path': p.absolute(p.join('lists', 'tv.m3u'))},
    );
  });

  test('iptv-import：--yes 才表态删旧频道', () {
    expect(
      _build('iptv-import', <String>['https://tv.example/a.m3u', '--yes']).body,
      <String, Object?>{
        'url': 'https://tv.example/a.m3u',
        'removeMissing': true,
      },
    );
    expect(
      _build('iptv-import', <String>['-y', 'lists/tv.m3u']).body,
      containsPair('removeMissing', true),
    );
  });

  test('iptv-import：没给来源、别的协议报用法错误', () {
    expect(() => _build('iptv-import', <String>[]), _usageError());
    expect(() => _build('iptv-import', <String>['']), _usageError());
    expect(
      () => _build('iptv-import', <String>['ftp://tv.example/a.m3u']),
      _usageError(),
    );
  });

  test('iptv-import：渲染新增数与删掉的旧频道', () {
    final String text = _spec('iptv-import').render!(<String, Object?>{
      'name': 'tv',
      'channels': 3,
      'added': 1,
      'removed': 2,
      'collectionIds': <Object?>[7],
    });
    expect(text, contains('新增 1 个'));
    expect(text, contains('2 个旧频道已删除'));
  });

  test('cover-frame：--at 认秒数与 [hh:]mm:ss[.ms]', () {
    final CtlRequestSpec spec = _build('cover-frame', <String>[
      'video/ep1',
      '--at',
      '1:02:03.5',
    ]);
    expect(spec.method, 'POST');
    expect(spec.path, '/api/admin/video/cover-frame');
    expect(spec.body, <String, Object?>{'uid': 'video/ep1', 'atMs': 3723500});
    expect(
      _build('cover-frame', <String>['u', '--at', '12.5']).body,
      <String, Object?>{'uid': 'u', 'atMs': 12500},
    );
  });

  test('cover-frame：缺 uid / 缺 --at / 时间不对报用法错误', () {
    expect(() => _build('cover-frame', <String>['u']), _usageError());
    expect(() => _build('cover-frame', <String>['--at', '1']), _usageError());
    expect(
      () => _build('cover-frame', <String>['u', '--at', 'abc']),
      _usageError(),
    );
    expect(
      () => _build('cover-frame', <String>['u', '--at', '1:75']),
      _usageError(),
    );
  });
}
