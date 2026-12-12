import 'package:flutter_test/flutter_test.dart';

import '../../tool/i18n_source.dart';
import '../helpers/scan_scale.dart';

final RegExp _interpolationRe = RegExp(r'\$(?:\{(\w+)\}|(\w+))');

Set<String> _extractInterpolations(String value) => _interpolationRe
    .allMatches(value)
    .map((RegExpMatch match) => match.group(1) ?? match.group(2)!)
    .toSet();

void main() {
  test('插值比较使用变量名，允许译文用花括号分隔相邻文字', () {
    expect(_extractInterpolations(r'Active $n days'), <String>{'n'});
    expect(_extractInterpolations(r'최근 ${n}일'), <String>{'n'});
    expect(_extractInterpolations(r'$count / ${total}'), <String>{
      'count',
      'total',
    });
    expect(_extractInterpolations('No variables'), isEmpty);
    expect(_extractInterpolations(r'${other}'), isNot(contains('n')));
  });

  group('i18n completeness', () {
    late Map<String, String> baseStrings;
    late Set<String> baseKeys;
    late List<String> translationLocales;

    setUpAll(() {
      baseStrings = appI18nTable(kI18nBaseLocale);
      baseKeys = baseStrings.keys.toSet();
      translationLocales = appI18nLocales()..remove(kI18nBaseLocale);
    });

    test('base strings are non-empty', () {
      expect(baseStrings, isNotEmpty);
    });

    test('at least one translation exists', () {
      expectScanScale(
        translationLocales.length,
        what: 'i18n_src 下除 en 外的语言',
        atLeast: 12,
        measured: 16,
      );
    });

    test('every translation covers 100% of base keys', () {
      for (final String locale in translationLocales) {
        final Set<String> missing = baseKeys.difference(
          appI18nTable(locale).keys.toSet(),
        );
        expect(
          missing,
          isEmpty,
          reason:
              '$locale is missing ${missing.length} key(s): '
              '${missing.take(10).join(", ")}'
              '${missing.length > 10 ? "..." : ""}',
        );
      }
    });

    test('no translations have orphaned keys absent from base', () {
      for (final String locale in translationLocales) {
        final Set<String> extra = appI18nTable(
          locale,
        ).keys.toSet().difference(baseKeys);
        expect(
          extra,
          isEmpty,
          reason:
              '$locale has ${extra.length} orphaned key(s): '
              '${extra.take(10).join(", ")}',
        );
      }
    });

    test('interpolation variables match between base and translations', () {
      for (final String locale in translationLocales) {
        final Map<String, String> translation = appI18nTable(locale);
        for (final MapEntry<String, String> base in baseStrings.entries) {
          final String? transValue = translation[base.key];
          if (transValue == null) continue;
          final Set<String> baseVars = _extractInterpolations(base.value);
          if (baseVars.isEmpty) continue;
          final Set<String> missingVars = baseVars.difference(
            _extractInterpolations(transValue),
          );
          expect(
            missingVars,
            isEmpty,
            reason:
                '$locale key "${base.key}" is missing interpolation(s): '
                '$missingVars',
          );
        }
      }
    });
  });
}
