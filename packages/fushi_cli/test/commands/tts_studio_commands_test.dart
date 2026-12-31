import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

CtlCommandGroup _group() => kCtlCommandGroups.singleWhere(
  (CtlCommandGroup g) => g.name == 'tts-studio',
);

CtlRequestSpec _build(String command, List<String> args) {
  final CtlCommandSpec spec = _group().find(command)!;
  final ArgParser parser = ArgParser();
  spec.configureParser(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

Matcher _usageError() => throwsA(isA<CtlUsageError>());

const String _key = 'book:abc/1';
const String _path = '/api/admin/tts/studio/books/book%3Aabc%2F1';

void main() {
  test('tts-studio 组只注册一次，每条命令都引用 TtsStudioOps 的声明', () {
    expect(
      kCtlCommandGroups.where((CtlCommandGroup g) => g.name == 'tts-studio'),
      hasLength(1),
    );
    expect(
      <OpSpec?>[for (final CtlCommandSpec s in _group().commands) s.op],
      <OpSpec>[
        TtsStudioOps.voices,
        TtsStudioOps.overview,
        TtsStudioOps.status,
        TtsStudioOps.unvoiced,
        TtsStudioOps.render,
        TtsStudioOps.cancel,
        TtsStudioOps.retry,
        TtsStudioOps.cast,
        TtsStudioOps.castLines,
        TtsStudioOps.annotate,
        TtsStudioOps.annotateCancel,
        TtsStudioOps.setVoice,
        TtsStudioOps.setLine,
        TtsStudioOps.setLines,
        TtsStudioOps.cueLines,
        TtsStudioOps.setCueLines,
        TtsStudioOps.illustrations,
        TtsStudioOps.setAvatar,
        TtsStudioOps.removeAvatar,
        TtsStudioOps.setMood,
        TtsStudioOps.removeMood,
      ],
    );
  });

  test('读：路径来自声明，条目键整段编码', () {
    final CtlRequestSpec voices = _build('voices', const <String>[]);
    expect(voices.method, 'GET');
    expect(voices.path, '/api/admin/tts/studio/voices');
    expect(_build('book', const <String>[_key]).path, _path);
    expect(_build('status', const <String>[_key]).path, '$_path/status');
    final CtlRequestSpec unvoiced = _build('unvoiced', const <String>[
      _key,
      '--offset',
      '100',
      '--limit',
      '50',
    ]);
    expect(unvoiced.path, '$_path/unvoiced');
    expect(unvoiced.query, <String, String>{'offset': '100', 'limit': '50'});
    expect(() => _build('book', const <String>[]), _usageError());
    expect(
      () => _build('unvoiced', const <String>[_key, '--limit', '0']),
      _usageError(),
    );
  });

  test('头像与表情：图片转绝对路径，图片与插画二选一，表情名先验', () {
    final CtlRequestSpec images = _build('cast-images', const <String>[
      _key,
      '--volume',
      'book:v2',
    ]);
    expect(images.path, '$_path/cast/illustrations');
    expect(images.query, <String, String>{'volume': 'book:v2'});

    final CtlRequestSpec set = _build('cast-avatar', const <String>[
      _key,
      'アリス',
      '--illustration',
      '3',
      '--crop',
      '10,20,300',
      '--start-section',
      '4',
      '--scope',
      'book',
    ]);
    expect(set.method, 'POST');
    final String avatars = '$_path/cast/avatars/${Uri.encodeComponent('アリス')}';
    expect(set.path, avatars);
    expect(set.body, <String, Object?>{
      'illustration': 3,
      'crop': '10,20,300',
      'startSection': 4,
      'scope': 'book',
    });

    final CtlRequestSpec mood = _build('cast-mood', const <String>[
      _key,
      'アリス',
      'smile',
      '--image',
      'smile.png',
      '--avatar',
      '1.png',
    ]);
    expect((mood.method, mood.path), ('PUT', '$avatars/moods/smile'));
    expect(mood.body, <String, Object?>{
      'image': ctlAbsolutePath('smile.png'),
      'avatar': '1.png',
    });

    final CtlRequestSpec remove = _build('cast-avatar-rm', const <String>[
      _key,
      'アリス',
      '--avatar',
      '1.png',
    ]);
    expect((remove.method, remove.path), ('DELETE', avatars));
    expect(remove.query, <String, String>{'avatar': '1.png'});
    expect(
      _build('cast-mood-rm', const <String>[_key, 'アリス', 'sad']).path,
      '$avatars/moods/sad',
    );

    for (final List<String> bad in <List<String>>[
      <String>['cast-avatar', _key, 'A'],
      <String>['cast-avatar', _key, 'A', '--image', 'a', '--illustration', '1'],
      <String>['cast-mood', _key, 'A', 'happy', '--image', 'a'],
    ]) {
      expect(() => _build(bad.first, bad.sublist(1)), _usageError());
    }
  });

  test('头像与插画的文字输出', () {
    final String avatars = _group().find('cast-avatar')!.render!(
      <String, Object?>{
        'character': <String, Object?>{
          'name': 'アリス',
          'avatars': <Object?>[
            <String, Object?>{
              'avatar': '1.png',
              'path': '/a/1.png',
              'from': 'series',
              'startVolume': 'book:v1',
              'startSection': 2,
              'moods': <String>['smile', 'sad'],
            },
            <String, Object?>{
              'avatar': '2.png',
              'missing': true,
              'from': 'book',
              'pendingVolume': '第2巻',
              'startSection': 0,
              'moods': <String>[],
            },
          ],
        },
      },
    );
    expect(avatars, contains('book:v1 第 2 章'));
    expect(avatars, contains('smile sad'));
    expect(avatars, contains('未导入：第2巻'));
    final String images = _group().find('cast-images')!.render!(
      <String, Object?>{
        'illustrations': <Object?>[],
        'volumes': <Object?>[
          <String, Object?>{'volume': 'book:v1', 'title': '一'},
          <String, Object?>{'volume': 'book:v2', 'title': '二'},
        ],
      },
    );
    expect(images, contains('没有能用的插画'));
    expect(images, contains('book:v2'));
  });

  test('render：只带给出的选项；--yes 才带表态参数 confirm', () {
    final CtlRequestSpec plain = _build('render', const <String>[_key]);
    expect(plain.method, 'POST');
    expect(plain.path, '$_path/render');
    expect(plain.body, anyOf(isNull, isEmpty));

    final CtlRequestSpec full = _build('render', const <String>[
      _key,
      '--sections',
      '3, 5,7',
      '--voice',
      'v1',
      '--no-verify',
      '--pause',
      'literary',
      '--loudness',
      '--online-concurrency',
      '2',
      '--sentence-gap-ms',
      '300',
      '--on-rate-limit',
      'pause',
      '--yes',
    ]);
    expect(full.body, <String, Object?>{
      'sections': <String>['3', '5', '7'],
      'voice': 'v1',
      'verify': false,
      'pause': 'literary',
      'loudness': true,
      'onlineConcurrency': 2,
      'sentenceGapMs': 300,
      'onRateLimit': 'pause',
      'confirm': true,
    });
  });

  test('render：章编号不是整数、枚举值不认识、间隔为负都是用法错误', () {
    expect(
      () => _build('render', const <String>[_key, '--sections', '1,x']),
      _usageError(),
    );
    expect(
      () => _build('render', const <String>[_key, '--sentence-gap-ms', '-1']),
      _usageError(),
    );
    expect(
      () => _build('render', const <String>[_key, '--pause', 'slow']),
      throwsA(isA<ArgParserException>()),
    );
  });

  test('cancel / retry：POST 到各自的路径，不带 body', () {
    final CtlRequestSpec cancel = _build('cancel', const <String>[_key]);
    expect(cancel.method, 'POST');
    expect(cancel.path, '$_path/render/cancel');
    expect(cancel.body, anyOf(isNull, isEmpty));
    final CtlRequestSpec retry = _build('retry', const <String>[_key]);
    expect(retry.path, '$_path/render/retry');
  });

  test('cast / cast-lines：只带给出的筛选', () {
    expect(_build('cast', const <String>[_key]).path, '$_path/cast');
    final CtlRequestSpec lines = _build('cast-lines', const <String>[
      _key,
      '--section',
      '3',
      '--speaker',
      'Alice',
      '--all',
      '--limit',
      '500',
    ]);
    expect(lines.method, 'GET');
    expect(lines.path, '$_path/cast/lines');
    expect(lines.query, <String, String>{
      'section': '3',
      'speaker': 'Alice',
      'all': 'true',
      'limit': '500',
    });
  });

  test('annotate：同意发送正文才带 consentUpload', () {
    final CtlRequestSpec plain = _build('annotate', const <String>[_key]);
    expect(plain.method, 'POST');
    expect(plain.path, '$_path/cast/annotate');
    expect(plain.body, anyOf(isNull, isEmpty));
    expect(
      _build('annotate', const <String>[
        _key,
        '--sections',
        '3,4',
        '--again',
        '--consent-upload',
      ]).body,
      <String, Object?>{
        'sections': <String>['3', '4'],
        'again': true,
        'consentUpload': true,
      },
    );
    expect(
      _build('annotate-cancel', const <String>[_key]).path,
      '$_path/cast/annotate/cancel',
    );
  });

  test('cast-voice：--voice 与 --clear 二选一；清掉 = 空串', () {
    final CtlRequestSpec set = _build('cast-voice', const <String>[
      _key,
      'A/B',
      '--voice',
      'v1',
      '--scope',
      'book',
    ]);
    expect(set.method, 'PUT');
    expect(set.path, '$_path/cast/voices/A%2FB');
    expect(set.body, <String, Object?>{'voice': 'v1', 'scope': 'book'});
    expect(
      _build('cast-voice', const <String>[_key, 'A', '--clear']).body,
      <String, Object?>{'voice': ''},
    );
    expect(
      () => _build('cast-voice', const <String>[_key, 'A']),
      _usageError(),
    );
    expect(
      () => _build('cast-voice', const <String>[
        _key,
        'A',
        '--voice',
        'v1',
        '--clear',
      ]),
      _usageError(),
    );
  });

  test('cast-line：行 id 整段编码，要给 --speaker', () {
    final CtlRequestSpec set = _build('cast-line', const <String>[
      _key,
      '3:120',
      '--speaker',
      'Dave',
      '--new-character',
    ]);
    expect(set.path, '$_path/cast/lines/3%3A120');
    expect(set.body, <String, Object?>{
      'speaker': 'Dave',
      'newCharacter': true,
    });
    expect(
      () => _build('cast-line', const <String>[_key, '3:120']),
      _usageError(),
    );
  });

  test('cast-lines-set：读文件，cast-lines 的输出改完能直接用；经操作目录执行（可撤销）', () {
    final Directory dir = Directory.systemTemp.createTempSync('cast_lines');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File file = File('${dir.path}/ch.json');
    CtlRequestSpec build(
      Object? content, [
      List<String> flags = const <String>[],
    ]) {
      file.writeAsStringSync(content is String ? content : jsonEncode(content));
      return _build('cast-lines-set', <String>[_key, file.path, ...flags]);
    }

    Object? args(Object? content, [List<String> flags = const <String>[]]) =>
        (build(content, flags).body! as Map<Object?, Object?>)['args'];

    const List<String> dave = <String>['--new-character', 'Dave'];
    final CtlRequestSpec plain = build(<Object?>[
      <String, Object?>{'line': '3:0', 'rev': 'r1', 'speaker': 'Dave'},
    ], dave);
    expect(plain.method, 'POST');
    expect(plain.path, '/api/admin/ops/call');
    expect(plain.body, <String, Object?>{
      'id': 'tts.studio.cast.lines.set',
      'args': <String, Object?>{
        'key': _key,
        'lines': <Object?>[
          <String, Object?>{'line': '3:0', 'rev': 'r1', 'speaker': 'Dave'},
        ],
        'newCharacters': <String>['Dave'],
      },
    });
    final Map<String, Object?> read = <String, Object?>{
      'total': 1,
      'lines': <Object?>[
        <String, Object?>{
          'lineId': '3:0',
          'rev': 'r1',
          'text': 'x',
          'speaker': 'Dave',
          'review': true,
          'tone': 'low',
        },
      ],
    };
    // 不当标注存时演出字段不带（会被拒收）。
    expect(build(read, dave).body, plain.body);
    // emotion 给了才带（null = 清掉），没给就不带（不改）。
    expect(
      args(<Object?>[
        <String, Object?>{'line': '3:0', 'speaker': 'Dave', 'emotion': 'joy'},
        <String, Object?>{'line': '3:9', 'speaker': 'Dave', 'emotion': null},
      ]),
      <String, Object?>{
        'key': _key,
        'lines': <Object?>[
          <String, Object?>{'line': '3:0', 'speaker': 'Dave', 'emotion': 'joy'},
          <String, Object?>{'line': '3:9', 'speaker': 'Dave', 'emotion': null},
        ],
      },
    );
    // 整章标注。
    final Object characters = <Object?>[
      <String, Object?>{'op': 'add', 'name': 'Dave'},
    ];
    expect(
      args(
        <String, Object?>{...read, 'characters': characters},
        <String>['--annotation', '--finished-sections', '3, 4'],
      ),
      <String, Object?>{
        'key': _key,
        'lines': <Object?>[
          <String, Object?>{
            'line': '3:0',
            'rev': 'r1',
            'speaker': 'Dave',
            'tone': 'low',
          },
        ],
        'characters': characters,
        'annotation': true,
        'finishedSections': <String>['3', '4'],
      },
    );
    // 只检查：直接打路由，不留撤销记录。
    final CtlRequestSpec dry = build(
      <String, Object?>{'characters': characters},
      <String>['--dry-run'],
    );
    expect(dry.method, 'PUT');
    expect(dry.path, '$_path/cast/lines');
    expect(dry.body, <String, Object?>{
      'characters': characters,
      'dryRun': true,
    });
    expect(() => build('{'), _usageError());
    expect(() => build(<Object?>['x']), _usageError());
    expect(() => build(<String, Object?>{'a': 1}), _usageError());
    expect(
      () => _build('cast-lines-set', <String>[_key, '${dir.path}/none.json']),
      _usageError(),
    );
  });

  test('cue-lines / cue-lines-set：--all 的输出改完能直接用，对上正文的与没写说话人的跳过', () {
    final CtlRequestSpec read = _build('cue-lines', const <String>[
      _key,
      '--section',
      '3',
      '--all',
      '--limit',
      '500',
    ]);
    expect(read.path, '$_path/cast/cues');
    expect(read.query, <String, String>{
      'section': '3',
      'all': 'true',
      'limit': '500',
    });

    final Directory dir = Directory.systemTemp.createTempSync('cue_lines');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File file = File('${dir.path}/cues.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'cues': <Object?>[
            <String, Object?>{
              'cue': '0:1:0',
              'rev': 'r1',
              'text': 't',
              'aligned': false,
              'speaker': 'Dave',
            },
            <String, Object?>{
              'cue': '0:2:1',
              'rev': 'r2',
              'aligned': true,
              'speaker': 'Alice',
            },
            <String, Object?>{'cue': '0:3:2', 'rev': 'r3'},
            <String, Object?>{'cue': '0:4:3', 'rev': 'r4', 'speaker': null},
          ],
        }),
      );
    final CtlRequestSpec write = _build('cue-lines-set', <String>[
      _key,
      file.path,
      '--new-character',
      'Dave',
    ]);
    expect(write.body, <String, Object?>{
      'id': 'tts.studio.cast.cues.set',
      'args': <String, Object?>{
        'key': _key,
        'cues': <Object?>[
          <String, Object?>{'cue': '0:1:0', 'rev': 'r1', 'speaker': 'Dave'},
          <String, Object?>{'cue': '0:4:3', 'rev': 'r4', 'speaker': null},
        ],
        'newCharacters': <String>['Dave'],
      },
    });
    file.writeAsStringSync('{}');
    expect(
      () => _build('cue-lines-set', <String>[_key, file.path]),
      _usageError(),
    );
  });

  test('cast-lines-set 的输出列出退回的句子与角色', () {
    final String out = _group().find('cast-lines-set')!.render!(
      <String, Object?>{
        'set': 3,
        'changed': 2,
        'review': 1,
        'characters': 1,
        'rejectedCharacters': <Object?>[
          <String, Object?>{'name': '僕', 'reason': 'not_a_name'},
        ],
        'finishedSections': <int>[3],
        'unlabelled': 1,
        'rejected': <Object?>[
          <String, Object?>{
            'line': '3:9',
            'reason': 'changed_since_read',
            'current': <String, Object?>{'speaker': 'Bob', 'rev': 'r9'},
          },
        ],
      },
    );
    expect(out, contains('写了 3 句（2 句有变化），还要复核 1 句'));
    expect(out, contains('退回 3:9：changed_since_read（现在是 Bob，rev r9）'));
    expect(out, contains('没收的角色 僕：not_a_name'));
    expect(out, contains('标成已标注的章：3（1 句台词没标，记成不明）'));
  });

  test('枚举与档位与声明一致（app 侧另有测试对齐引擎）', () {
    expect(TtsStudioOps.pause.enumValues, same(TtsStudioOps.pausePresets));
    expect(
      TtsStudioOps.onRateLimit.enumValues,
      same(TtsStudioOps.rateLimitActions),
    );
    expect(TtsStudioOps.render.needsConfirmation, isTrue);
    expect(TtsStudioOps.retry.needsConfirmation, isTrue);
    expect(TtsStudioOps.cancel.needsConfirmation, isFalse);
    expect(TtsStudioOps.render.longRunning, isTrue);
    expect(TtsStudioOps.retry.longRunning, isTrue);
  });
}
