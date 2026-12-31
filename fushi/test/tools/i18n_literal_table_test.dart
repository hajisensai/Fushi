// tests-for-changes: fushi/tool/gen_i18n.dart
// tests-for-changes: fushi/slang.yaml
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart' show parseString;
import 'package:analyzer/dart/ast/ast.dart';
import 'package:fushi/i18n/strings.g.dart' show AppLocale;
import 'package:test/test.dart';

import '../../tool/gen_i18n.dart' show compactLocaleLiterals;
import '../../tool/i18n_source.dart' show I18nSource;
import '../flutter_test_config.dart' as app_defaults;
import '../helpers/ast_receiver.dart' show receiverOf;
import '../helpers/dart_decl_ast.dart' show nodesOf;

const String _source = r"""/// Locales: 2
class _StringsEn implements BaseTranslations<AppLocale, _StringsEn> {
  String get first => 'don\'t change \$ or \\ or \n';
  String get second => '';
  String get fallback => 'base only';
  String get link => 'base text';
  String greet({required Object who}) => 'hello $who';
}
class _StringsZhCn extends _StringsEn {
  @override String get second => '第二';
  @override String get first => '第一';
  @override String get link => '${_root.first}';
  @override String greet({required Object who}) => '你好 $who';
}
""";

Future<void> main() => app_defaults.testExecutable(_tests);

void _tests() {
  test('share by key, preserving exact escaping, fallback and interpolation', () {
    for (final String nl in <String>['\n', '\r\n']) {
      final String out = compactLocaleLiterals(_source.replaceAll('\n', nl));
      expect(
        out,
        contains(r"""const <String>[
'don\'t change \$ or \\ or \n',
'',
];"""),
      );
      expect(
        out,
        contains(
          "@override List<String> get _literalTable => const <String>[\n'第一',\n'第二',\n];",
        ),
      );
      expect(out, contains('String get first => _literalTable[0];'));
      expect(out, contains('String get second => _literalTable[1];'));
      expect(out, isNot(contains('@override String get first')));
      for (final String line in _source.split('\n')) {
        if (line.contains('get link') ||
            line.contains('greet(') ||
            line.contains('get fallback')) {
          expect(out, contains(line));
        }
      }
    }
  });

  test(
    'share matching parameter order, including escapes and empty segments',
    () {
      const String en = r"String f({required Object x}) => 'a\${x}\\${x}${x}';";
      const String zh = r"String f({required Object x}) => '${x}和${x}尾';";
      final String out = compactLocaleLiterals(
        _source
            .replaceFirst(
              r"String greet({required Object who}) => 'hello $who';",
              en,
            )
            .replaceFirst(
              r"String greet({required Object who}) => '你好 $who';",
              zh,
            ),
      );
      expect(
        out,
        contains(
          r"String f({required Object x}) => '${_literalTable[2]}${x}${_literalTable[3]}${x}${_literalTable[4]}';",
        ),
      );
      expect(
        out,
        contains(
          r"'a\${x}\\',"
          "\n'',\n'',",
        ),
      );
      expect(out, contains("'',\n'和',\n'尾',"));
      expect(out, isNot(contains('@override String f(')));
    },
  );

  test('different argument order or repetition keeps both methods intact', () {
    const String signature = 'String f({required Object x, required Object y})';
    const String en = r"'${x} ${y}'";
    for (final String zh in <String>[
      r"'${y} ${x}'",
      r"'${x}${y}${y}'",
      r"'${x}'",
      r"'${x}${_root.title}'",
    ]) {
      final String out = compactLocaleLiterals(
        _source
            .replaceFirst(
              r"String greet({required Object who}) => 'hello $who';",
              '$signature => $en;',
            )
            .replaceFirst(
              r"String greet({required Object who}) => '你好 $who';",
              '$signature => $zh;',
            ),
      );
      expect(out, contains('$signature => $en;'));
      expect(out, contains('@override $signature => $zh;'));
    }
  });

  test(
    'localized parameters preserve order, spelling and object conversion',
    () {
      // Expected values come from the i18n source, not from hard-coded copy.
      final I18nSource source = I18nSource('.');
      String fill(String locale, String key, Map<String, Object> args) {
        String text = source.readLocale(locale)[key]!;
        args.forEach((String name, Object value) {
          text = text
              .replaceAll('\${$name}', value.toString())
              .replaceAll('\$$name', value.toString());
        });
        return text;
      }

      expect(
        AppLocale.en.translations.activity_days_ago(n: 7),
        fill('en', 'activity_days_ago', <String, Object>{'n': 7}),
      );
      expect(
        AppLocale.ja.translations.activity_days_ago(n: 7),
        fill('ja', 'activity_days_ago', <String, Object>{'n': 7}),
      );
      expect(
        AppLocale.zhCn.translations.adaptation_progress_anchor(
          episode: 4,
          position: '02:19',
        ),
        fill('zh-CN', 'adaptation_progress_anchor', <String, Object>{
          'episode': 4,
          'position': '02:19',
        }),
      );
    },
  );

  test('a format drift that shares too few keys fails generation', () {
    expect(
      () => compactLocaleLiterals(_source, minSharedRatio: 0.9),
      throwsStateError,
    );
    expect(() => compactLocaleLiterals(_source), returnsNormally);
  });

  test('inconsistent locale layout or duplicate key fails generation', () {
    expect(
      () => compactLocaleLiterals(
        _source.replaceFirst('Locales: 2', 'Locales: 3'),
      ),
      throwsStateError,
    );
    expect(
      () => compactLocaleLiterals(
        _source.replaceFirst('extends _StringsEn', 'extends _StringsOther'),
      ),
      throwsStateError,
    );
    expect(
      () => compactLocaleLiterals(
        _source.replaceFirst('get second', 'get first'),
      ),
      throwsStateError,
    );
  });

  test(
    'the installed generator emits one table per locale with shared accessors',
    () {
      final CompilationUnit unit = parseString(
        content: File('lib/i18n/strings.g.dart').readAsStringSync(),
        throwIfDiagnostics: false,
      ).unit;
      final List<int> tableLengths = <int>[];
      final Set<int> slots = <int>{};
      for (final MethodDeclaration m in nodesOf<MethodDeclaration>(unit)) {
        if (m.isGetter && m.name.lexeme == '_literalTable') {
          final Expression body = (m.body as ExpressionFunctionBody).expression;
          tableLengths.add((body as ListLiteral).elements.length);
        }
      }
      for (final IndexExpression e in nodesOf<IndexExpression>(unit)) {
        final Expression? target = receiverOf(e);
        if (target is SimpleIdentifier && target.name == '_literalTable') {
          slots.add((e.index as IntegerLiteral).value!);
        }
      }
      expect(tableLengths.length, AppLocale.values.length);
      expect(tableLengths.toSet().length, 1, reason: 'one length for all');
      expect(slots, isNotEmpty);
      expect(
        slots,
        orderedEquals(List<int>.generate(slots.length, (int i) => i)),
      );
      expect(tableLengths.first, slots.length);
    },
  );
}
