import 'package:args/args.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:test/test.dart';

/// `fushi_cli dict headwords` / `dict article`：声明在
/// `lib/src/ops/specs/dictionary_ops.dart`（spec 2026-12-10-mdx-browse-mode §8）。
CtlCommandSpec _spec(String command) => kCtlCommandGroups
    .singleWhere((CtlCommandGroup g) => g.name == 'dict')
    .find(command)!;

CtlRequestSpec _build(String command, List<String> args) {
  final CtlCommandSpec spec = _spec(command);
  final ArgParser parser = ArgParser();
  spec.configure?.call(parser);
  return spec.build(CtlCommandContext(parser.parse(args)));
}

Matcher _usageError() => throwsA(isA<CtlUsageError>());

void main() {
  test('两条命令引用同一份声明', () {
    expect(_spec('headwords').op, same(DictionaryOps.headwordsSearch));
    expect(_spec('article').op, same(DictionaryOps.articleGet));
    expect(DictionaryOps.headwordsSearch.risk, OpRisk.read);
    expect(DictionaryOps.articleGet.risk, OpRisk.read);
  });

  test('headwords：词头拼进 query，可选项只在给出时带上；多本词典用换行连成一个值', () {
    final CtlRequestSpec plain = _build('headwords', <String>['ねこ', 'ぜ']);
    expect(plain.method, 'GET');
    expect(plain.path, '/api/admin/dictionaries/headwords');
    expect(plain.query, <String, String>{'query': 'ねこ ぜ'});

    final CtlRequestSpec full = _build('headwords', <String>[
      'mono',
      '--match',
      'exact',
      '--dict',
      '大辞林',
      '-d',
      'Oxford, 2nd',
      '-n',
      '5',
    ]);
    expect(full.query, <String, String>{
      'query': 'mono',
      'match': 'exact',
      'dictionaries': '大辞林\nOxford, 2nd',
      'limit': '5',
    });
    expect(() => _build('headwords', <String>[]), _usageError());
    expect(
      () => _build('headwords', <String>['x', '--match', 'fuzzy']),
      throwsA(isA<FormatException>()),
    );
    expect(() => _build('headwords', <String>['x', '-n', '0']), _usageError());
  });

  test('article：词典 + 词头（其余位置参数拼成词头），--max-chars / --html', () {
    final CtlRequestSpec plain = _build('article', <String>['大辞林', 'ねこ']);
    expect(plain.method, 'GET');
    expect(plain.path, '/api/admin/dictionaries/article');
    expect(plain.query, <String, String>{
      'dictionary': '大辞林',
      'headword': 'ねこ',
    });
    final CtlRequestSpec full = _build('article', <String>[
      'Oxford',
      'ice',
      'cream',
      '--max-chars',
      '200',
      '--html',
    ]);
    expect(full.query, <String, String>{
      'dictionary': 'Oxford',
      'headword': 'ice cream',
      'maxChars': '200',
      'html': 'true',
    });
    expect(() => _build('article', <String>['大辞林']), _usageError());
  });

  test('render：按词典分组列词头，多记录 / 经别名 / 未就绪都标出来', () {
    final String out = _spec('headwords').render!(<String, Object?>{
      'query': 'きく',
      'match': 'prefix',
      'dictionaries': <Object?>[
        <String, Object?>{
          'name': 'djr',
          'displayName': '大辞林',
          'total': 1000,
          'totalCapped': true,
          'headwords': <Object?>[
            <String, Object?>{'headword': 'きく', 'records': 3, 'via': '聞く'},
            <String, Object?>{'headword': 'きくか', 'records': 1},
          ],
        },
      ],
      'notReady': <Object?>['Oxford'],
      'notBrowsable': <Object?>['JMdict'],
    });
    expect(
      out,
      '大辞林（1000+）\n'
      '  きく  ×3  ← 聞く\n'
      '  きくか\n'
      '（词头表未就绪，未检索：Oxford）\n'
      '（不支持翻阅，未检索：JMdict）',
    );
    expect(
      _spec('headwords').render!(<String, Object?>{
        'dictionaries': <Object?>[],
        'notReady': <Object?>[],
      }),
      '没有命中的词头',
    );

    final String article = _spec('article').render!(<String, Object?>{
      'dictionary': 'djr',
      'displayName': '大辞林',
      'headword': 'ねこ',
      'records': <Object?>[
        <String, Object?>{'text': '猫 一'},
        <String, Object?>{'text': '猫 二', 'html': '<b>猫</b> 二'},
      ],
      'truncated': true,
    });
    expect(
      article,
      '大辞林 › ねこ\n'
      '── 1/2 ──\n'
      '猫 一\n'
      '── 2/2 ──\n'
      '猫 二\n'
      '── HTML ──\n'
      '<b>猫</b> 二\n'
      '…（已截断；--max-chars 取更多）',
    );
  });
}
