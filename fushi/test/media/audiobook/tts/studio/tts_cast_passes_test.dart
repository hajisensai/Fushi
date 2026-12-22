import 'dart:convert';

import 'package:test/test.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_passes.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_prompt.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

TtsPlanSentence _s(int section, int matchStart, String text) => TtsPlanSentence(
  section: section,
  href: 'c$section.xhtml',
  text: text,
  spokenText: text,
  matchStart: matchStart,
  matchEnd: matchStart + text.length,
  studyStart: matchStart,
  studyEnd: matchStart + text.length,
);

/// 后记章：没有角色说出口的台词，但有独立一行的『書名』和「標牌」——切句后
/// 两行都以括弧开头，[ttsCastLooksLikeDialogue] 判为台词，块的 hasDialogue 为真。
final List<TtsPlanSentence> _afterword = <TtsPlanSentence>[
  _s(7, 0, 'あとがき'),
  _s(7, 10, '『ドレスな僕がやんごとなき方々の家庭教師様な件』'),
  _s(7, 40, '六巻です！'),
  _s(7, 50, '「立ち入り禁止」'),
  _s(7, 60, 'ありがとうございました。'),
];

/// 直接改 [cast] 的提交（没有盘、也没有并发写入）。
Future<TtsCast> Function(void Function(TtsCast)) _commitTo(TtsCast cast) =>
    (void Function(TtsCast) apply) async {
      apply(cast);
      return cast;
    };

/// 跑一次两遍标注：第一遍回 [rosterReply]、第二遍回 [linesReply]。
Future<({TtsCast cast, int saves, List<String> systems})> _run({
  required List<TtsPlanSentence> sentences,
  required String rosterReply,
  required String linesReply,
}) async {
  final TtsCast cast = TtsCast();
  final List<String> systems = <String>[];
  int saves = 0;
  final int section = sentences.first.section;
  await runTtsCastPasses(
    cast: cast,
    bySection: <int, List<TtsPlanSentence>>{section: sentences},
    todo: <int>[section],
    substitutions: const <CastTextSubstitution>[],
    ask: (String system, String user) async {
      systems.add(system);
      return (
        text: system.startsWith('You build the cast list')
            ? rosterReply
            : linesReply,
        truncated: false,
      );
    },
    commit: (void Function(TtsCast) apply) async {
      saves++;
      apply(cast);
      return cast;
    },
    onProgress: (int done, int total) {},
    isCancelled: () => false,
  );
  return (cast: cast, saves: saves, systems: systems);
}

void main() {
  group('设定占位', () {
    final SettingMap settings = SettingMap.parse(
      'id\tsource\treplacement\nA\t青葉\t代号\nB\t北山\t别名\n',
    );
    Future<void> annotate(TtsCast cast, String name) async {
      await runTtsCastPasses(
        cast: cast,
        bySection: <int, List<TtsPlanSentence>>{
          0: <TtsPlanSentence>[_s(0, 0, '青葉は駅に着いた。'), _s(0, 10, '「青葉です」')],
        },
        todo: <int>[0],
        settings: settings,
        substitutions: const <CastTextSubstitution>[
          CastTextSubstitution(source: '青葉', replacement: '旧名'),
          CastTextSubstitution(source: '駅', replacement: '港'),
        ],
        ask: (String system, String user) async {
          expect(user, contains('[[SETTING_A]]は港'));
          expect(user, isNot(contains('青葉')));
          expect(user, isNot(contains('旧名')));
          expect(user, isNot(contains('代号')));
          expect(system, contains(settings.instruction));
          return (
            text: system.startsWith('You build the cast list')
                ? '[{"op":"add","name":"$name","aliases":["$nameさん"],"desc":"$nameの説明"}]'
                : r'[{"i":2,"s":"\u005b\u005bSETTING_A]]"}]',
            truncated: false,
          );
        },
        commit: _commitTo(cast),
        onProgress: (int done, int total) {},
        isCancelled: () => false,
      );
    }

    test('两遍都过滤正文与角色上下文，按原名解析转义 JSON 并保留既有替换', () async {
      final TtsCast cast = TtsCast();
      await annotate(cast, '[[SETTING_A]]');
      expect(cast.roster.keys, <String>['青葉']);
      expect(cast.roster['青葉']!.description, '青葉の説明');
      expect(cast.roster['青葉']!.aliases, contains('青葉さん'));
      expect(cast.speakerOf(0, 10), '青葉');
    });
    test('本批未出现、未知或损坏的标记不能写入角色表', () async {
      for (final String token in <String>[
        '[[SETTING_B]]',
        '[[SETTING_Z]]',
        '[[SETTING_A]',
      ]) {
        final TtsCast cast = TtsCast();
        await expectLater(
          annotate(cast, token),
          throwsA(isA<TtsCastAnnotateFailure>()),
        );
        expect(cast.roster, isEmpty);
        expect(cast.annotatedSections, isEmpty);
      }
    });
  });

  group('两遍标注主循环', () {
    test('无台词章含句首『書名』/「標牌」：两遍都回 [] 不报 bad_output，章标完', () async {
      expect(chunkTtsCastSection(_afterword).single.hasDialogue, isTrue);

      final ({TtsCast cast, int saves, List<String> systems}) r = await _run(
        sentences: _afterword,
        rosterReply: '[]',
        linesReply: '[]',
      );

      expect(r.systems, <String>[
        ttsRosterSystemPrompt(TtsCastScript.japanese),
        ttsCastLinesSystemPrompt(TtsCastScript.japanese),
      ]);
      expect(r.saves, 2);
      expect(r.cast.annotatedSections, <int>{7});
      // 模型没回的括弧行按现有兜底记「不明、零把握」进复核，其余记旁白。
      expect(r.cast.lines[ttsLineKey(7, 10)]?.speaker, kTtsUnknown);
      expect(r.cast.lines[ttsLineKey(7, 10)]?.confidence, 0);
      expect(r.cast.lines[ttsLineKey(7, 50)]?.speaker, kTtsUnknown);
      for (final int start in <int>[0, 40, 60]) {
        expect(r.cast.lines[ttsLineKey(7, start)]?.speaker, kTtsNarrator);
      }
    });

    test('有效标注照常并入', () async {
      final ({TtsCast cast, int saves, List<String> systems}) r = await _run(
        sentences: <TtsPlanSentence>[
          _s(3, 0, 'スバルは振り返った。'),
          _s(3, 20, '「行くぞ」'),
        ],
        rosterReply: '[{"op":"add","name":"スバル"}]',
        linesReply: '[{"i":2,"s":"スバル"}]',
      );
      expect(r.cast.roster.keys, contains('スバル'));
      expect(r.cast.lines[ttsLineKey(3, 20)]?.speaker, 'スバル');
      expect(r.cast.lines[ttsLineKey(3, 0)]?.speaker, kTtsNarrator);
    });

    test('第二遍非空数组全废仍报 bad_output', () async {
      await expectLater(
        _run(
          sentences: _afterword,
          rosterReply: '[]',
          linesReply: '[{"line":1,"speaker":"スバル"}]',
        ),
        throwsA(
          isA<TtsCastAnnotateFailure>()
              .having(
                (TtsCastAnnotateFailure f) => f.code,
                'code',
                'bad_output',
              )
              .having(
                (TtsCastAnnotateFailure f) => f.detail,
                'detail',
                'lines, section 7: no usable entries',
              ),
        ),
      );
    });

    test('第一遍缺 JSON 数组报 bad_output', () async {
      await expectLater(
        _run(sentences: _afterword, rosterReply: '抱歉', linesReply: '[]'),
        throwsA(
          isA<TtsCastAnnotateFailure>().having(
            (TtsCastAnnotateFailure f) => f.detail,
            'detail',
            'roster, section 7: no JSON array',
          ),
        ),
      );
    });
  });

  group('BUG-5466', () {
    test('中文书两遍都用中文示例的提示词', () async {
      final ({TtsCast cast, int saves, List<String> systems}) r = await _run(
        sentences: <TtsPlanSentence>[
          _s(4, 0, '戰場原黑儀回過頭來。'),
          _s(4, 20, '「阿良良木同學。」'),
        ],
        rosterReply: '[{"op":"add","name":"戰場原黑儀"}',
        linesReply: '[{"i":2,"s":"戰場原黑儀"}',
      );
      expect(r.systems, <String>[
        ttsRosterSystemPrompt(TtsCastScript.chinese),
        ttsCastLinesSystemPrompt(TtsCastScript.chinese),
      ]);
      expect(r.cast.roster.keys, contains('戰場原黑儀'));
      expect(r.cast.lines[ttsLineKey(4, 20)]?.speaker, '戰場原黑儀');
    });

    test('bad_output 带上模型原始回复，进错误日志的文本里有它', () async {
      Object? error;
      try {
        await _run(
          sentences: <TtsPlanSentence>[_s(5, 0, '「行くぞ」')],
          rosterReply: 'I cannot help with that.',
          linesReply: '[]',
        );
      } on TtsCastAnnotateFailure catch (e) {
        error = e;
      }
      final TtsCastAnnotateFailure failure = error! as TtsCastAnnotateFailure;
      expect(failure.code, 'bad_output');
      expect(failure.detail, 'roster, section 5: no JSON array');
      expect(failure.reply, 'I cannot help with that.');
      expect(failure.toString(), contains('I cannot help with that.'));
    });
  });
  group('BUG-5469', () {
    /// 第 9 章 100 句：偶数句旁白、奇数句台词，正文各不相同；一块装得下。
    final List<TtsPlanSentence> book = <TtsPlanSentence>[
      for (int i = 0; i < 100; i++)
        _s(9, i * 20, i.isEven ? '地の文$i。' : '「台詞$i」'),
    ];
    final Map<String, int> indexOf = <String, int>{
      for (int i = 0; i < book.length; i++) book[i].text: i,
    };

    /// 用户提示词里 [header] 下、空行前的各行。
    List<String> section(String user, String header) {
      final List<String> lines = user.split('\n');
      final int at = lines.indexOf(header);
      if (at < 0) return const <String>[];
      return lines.skip(at + 1).takeWhile((String l) => l.isNotEmpty).toList();
    }

    /// 第二遍一块要标的句子（按全书下标）。
    List<int> labelled(String user) => <int>[
      for (final String l in section(user, '[lines to label]'))
        indexOf[l.substring(l.indexOf(': ') + 2)]!,
    ];

    /// 跑两遍：块超过 [maxRoster] / [maxLines] 句就回截断（正文 [cut]），否则第一遍
    /// 登记一个角色、第二遍把所有台词行归给「A」。
    Future<({TtsCast cast, List<List<int>> leaves, List<String> users})> run({
      int maxRoster = 1000,
      int maxLines = 1000,
      String cut = '',
    }) async {
      final TtsCast cast = TtsCast();
      final List<List<int>> leaves = <List<int>>[];
      final List<String> users = <String>[];
      await runTtsCastPasses(
        cast: cast,
        bySection: <int, List<TtsPlanSentence>>{9: book},
        todo: const <int>[9],
        substitutions: const <CastTextSubstitution>[],
        ask: (String system, String user) async {
          if (system.startsWith('You build the cast list')) {
            final int n = section(user, '[passage]').length;
            if (n > maxRoster) return (text: cut, truncated: true);
            return (text: '[{"op":"add","name":"A"}]', truncated: false);
          }
          final List<int> lines = labelled(user);
          if (lines.length > maxLines) return (text: cut, truncated: true);
          leaves.add(lines);
          users.add(user);
          return (
            text: jsonEncode(<Object?>[
              for (int k = 0; k < lines.length; k++)
                if (lines[k].isOdd) <String, Object?>{'i': k + 1, 's': 'A'},
            ]),
            truncated: false,
          );
        },
        commit: _commitTo(cast),
        onProgress: (int done, int total) {},
        isCancelled: () => false,
      );
      return (cast: cast, leaves: leaves, users: users);
    }

    void expectAllLabelled(TtsCast cast) {
      expect(cast.annotatedSections, <int>{9});
      for (int i = 0; i < book.length; i++) {
        expect(
          cast.lines[ttsLineKey(9, i * 20)]?.speaker,
          i.isOdd ? 'A' : kTtsNarrator,
          reason: 'sentence $i',
        );
      }
    }

    test('第二遍 100 句一块回空正文截断：缩块重问到装得下，按序标全，滚动上下文接得上', () async {
      final ({TtsCast cast, List<List<int>> leaves, List<String> users}) r =
          await run(maxLines: 30);
      expectAllLabelled(r.cast);
      // 100 → 50 → 25 之后一路 25 句一块：按原顺序首尾相接，覆盖整章。
      expect(r.leaves.length, greaterThan(1));
      expect(r.leaves.every((List<int> l) => l.length <= 30), isTrue);
      expect(r.leaves.expand((List<int> l) => l).toList(), <int>[
        for (int i = 0; i < 100; i++) i,
      ]);
      for (int k = 1; k < r.leaves.length; k++) {
        final int first = r.leaves[k].first;
        // 后一块看得到前一块刚归属的台词，和紧挨着的前文。
        final int lastSpoken = first.isOdd ? first - 2 : first - 1;
        expect(
          section(r.users[k], '[already attributed, just before]'),
          contains('A: ${book[lastSpoken].text}'),
        );
        expect(
          section(r.users[k], '[context before]'),
          contains('context: ${book[first - 1].text}'),
        );
      }
    });

    test('缩过的块大小沿用到后面的块：不再每块先整块撞一次上限', () async {
      int truncations = 0;
      final List<int> sizes = <int>[];
      final TtsCast cast = TtsCast();
      await runTtsCastPasses(
        cast: cast,
        bySection: <int, List<TtsPlanSentence>>{9: book},
        todo: const <int>[9],
        substitutions: const <CastTextSubstitution>[],
        ask: (String system, String user) async {
          if (system.startsWith('You build the cast list')) {
            return (text: '[{"op":"add","name":"A"}]', truncated: false);
          }
          final List<int> lines = labelled(user);
          sizes.add(lines.length);
          if (lines.length > 30) {
            truncations++;
            return (text: '', truncated: true);
          }
          return (
            text: jsonEncode(<Object?>[
              for (int k = 0; k < lines.length; k++)
                if (lines[k].isOdd) <String, Object?>{'i': k + 1, 's': 'A'},
            ]),
            truncated: false,
          );
        },
        commit: _commitTo(cast),
        onProgress: (int done, int total) {},
        isCancelled: () => false,
      );
      expectAllLabelled(cast);
      // 只有开头的 100 句、50 句两次撞了上限，之后都是 25 句一块。
      expect(truncations, 2);
      expect(sizes, <int>[100, 50, 25, 25, 25, 25]);
    });

    test('截断的前半截：答到的行收下，从下一行接着问，没答到的不记成旁白 / 不明', () async {
      final List<List<int>> asked = <List<int>>[];
      final List<String> users = <String>[];
      final TtsCast cast = TtsCast();
      await runTtsCastPasses(
        cast: cast,
        bySection: <int, List<TtsPlanSentence>>{9: book},
        todo: const <int>[9],
        substitutions: const <CastTextSubstitution>[],
        ask: (String system, String user) async {
          if (system.startsWith('You build the cast list')) {
            return (text: '[{"op":"add","name":"A"}]', truncated: false);
          }
          final List<int> lines = labelled(user);
          asked.add(lines);
          users.add(user);
          final List<Map<String, Object?>> entries = <Map<String, Object?>>[
            for (int k = 0; k < lines.length; k++)
              if (lines[k].isOdd) <String, Object?>{'i': k + 1, 's': 'A'},
          ];
          if (asked.length > 1) {
            return (text: jsonEncode(entries), truncated: false);
          }
          // 第一次：写到第 40 行（块内编号）的那一条就撞了上限，下一条只有半截。
          final List<Map<String, Object?>> head = entries
              .where((Map<String, Object?> e) => (e['i']! as int) <= 40)
              .toList();
          final String whole = jsonEncode(head);
          return (
            text: '${whole.substring(0, whole.length - 1)},{"i":42,"s":',
            truncated: true,
          );
        },
        commit: _commitTo(cast),
        onProgress: (int done, int total) {},
        isCancelled: () => false,
      );
      expectAllLabelled(cast);
      // 第一块 100 句答到第 40 行；第二问从第 41 句（下标 40）起，不重问前 40 句。
      expect(asked.first, <int>[for (int i = 0; i < 100; i++) i]);
      expect(asked[1].first, 40);
      expect(asked.expand((List<int> l) => l).skip(100).toList(), <int>[
        for (int i = 40; i < 100; i++) i,
      ]);
      expect(
        section(users[1], '[already attributed, just before]'),
        contains('A: ${book[39].text}'),
      );
      expect(
        section(users[1], '[context before]'),
        contains('context: ${book[39].text}'),
      );
    });

    test('数组停在半个元素上（没被截断）：同样从答到的下一行接着问', () async {
      final List<List<int>> asked = <List<int>>[];
      final TtsCast cast = TtsCast();
      await runTtsCastPasses(
        cast: cast,
        bySection: <int, List<TtsPlanSentence>>{9: book},
        todo: const <int>[9],
        substitutions: const <CastTextSubstitution>[],
        ask: (String system, String user) async {
          if (system.startsWith('You build the cast list')) {
            return (text: '[{"op":"add","name":"A"}]', truncated: false);
          }
          final List<int> lines = labelled(user);
          asked.add(lines);
          if (asked.length == 1) {
            return (
              text:
                  '[{"i":2,"s":"A"},{"i":4,"s":"A"},{"i":6,s:"A"},{"i":8,"s":"A"}]',
              truncated: false,
            );
          }
          return (
            text: jsonEncode(<Object?>[
              for (int k = 0; k < lines.length; k++)
                if (lines[k].isOdd) <String, Object?>{'i': k + 1, 's': 'A'},
            ]),
            truncated: false,
          );
        },
        commit: _commitTo(cast),
        onProgress: (int done, int total) {},
        isCancelled: () => false,
      );
      expectAllLabelled(cast);
      expect(asked[1].first, 4);
      // 没被截断：块大小不缩，剩下的 96 句一块问完。
      expect(asked[1], hasLength(96));
    });

    test('只是少了 ]、又没被截断：按答完算，不多问一次（BUG-5466）', () async {
      final List<List<int>> asked = <List<int>>[];
      final TtsCast cast = TtsCast();
      await runTtsCastPasses(
        cast: cast,
        bySection: <int, List<TtsPlanSentence>>{9: book},
        todo: const <int>[9],
        substitutions: const <CastTextSubstitution>[],
        ask: (String system, String user) async {
          if (system.startsWith('You build the cast list')) {
            return (text: '[{"op":"add","name":"A"}', truncated: false);
          }
          final List<int> lines = labelled(user);
          asked.add(lines);
          final String whole = jsonEncode(<Object?>[
            for (int k = 0; k < lines.length; k++)
              if (lines[k].isOdd) <String, Object?>{'i': k + 1, 's': 'A'},
          ]);
          return (text: whole.substring(0, whole.length - 1), truncated: false);
        },
        commit: _commitTo(cast),
        onProgress: (int done, int total) {},
        isCancelled: () => false,
      );
      expectAllLabelled(cast);
      expect(asked, hasLength(1));
      expect(cast.roster.keys, contains('A'));
    });

    test('第一遍截断也缩块：收下已完整的操作，重问时看得到刚登记的角色', () async {
      final List<String> rosterUsers = <String>[];
      final TtsCast cast = TtsCast();
      await runTtsCastPasses(
        cast: cast,
        bySection: <int, List<TtsPlanSentence>>{9: book},
        todo: const <int>[9],
        substitutions: const <CastTextSubstitution>[],
        ask: (String system, String user) async {
          if (!system.startsWith('You build the cast list')) {
            return (text: '[]', truncated: false);
          }
          rosterUsers.add(user);
          if (section(user, '[passage]').length > 60) {
            // 写完一条操作、第二条写到一半撞了上限。
            return (
              text: '[{"op":"add","name":"R0"},{"op":"add","name":"R',
              truncated: true,
            );
          }
          return (
            text: '[{"op":"add","name":"R${rosterUsers.length}"}]',
            truncated: false,
          );
        },
        commit: _commitTo(cast),
        onProgress: (int done, int total) {},
        isCancelled: () => false,
      );
      // 100 句撞上限 → 50 句、50 句。
      expect(rosterUsers, hasLength(3));
      expect(cast.roster.keys, containsAll(<String>['R0', 'R2', 'R3']));
      expect(section(rosterUsers[1], '[passage]').length, 50);
      expect(section(rosterUsers[2], '[passage]').length, 50);
      expect(
        section(rosterUsers[1], '[current cast list]').join('\n'),
        contains('R0'),
      );
      expect(
        section(rosterUsers[2], '[current cast list]').join('\n'),
        contains('R2'),
      );
      expect(cast.annotatedSections, <int>{9});
    });

    test('缩到下限仍截断：报 output_limit，不并入半成品', () async {
      Object? error;
      final TtsCast cast = TtsCast();
      try {
        await runTtsCastPasses(
          cast: cast,
          bySection: <int, List<TtsPlanSentence>>{9: book},
          todo: const <int>[9],
          substitutions: const <CastTextSubstitution>[],
          ask: (String system, String user) async =>
              system.startsWith('You build the cast list')
              ? (text: '[]', truncated: false)
              : (text: '', truncated: true),
          commit: _commitTo(cast),
          onProgress: (int done, int total) {},
          isCancelled: () => false,
        );
      } on TtsCastAnnotateFailure catch (e) {
        error = e;
      }
      final TtsCastAnnotateFailure failure = error! as TtsCastAnnotateFailure;
      expect(failure.code, kTtsCastFailureOutputLimit);
      final RegExpMatch m = RegExp(
        r'^lines, section 9: (\d+) sentences$',
      ).firstMatch(failure.detail!)!;
      expect(
        int.parse(m.group(1)!),
        lessThanOrEqualTo(kTtsCastSplitMinSentences),
      );
      expect(failure.reply, isNull);
      expect(cast.annotatedSections, isEmpty);
    });

    test('第一遍缩到下限仍截断：报 output_limit（roster），带上截断的前半截', () async {
      await expectLater(
        run(maxRoster: 0, cut: '[{"op":'),
        throwsA(
          isA<TtsCastAnnotateFailure>()
              .having(
                (TtsCastAnnotateFailure f) => f.code,
                'code',
                kTtsCastFailureOutputLimit,
              )
              .having(
                (TtsCastAnnotateFailure f) => f.detail,
                'detail',
                startsWith('roster, section 9: '),
              )
              .having(
                (TtsCastAnnotateFailure f) => f.reply,
                'reply',
                '[{"op":',
              ),
        ),
      );
    });
  });

  group('回复数组的收尾方式', () {
    final TtsCastSpeakerIndex speakers = TtsCastSpeakerIndex(
      const <TtsCastCharacter>[TtsCastCharacter(name: 'A')],
    );

    test('闭合 / 只少 ] / 停在半个元素上', () {
      expect(
        parseTtsCastReply('[{"i":1,"s":"A"}]', 9, speakers: speakers)!.end,
        TtsCastReplyEnd.closed,
      );
      expect(
        parseTtsCastReply('[{"i":1,"s":"A"},\n', 9, speakers: speakers)!.end,
        TtsCastReplyEnd.unterminated,
      );
      expect(
        parseTtsCastReply(
          '[{"i":1,"s":"A"},{"i":2,"s":',
          9,
          speakers: speakers,
        )!.end,
        TtsCastReplyEnd.cut,
      );
      // 闭合了但中间有坏元素：坏元素之后的没读到，不算写完。
      expect(
        parseTtsRosterReply(
          '[{"op":"add","name":"A"},{"op":"add",name:"B"}]',
        )!.end,
        TtsCastReplyEnd.cut,
      );
      expect(
        parseTtsRosterReply('[{"op":"add","name":"A"}')!.end,
        TtsCastReplyEnd.unterminated,
      );
    });

    test('covered：编号一路递增的那一段的最后一个编号，回头之后的不算', () {
      TtsCastParseResult parse(String reply) =>
          parseTtsCastReply(reply, 9, speakers: speakers)!;
      expect(parse('[{"i":2,"s":"A"},{"i":5,"s":"A"}]').covered, 5);
      expect(
        parse('[{"i":5,"s":"A"},{"i":3,"s":"A"},{"i":9,"s":"A"}]').covered,
        5,
      );
      // 越界 / 没有编号的元素不参与。
      expect(parse('[{"i":2,"s":"A"},{"i":40,"s":"A"},{"s":"A"}]').covered, 2);
    });

    test('思考途中被截断（<think> 没闭合）：思考里复述的示例数组不当回复', () {
      expect(
        parseTtsRosterReply(
          '<think>The example is [{"op":"add","name":"エミリア"}] so I',
        ),
        isNull,
      );
      expect(
        parseTtsRosterReply(
          '<think>hm [{"op":"add","name":"X"}]</think>[{"op":"add","name":"A"}]',
        )!.ops.single.name,
        'A',
      );
    });
  });

  group('ttsCastChunkAt / TtsCastWindow', () {
    final List<TtsPlanSentence> all = <TtsPlanSentence>[
      for (int i = 0; i < 20; i++)
        _s(1, i * 10, i.isOdd ? '「${i + 10}」' : '文${i + 10}。'),
    ];
    final List<bool> flags = ttsCastDialogueFlags(all);

    test('从任意一句起切块：上下文取自前后文，台词标记跟着走', () {
      final TtsCastChunk chunk = ttsCastChunkAt(
        all,
        flags,
        6,
        window: const TtsCastWindow(maxSentences: 5, maxChars: 1000),
      );
      expect(chunk.sentences, all.sublist(6, 11));
      expect(chunk.before, all.sublist(6 - kTtsCastContextSentences, 6));
      expect(chunk.after, all.sublist(11, 11 + kTtsCastContextSentences));
      expect(chunk.dialogue, flags.sublist(6, 11));
      // 与固定大小切块同一口径。
      expect(
        chunkTtsCastSection(
          all,
          maxSentences: 6,
        ).map((TtsCastChunk c) => c.sentences.length),
        <int>[6, 6, 6, 2],
      );
    });

    test('按比例收窄：句数取前几句，字数上限按同一比例缩，至少一句', () {
      final TtsCastChunk chunk = ttsCastChunkAt(
        all,
        flags,
        0,
        window: TtsCastWindow.lines,
      );
      final TtsCastWindow half = TtsCastWindow.lines.narrowedTo(chunk, 10);
      expect(half.maxSentences, 10);
      expect(half.maxChars, kTtsCastChunkMaxChars ~/ 2);
      // 缩过的窗口往后切，还是同样句数一块。
      expect(
        ttsCastChunkAt(all, flags, 10, window: half).sentences,
        all.sublist(10, 20),
      );
      expect(
        TtsCastWindow(
          maxSentences: 1 << 30,
          maxChars: 100,
        ).narrowedTo(chunk, 7).maxChars,
        35,
      );
      expect(
        ttsCastChunkAt(all, flags, 0, window: half).sentences,
        all.sublist(0, 10),
      );
      expect(TtsCastWindow.lines.narrowedTo(chunk, 0).maxSentences, 1);
      // 只会缩，不会放大。
      expect(half.narrowedTo(chunk, 15).maxSentences, 10);
    });
  });

  // 多视角的书：各章叙述者不同、都自称「我」。自称跟着「章 → 叙述者」走，不进
  // 别名——否则后几章的叙述者会被并进第一个人，整本书的「我」都归到他名下。
  group('多视角的第一人称书', () {
    final List<TtsPlanSentence> ch1 = <TtsPlanSentence>[
      _s(1, 0, '我叫阿良良木，那天我在樓梯上接住了她。'),
      _s(1, 30, '「妳沒事吧？」'),
      _s(1, 40, '「別管我。」戰場原說。'),
      _s(1, 60, '我愣住了。'),
    ];
    final List<TtsPlanSentence> ch2 = <TtsPlanSentence>[
      _s(2, 0, '我是戰場原，我討厭被人看穿。'),
      _s(2, 30, '「你跟來做什麼？」'),
      _s(2, 40, '「我擔心妳。」阿良良木說。'),
      _s(2, 60, '我別過臉去。'),
    ];
    final List<TtsPlanSentence> ch3 = <TtsPlanSentence>[
      _s(3, 0, '羽川翼看著兩人走遠。'),
      _s(3, 30, '「真是的。」'),
    ];

    Future<({TtsCast cast, List<String> rosterUsers, List<String> linesUsers})>
    run({TtsCast? seed, String ch2Roster = ''}) async {
      final TtsCast cast = seed ?? TtsCast();
      final List<String> rosterUsers = <String>[];
      final List<String> linesUsers = <String>[];
      await runTtsCastPasses(
        cast: cast,
        bySection: <int, List<TtsPlanSentence>>{1: ch1, 2: ch2, 3: ch3},
        todo: const <int>[1, 2, 3],
        substitutions: const <CastTextSubstitution>[],
        ask: (String system, String user) async {
          if (system.startsWith('You build the cast list')) {
            rosterUsers.add(user);
            if (user.contains('我叫阿良良木')) {
              return (
                text:
                    '[{"op":"add","name":"阿良良木","aliases":["我"],"pov":true,"self":["我"]},'
                    '{"op":"add","name":"戰場原"}]',
                truncated: false,
              );
            }
            if (user.contains('我是戰場原')) {
              return (
                text: ch2Roster.isNotEmpty
                    ? ch2Roster
                    : '[{"op":"update","name":"戰場原","pov":true,"self":["我"]}]',
                truncated: false,
              );
            }
            return (text: '[{"op":"add","name":"羽川翼"}]', truncated: false);
          }
          linesUsers.add(user);
          // 模型两章都把叙述者的台词答成自称「我」，对方答名字。
          if (user.contains('「妳沒事吧？」')) {
            return (
              text: '[{"i":2,"s":"我"},{"i":3,"s":"戰場原"}]',
              truncated: false,
            );
          }
          if (user.contains('「你跟來做什麼？」')) {
            return (
              text: '[{"i":2,"s":"我"},{"i":3,"s":"阿良良木"}]',
              truncated: false,
            );
          }
          return (text: '[{"i":2,"s":"我"}]', truncated: false);
        },
        commit: _commitTo(cast),
        onProgress: (int done, int total) {},
        isCancelled: () => false,
      );
      return (cast: cast, rosterUsers: rosterUsers, linesUsers: linesUsers);
    }

    test('各章的「我」归各章的叙述者，自称不进别名、不并人', () async {
      final ({TtsCast cast, List<String> rosterUsers, List<String> linesUsers})
      r = await run();
      final TtsCast cast = r.cast;
      expect(cast.roster.keys, <String>['阿良良木', '戰場原', '羽川翼']);
      for (final TtsCastCharacter c in cast.roster.values) {
        expect(c.aliases, isEmpty, reason: c.name);
      }
      expect(cast.narratorsOf(1).single.name, '阿良良木');
      expect(cast.narratorsOf(2).single.name, '戰場原');
      expect(cast.narratorsOf(3), isEmpty);

      // 第一遍的角色表里看不到「我」这个别名，模型没有东西可以去「update」。
      expect(r.rosterUsers[1], isNot(contains('aliases: 我')));

      // 第二遍每章只列这一章的叙述者。
      expect(
        r.linesUsers[0],
        contains(
          '[first-person narrator of this chapter]\n'
          '- 阿良良木 (the narration calls them: 我)\n',
        ),
      );
      expect(
        r.linesUsers[1],
        contains(
          '[first-person narrator of this chapter]\n'
          '- 戰場原 (the narration calls them: 我)\n',
        ),
      );
      expect(r.linesUsers[2], isNot(contains('first-person narrator')));

      // 第一章的「我」是阿良良木，第二章的「我」是戰場原。
      expect(cast.speakerOf(1, 30), '阿良良木');
      expect(cast.speakerOf(1, 40), '戰場原');
      expect(cast.speakerOf(2, 30), '戰場原');
      expect(cast.speakerOf(2, 40), '阿良良木');
      // 第三章不是第一人称：自称没有人可指，记不明进复核，不归给第一个人。
      expect(cast.speakerOf(3, 30), kTtsUnknown);
      expect(cast.lines[ttsLineKey(3, 30)]!.needsReview, isTrue);
    });

    test('模型把后一章的叙述者答成自称 / 想并进前一个人：不收，前一章不受影响', () async {
      final ({TtsCast cast, List<String> rosterUsers, List<String> linesUsers})
      r = await run(
        ch2Roster:
            '[{"op":"update","name":"我","pov":true,"self":["我"]},'
            '{"op":"merge","name":"我","into":"阿良良木"}]',
      );
      expect(r.cast.roster.keys, <String>['阿良良木', '戰場原', '羽川翼']);
      expect(r.cast.roster['阿良良木']!.aliases, isEmpty);
      expect(r.cast.narratorsOf(1).single.name, '阿良良木');
      expect(r.cast.narratorsOf(2), isEmpty);
      expect(r.cast.speakerOf(1, 30), '阿良良木');
      // 第二章认不出叙述者：「我」的台词进复核，不落到阿良良木名下。
      expect(r.cast.speakerOf(2, 30), kTtsUnknown);
      expect(r.cast.speakerOf(2, 40), '阿良良木');
    });

    test('重新标注：这一章的叙述者由第一遍重新登记，不留上一次的', () async {
      final TtsCast seed = TtsCast(
        roster: <String, TtsCastCharacter>{
          '羽川翼': const TtsCastCharacter(name: '羽川翼'),
        },
      )..addNarrator(1, '羽川翼', words: <String>['我']);
      final ({TtsCast cast, List<String> rosterUsers, List<String> linesUsers})
      r = await run(seed: seed);
      expect(r.cast.narratorsOf(1).single.name, '阿良良木');
      expect(r.cast.speakerOf(1, 30), '阿良良木');
    });

    test('存盘往返后叙述者还在', () async {
      final ({TtsCast cast, List<String> rosterUsers, List<String> linesUsers})
      r = await run();
      final TtsCast back = TtsCast.fromJson(
        jsonDecode(jsonEncode(r.cast.toJson())),
      );
      expect(back.narratorsOf(1).single.name, '阿良良木');
      expect(back.narratorsOf(2).single.name, '戰場原');
    });
  });
}
