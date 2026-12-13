// tests-for-changes: fushi/tool/gen_i18n.dart
// tests-for-changes: fushi/slang.yaml
import 'dart:io';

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
        r'String get \w+ =>\s+_literalTable\[(\d+)\];',
      ).allMatches(text).map((RegExpMatch m) => int.parse(m[1]!)).toList();
      expect(slots, isNotEmpty);
      expect(
        slots,
        orderedEquals(List<int>.generate(slots.length, (int i) => i)),
      );
    },
  );
}
