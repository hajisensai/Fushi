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
  spec.configure?.call(parser);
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

  test('cast-lines-set：读文件，cast-lines 的输出改完能直接用', () {
    final Directory dir = Directory.systemTemp.createTempSync('cast_lines');
    addTearDown(() => dir.deleteSync(recursive: true));
    final File file = File('${dir.path}/ch.json');
    CtlRequestSpec build(Object? content) {
      file.writeAsStringSync(content is String ? content : jsonEncode(content));
      return _build('cast-lines-set', <String>[
        _key,
        file.path,
        '--new-character',
        'Dave',
      ]);
    }

    final CtlRequestSpec plain = build(<Object?>[
      <String, Object?>{'line': '3:0', 'speaker': 'Dave'},
    ]);
    expect(plain.method, 'PUT');
    expect(plain.path, '$_path/cast/lines');
    expect(plain.body, <String, Object?>{
      'lines': <Object?>[
        <String, Object?>{'line': '3:0', 'speaker': 'Dave'},
      ],
      'newCharacters': <String>['Dave'],
    });
    expect(
      build(<String, Object?>{
        'total': 1,
        'lines': <Object?>[
          <String, Object?>{'lineId': '3:0', 'text': 'x', 'speaker': 'Dave'},
        ],
      }).body,
      plain.body,
    );
    // emotion 给了才带（null = 清掉），没给就不带（不改）。
    expect(
      build(<Object?>[
        <String, Object?>{'line': '3:0', 'speaker': 'Dave', 'emotion': 'joy'},
        <String, Object?>{'line': '3:9', 'speaker': 'Dave', 'emotion': null},
      ]).body,
      <String, Object?>{
        'lines': <Object?>[
          <String, Object?>{'line': '3:0', 'speaker': 'Dave', 'emotion': 'joy'},
          <String, Object?>{'line': '3:9', 'speaker': 'Dave', 'emotion': null},
        ],
        'newCharacters': <String>['Dave'],
      },
    );
    expect(() => build('{'), _usageError());
    expect(() => build(<Object?>['x']), _usageError());
    expect(() => build(<String, Object?>{'a': 1}), _usageError());
    expect(
      () => _build('cast-lines-set', <String>[_key, '${dir.path}/none.json']),
      _usageError(),
    );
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
