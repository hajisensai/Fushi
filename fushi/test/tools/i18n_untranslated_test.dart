import 'package:test/test.dart';

import '../../tool/i18n_source.dart';
import '../../tool/i18n_untranslated.dart';

/// 发包前统计未翻译文案、批量导出 / 导回（拍板台 hKRHSuu4-J 之 c）。
void main() {
  const Map<String, String> english = <String, String>{
    'greet': r'Hello, ${name}',
    'brand': 'Kavita',
    'size': r'${n} · $size',
  };
  Map<String, Map<String, String>> tables() => <String, Map<String, String>>{
    'en': <String, String>{...english},
    'ja': <String, String>{...english},
    'de': <String, String>{...english, 'greet': r'Hallo, ${name}'},
  };

  test('只数还是英文原文的；只有占位符的不算', () {
    final Map<String, Map<String, String>> pending = untranslatedStrings(
      tables(),
      <String, ({String english, Set<String> locales})>{},
    );
    expect(pending.keys, <String>['de', 'ja']);
    expect(pending['ja']!.keys, <String>['greet', 'brand']);
    expect(pending['de']!.keys, <String>['brand']);
  });

  test('导回：译文写进表；留着英文的记成「本来就这么写」，英文改了才重新算', () {
    final Map<String, Map<String, String>> all = tables();
    final SameAsEnglish reviewed =
        <String, ({String english, Set<String> locales})>{};
    final ({int translated, int same}) n = importTranslations(
      locale: 'ja',
      translated: <String, Object?>{
        'greet': r'こんにちは、${name}',
        'brand': 'Kavita',
      },
      english: english,
      table: all['ja']!,
      reviewed: reviewed,
    );
    expect(n, (translated: 1, same: 1));
    expect(all['ja']!['greet'], r'こんにちは、${name}');
    expect(untranslatedStrings(all, reviewed)['ja'], isEmpty);
    expect(untranslatedStrings(all, reviewed)['de']!.keys, <String>['brand']);

    all['en']!['brand'] = all['ja']!['brand'] = 'Kavita server';
    expect(untranslatedStrings(all, reviewed)['ja']!.keys, <String>['brand']);
  });

  test('占位符丢了、空译文、不认识的键：整份拒收，一处不改', () {
    for (final Map<String, Object?> bad in <Map<String, Object?>>[
      <String, Object?>{'brand': 'X', 'greet': 'こんにちは'},
      <String, Object?>{'brand': ' '},
      <String, Object?>{'nope': 'x'},
    ]) {
      final Map<String, String> table = <String, String>{...english};
      expect(
        () => importTranslations(
          locale: 'ja',
          translated: bad,
          english: english,
          table: table,
          reviewed: <String, ({String english, Set<String> locales})>{},
        ),
        throwsA(isA<I18nSourceError>()),
      );
      expect(table, english);
    }
  });
}
