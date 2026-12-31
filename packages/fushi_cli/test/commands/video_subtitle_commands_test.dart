import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_cli/src/commands/video_commands.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

CtlCommandSpec _spec(String command) => videoCommandGroups
    .firstWhere((CtlCommandGroup g) => g.name == 'video')
    .find(command)!;

CtlRequestSpec _build(String command, List<String> args) {
  final CtlCommandSpec spec = _spec(command);
  final ArgParser parser = ArgParser();
  spec.configureParser(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

Matcher _usageError() => throwsA(isA<CtlUsageError>());

void main() {
  group('subtitle-gen', () {
    test('缺省：bookUid + AI 校对开', () {
      final CtlRequestSpec r = _build('subtitle-gen', <String>['book-1']);
      expect(r.method, 'POST');
      expect(r.path, '/api/admin/video/subtitle-gen');
      expect(r.body, <String, Object?>{'bookUid': 'book-1', 'proofread': true});
    });

    test('--frames / --no-frames：明说才进 body（不给 = 交给 app 取「参考画面」设置）', () {
      expect(
        _build('subtitle-gen', <String>['book-1', '--frames']).body,
        <String, Object?>{
          'bookUid': 'book-1',
          'proofread': true,
          'frames': true,
        },
      );
      expect(
        _build('subtitle-gen', <String>['book-1', '--no-frames']).body,
        <String, Object?>{
          'bookUid': 'book-1',
          'proofread': true,
          'frames': false,
        },
      );
    });

    test('--no-other-subtitles / --no-glossary：明说才进 body', () {
      expect(
        _build('subtitle-gen', <String>[
          'book-1',
          '--no-other-subtitles',
          '--no-glossary',
        ]).body,
        <String, Object?>{
          'bookUid': 'book-1',
          'proofread': true,
          'otherSubtitles': false,
          'glossary': false,
        },
      );
    });

    test('整季 + 全部选项', () {
      final CtlRequestSpec r = _build('subtitle-gen', <String>[
        '--collection',
        '12',
        '--no-ai',
        '--segmenter',
        'moss',
        '--moss-backend',
        'vulkan',
        '--regen-glossary',
        '--consent-ai',
        '--wait',
      ]);
      expect(r.body, <String, Object?>{
        'collectionId': 12,
        'proofread': false,
        'segmenter': 'moss',
        'mossBackend': 'vulkan',
        'regenerateGlossary': true,
        'consentAi': true,
        'wait': true,
      });
    });

    test('bookUid 与 --collection 恰好一个；collection 必须是正整数；枚举值受限', () {
      expect(() => _build('subtitle-gen', <String>[]), _usageError());
      expect(
        () => _build('subtitle-gen', <String>['b', '--collection', '3']),
        _usageError(),
      );
      expect(
        () => _build('subtitle-gen', <String>['--collection', 'x']),
        _usageError(),
      );
      expect(
        () => _build('subtitle-gen', <String>['b', '--segmenter', 'magic']),
        throwsA(isA<ArgParserException>()),
      );
    });

    test('render：运行中给出查询 / 取消提示；完成列出各集与用量', () {
      final String Function(Object?) render = _spec('subtitle-gen').render!;
      expect(
        render(<String, Object?>{
          'id': 'vj3',
          'status': 'running',
          'title': 'K-ON',
          'episodes': 12,
        }),
        allOf(contains('vj3 running'), contains('video job vj3 --wait')),
      );
      final String done = render(<String, Object?>{
        'id': 'vj3',
        'status': 'succeeded',
        'title': 'K-ON',
        'episodes': 1,
        'result': <String, Object?>{
          'episodes': <Object?>[
            <String, Object?>{'status': 'exported', 'output': '/v/ep01.ja.srt'},
          ],
          'usage': <String, Object?>{
            'calls': 3,
            'input': 10,
            'cacheRead': 0,
            'cacheWrite': 0,
            'output': 5,
            'callsWithoutUsage': 1,
          },
        },
      });
      expect(done, contains('exported  /v/ep01.ja.srt'));
      expect(done, contains('1 次未报用量'));
    });
  });

  group('subtitle-glossary', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('cli_gloss_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('不带 --set：GET，目标进 query', () {
      final CtlRequestSpec book = _build('subtitle-glossary', <String>['b1']);
      expect(book.method, 'GET');
      expect(book.path, '/api/admin/video/subtitle-glossary');
      expect(book.query, <String, String>{'bookUid': 'b1'});
      final CtlRequestSpec season = _build('subtitle-glossary', <String>[
        '--collection',
        '4',
      ]);
      expect(season.query, <String, String>{'collectionId': '4'});
    });

    test('--language 选表：进 query / body；不给不带（服务端缺省日语）', () {
      final CtlRequestSpec zh = _build('subtitle-glossary', <String>[
        'b1',
        '--language',
        'zh',
      ]);
      expect(zh.query, <String, String>{'bookUid': 'b1', 'language': 'zh'});
      final File file = File('${tmp.path}/g.json')
        ..writeAsStringSync('[{"ja": "林晓明"}]');
      final CtlRequestSpec put = _build('subtitle-glossary', <String>[
        'b1',
        '--language',
        'zh',
        '--set',
        file.path,
      ]);
      expect(put.body!['language'], 'zh');
      expect(
        () => _build('subtitle-glossary', <String>['b1', '--language', 'yue']),
        throwsA(anything),
      );
    });

    test('--set：读文件（数组或带 entries 的对象）→ PUT', () {
      final File arrayFile = File(p.join(tmp.path, 'a.json'))
        ..writeAsStringSync(
          jsonEncode(<Object?>[
            <String, Object?>{'ja': '唯', 'reading': 'ゆい'},
          ]),
        );
      final CtlRequestSpec r = _build('subtitle-glossary', <String>[
        'b1',
        '--set',
        arrayFile.path,
      ]);
      expect(r.method, 'PUT');
      expect(r.body, <String, Object?>{
        'bookUid': 'b1',
        'entries': <Object?>[
          <String, Object?>{'ja': '唯', 'reading': 'ゆい'},
        ],
      });

      final File objectFile = File(p.join(tmp.path, 'o.json'))
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'workKey': 'collection:4',
            'entries': <Object?>[
              <String, Object?>{'ja': '澪'},
            ],
          }),
        );
      final CtlRequestSpec r2 = _build('subtitle-glossary', <String>[
        '--collection',
        '4',
        '--set',
        objectFile.path,
      ]);
      expect((r2.body!['entries']! as List<Object?>).single, <String, Object?>{
        'ja': '澪',
      });
    });

    test('--set：文件不存在 / 不是 JSON / 缺 ja 都是用法错误', () {
      expect(
        () => _build('subtitle-glossary', <String>[
          'b1',
          '--set',
          p.join(tmp.path, 'missing.json'),
        ]),
        _usageError(),
      );
      final File bad = File(p.join(tmp.path, 'bad.json'))
        ..writeAsStringSync('{not json');
      expect(
        () => _build('subtitle-glossary', <String>['b1', '--set', bad.path]),
        _usageError(),
      );
      final File noJa = File(p.join(tmp.path, 'noja.json'))
        ..writeAsStringSync(
          jsonEncode(<Object?>[
            <String, Object?>{'reading': 'ゆい'},
          ]),
        );
      expect(
        () => _build('subtitle-glossary', <String>['b1', '--set', noJa.path]),
        _usageError(),
      );
    });

    test('render：表头带作品与键，空表给提示', () {
      final String Function(Object?) render = _spec(
        'subtitle-glossary',
      ).render!;
      expect(
        render(<String, Object?>{
          'workKey': 'collection:4',
          'japaneseTitle': 'けいおん!',
          'hasScrapedData': false,
          'entries': <Object?>[],
        }),
        allOf(contains('けいおん!  collection:4（未刮削）'), contains('专名表为空')),
      );
      expect(
        render(<String, Object?>{
          'workKey': 'collection:4',
          'japaneseTitle': 'けいおん!',
          'hasScrapedData': true,
          'entries': <Object?>[
            <String, Object?>{
              'ja': '唯',
              'misrecognitions': <String>['結衣'],
              'userEdited': true,
            },
          ],
        }),
        allOf(contains('唯'), contains('結衣'), contains('✓')),
      );
    });
  });

  group('transcript', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('cli_transcript_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    String file(Object? json) => (File(
      p.join(tmp.path, 'lines.json'),
    )..writeAsStringSync(jsonEncode(json))).path;

    test('三种目标恰好给一个', () {
      expect(() => _build('transcript', <String>[]), _usageError());
      expect(
        () => _build('transcript', <String>['b1', '--id', 'x']),
        _usageError(),
      );
      final CtlRequestSpec book = _build('transcript', <String>[
        'b1',
        '--episode',
        '2',
        '--offset',
        '120',
        '--limit',
        '80',
      ]);
      expect(book.method, 'GET');
      expect(book.path, VideoSubtitleTranscriptOps.root);
      expect(book.query, <String, String>{
        'bookUid': 'b1',
        'episode': '2',
        'offset': '120',
        'limit': '80',
      });
      expect(
        _build('transcript', <String>['--audiobook-job', 'j1']).query,
        <String, String>{'audiobookJobId': 'j1'},
      );
      expect(
        () => _build('transcript', <String>['b1', '--limit', '0']),
        _usageError(),
      );
    });

    test('transcript-set：读取输出改完直接交回，revision 取自文件；经操作目录留撤销记录', () {
      final CtlRequestSpec r = _build('transcript-set', <String>[
        'b1',
        '--file',
        file(<String, Object?>{
          'revision': 'r1',
          'lines': <Object?>[
            <String, Object?>{
              'id': 0,
              'text': '唯',
              'rev': 'x',
              'startMs': 1000,
            },
          ],
        }),
      ]);
      expect(r.body, <String, Object?>{
        'id': 'video.subtitle.transcript.set',
        'args': <String, Object?>{
          'bookUid': 'b1',
          'revision': 'r1',
          'lines': <Object?>[
            <String, Object?>{'id': 0, 'text': '唯', 'rev': 'x'},
          ],
        },
      });
    });

    test('transcript-set --dry-run：直接打路由，不留记录', () {
      final CtlRequestSpec r = _build('transcript-set', <String>[
        '--id',
        't1',
        '--revision',
        'r1',
        '--dry-run',
        '--file',
        file(<Object?>[
          <String, Object?>{'id': 0, 'text': '唯', 'rev': 'x'},
        ]),
      ]);
      expect(r.path, VideoSubtitleTranscriptOps.root);
      expect(r.body!['transcriptId'], 't1');
      expect(r.body!['dryRun'], true);
    });

    test('transcript-set：缺文件 / 缺 revision / 缺 rev / 行不对都是用法错误', () {
      expect(() => _build('transcript-set', <String>['b1']), _usageError());
      for (final Object? json in <Object?>[
        <Object?>[],
        <Object?>[
          <String, Object?>{'id': 0, 'text': '唯', 'rev': 'x'},
        ],
        <String, Object?>{
          'revision': 'r1',
          'lines': <Object?>[
            <String, Object?>{'id': 0, 'text': '唯'},
          ],
        },
        <String, Object?>{
          'revision': 'r1',
          'lines': <Object?>[
            <String, Object?>{'id': '0', 'text': '唯', 'rev': 'x'},
          ],
        },
      ]) {
        expect(
          () => _build('transcript-set', <String>['b1', '--file', file(json)]),
          _usageError(),
        );
      }
    });

    test('渲染：参考与疑似写法跟在行后，没采用的行带原因', () {
      final String page = _spec('transcript').render!(<String, Object?>{
        'title': 'K-ON 01',
        'subtitle': 'ep01.ja.srt',
        'revision': 'r1',
        'total': 2,
        'nextOffset': 1,
        'lines': <Object?>[
          <String, Object?>{
            'id': 0,
            'startMs': 61000,
            'text': '結衣が来た',
            'rev': 'x1',
            'references': <Object?>[
              <String, Object?>{'language': 'en', 'text': 'Yui is here'},
            ],
            'suspects': <String>['結衣→唯?'],
          },
        ],
      });
      expect(
        page,
        allOf(
          contains('0\tx1\t[01:01.00] 結衣が来た'),
          contains('参考(en): Yui is here'),
          contains('結衣→唯?'),
          contains('--offset 1'),
        ),
      );
      final String set = _spec('transcript-set').render!(<String, Object?>{
        'dryRun': false,
        'changed': 1,
        'unchanged': 0,
        'changes': <Object?>[
          <String, Object?>{'id': 0, 'before': '結衣', 'after': '唯'},
        ],
        'rejected': <Object?>[
          <String, Object?>{'id': 9, 'reason': 'unknown_id'},
          <String, Object?>{
            'id': 3,
            'reason': 'changed_since_read',
            'text': '今の字',
            'rev': 'x3',
          },
        ],
        'written': <String>['ep01.ja.srt'],
      });
      expect(
        set,
        allOf(
          contains('0: 結衣 -> 唯'),
          contains('9: unknown_id'),
          contains('3: changed_since_read（现在是「今の字」，rev x3）'),
          contains('写入 ep01.ja.srt'),
        ),
      );
    });
  });
}
