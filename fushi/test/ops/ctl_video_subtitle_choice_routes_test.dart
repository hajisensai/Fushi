// 配字幕的固定选项：问用户 / 「以后都这样」才存 / 撤销；没搜过就拒绝识别；绕过命令；核对报告。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/ai/mcp/ai_mcp_tool_host.dart';
import 'package:fushi/src/ai/mcp/subtitle_choice_confirm.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_check_report.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_video_subtitle_choice_routes.dart';
import 'package:fushi/src/ops/op_context.dart';

Matcher _code(String code) =>
    throwsA(isA<CtlFailure>().having((CtlFailure f) => f.code, 'code', code));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late SubtitleSearchLedger ledger;
  late OpCatalog catalog;
  late List<SubtitleChoiceQuestion> asked;
  late SubtitleChoiceAnswer answer;
  late Directory tmp;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('fushi-sub-choice-');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    ledger = SubtitleSearchLedger();
    asked = <SubtitleChoiceQuestion>[];
    answer = (
      outcome: AiMcpConfirmOutcome.approved,
      choice: 'ass',
      always: false,
    );
    catalog = OpCatalog.build(<CtlRoute>[
      for (final FushiOp op in buildVideoSubtitleChoiceOpsFor(
        database: () => db,
        prefs: () => prefs,
        gates: OpGates.fake(
          moduleOn: (ModuleId _) => true,
          readonly: () => false,
        ),
        ledger: ledger,
        confirm: (SubtitleChoiceQuestion q, CtlCallOrigin _) async {
          asked.add(q);
          return answer;
        },
      ))
        op.route,
    ], const <OpDescription>[]);
  });
  tearDown(() async {
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<OpInvocation> invoke(
    OpSpec op, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) => OpInvoker(
    catalog,
  ).invoke(op.id, args, origin: CtlCallOrigin.mcp, captureUndo: true);

  Future<OpUndoStatus> undo(OpInvocation done) async =>
      (await catalog[done.op.id]!.undo!.revert(
        jsonDecode(jsonEncode(done.undo!.storagePayload))
            as Map<String, Object?>,
      )).status;

  const Map<String, Object?> format = <String, Object?>{'question': 'format'};
  Map<String, Object?> missing(List<String> uids) => <String, Object?>{
    'question': 'missing',
    'bookUids': uids,
  };

  test('不勾「以后都这样」：只回这次的答案，不存，下次还问', () async {
    expect(
      (await invoke(VideoSubtitleChoiceOps.ask, format)).result,
      <String, Object?>{'choice': 'ass', 'permanent': false},
    );
    expect(SubtitleUserChoices.read(prefs), const SubtitleUserChoices());
    await invoke(VideoSubtitleChoiceOps.ask, format);
    expect(asked, hasLength(2));
  });

  test('勾了才存，之后不再问；撤销放回原来', () async {
    answer = (
      outcome: AiMcpConfirmOutcome.approved,
      choice: 'ass',
      always: true,
    );
    final OpInvocation done = await invoke(VideoSubtitleChoiceOps.ask, format);
    expect(SubtitleUserChoices.read(prefs).format, SubtitleFormatChoice.ass);
    expect(
      (await invoke(VideoSubtitleChoiceOps.ask, format)).result,
      <String, Object?>{'choice': 'ass', 'permanent': true},
    );
    expect(asked, hasLength(1));
    expect(done.undo!.payload['after'], 'ass');
    expect(done.op.id, 'video.subtitle.choice.ask');
    expect(await undo(done), OpUndoStatus.done);
    expect(
      (await invoke(VideoSubtitleChoiceOps.read)).result,
      <String, Object?>{'format': null, 'missing': null},
    );
  });

  test('问过之后用户又在设置里改了：撤销不动它', () async {
    answer = (
      outcome: AiMcpConfirmOutcome.approved,
      choice: 'ass',
      always: true,
    );
    final OpInvocation done = await invoke(VideoSubtitleChoiceOps.ask, format);
    await prefs.set(kSubtitleFormatChoicePref, 'srt');
    expect(await undo(done), OpUndoStatus.superseded);
    expect(SubtitleUserChoices.read(prefs).format, SubtitleFormatChoice.srt);
  });

  test('没人回答：报错，什么都不记', () async {
    answer = (
      outcome: AiMcpConfirmOutcome.expired,
      choice: null,
      always: false,
    );
    ledger.recordSearch('v', 'ja', SubtitleSearchFinding.none);
    await expectLater(
      invoke(VideoSubtitleChoiceOps.ask, missing(<String>['v'])),
      _code(kSubtitleChoiceNotAnsweredCode),
    );
    expect(ledger.answer('v'), isNull);
  });

  test('没搜过的不给问也不给识别；搜过、用户选了识别才放行', () async {
    void gate() => requireSubtitleRecognizeAllowed(
      <String>['v'],
      language: 'ja',
      remembered: SubtitleUserChoices.read(prefs).missing,
      ledger: ledger,
    );
    expect(gate, _code(kSubtitleSearchRequiredCode));
    await expectLater(
      invoke(VideoSubtitleChoiceOps.ask, missing(<String>['v'])),
      _code(kSubtitleSearchRequiredCode),
    );
    ledger.recordSearch('v', 'ja', SubtitleSearchFinding.none);
    expect(gate, _code(kSubtitleChoiceRequiredCode));
    answer = (
      outcome: AiMcpConfirmOutcome.approved,
      choice: 'recognize',
      always: false,
    );
    await invoke(VideoSubtitleChoiceOps.ask, missing(<String>['v']));
    gate();
  });

  test('固定选了识别，遇到有候选 / 没搜成的仍然要问', () async {
    await prefs.set(kSubtitleMissingChoicePref, 'recognize');
    answer = (
      outcome: AiMcpConfirmOutcome.approved,
      choice: 'leave',
      always: false,
    );
    ledger
      ..recordSearch('none', 'ja', SubtitleSearchFinding.none)
      ..recordSearch('failed', 'ja', SubtitleSearchFinding.failed);
    await invoke(VideoSubtitleChoiceOps.ask, missing(<String>['none']));
    expect(asked, isEmpty);
    await invoke(
      VideoSubtitleChoiceOps.ask,
      missing(<String>['none', 'failed']),
    );
    expect(asked, hasLength(1));
  });

  test('绕过命令：点名的直接放行，别的不受影响', () async {
    final OpInvocation done = await invoke(
      VideoSubtitleChoiceOps.skipSearch,
      <String, Object?>{
        'bookUids': <String>['v'],
      },
    );
    expect(ledger.recognizeBlock('v', 'ja', remembered: null), isNull);
    expect(
      ledger.recognizeBlock('w', 'ja', remembered: null),
      SubtitleRecognizeBlock.notSearched,
    );
    expect(done.undo!.payload['added'], <String>['v']);
    expect(done.op.id, 'video.subtitle.choice.skip-search');
    expect(await undo(done), OpUndoStatus.done);
    expect(
      ledger.recognizeBlock('v', 'ja', remembered: null),
      SubtitleRecognizeBlock.notSearched,
    );
    // 已经收回过（或 Fushi 重启过）：没有可撤的。
    expect(await undo(done), OpUndoStatus.superseded);
  });

  group('核对报告', () {
    AudioCue cue(int startMs, int endMs) => AudioCue()
      ..startMs = startMs
      ..endMs = endMs;

    test('长空档含开头和结尾，短的不列', () {
      expect(
        subtitleGaps(<AudioCue>[
          cue(200000, 210000),
          cue(90000, 100000),
          cue(130000, 140000),
        ], 280000),
        <({int startMs, int endMs})>[
          (startMs: 0, endMs: 90000),
          (startMs: 140000, endMs: 200000),
          (startMs: 210000, endMs: 280000),
        ],
      );
    });

    test('合集：有字幕的给句数与空档，没有的列成 missing', () async {
      final int id = await db.createMediaCollection('show');
      for (final String name in <String>['ep1', 'ep2']) {
        final File video = File(p.join(tmp.path, '$name.mkv'))
          ..writeAsBytesSync(<int>[1]);
        await db.upsertVideoBook(
          VideoBooksCompanion.insert(
            bookUid: name,
            title: name,
            videoPath: rootRegistry.toStored(video.path),
          ),
        );
        await db.addToCollection(id, MediaKind.video, name);
      }
      File(p.join(tmp.path, 'ep1.ja.srt')).writeAsStringSync(
        '1\n00:00:01,000 --> 00:00:02,000\nあ\n\n'
        '2\n00:02:00,000 --> 00:02:01,000\nい\n',
      );
      final Map<Object?, Object?> report =
          (await invoke(VideoSubtitleChoiceOps.check, <String, Object?>{
                'collectionId': id,
              })).result!
              as Map<Object?, Object?>;
      expect(report['total'], 2);
      expect(report['withSubtitle'], 1);
      final List<Object?> videos = report['videos']! as List<Object?>;
      final Map<Object?, Object?> first =
          videos.first! as Map<Object?, Object?>;
      expect(first['lines'], 2);
      expect(first['format'], 'srt');
      expect(first['gaps'], <Map<String, Object?>>[
        <String, Object?>{'startMs': 2000, 'endMs': 120000},
      ]);
      expect((videos.last! as Map<Object?, Object?>)['status'], 'missing');

      // 上锁的成员当作不在合集里。
      addTearDown(MediaLockSession.instance.resetForTest);
      await db.setMediaLocked(TagHostKind.video, 'ep2', true);
      final Map<Object?, Object?> locked =
          (await invoke(VideoSubtitleChoiceOps.check, <String, Object?>{
                'collectionId': id,
              })).result!
              as Map<Object?, Object?>;
      expect(locked['total'], 1);
    });
  });
}
