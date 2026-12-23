import 'package:fushi_engine/tts/tts_voice_groups.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:test/test.dart';

void main() {
  TtsVoicePreset voice(String id, String name, {String group = ''}) =>
      TtsVoicePreset(id: id, providerId: 'edge', name: name, group: group);

  test('a group survives the round trip; none is not written', () {
    final TtsVoicePreset grouped = voice('a', 'Hori', group: 'Horimiya');
    expect(TtsVoicePreset.fromJson(grouped.toJson())!.group, 'Horimiya');
    expect(voice('a', 'Hori').toJson().containsKey('group'), isFalse);
    expect(
      TtsVoicePreset.fromJson(<String, Object?>{
        'id': 'a',
        'provider': 'edge',
        'group': 3,
      })!.group,
      '',
    );
    expect(grouped.copyWith(name: 'X').group, 'Horimiya');
    expect(grouped.copyWith(group: '').group, '');
  });

  test('names that end in the same title suggest a group', () {
    final List<TtsVoicePreset> voices = <TtsVoicePreset>[
      voice('hori', 'Irodori · Hori (Horimiya)'),
      voice('jp', 'Irodori-TTS (JP)'),
      voice('miya', 'Miyamura （ｈｏｒｉｍｉｙａ）'),
      voice('done', 'Remi (Horimiya)', group: 'Mine'),
      voice('plain', 'Nanami'),
      voice('cc', 'C.C. (Code Geass)'),
      voice('lelouch', 'Lelouch', group: 'Code Geass'),
    ];
    final Map<String, List<String>> suggested = suggestTtsVoiceGroups(voices);
    expect(suggested, <String, List<String>>{
      'Horimiya': <String>['hori', 'miya'],
      'Code Geass': <String>['cc'],
    });
    final List<TtsVoicePreset> next = assignTtsVoiceGroup(voices, <String>{
      'hori',
      'miya',
    }, 'Horimiya');
    expect(ttsVoiceGroups(next), <String>['Horimiya', 'Mine', 'Code Geass']);
    expect(next.map((TtsVoicePreset v) => v.name), <String>[
      for (final TtsVoicePreset v in voices) v.name,
    ]);
  });

  test('near-identical group names reuse the existing one', () {
    expect(
      canonicalTtsVoiceGroup(' horimiya ', <String>['Horimiya']),
      'Horimiya',
    );
    expect(canonicalTtsVoiceGroup(' New ', <String>['Horimiya']), 'New');
    expect(canonicalTtsVoiceGroup('  ', <String>['Horimiya']), '');
  });

  test('a group matches the work whose title contains it', () {
    expect(
      ttsVoiceGroupMatchesWork('Horimiya', <String?>[
        null,
        'Horimiya ホリミヤ 第01巻',
      ]),
      isTrue,
    );
    expect(
      ttsVoiceGroupMatchesWork('Horimiya', <String?>['Code Geass']),
      isFalse,
    );
    expect(ttsVoiceGroupMatchesWork('', <String?>['Horimiya']), isFalse);
    expect(ttsVoiceGroupMatchesWork('H', <String?>['Horimiya']), isFalse);
  });
}
