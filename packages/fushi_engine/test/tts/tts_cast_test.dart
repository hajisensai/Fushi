import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/cast/cast_voice_assignment.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:test/test.dart';

TtsCastLine _llm(String speaker, [String? tone]) =>
    TtsCastLine(speaker: speaker, source: TtsCastSource.llm, tone: tone);

void main() {
  group('合声', () {
    TtsCast cast(Map<String, String> voices, {CastVoiceAssignment? series}) {
      TtsCastLine by(String who) =>
          TtsCastLine(speaker: who, source: TtsCastSource.llm);
      return TtsCast(
        voices: voices,
        roster: <String, TtsCastCharacter>{
          for (final String n in <String>['A', 'B', 'C', 'A・B'])
            n: TtsCastCharacter(name: n),
        },
        lines: <String, TtsCastLine>{
          ttsLineKey(0, 0): by('A・B'),
          ttsLineKey(0, 5): by('A・B'),
          ttsLineKey(0, 9): by('B'),
        },
      )..series = series;
    }

    test('主角算到里面的每个人头上，不把合声当成一个人', () {
      final TtsCast c = cast(<String, String>{});
      expect(c.leadsOf(0), <String>['B']);
      c.setLeads(0, const <String>['A・B']);
      expect(c.leadsOf(0), <String>['A', 'B']);
    });

    test('没单独配声音时用里面第一个配了声音的人；配了用自己的', () {
      expect(cast(<String, String>{'B': 'vb'}).voiceOf('A・B'), 'vb');
      expect(cast(<String, String>{'B': 'vb', 'A・B': 'j'}).voiceOf('A・B'), 'j');
      final TtsCast s = cast(
        <String, String>{},
        series: CastVoiceAssignment(
          defaultVoice: 'd',
          byCharacter: <String, String>{'A': 'va'},
        ),
      );
      expect(s.voiceOf('A・B'), 'va');
      expect(s.voiceOf('C'), 'd');
    });

    test('是不是继承自系列，跟着实际用的那份声音走', () {
      // 用的是本书给成员 B 配的，系列的默认声音没用上。
      final TtsCast member = cast(<String, String>{
        'B': 'vb',
      }, series: CastVoiceAssignment(defaultVoice: 'd'));
      expect(member.voiceOf('A・B'), 'vb');
      expect(member.voiceInherited('A・B'), isFalse);

      // 用的是系列给成员 A 配的。
      final TtsCast seriesMember = cast(
        <String, String>{},
        series: CastVoiceAssignment(byCharacter: <String, String>{'A': 'va'}),
      );
      expect(seriesMember.voiceOf('A・B'), 'va');
      expect(seriesMember.voiceInherited('A・B'), isTrue);

      final TtsCast joint = cast(<String, String>{
        'A・B': 'j',
      }, series: CastVoiceAssignment(byCharacter: <String, String>{'A': 'va'}));
      expect(joint.voiceOf('A・B'), 'j');
      expect(joint.voiceInherited('A・B'), isFalse);

      final TtsCast seriesDefault = cast(
        <String, String>{},
        series: CastVoiceAssignment(defaultVoice: 'd'),
      );
      expect(seriesDefault.voiceOf('A・B'), 'd');
      expect(seriesDefault.voiceInherited('A・B'), isTrue);

      // 系列的「角色 × 类型」比本书的「角色」细，实际用的是系列的。
      final TtsCast seriesKind = cast(
        <String, String>{'A': 'va'},
        series: CastVoiceAssignment(
          byCharacterKind: <String, Map<CastLineKind, String>>{
            'A': <CastLineKind, String>{CastLineKind.spoken: 'vs'},
          },
        ),
      );
      expect(seriesKind.voiceOf('A'), 'vs');
      expect(seriesKind.voiceInherited('A'), isTrue);

      expect(cast(<String, String>{}).voiceInherited('A・B'), isFalse);
    });
  });

  group('TtsCast', () {
    test('setUserEmotion：换情绪去掉旧强度、别的照旧；同一个情绪不动；null 清掉', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          '1:0': const TtsCastLine(
            speaker: 'A',
            source: TtsCastSource.user,
            kind: CastLineKind.shout,
            beatMs: 200,
            emotion: CastEmotion.anger,
            intensity: 70,
            rateOffset: 0.1,
            pitchOffset: 1,
            volumeOffset: 2,
            seed: 7,
            tone: 't',
            voice: 'v',
            say: 's',
            nameRefs: <String, String>{'x': 'y'},
          ),
        },
      );
      final Map<String, Object?> before = cast.lines['1:0']!.toJson();
      cast.setUserEmotion(1, 0, CastEmotion.anger);
      expect(cast.lines['1:0']!.toJson(), before);
      cast.setUserEmotion(1, 0, CastEmotion.joy);
      expect(
        cast.lines['1:0']!.toJson(),
        <String, Object?>{...before, 'e': 'joy'}..remove('ei'),
      );
      cast.setUserEmotion(1, 0, null);
      expect(
        cast.lines['1:0']!.toJson(),
        <String, Object?>{...before}
          ..remove('e')
          ..remove('ei'),
      );
    });

    test('mergeLlm 替换本章旧 llm 行、保留用户手改行与别章行', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          '1:0': _llm('A'),
          '1:5': _llm('B'),
          '2:0': _llm('C'),
          '12:0': _llm('D'),
        },
      )..setUserSpeaker(1, 9, 'U');
      cast.mergeLlm(1, <String, TtsCastLine>{
        '1:0': _llm('X'),
        '1:9': _llm('Y'),
      });
      expect(cast.speakerOf(1, 0), 'X');
      expect(cast.lines.containsKey('1:5'), isFalse);
      expect(cast.speakerOf(1, 5), kTtsNarrator);
      expect(cast.speakerOf(1, 9), 'U');
      expect(cast.lines['1:9']!.source, TtsCastSource.user);
      expect(cast.speakerOf(2, 0), 'C');
      expect(cast.speakerOf(12, 0), 'D');
      expect(cast.annotatedSections, <int>{1});
    });

    test('renameSpeaker 合并角色并迁移声音（目标已有声音时保留目标的）', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          '0:0': _llm('スバル', '怒り'),
          '0:1': _llm('菜月昴'),
          '0:2': _llm('レム'),
        },
        voices: <String, String>{'菜月昴': 'v1', 'レム': 'v2'},
      );
      cast.renameSpeaker('菜月昴', 'スバル');
      expect(cast.speakerOf(0, 1), 'スバル');
      expect(cast.lines['0:0']!.tone, '怒り');
      expect(cast.voices, <String, String>{'スバル': 'v1', 'レム': 'v2'});

      cast.renameSpeaker('レム', 'スバル');
      expect(cast.voices, <String, String>{'スバル': 'v1'});
      expect(cast.presetFor(0, 2), 'v1');
    });

    test('speakers() 不含旁白，按台词数降序', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          '0:0': _llm('A'),
          '0:1': _llm('B'),
          '0:2': _llm('B'),
          '0:3': _llm(kTtsNarrator),
          '0:4': _llm(kTtsNarrator),
          '0:5': _llm(kTtsNarrator),
        },
      );
      expect(cast.speakers().map((s) => '${s.speaker}${s.count}'), <String>[
        'B2',
        'A1',
      ]);
    });

    test('presetFor：没配声音 / 旁白返回 null', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{'0:0': _llm('A'), '0:1': _llm('B')},
        voices: <String, String>{'A': 'va'},
      );
      expect(cast.presetFor(0, 0), 'va');
      expect(cast.presetFor(0, 1), isNull);
      expect(cast.presetFor(0, 99), isNull);
    });

    test('JSON 往返', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{'0:0': _llm('A', '笑い')},
        voices: <String, String>{'A': 'va', kTtsNarrator: 'vn'},
        annotatedSections: <int>{3, 0},
      )..setUserSpeaker(1, 4, 'B');
      final TtsCast back = TtsCast.fromJson(
        jsonDecode(jsonEncode(cast.toJson())),
      );
      expect(back.lines.length, 2);
      expect(back.lines['0:0']!.speaker, 'A');
      expect(back.lines['0:0']!.tone, '笑い');
      expect(back.lines['0:0']!.source, TtsCastSource.llm);
      expect(back.lines['1:4']!.source, TtsCastSource.user);
      expect(back.lines['1:4']!.tone, isNull);
      expect(back.voices, cast.voices);
      expect(back.annotatedSections, <int>{0, 3});
      expect(cast.toJson()['annotated'], <int>[0, 3]);
    });

    test('needsReview / reviewCount：不明、低把握、无提示推断的 llm 台词', () {
      TtsCastLine line(
        String speaker, {
        double? c,
        TtsCastEvidence? ev,
        TtsCastSource src = TtsCastSource.llm,
      }) => TtsCastLine(
        speaker: speaker,
        source: src,
        confidence: c,
        evidence: ev,
      );
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          '0:0': line('A', c: 0.9, ev: TtsCastEvidence.explicit),
          '0:1': line(kTtsUnknown, c: 0.9),
          '0:2': line('A', c: 0.5, ev: TtsCastEvidence.explicit),
          '0:3': line('A', c: 0.95, ev: TtsCastEvidence.implicit),
          '0:4': line('A'),
          '0:5': line(kTtsNarrator, c: 0),
          '0:6': line(kTtsUnknown, src: TtsCastSource.user),
        },
      );
      expect(
        <String, bool>{
          for (final MapEntry<String, TtsCastLine> e in cast.lines.entries)
            e.key: e.value.needsReview,
        },
        <String, bool>{
          '0:0': false,
          '0:1': true,
          '0:2': true,
          '0:3': true,
          '0:4': false,
          '0:5': false,
          '0:6': false,
        },
      );
      expect(cast.reviewCount, 3);
    });

    test('mergeRoster：同名并别名、只补空特征', () {
      final TtsCast cast = TtsCast()
        ..mergeRoster(const <TtsCastCharacter>[
          TtsCastCharacter(name: 'A', aliases: <String>['a1'], gender: 'male'),
        ])
        ..mergeRoster(const <TtsCastCharacter>[
          TtsCastCharacter(
            name: 'A',
            aliases: <String>['a1', 'a2'],
            gender: 'female',
            age: 'teen',
          ),
          TtsCastCharacter(name: 'B'),
        ]);
      expect(cast.roster.keys, <String>['A', 'B']);
      expect(cast.roster['A']!.aliases, <String>['a1', 'a2']);
      expect(cast.roster['A']!.gender, 'male');
      expect(cast.roster['A']!.age, 'teen');
    });

    test('renameSpeaker：保留把握 / 依据，角色表旧名成为别名；并入不明不进角色表', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          '0:0': const TtsCastLine(
            speaker: 'B',
            source: TtsCastSource.llm,
            confidence: 0.4,
            evidence: TtsCastEvidence.anaphoric,
          ),
        },
        roster: <String, TtsCastCharacter>{
          'A': const TtsCastCharacter(name: 'A'),
          'B': const TtsCastCharacter(
            name: 'B',
            aliases: <String>['b1'],
            gender: 'female',
          ),
          'C': const TtsCastCharacter(name: 'C'),
        },
      );
      cast.renameSpeaker('B', 'A');
      expect(cast.lines['0:0']!.speaker, 'A');
      expect(cast.lines['0:0']!.confidence, 0.4);
      expect(cast.lines['0:0']!.evidence, TtsCastEvidence.anaphoric);
      expect(cast.roster.keys, <String>['A', 'C']);
      expect(cast.roster['A']!.aliases, <String>['B', 'b1']);
      expect(cast.roster['A']!.gender, 'female');

      cast.renameSpeaker('C', kTtsUnknown);
      expect(cast.roster.keys, <String>['A']);
    });

    test('JSON 往返：角色表、把握、依据；把握越界夹到 0..1', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          '0:0': const TtsCastLine(
            speaker: kTtsUnknown,
            source: TtsCastSource.llm,
            confidence: 0.25,
            evidence: TtsCastEvidence.implicit,
          ),
        },
        roster: <String, TtsCastCharacter>{
          'A': const TtsCastCharacter(
            name: 'A',
            aliases: <String>['a1'],
            gender: 'female',
            age: 'elderly',
            description: '老婆',
          ),
        },
      );
      final TtsCast back = TtsCast.fromJson(
        jsonDecode(jsonEncode(cast.toJson())),
      );
      expect(back.lines['0:0']!.confidence, 0.25);
      expect(back.lines['0:0']!.evidence, TtsCastEvidence.implicit);
      final TtsCastCharacter a = back.roster['A']!;
      expect(a.aliases, <String>['a1']);
      expect(
        (a.name, a.gender, a.age, a.description),
        ('A', 'female', 'elderly', '老婆'),
      );
      expect(
        TtsCastLine.fromJson(<String, Object?>{'s': 'A', 'c': 3})!.confidence,
        1.0,
      );
    });

    test('fromJson 容忍坏形状', () {
      expect(TtsCast.fromJson('nope').isEmpty, isTrue);
      final TtsCast cast = TtsCast.fromJson(<String, Object?>{
        'lines': <String, Object?>{
          '0:0': 5,
          '0:1': <String, Object?>{'s': 'A'},
        },
        'voices': <String, Object?>{'A': 1, 'B': 'vb'},
        'annotated': <Object?>[1, 'x'],
      });
      expect(cast.lines.keys, <String>['0:1']);
      expect(cast.voices, <String, String>{'B': 'vb'});
      expect(cast.annotatedSections, <int>{1});
    });
  });

  group('TtsCastStore', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('tts_cast_test');
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    test('没存过返回空表；存了能读回，不同书互不干扰', () async {
      final TtsCastStore store = TtsCastStore(Directory('${root.path}/cast'));
      expect((await store.load('book-a')).isEmpty, isTrue);
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{'0:0': _llm('A')},
        voices: <String, String>{'A': 'va'},
      )..mergeLlm(0, <String, TtsCastLine>{'0:0': _llm('A')});
      await store.save('book-a', cast);
      final TtsCast back = await store.load('book-a');
      expect(back.speakerOf(0, 0), 'A');
      expect(back.voices, <String, String>{'A': 'va'});
      expect(back.annotatedSections, <int>{0});
      expect((await store.load('book-b')).isEmpty, isTrue);
      expect(
        Directory('${root.path}/cast').listSync().whereType<File>().where(
          (File f) => f.path.endsWith('.tmp'),
        ),
        isEmpty,
      );
    });

    test('坏文件改名 .corrupt 并返回空表', () async {
      final TtsCastStore store = TtsCastStore(root);
      await store.save('book', TtsCast(voices: <String, String>{'A': 'v'}));
      final File file = root.listSync().whereType<File>().single;
      await file.writeAsString('{not json');
      expect((await store.load('book')).isEmpty, isTrue);
      expect(File('${file.path}.corrupt').existsSync(), isTrue);
      expect(file.existsSync(), isFalse);
    });

    test('并发 update 串行读-改-写，双方增量都保留（跨实例，BUG-6321）', () async {
      final TtsCastStore a = TtsCastStore(root);
      final TtsCastStore b = TtsCastStore(root);
      final Completer<void> entered = Completer<void>();
      final Completer<void> release = Completer<void>();

      final Future<TtsCast> first = a.update('book-race', (TtsCast cast) async {
        entered.complete();
        await release.future;
        cast.setLineOverrides(0, 0, voice: 'v-backfill', say: '読み');
      });
      await entered.future;
      final Future<TtsCast> second = b.update('book-race', (TtsCast cast) {
        cast.setUserSpeaker(0, 10, 'アリス');
        cast.voices['アリス'] = 'v-alice';
      });
      release.complete();
      await Future.wait(<Future<TtsCast>>[first, second]);

      final TtsCast loaded = await a.load('book-race');
      expect(loaded.presetFor(0, 0), 'v-backfill');
      expect(loaded.sayFor(0, 0), '読み');
      expect(loaded.speakerOf(0, 10), 'アリス');
      expect(loaded.voices['アリス'], 'v-alice');
    });

    test('CastVoicingStore 并发 update 串行读-改-写，双方增量都保留（BUG-6321）', () async {
      final CastVoicingStore a = CastVoicingStore(root);
      final CastVoicingStore b = CastVoicingStore(root);
      await a.save(
        'book-race',
        CastVoicingLedger()
          ..recordFailure(lineId: '0:0', text: 'a', voice: 'v1', code: 'net'),
      );
      final Completer<void> entered = Completer<void>();
      final Completer<void> release = Completer<void>();

      final Future<CastVoicingLedger> first = a.update('book-race', (
        CastVoicingLedger ledger,
      ) async {
        entered.complete();
        await release.future;
        ledger.resolve('0:0');
      });
      await entered.future;
      final Future<CastVoicingLedger> second = b.update('book-race', (
        CastVoicingLedger ledger,
      ) {
        ledger.recordFailure(
          lineId: '1:5',
          text: 'b',
          voice: 'v2',
          code: 'rejected',
        );
      });
      release.complete();
      await Future.wait(<Future<CastVoicingLedger>>[first, second]);

      final CastVoicingLedger loaded = await a.load('book-race');
      expect(loaded.isPlaceholder('0:0'), isFalse);
      expect(loaded.isPlaceholder('1:5'), isTrue);
      expect(loaded.entries['1:5']!.lastAttempt!.code, 'rejected');
    });
  });

  test('没对上正文的字幕：往返、旧表照读、重新标注不动、改名跟着改、整份放回', () {
    final TtsCast cast = TtsCast()
      ..setCueSpeaker(ttsCueKey(0, 1000, ' 第一章\n'), kTtsNarrator)
      ..setCueSpeaker(ttsCueKey(1, 5, 'x'), 'A', emotion: CastEmotion.joy);
    expect(cast.isEmpty, isFalse);
    expect(cast.speakers(), isEmpty, reason: '台词数只数正文');
    final TtsCast back = TtsCast.fromJson(
      jsonDecode(jsonEncode(cast.toJson())),
    );
    expect(back.toJson(), cast.toJson());
    expect(back.cueLines['0:1000:第一章']!.speaker, kTtsNarrator);
    expect(back.cueLines['1:5:x']!.emotion, CastEmotion.joy);

    back.mergeLlm(0, const <String, TtsCastLine>{});
    back.renameSpeaker('A', 'B');
    expect(back.cueLines['1:5:x']!.speaker, 'B');
    expect(back.cueLines, hasLength(2));
    back.assignFrom(cast);
    expect(back.cueLines['1:5:x']!.speaker, 'A');
    back.setCueSpeaker('1:5:x', null);
    expect(back.cueLines.keys, <String>['0:1000:第一章']);

    expect(TtsCast.fromJson(<String, Object?>{'v': 1}).cueLines, isEmpty);
    expect(TtsCast().toJson(), isNot(contains('cues')));
  });
}
