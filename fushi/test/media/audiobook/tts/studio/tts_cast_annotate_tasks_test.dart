import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotate_tasks.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotator.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_changes.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi_engine/tts/cast/cast_voice_assignment.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

/// 标注任务表（`tts_cast_annotate_tasks.dart`）与选角表改动记录
/// （`tts_cast_changes.dart`）。

const TtsBookPlan _plan = TtsBookPlan(<TtsPlanSentence>[]);

TtsCastAnnotateRequest _request(String bookKey) =>
    TtsCastAnnotateRequest(bookKey: bookKey, plan: _plan);

TtsCastLine _line(String speaker) =>
    TtsCastLine(speaker: speaker, source: TtsCastSource.llm);

Matcher _blocked(String code) => throwsA(
  isA<TtsCastEditBlocked>().having(
    (TtsCastEditBlocked e) => e.code,
    'code',
    code,
  ),
);

void main() {
  group('任务表', () {
    test('一本书同时只有一个；别的书不受影响；结束后可再起', () async {
      final Completer<void> gate = Completer<void>();
      final TtsCastAnnotateTasks tasks = TtsCastAnnotateTasks(
        runner: (TtsCastAnnotateTask _) => gate.future,
        blocker: (String _) => null,
      );
      final TtsCastAnnotateTask a = tasks.start(_request('a'));
      expect(() => tasks.start(_request('a')), _blocked(kTtsCastEditingCode));
      tasks.start(_request('b'));
      gate.complete();
      await a.finished;
      expect(a.status, TtsCastAnnotateStatus.completed);
      expect(tasks.runningFor('a'), isNull);
      expect(tasks.taskFor('a'), same(a));
      expect(tasks.start(_request('a')), isNot(same(a)));
    });

    test('被占着就不起，也不顶掉上一次的记录', () async {
      String? blocker;
      final TtsCastAnnotateTasks tasks = TtsCastAnnotateTasks(
        runner: (TtsCastAnnotateTask _) async {},
        blocker: (String _) => blocker,
      );
      final TtsCastAnnotateTask first = tasks.start(_request('a'));
      await first.finished;
      blocker = kTtsCastRenderQueuedCode;
      expect(
        () => tasks.start(_request('a')),
        _blocked(kTtsCastRenderQueuedCode),
      );
      expect(tasks.taskFor('a'), same(first));
    });

    test('取消只对在跑的有效一次；失败留下原因；意外异常归为 internal', () async {
      final TtsCastAnnotateTasks tasks = TtsCastAnnotateTasks(
        runner: (TtsCastAnnotateTask task) async {
          switch (task.bookKey) {
            case 'cancel':
              await task.cancelled;
              throw const TtsCastAnnotateFailure('cancelled');
            case 'fail':
              throw const TtsCastAnnotateFailure('network');
            default:
              throw StateError('boom');
          }
        },
        blocker: (String _) => null,
      );
      final TtsCastAnnotateTask c = tasks.start(_request('cancel'));
      expect(tasks.cancel('cancel'), isTrue);
      expect(tasks.cancel('cancel'), isFalse);
      await c.finished;
      expect(c.status, TtsCastAnnotateStatus.cancelled);
      expect(tasks.cancel('cancel'), isFalse);

      final TtsCastAnnotateTask f = tasks.start(_request('fail'));
      await f.finished;
      expect(f.status, TtsCastAnnotateStatus.failed);
      expect(f.failure!.code, 'network');

      final TtsCastAnnotateTask x = tasks.start(_request('x'));
      await x.finished;
      expect(x.failure!.code, 'internal');
    });
  });

  group('占用互斥', () {
    test('AI 在改时第二处进不来，放开后可以', () async {
      final Completer<void> gate = Completer<void>();
      final Future<void> first = runTtsCastAiEdit('x1', () => gate.future);
      expect(ttsCastEditBlocker('x1'), kTtsCastEditingCode);
      expect(ttsCastEditBlocker('x2'), isNull);
      await expectLater(
        () => runTtsCastAiEdit('x1', () async {}),
        _blocked(kTtsCastEditingCode),
      );
      gate.complete();
      await first;
      expect(ttsCastEditBlocker('x1'), isNull);
    });
  });

  group('改动记录', () {
    test('各字段都能记下并原样退回，过一遍 JSON 也一样', () {
      final TtsCast cast = TtsCast();
      cast.roster['A'] = const TtsCastCharacter(name: 'A');
      cast.lines['1:0'] = _line('A');
      cast.voices['A'] = 'v1';
      cast.annotatedSections = <int>{...cast.annotatedSections, 1};
      final Map<String, Object?> before = cast.toJson();
      final List<TtsCastChange> changes = recordTtsCastChanges(cast, (
        TtsCast c,
      ) {
        c.roster['B'] = const TtsCastCharacter(name: 'B', gender: 'male');
        c.lines['1:0'] = _line('B');
        c.lines['2:0'] = _line('A');
        c.voices.remove('A');
        c.annotatedSections = <int>{...c.annotatedSections, 2};
      });
      expect(changes.map((TtsCastChange c) => c.field).toSet(), <String>{
        'roster',
        'lines',
        'voices',
        'annotated',
      });
      final List<TtsCastChange> restored = <TtsCastChange>[
        for (final TtsCastChange c in changes)
          TtsCastChange.fromJson(c.toJson())!,
      ];
      expect(revertTtsCastChanges(cast, restored), isTrue);
      expect(cast.toJson(), before);
    });

    test('一处冲突整次不动；别处之后的改动留着', () {
      final TtsCast cast = TtsCast();
      final List<TtsCastChange> changes = recordTtsCastChanges(cast, (
        TtsCast c,
      ) {
        c.lines['1:0'] = _line('A');
        c.lines['1:5'] = _line('A');
      });
      cast.lines['3:0'] = _line('C');
      cast.lines['1:5'] = _line('Z');
      expect(revertTtsCastChanges(cast, changes), isFalse);
      expect(cast.lines['1:0']!.speaker, 'A');
      cast.lines['1:5'] = _line('A');
      expect(revertTtsCastChanges(cast, changes), isTrue);
      expect(cast.lines.keys, <String>['3:0']);
    });

    test('分批改动合成一批：改前取最早、改后取最后，改回去的不留', () {
      final TtsCast cast = TtsCast();
      List<TtsCastChange> step(void Function(TtsCast) edit) =>
          recordTtsCastChanges(cast, edit);
      final List<TtsCastChange> merged = mergeTtsCastChanges(
        step((TtsCast c) {
          c.lines['1:0'] = _line('A');
          c.lines['2:0'] = _line('A');
        }),
        step((TtsCast c) {
          c.lines['1:0'] = _line('B');
          c.lines.remove('2:0');
        }),
      );
      expect(merged, hasLength(1));
      expect(merged.single.before, isNull);
      expect(revertTtsCastChanges(cast, merged), isTrue);
      expect(cast.lines, isEmpty);
    });

    test('系列声音：只退自己改的那一条，旁白与重试声音不受影响', () {
      final CastVoiceAssignment voices = CastVoiceAssignment(
        narrationVoice: 'n',
        retryVoices: <String>['r'],
      );
      final List<TtsCastChange> changes = recordTtsSeriesVoiceChanges(
        voices,
        (CastVoiceAssignment v) => v.byCharacter['A/B'] = 'v1',
      );
      voices.byCharacter['C'] = 'v2';
      expect(revertTtsSeriesVoiceChanges(voices, changes), isTrue);
      expect(voices.byCharacter, <String, String>{'C': 'v2'});
      expect(voices.narrationVoice, 'n');
      expect(voices.retryVoices, <String>['r']);
      expect(revertTtsSeriesVoiceChanges(voices, changes), isFalse);
    });
  });
}
