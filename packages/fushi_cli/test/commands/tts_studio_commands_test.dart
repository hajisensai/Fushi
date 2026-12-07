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
