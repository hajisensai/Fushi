// tests-for-changes: fushi/tool/gen_i18n.dart
// tests-for-changes: fushi/slang.yaml
import 'dart:io';

import 'package:fushi/i18n/strings.g.dart' show AppLocale;
import 'package:test/test.dart';

import '../../tool/gen_i18n.dart' show compactLocaleLiterals;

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

void main() {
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
      expect(AppLocale.en.translations.activity_days_ago(n: 7), '7 d ago');
      expect(AppLocale.ja.translations.activity_days_ago(n: 7), '7日前');
      expect(
        AppLocale.zhCn.translations.adaptation_progress_anchor(
          episode: 4,
          position: '02:19',
        ),
        '第 4 集 ≈ 02:19',
      );
    },
  );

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
      final String text = File('lib/i18n/strings.g.dart').readAsStringSync();
      final int locales = int.parse(
        RegExp(r'/// Locales: (\d+)').firstMatch(text)![1]!,
      );
      expect('get _literalTable =>'.allMatches(text).length, locales);
      final List<int> slots = RegExp(
        r'_literalTable\[(\d+)\](?:;|\})',
      ).allMatches(text).map((RegExpMatch m) => int.parse(m[1]!)).toList();
      expect(slots, isNotEmpty);
      final Iterable<RegExpMatch> rows = RegExp(
        r'get _literalTable => const <String>\[\r?\n(.*?)\r?\n  \];',
        dotAll: true,
      ).allMatches(text);
      expect(rows.length, locales);
      for (final RegExpMatch row in rows) {
        expect(row[1]!.split('\n').length, slots.length);
      }
      expect(
        slots,
        orderedEquals(List<int>.generate(slots.length, (int i) => i)),
      );
    },
  );
}
