import 'dart:convert';

import 'package:fushi_engine/tts/cast/cast_first_person.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:test/test.dart';

TtsCast _cast() => TtsCast(
  roster: <String, TtsCastCharacter>{
    '阿良良木': const TtsCastCharacter(name: '阿良良木'),
    '戰場原': const TtsCastCharacter(name: '戰場原'),
    '羽川': const TtsCastCharacter(name: '羽川'),
  },
);

void main() {
  group('第一人称自称', () {
    test('常见自称认得出，大小写与首尾空白不敏感；名字不是自称', () {
      for (final String w in <String>[
        '我',
        '僕',
        ' 俺 ',
        'I',
        'i',
        'わたし',
        '本小姐',
      ]) {
        expect(isCastFirstPersonWord(w), isTrue, reason: w);
      }
      for (final String w in <String>['阿良良木', 'スバル', 'Sam', '']) {
        expect(isCastFirstPersonWord(w), isFalse, reason: w);
      }
    });

    test('叙述者的自称：常见自称 + 这一章报上来的', () {
      const TtsCastPov pov = TtsCastPov(name: 'A', words: <String>['本宫']);
      expect(pov.says('本宫'), isTrue);
      expect(pov.says('我'), isTrue);
      expect(pov.says('A'), isFalse);
    });
  });

  group('TtsCast 的「章 → 叙述者」', () {
    test('各章各记各的叙述者；同一位再登记只补自称；表外的名字不登记', () {
      final TtsCast cast = _cast();
      expect(cast.addNarrator(1, '阿良良木', words: <String>['我']), isTrue);
      expect(cast.addNarrator(1, '阿良良木', words: <String>['我', '本人']), isTrue);
      expect(cast.addNarrator(2, '戰場原', words: <String>['我']), isTrue);
      expect(cast.addNarrator(2, '路人'), isFalse);
      expect(cast.narratorsOf(1).single.name, '阿良良木');
      expect(cast.narratorsOf(1).single.words, <String>['我', '本人']);
      expect(cast.narratorsOf(2).single.name, '戰場原');
      expect(cast.narratorsOf(3), isEmpty);
      // 自称不进别名：角色表原样。
      expect(cast.roster['阿良良木']!.aliases, isEmpty);
      expect(cast.roster['戰場原']!.aliases, isEmpty);

      cast.clearNarrators(1);
      expect(cast.narratorsOf(1), isEmpty);
      expect(cast.narratorsOf(2), hasLength(1));
    });

    test('章内换视角：按出现顺序记多位', () {
      final TtsCast cast = _cast()
        ..addNarrator(4, '羽川')
        ..addNarrator(4, '阿良良木');
      expect(cast.narratorsOf(4).map((TtsCastPov p) => p.name), <String>[
        '羽川',
        '阿良良木',
      ]);
    });

    test('JSON 往返；没有叙述者时不写 pov；旧文件（没有 pov）照读', () {
      final TtsCast cast = _cast()
        ..addNarrator(1, '阿良良木', words: <String>['我'])
        ..addNarrator(12, '戰場原');
      final Object? wire = jsonDecode(jsonEncode(cast.toJson()));
      expect((wire! as Map<String, Object?>)['pov'], <String, Object?>{
        '1': <Object?>[
          <String, Object?>{
            'n': '阿良良木',
            'w': <Object?>['我'],
          },
        ],
        '12': <Object?>[
          <String, Object?>{'n': '戰場原'},
        ],
      });
      final TtsCast back = TtsCast.fromJson(wire);
      expect(back.narratorsOf(1).single.name, '阿良良木');
      expect(back.narratorsOf(1).single.words, <String>['我']);
      expect(back.narratorsOf(12).single.name, '戰場原');

      expect(_cast().toJson().containsKey('pov'), isFalse);
      expect(TtsCast.fromJson(_cast().toJson()).pov, isEmpty);
      // 坏条目丢掉，不影响别的章。
      final TtsCast lenient = TtsCast.fromJson(<String, Object?>{
        'pov': <String, Object?>{
          'x': <Object?>[
            <String, Object?>{'n': 'A'},
          ],
          '3': <Object?>[
            <String, Object?>{'n': ''},
            7,
          ],
          '5': <Object?>[
            <String, Object?>{'n': 'B'},
          ],
        },
      });
      expect(lenient.pov.keys, <int>[5]);
    });

    test('每章主角：用户指定 > 开过口的叙述者 > 台词最多；落盘往返、改名跟着走', () {
      TtsCastLine by(String speaker) =>
          TtsCastLine(speaker: speaker, source: TtsCastSource.llm);
      final TtsCast cast = _cast()
        ..lines.addAll(<String, TtsCastLine>{
          ttsLineKey(1, 0): by('戰場原'),
          ttsLineKey(1, 1): by('戰場原'),
          ttsLineKey(1, 2): by('阿良良木'),
          ttsLineKey(1, 3): by(kTtsNarrator),
          ttsLineKey(11, 0): by('羽川'),
          ttsLineKey(12, 0): by(kTtsUnknown),
        });
      expect(cast.leadsOf(1), <String>['戰場原']);
      expect(cast.leadsOf(11), <String>['羽川'], reason: '第 1 章与第 11 章不串');
      expect(cast.leadsOf(12), isEmpty);

      cast.addNarrator(1, '羽川');
      expect(cast.leadsOf(1), <String>['戰場原'], reason: '本章没开口的叙述者不算');
      cast.addNarrator(1, '阿良良木');
      expect(cast.leadsOf(1), <String>['阿良良木']);

      cast.setLeads(1, <String>['羽川', '戰場原']);
      cast.mergeLlm(1, <String, TtsCastLine>{ttsLineKey(1, 0): by('阿良良木')});
      cast.clearNarrators(1);
      expect(cast.leadsOf(1), <String>['羽川', '戰場原'], reason: '重新标注不动它');

      final TtsCast back = TtsCast.fromJson(jsonDecode(jsonEncode(cast)));
      expect(back.leadsOf(1), <String>['羽川', '戰場原']);
      expect(
        TtsCast.fromJson(<String, Object?>{
          'leads': <String, Object?>{
            'x': <String>['a'],
            '2': 3,
            '3': <int>[1],
          },
        }).leads,
        isEmpty,
      );

      back.renameSpeaker('羽川', '戰場原');
      expect(back.leads[1], <String>['戰場原']);
      back.renameSpeaker('戰場原', kTtsUnknown);
      expect(back.leads, isEmpty);
      expect(back.leadsOf(1), <String>['阿良良木'], reason: '没有指定就回到自动');
    });

    test('改名 / 合并角色：叙述者指针跟着走；并进不明就去掉', () {
      final TtsCast cast = _cast()
        ..addNarrator(1, '阿良良木', words: <String>['我'])
        ..addNarrator(2, '戰場原', words: <String>['我'])
        ..addNarrator(3, '羽川', words: <String>['我'])
        ..addNarrator(3, '阿良良木', words: <String>['僕']);
      cast.renameSpeaker('阿良良木', '曆');
      expect(cast.narratorsOf(1).single.name, '曆');
      expect(cast.narratorsOf(2).single.name, '戰場原');

      // 合并进同章已有的叙述者：并成一条，自称合起来。
      cast.renameSpeaker('羽川', '曆');
      expect(cast.narratorsOf(3).single.name, '曆');
      expect(cast.narratorsOf(3).single.words, <String>['我', '僕']);

      cast.renameSpeaker('戰場原', kTtsUnknown);
      expect(cast.narratorsOf(2), isEmpty);
      expect(cast.pov.containsKey(2), isFalse);
    });
  });
}
