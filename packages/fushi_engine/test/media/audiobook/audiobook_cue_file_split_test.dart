import 'dart:io';

import 'package:drift/native.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart';
import 'package:fushi_engine/media/audiobook/srt_book_reimport.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// BUG-4279：「单时间轴字幕 + 多个音频文件」的 cue 归文件只有一个入口
/// [splitSingleTimelineCuesAcrossAudioFiles]，导入 / 重新导入路径都经它。
const String _kSrt =
    '1\n00:00:00,000 --> 00:00:01,500\nA\n\n'
    '2\n00:00:02,500 --> 00:00:03,500\nB\n\n'
    '3\n00:00:04,500 --> 00:00:05,500\nC\n';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_cue_split_');
    AudiobookStorage.documentsRootResolver = () async => tmp;
    AudiobookStorage.audioDurationProbeMs = (String path) async =>
        const <String, int>{'01.mp3': 2000, '02.mp3': 2000, '03.mp3': 2000}[p
            .basename(path)] ??
        0;
  });

  tearDown(() async {
    AudiobookStorage.documentsRootResolver = null;
    AudiobookStorage.audioDurationProbeMs = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String audio(String name) {
    final File f = File(p.join(tmp.path, 'lib', name))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(<int>[1, 2, 3]);
    return f.path;
  }

  List<AudioCue> globalCues() => <AudioCue>[
    for (final (int i, int s, int e) in <(int, int, int)>[
      (0, 0, 1500),
      (1, 2500, 3500),
      (2, 4500, 5500),
    ])
      AudioCue()
        ..bookKey = 'u1'
        ..chapterHref = SrtParser.defaultChapter
        ..sentenceIndex = i
        ..textFragmentId = 's$i'
        ..text = 't$i'
        ..startMs = s
        ..endMs = e
        ..audioFileIndex = 0,
  ];

  List<(int, int)> placement(List<AudioCue> cues) => <(int, int)>[
    for (final AudioCue c
        in List<AudioCue>.of(cues)..sort(
          (AudioCue a, AudioCue b) => a.startMs == b.startMs
              ? a.audioFileIndex.compareTo(b.audioFileIndex)
              : a.sentenceIndex.compareTo(b.sentenceIndex),
        ))
      (c.audioFileIndex, c.startMs),
  ];

  test('多个文件：按实测时长分到各文件、改成文件内时间 → CueFileSplitDone', () async {
    final CueFileSplitOutcome out =
        await splitSingleTimelineCuesAcrossAudioFiles(
          cues: globalCues(),
          subtitlePath: '/x/book.SRT',
          audioPaths: <String>[
            audio('01.mp3'),
            audio('02.mp3'),
            audio('03.mp3'),
          ],
        );
    expect(out, isA<CueFileSplitDone>());
    final CueFileSplitDone done = out as CueFileSplitDone;
    expect(placement(done.cues), <(int, int)>[(0, 0), (1, 500), (2, 500)]);
    expect(done.fileDurationsMs, <int>[2000, 2000, 2000]);
  });

  test('不需要切 → CueFileSplitNotNeeded、cue 原样：单文件、SMIL / JSON、已分过文件', () async {
    final List<String> two = <String>[audio('01.mp3'), audio('02.mp3')];
    Future<List<AudioCue>> notNeeded(
      List<AudioCue> cues,
      String subtitle,
      List<String> paths,
    ) async {
      final CueFileSplitOutcome out =
          await splitSingleTimelineCuesAcrossAudioFiles(
            cues: cues,
            subtitlePath: subtitle,
            audioPaths: paths,
          );
      expect(out, isA<CueFileSplitNotNeeded>(), reason: subtitle);
      return (out as CueFileSplitNotNeeded).cues;
    }

    expect(
      placement(
        await notNeeded(globalCues(), 'b.srt', <String>[audio('01.mp3')]),
      ),
      <(int, int)>[(0, 0), (0, 2500), (0, 4500)],
    );
    for (final String format in <String>['b.smil', 'b.json']) {
      expect(
        placement(await notNeeded(globalCues(), format, two)),
        <(int, int)>[(0, 0), (0, 2500), (0, 4500)],
        reason: format,
      );
    }
    final List<AudioCue> mapped = globalCues()..last.audioFileIndex = 1;
    expect(
      (await notNeeded(mapped, 'b.srt', two)).map((AudioCue c) => c.startMs),
      <int>[0, 2500, 4500],
    );
    expect(await notNeeded(<AudioCue>[], 'b.srt', two), isEmpty);
  });

  test('探不出时长 → CueFileSplitFailed：cue 原样、列出探不出的文件，不猜', () async {
    final String unknown = audio('unknown.mp3');
    final String broken = audio('broken.mp3');
    final CueFileSplitOutcome out =
        await splitSingleTimelineCuesAcrossAudioFiles(
          cues: globalCues(),
          subtitlePath: 'b.srt',
          audioPaths: <String>[audio('01.mp3'), unknown, broken],
        );
    expect(out, isA<CueFileSplitFailed>());
    final CueFileSplitFailed failed = out as CueFileSplitFailed;
    expect(placement(failed.cues), <(int, int)>[(0, 0), (0, 2500), (0, 4500)]);
    expect(failed.unprobedAudioPaths, <String>[unknown, broken]);
    expect(failed.audioPaths, hasLength(3));
    expect(failed.unprobedFileNames, <String>['unknown.mp3', 'broken.mp3']);
    expect(
      failed.reason,
      'subtitle cues not split across 3 audio files: '
      'no duration for unknown.mp3, broken.mp3',
    );
  });

  test('没装配时长探测：全部探不出 → CueFileSplitFailed', () async {
    AudiobookStorage.audioDurationProbeMs = null;
    final CueFileSplitOutcome out =
        await splitSingleTimelineCuesAcrossAudioFiles(
          cues: globalCues(),
          subtitlePath: 'b.srt',
          audioPaths: <String>[audio('01.mp3'), audio('02.mp3')],
        );
    expect((out as CueFileSplitFailed).unprobedAudioPaths, hasLength(2));
  });

  group('healthWithCueFileSplit', () {
    final DateTime at = DateTime.utc(2026, 1, 2);
    final CueFileSplitFailed failed = CueFileSplitFailed(
      cues: const <AudioCue>[],
      audioPaths: const <String>['/a/01.mp3', '/a/02.mp3'],
      unprobedAudioPaths: const <String>['/a/02.mp3'],
    );

    test('不需要切 / 切好了：健康度原样', () {
      final AudiobookHealth ok = AudiobookHealth.fromRatePct(
        ratePct: 95,
        reason: 'r',
        measuredAt: at,
      );
      for (final CueFileSplitOutcome o in <CueFileSplitOutcome>[
        const CueFileSplitNotNeeded(<AudioCue>[]),
        const CueFileSplitDone(cues: <AudioCue>[], fileDurationsMs: <int>[1]),
      ]) {
        expect(identical(healthWithCueFileSplit(ok, o), ok), isTrue);
      }
    });

    test('切不了：ok 降成 partial（匹配率照留），reason 追加说明', () {
      final AudiobookHealth h = healthWithCueFileSplit(
        AudiobookHealth.fromRatePct(
          ratePct: 95,
          reason: '19/20 cues matched',
          measuredAt: at,
        ),
        failed,
      );
      expect(h.kind, HealthKind.partial);
      expect(h.ratePct, 95);
      expect(h.measuredAt, at);
      expect(
        h.reason,
        '19/20 cues matched; subtitle cues not split across 2 audio files: '
        'no duration for 02.mp3',
      );
    });

    test('切不了：partial / failed 保持原档，notApplicable / unrun 记成 partial', () {
      expect(
        healthWithCueFileSplit(
          AudiobookHealth.fromRatePct(ratePct: 40, measuredAt: at),
          failed,
        ).kind,
        HealthKind.partial,
      );
      expect(
        healthWithCueFileSplit(
          AudiobookHealth.failed(reason: 'x', measuredAt: at),
          failed,
        ).kind,
        HealthKind.failed,
      );
      final AudiobookHealth na = healthWithCueFileSplit(
        AudiobookHealth.notApplicable(measuredAt: at),
        failed,
      );
      expect(na.kind, HealthKind.partial);
      expect(na.reason, failed.reason);
      expect(
        healthWithCueFileSplit(AudiobookHealth.unrun(), failed).kind,
        HealthKind.partial,
      );
    });
  });

  group('reimportSrtBook', () {
    late FushiDatabase db;
    late SrtBookRepository repo;

    setUp(() {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      repo = SrtBookRepository(db);
    });

    tearDown(() async => db.close());

    Future<String> seed(List<String> audioPaths) async {
      final Directory persist = await AudiobookStorage.ensurePersistDir('u1');
      final File srt = File(p.join(persist.path, 'book.srt'))
        ..writeAsStringSync(_kSrt);
      final SrtBook book = SrtBook()
        ..uid = 'u1'
        ..title = 'Book'
        ..srtPath = srt.path
        ..importedAt = 1
        ..bookKey = ''
        ..audioPaths = audioPaths;
      await repo.save(book);
      return srt.path;
    }

    test('只换音频（2 → 3 个文件）：用库里那份字幕按新音频重新分配 cue', () async {
      await seed(<String>[audio('01.mp3'), audio('02.mp3')]);
      await repo.saveCues(uid: 'u1', cues: globalCues());

      await reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'u1',
        audioPaths: <String>[audio('01.mp3'), audio('02.mp3'), audio('03.mp3')],
        copyAudio: false,
      );

      expect(placement(await repo.cuesFor('u1')), <(int, int)>[
        (0, 0),
        (1, 500),
        (2, 500),
      ]);
    });

    test('只换音频、新文件探不出时长：cue 留在第 0 个文件，outcome 报 cuesNotSplit', () async {
      await seed(<String>[audio('01.mp3'), audio('02.mp3')]);
      await repo.saveCues(uid: 'u1', cues: globalCues());

      final SrtBookReimportOutcome outcome = await reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'u1',
        audioPaths: <String>[audio('01.mp3'), audio('bad.mp3')],
        copyAudio: false,
      );

      expect(outcome.cuesNotSplit, isNotNull);
      expect(outcome.cuesNotSplit!.unprobedFileNames, <String>['bad.mp3']);
      expect(placement(await repo.cuesFor('u1')), <(int, int)>[
        (0, 0),
        (0, 2500),
        (0, 4500),
      ]);
      // 拍板台 pr4882b：结论随 cue 落在行上，书架一直看得到。
      expect((await repo.findByUid('u1'))!.cuesNotSplitFiles, <String>[
        'bad.mp3',
      ]);

      // 再换成探得出时长的音频：cue 切好，行上的结论随这组 cue 一起清掉。
      final SrtBookReimportOutcome fixed = await reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'u1',
        audioPaths: <String>[audio('01.mp3'), audio('02.mp3')],
        copyAudio: false,
      );
      expect(fixed.cuesNotSplit, isNull);
      expect((await repo.findByUid('u1'))!.cuesNotSplitFiles, isNull);
    });

    test('换字幕、现有音频探不出时长：outcome 报 cuesNotSplit', () async {
      await seed(<String>[audio('01.mp3'), audio('bad.mp3')]);
      final File next = File(p.join(tmp.path, 'next.srt'))
        ..writeAsStringSync(_kSrt);

      final SrtBookReimportOutcome outcome = await reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'u1',
        subtitlePath: next.path,
        copyAudio: false,
      );

      expect(outcome.cuesNotSplit!.unprobedFileNames, <String>['bad.mp3']);
      expect(outcome.cueCount, 3);
      expect((await repo.findByUid('u1'))!.cuesNotSplitFiles, <String>[
        'bad.mp3',
      ]);
    });

    test('切得开时 outcome.cuesNotSplit 为 null', () async {
      await seed(<String>[audio('01.mp3'), audio('02.mp3')]);
      await repo.saveCues(uid: 'u1', cues: globalCues());
      final SrtBookReimportOutcome outcome = await reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'u1',
        audioPaths: <String>[audio('01.mp3'), audio('03.mp3')],
        copyAudio: false,
      );
      expect(outcome.cuesNotSplit, isNull);
    });

    test('只换音频且换前换后都是单文件：cue 不动', () async {
      await seed(<String>[audio('01.mp3')]);
      final List<AudioCue> cues = globalCues()..first.text = 'kept';
      await repo.saveCues(uid: 'u1', cues: cues);

      await reimportSrtBook(
        db: db,
        repo: repo,
        uid: 'u1',
        audioPaths: <String>[audio('02.mp3')],
        copyAudio: false,
      );

      expect(
        (await repo.cuesFor('u1')).map((AudioCue c) => c.text),
        contains('kept'),
      );
    });
  });
}
