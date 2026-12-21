import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/fushi_choice_search.dart';

/// 选择对话框 / 声音列表的即时搜索：多词、归一、整词优先。
void main() {
  const Map<String, String> voices = <String, String>{
    'Irodori · Miyamura (Horimiya)': 'Irodori-TTS',
    "Irodori · Hori's mother (Horimiya)": 'Irodori-TTS',
    'Irodori · Hori (Horimiya)': 'Irodori-TTS',
    'ナナミ': 'Microsoft Edge',
  };

  List<String> search(String query) => searchChoices(
    voices.keys.toList(),
    query,
    labelOf: (String name) => name,
    termsOf: (String name) => <String>[voices[name]!],
  );

  test('an empty or blank query keeps everything in order', () {
    expect(search(''), voices.keys);
    expect(search('  　'), voices.keys);
  });

  test('whole-word matches come before partial ones', () {
    expect(search('hori'), <String>[
      "Irodori · Hori's mother (Horimiya)",
      'Irodori · Hori (Horimiya)',
      'Irodori · Miyamura (Horimiya)',
    ]);
  });

  test('every word has to match, in any order', () {
    expect(search('mother HORI'), <String>[
      "Irodori · Hori's mother (Horimiya)",
    ]);
    expect(search('mother nanami'), isEmpty);
  });

  test('extra terms and kana / width variants match', () {
    expect(search('edge'), <String>['ナナミ']);
    expect(search('ななみ'), <String>['ナナミ']);
    expect(search('ＥＤＧＥ'), <String>['ナナミ']);
  });
}
