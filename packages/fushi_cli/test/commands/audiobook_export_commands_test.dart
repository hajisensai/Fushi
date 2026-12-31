import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_cli/src/commands/audiobook_export_commands.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

CtlCommandSpec _spec(String group, String command) => kCtlCommandGroups
    .singleWhere((CtlCommandGroup g) => g.name == group)
    .find(command)!;

CtlRequestSpec _build(String group, String command, List<String> args) {
  final CtlCommandSpec spec = _spec(group, command);
  final ArgParser parser = ArgParser();
  spec.configure?.call(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

Matcher _usageError() => throwsA(isA<CtlUsageError>());

void main() {
  const String book = '/api/admin/library/items/book%3Ab1/audiobook';

  test('命令引用 AudiobookExportOps 的声明', () {
    expect(_spec('audiobook', 'export-m4b').op, AudiobookExportOps.m4b);
    expect(_spec('audiobook', 'export-srt').op, AudiobookExportOps.srt);
    expect(
      _spec('audiobook', 'export-transcript').op,
      AudiobookExportOps.transcript,
    );
    expect(_spec('audiobook', 'cues').op, AudiobookExportOps.cues);
    expect(_spec('audiobook', 'clip').op, AudiobookExportOps.clip);
    expect(_spec('tts', 'clip').op, AudiobookExportOps.mangaClip);
  });

  test('export-m4b：相对路径转绝对、默认等结束；--aac 自带同意重编码', () {
    final CtlRequestSpec r = _build('audiobook', 'export-m4b', <String>[
      'book:b1',
      '--out',
      'a.m4b',
    ]);
    expect((r.method, r.path), ('POST', '$book/export-m4b'));
    expect(r.body?['out'], p.normalize(p.absolute('a.m4b')));
    expect(r.body?['wait'], isTrue);
    expect(r.body?.containsKey('reencode'), isFalse);
    final CtlRequestSpec aac = _build('audiobook', 'export-m4b', <String>[
      'book:b1',
      '--out',
      'a.m4b',
      '--aac',
      '--overwrite',
      '--no-wait',
    ]);
    expect(aac.body?['reencode'], isTrue);
    expect(aac.body?['aacCompatibility'], isTrue);
    expect(aac.body?['overwrite'], isTrue);
    expect(aac.body?.containsKey('wait'), isFalse);
    expect(
      () => _build('audiobook', 'export-m4b', <String>['book:b1']),
      _usageError(),
    );
  });

  test('export-srt / cues', () {
    final CtlRequestSpec srt = _build('audiobook', 'export-srt', <String>[
      'book:b1',
      '--out',
      'a.srt',
    ]);
    expect((srt.method, srt.path), ('POST', '$book/export-srt'));
    final CtlRequestSpec cues = _build('audiobook', 'cues', <String>[
      'book:b1',
      '--query',
      '雨',
      '--limit',
      '5',
    ]);
    expect((cues.method, cues.path), ('GET', '$book/cues'));
    expect(cues.query, <String, String>{'query': '雨', 'limit': '5'});
  });

  test('export-transcript：音频文件与 --job 恰给一样', () {
    CtlRequestSpec build(List<String> args) => _build(
      'audiobook',
      'export-transcript',
      <String>[...args, '--out', 'a.srt'],
    );
    final CtlRequestSpec files = build(<String>[
      '1.m4a',
      '2.m4a',
      '--language',
      'ja',
    ]);
    expect(
      (files.method, files.path),
      ('POST', '/api/admin/library/audiobook/transcript/export-srt'),
    );
    expect(files.body?['audio'], <String>[
      p.normalize(p.absolute('1.m4a')),
      p.normalize(p.absolute('2.m4a')),
    ]);
    expect(files.body?['language'], 'ja');
    expect(files.body?.containsKey('job'), isFalse);
    final CtlRequestSpec job = build(<String>['--job', 'j1']);
    expect(job.body?['job'], 'j1');
    expect(job.body?.containsKey('audio'), isFalse);
    expect(() => build(<String>[]), _usageError());
    expect(() => build(<String>['1.m4a', '--job', 'j1']), _usageError());
  });

  test('clip：句子范围要成对且不倒', () {
    final CtlRequestSpec r = _build('audiobook', 'clip', <String>[
      'book:b1',
      '--out',
      'a.mp4',
      '--from',
      '3',
      '--to',
      '5',
    ]);
    expect((r.body?['from'], r.body?['to']), (3, 5));
    for (final List<String> bad in <List<String>>[
      <String>['--to', '5'],
      <String>['--from', '5', '--to', '3'],
      <String>['--from', 'x'],
    ]) {
      expect(
        () => _build('audiobook', 'clip', <String>[
          'book:b1',
          '--out',
          'a.mp4',
          ...bad,
        ]),
        _usageError(),
      );
    }
  });

  test('tts clip：行 id 可省', () {
    final CtlRequestSpec r = _build('tts', 'clip', <String>[
      'book:v1',
      '--out',
      'a.mp4',
      '--line',
      'p0b0',
    ]);
    expect(
      (r.method, r.path),
      ('POST', '/api/admin/tts/manga/book%3Av1/export-clip'),
    );
    expect(r.body?['lineId'], 'p0b0');
    expect(
      _build('tts', 'clip', <String>[
        'book:v1',
        '--out',
        'a.mp4',
      ]).body?.containsKey('lineId'),
      isFalse,
    );
  });

  test('任务输出：完成给路径，失败给原因，进行中给查询方法', () {
    expect(
      renderAudiobookExportTask(<String, Object?>{
        'id': 't1',
        'status': 'done',
        'progress': 100,
        'result': <String, Object?>{'path': '/x/a.m4b', 'bytes': 9},
      }),
      allOf(contains('/x/a.m4b'), contains('完成')),
    );
    expect(
      renderAudiobookExportTask(<String, Object?>{
        'id': 't1',
        'status': 'failed',
        'error': '缺 reencode',
      }),
      contains('缺 reencode'),
    );
    expect(
      renderAudiobookExportTask(<String, Object?>{
        'id': 't1',
        'status': 'running',
      }),
      contains('audiobook task t1'),
    );
  });
}
