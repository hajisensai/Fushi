import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle_cue_editor.dart';
import 'package:fushi/src/media/video/subtitle_text_override.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

/// 手改单条字幕的写入口：写到句子自己的字幕源名下、只动给出的那几样、还原与编辑排同一条
/// 队列。
AudioCue _cue(int start, String text) => AudioCue()
  ..bookKey = ''
  ..chapterHref = ''
  ..sentenceIndex = 0
  ..textFragmentId = ''
  ..text = text
  ..startMs = start
  ..endMs = start + 1000
  ..audioFileIndex = 0;

const SubtitleOverrideKeys _old = (videoKey: 'v', sourceKey: 'file:old.srt');
const SubtitleOverrideKeys _new = (videoKey: 'v', sourceKey: 'file:new.srt');

void main() {
  late FushiDatabase db;
  late VideoPlayerController controller;
  late SubtitleOverrideKeys current;
  late SubtitleCueEditor editor;
  late List<SubtitleOverrideKeys> written;
  late List<Object> failures;
  final Object session = Object();

  Future<SubtitleCueOverrides> load(SubtitleOverrideKeys keys) async =>
      SubtitleCueOverrides.fromRows(
        await db.getVideoSubtitleTextOverrides(
          videoKey: keys.videoKey,
          sourceKey: keys.sourceKey,
        ),
      );

  /// 页面写字幕源指针：绑给播放器里现在这份。
  void point(SubtitleOverrideKeys keys, {Object? as}) {
    current = keys;
    controller.cueLayer.bind(keys, session: as ?? session);
  }

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    controller = VideoPlayerController();
    written = <SubtitleOverrideKeys>[];
    failures = <Object>[];
    editor = SubtitleCueEditor(
      database: db,
      currentKeys: () => current,
      onWritten: (SubtitleOverrideKeys keys) async {
        written.add(keys);
        if (keys == current) controller.setCueOverrides(await load(keys));
      },
      onFailed: (Object error, StackTrace _) => failures.add(error),
      nowMs: () => 1,
    );
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  test('字幕换掉之后才提交：写回旧字幕源名下，新源不多出一行', () async {
    controller.setCues(<AudioCue>[_cue(1000, '同一句'), _cue(3000, 'b')]);
    point(_old);
    final AudioCue typing = controller.cues.first;
    // 生成完成换源：新字幕里恰好有起点和原文都相同的句子；指针在 cue 之后才写。
    controller.setCues(<AudioCue>[_cue(1000, '同一句')]);
    controller.cueLayer.bind(_old, session: session);
    point(_new);
    expect(await editor.edit(typing, text: '改过'), isTrue);
    expect(
      (await load(_old)).overrideFor(1000, '同一句'),
      const SubtitleCueOverride(text: '改过'),
    );
    expect((await load(_new)).isEmpty, isTrue);
    expect(controller.cues.single.text, '同一句');

    // 新字幕自己的句子写到新源。
    await editor.edit(controller.cues.single, text: '新改');
    expect((await load(_new)).overrideFor(1000, '同一句')?.text, '新改');
    expect((await load(_old)).overrideFor(1000, '同一句')?.text, '改过');
    expect(controller.cues.single.text, '新改');
  });

  test('换集：新一集的指针先写、旧字幕还没换下去，旧字幕不改挂到新一集', () async {
    controller.setCues(<AudioCue>[_cue(1000, 'a')]);
    point(_old);
    const SubtitleOverrideKeys next = (
      videoKey: 'v#1',
      sourceKey: 'file:new.srt',
    );
    point(next, as: Object());
    await editor.edit(controller.cues.single, endMs: 2500);
    expect((await load(_old)).overrideFor(1000, 'a')?.endMs, 2500);
    expect((await load(next)).isEmpty, isTrue);
  });

  test('同一份字幕补进来的句子跟着这一份走', () async {
    controller.setCues(<AudioCue>[_cue(1000, 'a')]);
    point(_old);
    controller.updateCuesInSameSource(<AudioCue>[
      _cue(1000, 'a'),
      _cue(3000, 'b'),
    ]);
    final AudioCue added = controller.cues.last;
    controller.setCues(<AudioCue>[_cue(3000, 'b')]);
    point(_new);
    await editor.edit(added, text: 'B');
    expect((await load(_old)).overrideFor(3000, 'b')?.text, 'B');
  });

  test('连着改不同的样：后一次不用旧值盖掉前一次；换源后排着的也不丢', () async {
    controller.setCues(<AudioCue>[_cue(1000, 'a')]);
    point(_old);
    final AudioCue cue = controller.cues.single;
    final List<Future<bool>> all = <Future<bool>>[
      editor.edit(cue, startMs: 800),
      editor.edit(cue, endMs: 2600),
      editor.edit(cue, text: 'A'),
    ];
    controller.setCues(<AudioCue>[_cue(1000, 'a')]);
    point(_new);
    expect(await Future.wait(all), <bool>[true, true, true]);
    expect(
      (await load(_old)).overrideFor(1000, 'a'),
      const SubtitleCueOverride(text: 'A', startMs: 800, endMs: 2600),
    );
    expect((await load(_new)).isEmpty, isTrue);
  });

  test('还原与编辑排同一条队列：排在前面的打点不会在还原之后又写回来', () async {
    controller.setCues(<AudioCue>[_cue(1000, 'a')]);
    point(_old);
    final AudioCue cue = controller.cues.single;
    final Future<bool> first = editor.edit(cue, startMs: 800);
    final Future<bool> second = editor.edit(cue, endMs: 2600);
    final Future<bool> restored = editor.restore(cue);
    await Future.wait(<Future<bool>>[first, second, restored]);
    expect((await load(_old)).isEmpty, isTrue);
    expect(controller.cues.single.uneditedCue, isNull);
    expect(controller.cues.single.startMs, 1000);
  });

  test('只还原一样：另外两样留着', () async {
    controller.setCues(<AudioCue>[_cue(1000, 'a')]);
    point(_old);
    await editor.edit(controller.cues.single, text: 'A', startMs: 800);
    await editor.edit(controller.cues.single, endMs: 2600);
    await editor.restore(
      controller.cues.single,
      fields: const <SubtitleCueField>{SubtitleCueField.text},
    );
    expect(
      (await load(_old)).overrideFor(1000, 'a'),
      const SubtitleCueOverride(startMs: 800, endMs: 2600),
    );
  });

  test('一次写失败报出来，后面排着的照写', () async {
    controller.setCues(<AudioCue>[_cue(1000, 'a')]);
    point(_old);
    await db.customStatement(
      'CREATE TRIGGER boom BEFORE INSERT ON video_subtitle_text_overrides '
      "WHEN NEW.edited_text = 'boom' BEGIN SELECT RAISE(ABORT, 'boom'); END",
    );
    final AudioCue cue = controller.cues.single;
    final Future<bool> bad = editor.edit(cue, text: 'boom');
    final Future<bool> good = editor.edit(cue, text: 'A');
    expect(await bad, isFalse);
    expect(await good, isTrue);
    expect(failures, hasLength(1));
    expect(written, <SubtitleOverrideKeys>[_old]);
    expect((await load(_old)).overrideFor(1000, 'a')?.text, 'A');
  });
}
