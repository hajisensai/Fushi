import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 漫画里交给外部 AI 做的两组命令：`tts annotation-*` 与 `ocr blocks` / `ocr set-blocks`。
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

const String _annotation = '/api/admin/tts/manga/book%3Avol%2F1/annotation';
const String _blocks = '/api/admin/library/ocr/blocks';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('manga_agent_cli_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  String json(Object? value) => (File(
    p.join(tmp.path, 'in.json'),
  )..writeAsStringSync(value is String ? value : jsonEncode(value))).path;

  test('annotation-input：只带给出的选项', () {
    final CtlRequestSpec plain = _build('tts', 'annotation-input', <String>[
      'book:vol/1',
    ]);
    expect((plain.method, plain.path), ('GET', _annotation));
    expect(plain.query, anyOf(isNull, isEmpty));
    expect(
      _build('tts', 'annotation-input', <String>[
        'book:vol/1',
        '--pages',
        '3,5-8',
        '--limit',
        '4',
        '--no-roster',
      ]).query,
      <String, String>{'pages': '3,5-8', 'limit': '4', 'roster': 'false'},
    );
  });

  test('annotation-submit：读文件；数组就是 pages；写错的键与坏文件报错', () {
    final Map<String, Object?> page = <String, Object?>{
      'page': 1,
      'revision': 'r',
      'lines': <Object?>[],
    };
    final CtlRequestSpec r = _build('tts', 'annotation-submit', <String>[
      'book:vol/1',
      '--file',
      json(<String, Object?>{
        'roster': <String, Object?>{'characters': <Object?>[]},
        'pages': <Object?>[page],
      }),
      '--dry-run',
    ]);
    expect((r.method, r.path), ('POST', _annotation));
    expect(r.body, <String, Object?>{
      'roster': <String, Object?>{'characters': <Object?>[]},
      'pages': <Object?>[page],
      'dryRun': true,
    });
    CtlRequestSpec submit(Object? value) => _build(
      'tts',
      'annotation-submit',
      <String>['book:v', '--file', json(value)],
    );
    // 真写入走 `ops/call`：留得下撤销记录。
    final CtlRequestSpec written = submit(<Object?>[page]);
    expect(written.path, '/api/admin/ops/call');
    expect(written.body.toString(), contains('tts.manga.annotation.submit'));
    expect(written.body.toString(), contains('$page'));
    expect(() => submit(<String, Object?>{'page': <Object?>[]}), _usageError());
    expect(() => submit('{'), _usageError());
    expect(() => submit('3'), _usageError());
    expect(() => submit(<Object?>[1]), _usageError());
    expect(
      () => _build('tts', 'annotation-submit', <String>['book:v']),
      _usageError(),
    );
  });

  test('annotation-submit 的结果：逐页列出丢弃的行与原因', () {
    final String text = _spec('tts', 'annotation-submit').render!(
      <String, Object?>{
        'dryRun': false,
        'saved': true,
        'reset': true,
        'roster': <String, Object?>{'landed': true, 'characters': 2},
        'pages': <Object?>[
          <String, Object?>{
            'page': 3,
            'landed': true,
            'lines': 4,
            'dropped': <Object?>[
              <String, Object?>{'index': 1, 'reason': 'unknownSpeaker'},
            ],
          },
        ],
      },
    );
    expect(text, contains('旧标注先清掉'));
    expect(text, contains('2 人'));
    expect(text, contains('第 3 页：4 句'));
    expect(text, contains('丢弃第 2 条：unknownSpeaker'));
  });

  test('ocr blocks / set-blocks：路径、参数与渲染', () {
    final CtlRequestSpec get = _build('ocr', 'blocks', <String>[
      'book:m',
      '--chapter',
      '2',
      '--pages',
      '1-3',
    ]);
    expect((get.method, get.path), ('GET', _blocks));
    expect(get.query, <String, String>{
      'key': 'book:m',
      'chapter': '2',
      'pages': '1-3',
    });
    final List<Object?> pages = <Object?>[
      <String, Object?>{
        'page': 1,
        'revision': 'r',
        'blocks': <Object?>[
          <String, Object?>{'index': 0, 'text': 'あ'},
        ],
      },
    ];
    final CtlRequestSpec set = _build('ocr', 'set-blocks', <String>[
      'book:m',
      '--file',
      json(pages),
      '--dry-run',
    ]);
    expect((set.method, set.path), ('PUT', _blocks));
    expect(set.body, <String, Object?>{
      'key': 'book:m',
      'pages': pages,
      'dryRun': true,
    });
    expect(() => _build('ocr', 'blocks', <String>[]), _usageError());

    expect(
      _spec('ocr', 'blocks').render!(<String, Object?>{
        'pageCount': 9,
        'pages': <Object?>[
          <String, Object?>{
            'page': 1,
            'image': null,
            'blocks': <Object?>[
              <String, Object?>{'index': 0, 'text': 'あ\nい', 'confidence': 0.5},
            ],
          },
        ],
        'remaining': <int>[2, 3],
      }),
      allOf(contains('[0] あ / い  0.50'), contains('还有 2 页'), contains('页图不在')),
    );
    expect(
      _spec('ocr', 'set-blocks').render!(<String, Object?>{
        'dryRun': true,
        'changed': 1,
        'pages': <Object?>[
          <String, Object?>{
            'page': 1,
            'changed': <Object?>[
              <String, Object?>{'index': 0, 'before': 'あ', 'after': 'い'},
            ],
            'rejected': <Object?>[
              <String, Object?>{'index': 1, 'reason': 'tooLong'},
            ],
          },
        ],
        'outdatedAudio': <Object?>[<String, Object?>{}],
      }),
      allOf(
        contains('会改 1 块'),
        contains('あ → い'),
        contains('tooLong'),
        contains('1 句'),
      ),
    );
  });
}
