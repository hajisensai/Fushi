import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/media/video/subtitle/subtitle_transcript_service.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_video_subtitle_routes.dart';
import 'package:fushi/src/ops/ctl_video_subtitle_transcript_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';
import 'package:fushi_asr_core/asr_core.dart'
    show AsrAudioProfile, AsrCue, serializeAsrCueTokens, serializeAsrCuesToSrt;
import 'package:fushi_audio/fushi_audio_core.dart' show AudioCue;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/asr/asr_transcript_proofreader.dart';
import 'package:fushi_engine/foundation/file_set_commit.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence_loader.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/media/video/subtitle/image_subtitle_transcript.dart';
import 'package:fushi_engine/media/video/subtitle/srt_writer.dart'
    show SrtBlock;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:path/path.dart' as p;

import '../helpers/fake_ai_text_completer.dart';
import '../helpers/fake_video_subtitle.dart';

/// 字幕稿 / 语音转录稿读写（外部 AI 做字幕校对的路径）：稿子都由真管线生成到临时目录，
/// 只把识别器换成替身。
void main() {
  late FushiDatabase db;
  late Directory tmp;
  late MemoryGlossaryStore glossary;
  late AppVideoSubtitleService videos;
  late List<FushiOp> ops;
  late bool readonly;
  late Set<ModuleId> modulesOff;

  FushiOp get() => ops.first;
  FushiOp set() => ops.last;
  File srt() => File(p.join(tmp.path, 'ep01.ja.srt'));
  File ass() => File(p.join(tmp.path, 'ep01.ja.ass'));

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    tmp = Directory.systemTemp.createTempSync('ctl_vtranscript_');
    glossary = MemoryGlossaryStore();
    readonly = false;
    modulesOff = <ModuleId>{};
    videos = AppVideoSubtitleService(
      database: db,
      settings: FakeVideoSubtitleSettings(),
      glossaryStore: glossary,
      jobRegistry: VideoRemoteJobRegistry(),
      jobsRoot: () async => Directory(p.join(tmp.path, 'asr', 'video_subs')),
      probeDurationMs: (String _) async => 60000 * 24,
      mossPort: const ReadyModels(),
      asrModelPort: const ReadyModels(),
      recognizerResolver:
          ({
            required VideoSubtitleSegmenterMode mode,
            MossBackendPreference mossBackend = MossBackendPreference.auto,
            VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
            AsrAudioProfile audioProfile = AsrAudioProfile.mixedAudio,
          }) async =>
              VideoSubtitleRecognizerChoice(recognizer: FakeVideoRecognizer()),
      frameSource: (String videoPath, int atMs) async => null,
      evidenceSource: (AppVideoSubtitleTarget _) => const _FakeEvidence(),
    );
    ops = buildVideoSubtitleTranscriptOpsFor(
      service: () => SubtitleTranscriptService(
        videos: videos,
        asrJobsRoot: () async => Directory(p.join(tmp.path, 'asr')),
        audiobookJobAudio: (String id) async =>
            id == 'job1' ? <String>['/a/1.mp3', '/a/2.mp3'] : null,
        imageSubtitlesDirectory: () async =>
            Directory(p.join(tmp.path, 'subtitles')),
      ),
      gates: OpGates.fake(
        moduleOn: (ModuleId m) => !modulesOff.contains(m),
        readonly: () => readonly,
      ),
    );
    final File video = File(p.join(tmp.path, 'ep01.mkv'))
      ..writeAsBytesSync(List<int>.filled(40, 1));
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value<String>('a'),
        title: const Value<String>('K-ON 01'),
        videoPath: Value<StoredPath?>(rootRegistry.toStored(video.path)),
      ),
    );
  });
  tearDown(() async {
    FileSetCommit.debugBeforeReplace = null;
    SettingMap.debugOverride = SettingMap.empty;
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  Matcher failure(int status, [Object? message]) => throwsA(
    isA<CtlFailure>()
        .having((CtlFailure f) => f.status, 'status', status)
        .having((CtlFailure f) => f.message, 'message', message ?? anything),
  );

  Future<Map<String, Object?>> read([Map<String, String>? query]) async =>
      (await get().route.invoke(
            CtlCall(
              method: 'GET',
              path: VideoSubtitleTranscriptOps.root,
              query: query ?? const <String, String>{'bookUid': 'a'},
            ),
          ))!
          as Map<String, Object?>;

  Future<Map<String, Object?>> write(Map<String, Object?> body) async =>
      (await set().route.invoke(
            CtlCall(
              method: 'POST',
              path: VideoSubtitleTranscriptOps.root,
              body: body,
            ),
          ))!
          as Map<String, Object?>;

  Future<OpUndoRecord> writeForUndo(Map<String, Object?> args) async =>
      (await OpInvoker(
        OpCatalog(<FushiOp>[set()]),
      ).invoke('video.subtitle.transcript.set', args, captureUndo: true)).undo!;

  Future<OpUndoStatus> undo(OpUndoRecord record) async =>
      (await set().undo!.revert(
        // 凭据要能落库再读回来。
        (jsonDecode(jsonEncode(record.storagePayload)) as Map<String, dynamic>)
            .cast<String, Object?>(),
      )).status;

  List<Map<String, Object?>> lines(Map<String, Object?> data) =>
      (data['lines']! as List<Object?>).cast<Map<String, Object?>>();
  List<String> texts(Map<String, Object?> data) => <String>[
    for (final Map<String, Object?> l in lines(data)) l['text']! as String,
  ];

  /// 读到的那几行改成 [texts]（行号 → 新文字）交回去，指纹照读到的带上。
  List<Object?> edits(Map<String, Object?> page, Map<int, String> texts) =>
      <Object?>[
        for (final MapEntry<int, String> e in texts.entries)
          <String, Object?>{
            'id': e.key,
            'text': e.value,
            'rev': lines(
              page,
            ).firstWhere((Map<String, Object?> l) => l['id'] == e.key)['rev'],
          },
      ];
  List<Object?> rejectedReasons(Map<String, Object?> data) => <Object?>[
    for (final Object? r in data['rejected']! as List<Object?>)
      <Object?>[(r! as Map)['id'], (r as Map)['reason']],
  ];

  Future<void> generate() async {
    final AppVideoSubtitleJob job = videos.start(
      await videos.resolveBook('a'),
      const AppVideoSubtitleOptions(proofread: false),
    );
    await job.done;
    expect(job.status, AppVideoSubtitleJobStatus.succeeded);
    expect(srt().existsSync(), isTrue);
  }

  /// [run] 换到第 [step] 份文件之前断电。
  Future<void> cutPower(int step, Future<Object?> Function() run) async {
    int seen = 0;
    FileSetCommit.debugBeforeReplace = (String _) {
      if (seen++ == step) throw StateError('power cut');
    };
    await expectLater(run(), throwsA(anything));
    expect(seen, step + 1, reason: '真的断在这一步');
    FileSetCommit.debugBeforeReplace = null;
  }

  void writeReferenceAss() =>
      File(p.join(tmp.path, 'ep01.en.ass')).writeAsStringSync('''
[Script Info]
ScriptType: v4.00+
PlayResX: 1920
PlayResY: 1080

[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Default,Arial,60,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,0,0,0,0,100,100,0,0,1,3,0,2,10,10,40,1

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,Yui is here
Dialogue: 0,0:00:04.00,0:00:06.00,Default,,0,0,0,,Hello there
Dialogue: 0,0:00:07.00,0:00:09.00,Default,,0,0,0,,Thank you
Dialogue: 0,0:00:10.00,0:00:12.00,Default,,0,0,0,,See you later
${List<String>.generate(30, (int i) => 'Dialogue: 0,0:10:${'$i'.padLeft(2, '0')}.00,0:10:${'$i'.padLeft(2, '0')}.90,Default,,0,0,0,,Filler $i').join('\n')}
''');

  test('目标恰好给一个；没有条目 / 没生成过 / 没有任务都是 404', () async {
    await expectLater(read(const <String, String>{}), failure(400));
    await expectLater(
      read(const <String, String>{'bookUid': 'a', 'transcriptId': 'x'}),
      failure(400),
    );
    await expectLater(
      read(const <String, String>{'bookUid': 'zzz'}),
      failure(404),
    );
    await expectLater(read(), failure(404, contains('subtitle-gen --no-ai')));
    await expectLater(
      read(const <String, String>{'audiobookJobId': 'nope'}),
      failure(404),
    );
    await expectLater(
      read(const <String, String>{'audiobookJobId': 'job1'}),
      failure(404, contains('还没有完成')),
    );
    await expectLater(
      read(const <String, String>{'transcriptId': '../video_subs'}),
      failure(404),
    );
  });

  test('读：带 id 的行、参考行、专名表、可疑写法、分页', () async {
    await generate();
    final AppVideoSubtitleTarget target = await videos.resolveBook('a');
    glossary.rows[target.work.effectiveGlossaryKey] = const SubtitleGlossary(
      entries: <SubtitleGlossaryEntry>[
        SubtitleGlossaryEntry(
          ja: '唯',
          reading: 'ゆい',
          kind: '人名',
          misrecognitions: <String>['結衣'],
        ),
      ],
    );
    final Map<String, Object?> page = await read(const <String, String>{
      'bookUid': 'a',
      'limit': '3',
    });
    expect(page['kind'], 'videoSubtitle');
    expect(page['writable'], isTrue);
    expect(page['total'], 4);
    expect(page['nextOffset'], 3);
    expect(((page['glossary']! as List<Object?>).single! as Map)['ja'], '唯');
    final Map<String, Object?> first = lines(page).first;
    expect(first, containsPair('id', 0));
    expect(first, containsPair('startMs', 1000));
    expect(first, containsPair('endMs', 3000));
    expect(first, containsPair('text', '結衣が来た'));
    expect(first['suspects'], <String>['結衣→唯?']);
    final Map<Object?, Object?> reference =
        (first['references']! as List<Object?>).single! as Map;
    expect(reference['text'], 'Yui is here');
    expect(reference['sameLanguage'], isFalse);

    final Map<String, Object?> rest = await read(const <String, String>{
      'bookUid': 'a',
      'offset': '3',
      'limit': '3',
    });
    expect(texts(rest), <String>['またね']);
    expect(rest.containsKey('nextOffset'), isFalse);
    expect(rest.containsKey('glossary'), isFalse);
    await expectLater(
      read(const <String, String>{'bookUid': 'a', 'limit': '401'}),
      failure(400),
    );
  });

  test('写：只改字，行数与时间不变；没提交的行不动；SRT 与 ASS 一起更新；库里缓存的 cue 清掉', () async {
    writeReferenceAss();
    await generate();
    expect(ass().existsSync(), isTrue);
    await VideoBookRepository(db).saveSubtitleSelection(
      bookUid: 'a',
      subtitleSource: storedSubtitleSourceOf(ass().path),
      cues: <AudioCue>[
        AudioCue()
          ..bookKey = 'a'
          ..chapterHref = ''
          ..sentenceIndex = 0
          ..textFragmentId = ''
          ..text = '旧'
          ..startMs = 0
          ..endMs = 1000
          ..audioFileIndex = 0,
      ],
    );
    final String before = srt().readAsStringSync();
    final Map<String, Object?> page = await read();
    final Map<String, Object?> result = await write(<String, Object?>{
      'bookUid': 'a',
      'revision': page['revision'],
      'lines': edits(page, const <int, String>{0: '唯が来た!', 2: 'ありがとう'}),
    });
    expect(result['changed'], 1);
    expect(result['unchanged'], 1);
    expect(result['rejected'], isEmpty);
    expect(result['written'], <String>[srt().path, ass().path]);
    expect(
      srt().readAsStringSync(),
      before.replaceFirst('結衣が来た', '唯が来た！'),
      reason: '标点与内置校对一样统一成全角；其余逐字不变',
    );
    expect(ass().readAsStringSync(), contains('唯が来た！'));
    expect(ass().readAsStringSync(), isNot(contains('結衣')));
    expect(await VideoBookRepository(db).loadCues('a'), isEmpty);
    expect(
      localSubtitleFileOf(
        (await db.getVideoBookByBookUid('a'))!.subtitleSource,
      ),
      ass().path,
      reason: '用户选着的字幕不变',
    );

    final Map<String, Object?> again = await read();
    expect(again['revision'], page['revision'], reason: '改字不让行号过期');
    expect(lines(again).first['original'], '結衣が来た');

    // 照同一份稿重新导出（--no-ai 再跑）不丢外部 AI 的改动。
    await generate();
    expect(texts(await read()).first, '唯が来た！');
  });

  test('没采用的行逐条给原因，其余照写；dryRun 只判定', () async {
    await generate();
    final Map<String, Object?> page = await read();
    final String before = srt().readAsStringSync();
    final Map<String, Object?> body = <String, Object?>{
      'bookUid': 'a',
      'revision': page['revision'],
      'lines': <Object?>[
        ...edits(page, const <int, String>{1: 'こんばんは', 2: '  '}),
        ...edits(page, const <int, String>{1: 'おはよう'}),
        <String, Object?>{'id': 9, 'text': 'x', 'rev': 'x'},
      ],
    };
    readonly = true;
    final Map<String, Object?> dry = await write(<String, Object?>{
      ...body,
      'dryRun': true,
    });
    expect(dry['dryRun'], isTrue);
    expect(dry['changed'], 1);
    expect(
      rejectedReasons(dry),
      unorderedEquals(<Object?>[
        <Object?>[1, 'duplicate_id'],
        <Object?>[2, 'empty_text'],
        <Object?>[9, 'unknown_id'],
      ]),
    );
    expect(srt().readAsStringSync(), before);
    await expectLater(write(body), throwsA(isA<CtlFailure>()));
    readonly = false;
    final Map<String, Object?> done = await write(body);
    expect(done['rejected'], dry['rejected']);
    expect(texts(await read()), <String>['結衣が来た', 'こんばんは', 'ありがとう', 'またね']);
  });

  test('参数不对 400；行号过期 409；用户改过的字幕 409、一个字节不动', () async {
    await generate();
    final Map<String, Object?> before = await read();
    final Object? revision = before['revision'];
    Map<String, Object?> body(Object? revision, Object? lines) =>
        <String, Object?>{'bookUid': 'a', 'revision': revision, 'lines': lines};
    final List<Object?> edit = edits(before, const <int, String>{0: '唯が来た'});
    await expectLater(write(body(revision, <Object?>[])), failure(400));
    await expectLater(
      write(
        body(revision, <Object?>[
          <String, Object?>{'id': 0},
        ]),
      ),
      failure(400),
    );
    await expectLater(
      write(
        body(revision, <Object?>[
          <String, Object?>{'id': 0, 'text': '唯が来た'},
        ]),
      ),
      failure(400, contains('rev')),
    );
    await expectLater(write(body(null, edit)), failure(400));
    await expectLater(write(body('0000', edit)), failure(409));

    final String mine = '${srt().readAsStringSync()}\n用户加的\n';
    srt().writeAsStringSync(mine);
    final Map<String, Object?> page = await read();
    expect(page['writable'], isFalse);
    expect(page['notWritable'], isNotEmpty);
    await expectLater(write(body(revision, edit)), failure(409));
    expect(srt().readAsStringSync(), mine);
  });

  test('用户自带的字幕：名字与管线产物一样也不认', () async {
    srt().writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\n手写\n');
    File(
      p.join(tmp.path, 'ep01.ja.asr.srt'),
    ).writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\n手写\n');
    await VideoBookRepository(
      db,
    ).updateSubtitleSource('a', storedSubtitleSourceOf(srt().path));
    await expectLater(read(), failure(404));
  });

  test('撤销：放回原文；之后又改过这些行、或文件被换掉就算「之后又改过」', () async {
    await generate();
    final String original = srt().readAsStringSync();
    Future<Map<String, Object?>> args(int id, String text) async {
      final Map<String, Object?> page = await read();
      return <String, Object?>{
        'bookUid': 'a',
        'revision': page['revision'],
        'lines': edits(page, <int, String>{id: text}),
      };
    }

    final OpUndoRecord first = await writeForUndo(await args(0, '唯が来た'));
    final OpUndoRecord other = await writeForUndo(await args(3, 'じゃあね'));
    expect(await undo(first), OpUndoStatus.done);
    expect(texts(await read()), <String>['結衣が来た', 'こんにちは', 'ありがとう', 'じゃあね']);
    expect(await undo(other), OpUndoStatus.done);
    expect(srt().readAsStringSync(), original);
    expect(lines(await read()).first.containsKey('original'), isFalse);

    final OpUndoRecord second = await writeForUndo(await args(0, '唯が来た'));
    await write(await args(0, '唯ちゃんが来た'));
    expect(await undo(second), OpUndoStatus.superseded);
    expect(texts(await read()).first, '唯ちゃんが来た');

    final OpUndoRecord third = await writeForUndo(await args(1, 'やあ'));
    srt().writeAsStringSync('用户的字幕');
    expect(await undo(third), OpUndoStatus.superseded);
    expect(srt().readAsStringSync(), '用户的字幕');
  });

  test('读完之后别处改过的行退回现在的字，其余照写；没打算改的行不写回旧字', () async {
    await generate();
    final Map<String, Object?> page = await read();
    Map<String, Object?> args(Map<int, String> texts) => <String, Object?>{
      'bookUid': 'a',
      'revision': page['revision'],
      'lines': edits(page, texts),
    };
    await write(args(const <int, String>{0: '憂が来た', 1: 'やあ'}));
    final Map<String, Object?> stale = args(const <int, String>{
      0: '唯が来た',
      1: 'こんにちは',
      2: 'どうも',
    });
    for (final bool dryRun in <bool>[true, false]) {
      final Map<String, Object?> result = await write(<String, Object?>{
        ...stale,
        'dryRun': dryRun,
      });
      expect(result['changed'], 1);
      expect(result['unchanged'], 1);
      final Map<Object?, Object?> rejected =
          (result['rejected']! as List<Object?>).single! as Map;
      expect(rejected['id'], 0);
      expect(rejected['reason'], 'changed_since_read');
      expect(rejected['text'], '憂が来た');
      expect(
        rejected['rev'],
        lines(await read()).first['rev'],
        reason: '退回来的指纹就是现稿的，改完直接能交',
      );
    }
    expect(texts(await read()), <String>['憂が来た', 'やあ', 'どうも', 'またね']);
  });

  for (int step = 0; step < 4; step++) {
    test('写到第 $step 份文件时断电：再读时字幕稿、SRT、ASS 与归属一起做完', () async {
      writeReferenceAss();
      await generate();
      final Map<String, Object?> page = await read();
      await cutPower(
        step,
        () => write(<String, Object?>{
          'bookUid': 'a',
          'revision': page['revision'],
          'lines': edits(page, const <int, String>{0: '唯が来た'}),
        }),
      );
      final Map<String, Object?> after = await read();
      expect(after['writable'], isTrue, reason: '不当成用户改过');
      expect(texts(after).first, '唯が来た');
      expect(srt().readAsStringSync(), contains('唯が来た'));
      expect(ass().readAsStringSync(), contains('唯が来た'));
      // 重新导出仍认得自己的字幕（不会退到 .asr.srt）。
      await generate();
      expect(File(p.join(tmp.path, 'ep01.ja.asr.srt')).existsSync(), isFalse);
    });
  }

  test('撤销写到一半断电：再读时字幕稿与字幕都放回原文', () async {
    await generate();
    final String original = srt().readAsStringSync();
    final Map<String, Object?> page = await read();
    final OpUndoRecord record = await writeForUndo(<String, Object?>{
      'bookUid': 'a',
      'revision': page['revision'],
      'lines': edits(page, const <int, String>{0: '唯が来た'}),
    });
    await cutPower(1, () => undo(record));
    final Map<String, Object?> after = await read();
    expect(after['writable'], isTrue);
    expect(texts(after).first, '結衣が来た');
    expect(srt().readAsStringSync(), original);
  });

  test('写到一半断电之后用户换掉了字幕：不盖用户的', () async {
    await generate();
    final Map<String, Object?> page = await read();
    await cutPower(
      1,
      () => write(<String, Object?>{
        'bookUid': 'a',
        'revision': page['revision'],
        'lines': edits(page, const <int, String>{0: '唯が来た'}),
      }),
    );
    srt().writeAsStringSync('用户的字幕');
    expect((await read())['writable'], isFalse);
    expect(srt().readAsStringSync(), '用户的字幕');
  });

  test('没有真的写（全部没变）时撤销无事可做，也不算失败', () async {
    await generate();
    final Map<String, Object?> page = await read();
    final OpUndoRecord record = await writeForUndo(<String, Object?>{
      'bookUid': 'a',
      'revision': page['revision'],
      'lines': edits(page, const <int, String>{0: '結衣が来た'}),
    });
    expect(await undo(record), OpUndoStatus.done);
  });

  test('生成任务在跑时不写', () async {
    await generate();
    final Map<String, Object?> page = await read();
    final AppVideoSubtitleJob job = videos.start(
      await videos.resolveBook('a'),
      const AppVideoSubtitleOptions(proofread: false),
    );
    await expectLater(
      write(<String, Object?>{
        'bookUid': 'a',
        'revision': page['revision'],
        'lines': edits(page, const <int, String>{0: '唯が来た'}),
      }),
      failure(409, contains('正在生成')),
    );
    await expectLater(read(), failure(409, contains('正在生成')));
    await job.done;
  });

  test('换词表：读到占位标记，写回时回填；标记写坏的那行不采用', () async {
    await generate();
    SettingMap.debugOverride = SettingMap.parse(
      'id\tsource\treplacement\nYUI\t結衣\t唯',
    );
    final Map<String, Object?> page = await read();
    expect(texts(page).first, '[[SETTING_YUI]]が来た');
    expect(page['markers'], contains('SETTING'));
    final Map<String, Object?> bad = await write(<String, Object?>{
      'bookUid': 'a',
      'revision': page['revision'],
      'lines': edits(page, const <int, String>{0: '彼女が来た'}),
    });
    expect(rejectedReasons(bad), <Object?>[
      <Object?>[0, 'setting_marker_mismatch'],
    ]);
    final Map<String, Object?> good = await write(<String, Object?>{
      'bookUid': 'a',
      'revision': page['revision'],
      'lines': edits(page, const <int, String>{0: '[[SETTING_YUI]]が来た。'}),
    });
    expect(jsonEncode(good), isNot(contains('結衣')), reason: '原词不进回包');
    expect(texts(await read()).first, '唯が来た。');
  });

  test('模块门：视频关着读不了视频的稿，有声书的照常；只读时不写', () async {
    modulesOff = <ModuleId>{ModuleId.video};
    await expectLater(read(), failure(422));
    await expectLater(
      read(const <String, String>{'audiobookJobId': 'job1'}),
      failure(404),
    );
    modulesOff = <ModuleId>{ModuleId.books};
    await expectLater(
      read(const <String, String>{'audiobookJobId': 'job1'}),
      failure(422),
    );
  });

  test('专名表：读取带资料与识别稿抽样，写入回校验结论', () async {
    await generate();
    final CtlVideoSubtitleHandlers handlers = CtlVideoSubtitleHandlers(
      service: () => videos,
      consented: () => false,
      acceptConsent: () async {},
      defaultSegmenter: () => VideoSubtitleSegmenterMode.window,
      defaultMossBackend: () => MossBackendPreference.cpu,
    );
    final Map<String, Object?> data =
        (await handlers.glossary(
              const CtlCall(
                method: 'GET',
                path: kCtlVideoSubtitleGlossaryPath,
                query: <String, String>{'bookUid': 'a'},
              ),
            ))!
            as Map<String, Object?>;
    expect(data['sources'], isNotEmpty);
    expect(data['identitySample'], contains('こんにちは'));
    final Map<String, Object?> saved =
        (await handlers.setGlossary(
              const CtlCall(
                method: 'PUT',
                path: kCtlVideoSubtitleGlossaryPath,
                body: <String, Object?>{
                  'bookUid': 'a',
                  'entries': <Object?>[
                    <String, Object?>{'ja': '結衣', 'kind': '人名'},
                    <String, Object?>{
                      'ja': '唯',
                      'kind': '人名',
                      'misrecognitions': <String>['結衣'],
                    },
                    <String, Object?>{'ja': '平沢憂', 'kind': '人名'},
                  ],
                },
              ),
            ))!
            as Map<String, Object?>;
    final Map<Object?, Object?> checks = saved['checks']! as Map;
    expect(checks['conflicts'], hasLength(1));
    expect(checks['heardNames'], contains('結衣'));
    expect(checks['missingNames'], contains('平沢憂'));
  });

  group('图形字幕识别稿', () {
    late File subtitle;

    setUp(() async {
      subtitle = File(p.join(tmp.path, 'subtitles', 'graphic-ocr-a-3.srt'));
      await ImageSubtitleTranscript.create(
        subtitlePath: subtitle.path,
        cues: const <SrtBlock>[
          (startMs: 1000, endMs: 2000, text: 'こんにらは'),
          (startMs: 3000, endMs: 4000, text: '上の行\n下の行'),
        ],
        bookUid: 'a',
        videoPath: '/v/a.mkv',
        streamIndex: 3,
      );
    });

    const Map<String, String> byId = <String, String>{
      'transcriptId': 'graphic-ocr-a-3',
    };

    test('按 id 或正选着它的条目读；写回只改字、留换行；撤销放回原文', () async {
      final String before = subtitle.readAsStringSync();
      final Map<String, Object?> page = await read(byId);
      expect(page['kind'], 'imageSubtitle');
      expect(page['video'], '/v/a.mkv');
      expect(page['streamIndex'], 3);
      expect(texts(page), <String>['こんにらは', '上の行\n下の行']);
      await VideoBookRepository(
        db,
      ).updateSubtitleSource('a', storedSubtitleSourceOf(subtitle.path));
      expect((await read())['transcriptId'], 'graphic-ocr-a-3');

      final Map<String, Object?> args = <String, Object?>{
        ...byId,
        'revision': page['revision'],
        'lines': <Object?>[
          ...edits(page, const <int, String>{0: 'こんにちは', 1: '上の行\n下の行'}),
          <String, Object?>{'id': 9, 'text': 'x', 'rev': 'x'},
        ],
      };
      final Map<String, Object?> judged = await write(<String, Object?>{
        ...args,
        'dryRun': true,
      });
      expect(judged['changed'], 1);
      expect(rejectedReasons(judged), <Object?>[
        <Object?>[9, 'unknown_id'],
      ]);
      expect(subtitle.readAsStringSync(), before);

      final OpUndoRecord record = await writeForUndo(args);
      expect(
        subtitle.readAsStringSync(),
        before.replaceFirst('こんにらは', 'こんにちは'),
      );
      expect(lines(await read(byId)).first['original'], 'こんにらは');
      expect(await undo(record), OpUndoStatus.done);
      expect(subtitle.readAsStringSync(), before);
    });

    test('读完之后别处改过的行退回现在的字，其余照写', () async {
      final Map<String, Object?> page = await read(byId);
      Map<String, Object?> args(Map<int, String> texts) => <String, Object?>{
        ...byId,
        'revision': page['revision'],
        'lines': edits(page, texts),
      };
      await write(args(const <int, String>{1: '上の行'}));
      final Map<String, Object?> result = await write(
        args(const <int, String>{0: 'こんにちは', 1: '下の行'}),
      );
      expect(result['changed'], 1);
      final Map<Object?, Object?> rejected =
          (result['rejected']! as List<Object?>).single! as Map;
      expect(rejected['reason'], 'changed_since_read');
      expect(rejected['text'], '上の行');
      expect(texts(await read(byId)), <String>['こんにちは', '上の行']);
      // 原样交回读到的字：不是要改，不盖后来的改动。
      final Map<String, Object?> same = await write(
        args(const <int, String>{0: 'こんにらは', 1: '上の行\n下の行'}),
      );
      expect(same['unchanged'], 2);
      expect(texts(await read(byId)), <String>['こんにちは', '上の行']);
    });

    for (int step = 0; step < 2; step++) {
      test('写到第 $step 份文件时断电：再读时字幕与记录一起做完，不当成用户改过', () async {
        final Map<String, Object?> page = await read(byId);
        await cutPower(
          step,
          () => write(<String, Object?>{
            ...byId,
            'revision': page['revision'],
            'lines': edits(page, const <int, String>{0: 'こんにちは'}),
          }),
        );
        final Map<String, Object?> after = await read(byId);
        expect(after['writable'], isTrue);
        expect(texts(after).first, 'こんにちは');
        expect(lines(after).first['original'], 'こんにらは');
        expect(subtitle.readAsStringSync(), contains('こんにちは'));
      });
    }

    test('撤销写到一半断电：再读时原文放回完整', () async {
      final String before = subtitle.readAsStringSync();
      final Map<String, Object?> page = await read(byId);
      final OpUndoRecord record = await writeForUndo(<String, Object?>{
        ...byId,
        'revision': page['revision'],
        'lines': edits(page, const <int, String>{0: 'こんにちは'}),
      });
      await cutPower(1, () => undo(record));
      expect((await read(byId))['writable'], isTrue);
      expect(subtitle.readAsStringSync(), before);
    });

    test('撤销：之后又改过这一行、或字幕被用户换掉就不覆盖', () async {
      Future<OpUndoRecord> change(String text) async {
        final Map<String, Object?> page = await read(byId);
        return writeForUndo(<String, Object?>{
          ...byId,
          'revision': page['revision'],
          'lines': edits(page, <int, String>{0: text}),
        });
      }

      final OpUndoRecord first = await change('こんにちは');
      final OpUndoRecord second = await change('こんばんは');
      expect(await undo(first), OpUndoStatus.superseded);
      expect(texts(await read(byId)).first, 'こんばんは');
      subtitle.writeAsStringSync('用户的字幕');
      expect(await undo(second), OpUndoStatus.superseded);
      expect(subtitle.readAsStringSync(), '用户的字幕');
    });

    test('用户改过的不覆盖；没有识别记录的字幕不认；id 不能带路径', () async {
      final Map<String, Object?> page = await read(byId);
      subtitle.writeAsStringSync('用户的字幕');
      expect((await read(byId))['writable'], isFalse);
      await expectLater(
        write(<String, Object?>{
          ...byId,
          'revision': page['revision'],
          'lines': edits(page, const <int, String>{0: 'こんにちは'}),
        }),
        failure(409),
      );
      expect(subtitle.readAsStringSync(), '用户的字幕');
      File(
        p.join(tmp.path, 'subtitles', 'graphic-ocr-b-1.srt'),
      ).writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nx\n');
      for (final String id in <String>[
        'graphic-ocr-b-1',
        '../subtitles/graphic-ocr-a-3',
      ]) {
        await expectLater(
          read(<String, String>{'transcriptId': id}),
          failure(404),
        );
      }
    });
  });

  group('语音转录稿', () {
    const int total = 45;
    late Directory job;

    List<AsrCue> cues() => <AsrCue>[
      for (int i = 0; i < total; i++)
        AsrCue(
          startMs: i * 1000,
          endMs: i * 1000 + 900,
          text: '第$i行',
          audioFileIndex: 0,
          tokens: <String>['第', '$i', '行'],
          tokenOffsetsMs: const <int>[0, 300, 600],
          tokenEndOffsetsMs: const <int>[300, 600, 900],
        ),
    ];

    setUp(() {
      job = Directory(p.join(tmp.path, 'asr', 'abc123'))
        ..createSync(recursive: true);
      File(p.join(job.path, 'state.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': 3,
          'audioPaths': <String>['/a/1.mp3', '/a/2.mp3'],
          'modelId': 'm',
          'finished': true,
        }),
      );
      File(
        p.join(job.path, 'transcript.srt'),
      ).writeAsStringSync(serializeAsrCuesToSrt(cues()));
      File(
        p.join(job.path, 'transcript.tokens.jsonl'),
      ).writeAsStringSync(serializeAsrCueTokens(cues()));
    });

    test('按有声书任务读写：只交改了的行；留原稿备份，可撤销', () async {
      final String srtPath = p.join(job.path, 'transcript.srt');
      final File tokens = File(p.join(job.path, 'transcript.tokens.jsonl'));
      final String before = File(srtPath).readAsStringSync();
      final String tokensBefore = tokens.readAsStringSync();
      final Map<String, Object?> page = await read(const <String, String>{
        'audiobookJobId': 'job1',
        'limit': '40',
      });
      expect(page['kind'], 'speechTranscript');
      expect(page['transcriptId'], 'abc123');
      expect(page['total'], total);
      expect(lines(page), hasLength(40));
      final Map<String, Object?> rest = await read(const <String, String>{
        'audiobookJobId': 'job1',
        'offset': '40',
      });

      final Map<String, Object?> args = <String, Object?>{
        'audiobookJobId': 'job1',
        'revision': page['revision'],
        'lines': edits(rest, const <int, String>{41: '第四十一行。', 43: '第43行'}),
      };
      final Map<String, Object?> result = await write(<String, Object?>{
        ...args,
        'dryRun': true,
      });
      expect(result['changed'], 1);
      expect(result['unchanged'], 1);
      expect(rejectedReasons(result), isEmpty);
      expect(File(srtPath).readAsStringSync(), before);
      expect(asrTranscriptHasProofreadBackup(srtPath), isFalse);

      final OpUndoRecord record = await writeForUndo(args);
      expect(
        File(srtPath).readAsStringSync(),
        before.replaceFirst('第41行', '第四十一行。'),
      );
      final AsrTranscriptContent content = await readAsrTranscript(srtPath);
      expect(content.hasTokenTiming, isTrue);
      expect(content.cues[41].tokens.join(), '第四十一行。');
      expect(asrTranscriptHasProofreadBackup(srtPath), isTrue);
      expect(
        lines(
          await read(const <String, String>{
            'transcriptId': 'abc123',
            'offset': '41',
            'limit': '1',
          }),
        ).single['original'],
        '第41行',
      );

      expect(await undo(record), OpUndoStatus.done);
      expect(File(srtPath).readAsStringSync(), before);
      expect(tokens.readAsStringSync(), tokensBefore, reason: '逐字时间也原样放回');

      final OpUndoRecord again = await writeForUndo(args);
      await restoreAsrTranscriptOriginal(srtPath);
      expect(await undo(again), OpUndoStatus.superseded);
    });

    test('重复行号与空行：只退回那几行', () async {
      final Map<String, Object?> page = await read(const <String, String>{
        'transcriptId': 'abc123',
      });
      final Map<String, Object?> result = await write(<String, Object?>{
        'transcriptId': 'abc123',
        'revision': page['revision'],
        'lines': <Object?>[
          ...edits(page, const <int, String>{0: '一次', 1: '好', 44: ''}),
          ...edits(page, const <int, String>{0: '又一次'}),
        ],
      });
      expect(result['changed'], 2);
      expect(
        rejectedReasons(result),
        unorderedEquals(<Object?>[
          <Object?>[0, 'duplicate_id'],
          <Object?>[44, 'empty_text'],
        ]),
      );
    });

    test('读完之后用户还原了原稿、又有人改过：没打算改的行不写回旧字，变过的行退回现在的字', () async {
      final String srtPath = p.join(job.path, 'transcript.srt');
      const Map<String, String> byId = <String, String>{
        'transcriptId': 'abc123',
      };
      final Map<String, Object?> first = await read(byId);
      await write(<String, Object?>{
        ...byId,
        'revision': first['revision'],
        'lines': edits(first, const <int, String>{1: '一', 2: '二', 3: '三'}),
      });
      final Map<String, Object?> page = await read(byId);
      await restoreAsrTranscriptOriginal(srtPath);

      // 整页交回来，只改了第 3、4 行。
      final Map<String, Object?> result = await write(<String, Object?>{
        ...byId,
        'revision': page['revision'],
        'lines': edits(page, <int, String>{
          for (final Map<String, Object?> l in lines(page))
            l['id']! as int: l['text']! as String,
          3: '三。',
          4: '四。',
        }),
      });
      expect(result['changed'], 1);
      expect(rejectedReasons(result), <Object?>[
        <Object?>[3, 'changed_since_read'],
      ]);
      final Map<Object?, Object?> rejected =
          (result['rejected']! as List<Object?>).single! as Map;
      expect(rejected['text'], '第3行');
      final List<String> now = texts(await read(byId));
      expect(now.sublist(0, 5), <String>['第0行', '第1行', '第2行', '第3行', '四。']);

      // 照退回来的字与指纹再交，不用重读。
      final Map<String, Object?> again = await write(<String, Object?>{
        ...byId,
        'revision': page['revision'],
        'lines': <Object?>[
          <String, Object?>{'id': 3, 'text': '三。', 'rev': rejected['rev']},
        ],
      });
      expect(again['changed'], 1);
    });

    test('弹层的 AI 校对在跑：外部 AI 读写都 409、撤销不动手，校对写下的不会被盖掉', () async {
      final String srtPath = p.join(job.path, 'transcript.srt');
      final Map<String, Object?> page = await read(const <String, String>{
        'transcriptId': 'abc123',
      });
      final Map<String, Object?> args = <String, Object?>{
        'transcriptId': 'abc123',
        'revision': page['revision'],
        'lines': edits(page, const <int, String>{41: '第四十一行。'}),
      };
      final OpUndoRecord record = await writeForUndo(args);
      final GatedAiCompleter ai = GatedAiCompleter((String prompt, int _) {
        final List<String> rows = const LineSplitter().convert(prompt);
        final Map<String, Object?> targets =
            jsonDecode(rows[rows.indexOf(kAsrProofreadTargetHeader) + 1])
                as Map<String, Object?>;
        return jsonEncode(<String, String>{
          for (final MapEntry<String, Object?> e in targets.entries)
            e.key: '${e.value}。',
        });
      });
      final Future<AsrTranscriptProofreadFileOutcome> proofread =
          proofreadAsrTranscriptFile(
            srtPath: srtPath,
            proofreader: AsrTranscriptProofreader(completer: ai),
          );
      await ai.asked;
      await expectLater(
        read(const <String, String>{'transcriptId': 'abc123'}),
        failure(409),
      );
      await expectLater(write(args), failure(409));
      expect(await undo(record), OpUndoStatus.failed, reason: '没动过，等会儿能再撤');
      ai.release();
      expect((await proofread).changedCues, total);
      final String after = File(srtPath).readAsStringSync();
      expect(after, contains('第0行。'));
      expect(await undo(record), OpUndoStatus.superseded);
      expect(File(srtPath).readAsStringSync(), after);
    });

    test('没转完的任务不认', () async {
      File(p.join(job.path, 'state.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'audioPaths': <String>['/a/1.mp3', '/a/2.mp3'],
          'finished': false,
        }),
      );
      await expectLater(
        read(const <String, String>{'transcriptId': 'abc123'}),
        failure(404),
      );
    });

    test('视频选着「语音转录」拷过来的字幕：认得出、拷贝一起换；用户改过拷贝就不认', () async {
      final File copy = File(p.join(tmp.path, 'subs', 'ep01.srt'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(
          File(p.join(job.path, 'transcript.srt')).readAsBytesSync(),
        );
      await VideoBookRepository(
        db,
      ).updateSubtitleSource('a', storedSubtitleSourceOf(copy.path));
      final Map<String, Object?> page = await read();
      expect(page['kind'], 'speechTranscript');
      expect(page['subtitle'], copy.path);
      final OpUndoRecord record = await writeForUndo(<String, Object?>{
        'bookUid': 'a',
        'revision': page['revision'],
        'lines': edits(page, const <int, String>{41: '第四十一行。'}),
      });
      expect(copy.readAsStringSync(), contains('第四十一行。'));
      expect(
        copy.readAsStringSync(),
        File(p.join(job.path, 'transcript.srt')).readAsStringSync(),
      );
      copy.writeAsStringSync('用户的字幕');
      expect(await undo(record), OpUndoStatus.superseded);
      expect(copy.readAsStringSync(), '用户的字幕');
      await expectLater(read(), failure(404));
    });

    test('撤销写到一半断电：再读时稿子与逐字时间都放回原文', () async {
      final File srt = File(p.join(job.path, 'transcript.srt'));
      final File tokens = File(p.join(job.path, 'transcript.tokens.jsonl'));
      final String before = srt.readAsStringSync();
      final String tokensBefore = tokens.readAsStringSync();
      final Map<String, Object?> page = await read(const <String, String>{
        'transcriptId': 'abc123',
      });
      final OpUndoRecord record = await writeForUndo(<String, Object?>{
        'transcriptId': 'abc123',
        'revision': page['revision'],
        'lines': edits(page, const <int, String>{1: '第一行。'}),
      });
      await cutPower(1, () => undo(record));
      await read(const <String, String>{'transcriptId': 'abc123'});
      expect(srt.readAsStringSync(), before);
      expect(tokens.readAsStringSync(), tokensBefore);
    });

    for (int step = 0; step < 3; step++) {
      test('写到第 $step 份文件时断电：再读时稿子、逐字时间与拷贝一起做完', () async {
        final File copy = File(p.join(tmp.path, 'subs', 'ep01.srt'))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(
            File(p.join(job.path, 'transcript.srt')).readAsBytesSync(),
          );
        await VideoBookRepository(
          db,
        ).updateSubtitleSource('a', storedSubtitleSourceOf(copy.path));
        final Map<String, Object?> page = await read();
        await cutPower(
          step,
          () => write(<String, Object?>{
            'bookUid': 'a',
            'revision': page['revision'],
            'lines': edits(page, const <int, String>{41: '第四十一行。'}),
          }),
        );
        final Map<String, Object?> after = await read();
        expect(after['kind'], 'speechTranscript', reason: '拷贝仍认得出');
        expect(texts(after)[41], '第四十一行。');
        final AsrTranscriptContent content = await readAsrTranscript(
          p.join(job.path, 'transcript.srt'),
        );
        expect(content.cues[41].tokens.join(), '第四十一行。');
        expect(copy.readAsStringSync(), contains('第四十一行。'));
      });
    }
  });
}

/// 已有字幕的读取与对时（真收集器要整片音频）不在这里测，只给一条对好时的英文轨。
class _FakeEvidence implements SubtitleEvidenceSource {
  const _FakeEvidence();

  @override
  Future<String> sourceKey(
    String videoPath, {
    required bool Function(String path) isOwnOutput,
  }) async => 'fake';

  @override
  Future<List<SubtitleEvidenceTrack>> load(
    SubtitleEvidenceLoadRequest request,
  ) async => const <SubtitleEvidenceTrack>[
    SubtitleEvidenceTrack(
      label: 'ep01.en.ass',
      kind: SubtitleEvidenceKind.text,
      language: 'en',
      cues: <SubtitleEvidenceCue>[
        SubtitleEvidenceCue(startMs: 1000, endMs: 3000, text: 'Yui is here'),
      ],
    ),
  ];
}
