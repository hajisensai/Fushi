import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_audiobook_export.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_keying.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_unvoiced_backfill.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:path/path.dart' as p;

/// 制作出来的有声书 = 按章（spine 下标）认的一组成品：命名与排序、沿用、合并入库、
/// 导入的有声书整组替换、旧版按位置命名的成品、补回只重做受影响的章、导出。

TtsPlanSentence _s(int section, int start, String text) => TtsPlanSentence(
  section: section,
  href: 'c$section.xhtml',
  text: text,
  spokenText: text,
  matchStart: start,
  matchEnd: start + text.length,
  studyStart: start,
  studyEnd: start + text.length,
);

/// 四章、每章两句的计划（spine 1..4）。
final List<TtsPlanSentence> _plan = <TtsPlanSentence>[
  for (int section = 1; section <= 4; section++) ...<TtsPlanSentence>[
    _s(section, 0, 's${section}a'),
    _s(section, 10, 's${section}b'),
  ],
];

/// 假的缓存键：声音 + 念的文字。
String _keyOf(int planIndex) => 'v1|${_plan[planIndex].text}';

TtsChapterExpectation _expect(TtsRenderChapter chapter) =>
    ttsChapterExpectation(
      sentences: _plan,
      chapter: chapter,
      keyOf: _keyOf,
      pause: TtsPausePreset.standard,
      cast: TtsCast(),
    );

TtsRenderChapter _chapter(int section) =>
    groupTtsRenderChapters(_plan, sections: <int>{section}).single;

/// 这一章按 [_keyOf] 编出来的清单（[legacy] = 旧 sidecar：没记停顿）。
TtsChapterManifest _manifest(
  int section, {
  bool legacy = false,
  String? presetId,
  TtsChapterVerification? verification,
}) {
  final TtsChapterExpectation e = _expect(_chapter(section));
  return TtsChapterManifest(
    section: section,
    keys: e.keys,
    durationsMs: const <int>[1000, 1000],
    pausePreset: TtsPausePreset.standard.name,
    loudnorm: false,
    gapsMs: legacy ? null : e.gapsMs,
    presetId: presetId,
    verification: verification,
  );
}

/// 在 [dir] 里落一章成品（音频内容 = [bytes]）+ 清单。
TtsStoredChapter _store(
  Directory dir,
  String stem,
  TtsChapterManifest manifest, {
  List<int> bytes = const <int>[1, 2, 3],
  String suffix = kTtsPersistedManifestSuffix,
}) {
  dir.createSync(recursive: true);
  final File audio = File(p.join(dir.path, '$stem.m4a'))
    ..writeAsBytesSync(bytes);
  final File sidecar = File(p.join(dir.path, '$stem$suffix'))
    ..writeAsStringSync(manifest.encode());
  return TtsStoredChapter(
    audioPath: audio.path,
    manifestPath: sidecar.path,
    manifest: manifest,
  );
}

/// cue 落库按 bookKey 归属：与入库那一组用同一个。
const String _bookKey = 'merge_book';

AudioCue _cue(int section, int fileIndex, int startMs, int endMs) => AudioCue()
  ..bookKey = _bookKey
  ..chapterHref = 'c$section.xhtml'
  ..sentenceIndex = section * 10
  ..text = 's$section'
  ..textFragmentId = SubtitleRematchCodec.encodeHit(
    sectionIndex: section,
    normCharStart: startMs,
    normCharEnd: endMs,
  )
  ..startMs = startMs
  ..endMs = endMs
  ..audioFileIndex = fileIndex;

/// 这次任务做好的一章（工作目录里的成品，cue 的文件下标是任务内的位置）。
TtsRenderedChapter _rendered(Directory work, int section, {int runIndex = 0}) {
  final TtsChapterManifest manifest = _manifest(section, presetId: 'voiceA');
  final TtsStoredChapter stored = _store(
    work,
    ttsChapterFileStem(section),
    manifest,
    bytes: <int>[section, section, section],
    suffix: kTtsWorkManifestSuffix,
  );
  return TtsRenderedChapter(
    section: section,
    audioPath: stored.audioPath,
    manifest: manifest,
    cues: <AudioCue>[
      _cue(section, runIndex, 100, 900),
      _cue(section, runIndex, 1100, 1900),
    ],
    fileDurationMs: manifest.fileDurationMs!,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => LocaleSettings.setLocale(AppLocale.en));

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('tts_chapter_set_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上偶发句柄未释放，与测试结论无关。
    }
  });

  group('section-keyed naming', () {
    test('stem is the spine index, independent of the run', () {
      expect(ttsChapterFileStem(3), 'tts_s0003');
      expect(ttsChapterFileStem(1234), 'tts_s1234');
      expect(_chapter(3).stem, 'tts_s0003');
      expect(
        groupTtsRenderChapters(_plan).map((TtsRenderChapter c) => c.stem),
        <String>['tts_s0001', 'tts_s0002', 'tts_s0003', 'tts_s0004'],
      );
    });

    test('natural name order and plain order both equal section order', () {
      const List<int> sections = <int>[100, 2, 10, 9, 0, 10001, 9999];
      final List<String> names = <String>[
        for (final int s in sections) '/x/${ttsChapterFileStem(s)}.m4a',
      ];
      final List<int> sorted = List<int>.of(sections)..sort();
      final List<String> expected = <String>[
        for (final int s in sorted) '/x/${ttsChapterFileStem(s)}.m4a',
      ];
      expect(List<String>.of(names)..sort(compareAudioFilePath), expected);
      // 四位以内纯字典序也一样（文件管理器、旧工具）。
      final List<String> short = <String>[
        for (final int s in sections)
          if (s < 10000) ttsChapterFileStem(s),
      ]..sort();
      expect(short, <String>[
        for (final int s in sorted)
          if (s < 10000) ttsChapterFileStem(s),
      ]);
    });

    test('legacy positional stems are still recognised', () {
      expect(isTtsChapterStem('tts_000'), isTrue);
      expect(isTtsChapterStem('tts_s0003'), isTrue);
      expect(isTtsChapterStem('tts_audiobook'), isFalse);
      expect(isTtsChapterStem('01 chapter'), isFalse);
    });
  });

  group('stored chapters are identified by manifest section', () {
    test('legacy and section-keyed files both read; canonical wins', () {
      final Directory dir = Directory(p.join(tmp.path, 'persist'));
      // 旧版只做第 5、7 章时的成品：tts_000 = 第 5 章，tts_001 = 第 7 章。
      _store(dir, 'tts_000', _manifest(1));
      _store(dir, 'tts_001', _manifest(3));
      // 同一章既有旧名又有新名（改名被打断）：取新名。
      _store(dir, 'tts_s0003', _manifest(3), bytes: <int>[9]);
      File(p.join(dir.path, 'tts_audiobook.srt')).writeAsStringSync('');
      final Map<int, TtsStoredChapter> bySection = ttsStoredChaptersBySection(
        readTtsStoredChapters(dir, manifestSuffix: kTtsPersistedManifestSuffix),
      );
      expect(bySection.keys.toSet(), <int>{1, 3});
      expect(bySection[1]!.stem, 'tts_000');
      expect(bySection[1]!.canonical, isFalse);
      expect(bySection[3]!.stem, 'tts_s0003');
      expect(bySection[3]!.canonical, isTrue);
    });

    test('manifest records default voice and verification; old builds '
        'ignore the extra fields', () {
      final TtsChapterManifest m = _manifest(
        2,
        presetId: 'voiceA',
        verification: const TtsChapterVerification(checked: 2, flagged: 1),
      );
      final TtsChapterManifest back = TtsChapterManifest.decode(m.encode())!;
      expect(back.presetId, 'voiceA');
      expect(back.verification?.flagged, 1);
      // 版本号不变：旧版本按同一份解码规则读（多出的字段不看）。
      expect((jsonDecode(m.encode()) as Map<String, Object?>)['v'], 2);
      // 是不是同一章与这两项无关。
      expect(
        ttsChapterUpToDate(
          back,
          chapter: _chapter(2),
          expected: _expect(_chapter(2)),
          pause: TtsPausePreset.standard,
          loudnorm: false,
        ),
        isTrue,
      );
    });
  });

  group('reuse follows the section, not the run position (bug 3)', () {
    /// 一次任务里每章的沿用结果：section → 用到的成品主干（null = 要重做）。
    Map<int, String?> reuse(
      Directory persist,
      Directory work,
      Set<int> sections, {
      Set<int> regenerate = const <int>{},
    }) {
      final Map<int, TtsStoredChapter> persisted = ttsStoredChaptersBySection(
        readTtsStoredChapters(
          persist,
          manifestSuffix: kTtsPersistedManifestSuffix,
        ),
      );
      final Map<int, TtsStoredChapter> inWork = ttsStoredChaptersBySection(
        readTtsStoredChapters(work, manifestSuffix: kTtsWorkManifestSuffix),
      );
      return <int, String?>{
        for (final TtsRenderChapter c in groupTtsRenderChapters(
          _plan,
          sections: sections,
        ))
          c.section: findTtsReusableChapter(
            section: c.section,
            work: inWork,
            persisted: persisted,
            upToDate: (TtsChapterManifest m) => ttsChapterUpToDate(
              m,
              chapter: c,
              expected: _expect(c),
              pause: TtsPausePreset.standard,
              loudnorm: false,
            ),
            regenerate: regenerate.contains(c.section),
          )?.stem,
      };
    }

    test('render {2,3} then the whole book: 2 and 3 are reused', () {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final Directory work = Directory(p.join(tmp.path, 'work'));
      _store(persist, ttsChapterFileStem(2), _manifest(2));
      _store(persist, ttsChapterFileStem(3), _manifest(3));
      expect(reuse(persist, work, const <int>{}), <int, String?>{
        1: null,
        2: 'tts_s0002',
        3: 'tts_s0003',
        4: null,
      });
    });

    test('legacy positional library: reused by section without '
        're-synthesis, adopted under the section-keyed name', () async {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final Directory work = Directory(p.join(tmp.path, 'work'));
      // 旧版本先做了 {2,3}：落成 tts_000（第 2 章）、tts_001（第 3 章）。旧的按位置
      // 查找在全书任务里会拿第 1 章去对 tts_000（第 2 章的清单），什么都沿用不上。
      _store(persist, 'tts_000', _manifest(2, legacy: true), bytes: <int>[2]);
      _store(persist, 'tts_001', _manifest(3, legacy: true), bytes: <int>[3]);
      final Map<int, String?> got = reuse(persist, work, const <int>{});
      expect(got, <int, String?>{1: null, 2: 'tts_000', 3: 'tts_001', 4: null});

      final TtsStoredChapter legacy = ttsStoredChaptersBySection(
        readTtsStoredChapters(
          persist,
          manifestSuffix: kTtsPersistedManifestSuffix,
        ),
      )[3]!;
      await adoptTtsStoredChapter(legacy, work);
      expect(File(p.join(work.path, 'tts_s0003.m4a')).readAsBytesSync(), <int>[
        3,
      ]);
      // 续跑时工作目录里按章认。
      expect(reuse(persist, work, <int>{3})[3], 'tts_s0003');
    });

    test('a chapter asked to regenerate is not taken from the library', () {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final Directory work = Directory(p.join(tmp.path, 'work'));
      _store(persist, ttsChapterFileStem(2), _manifest(2));
      expect(reuse(persist, work, <int>{2}, regenerate: <int>{2})[2], isNull);
    });

    test('a changed sentence makes only its chapter stale', () {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final Directory work = Directory(p.join(tmp.path, 'work'));
      _store(persist, ttsChapterFileStem(2), _manifest(2));
      final TtsChapterManifest changed = _manifest(3);
      _store(
        persist,
        ttsChapterFileStem(3),
        TtsChapterManifest(
          section: 3,
          keys: <String>[changed.keys.first, 'other voice'],
          durationsMs: changed.durationsMs,
          pausePreset: changed.pausePreset,
          loudnorm: false,
          gapsMs: changed.gapsMs,
        ),
      );
      final Map<int, String?> got = reuse(persist, work, const <int>{});
      expect(got[2], 'tts_s0002');
      expect(got[3], isNull);
    });
  });

  group('existing audiobook classification', () {
    test('none / imported / generated', () {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final TtsStoredChapter one = _store(persist, 'tts_s0001', _manifest(1));
      final TtsStoredChapter three = _store(persist, 'tts_s0003', _manifest(3));
      final List<TtsStoredChapter> stored = <TtsStoredChapter>[one, three];
      expect(
        classifyTtsExistingAudiobook(audiobook: null, stored: stored).kind,
        TtsExistingAudiobookKind.none,
      );
      expect(
        classifyTtsExistingAudiobook(
          audiobook: Audiobook()
            ..bookKey = 'book'
            ..audioRoot = '/some/folder',
          stored: stored,
        ).kind,
        TtsExistingAudiobookKind.imported,
      );
      // 有一个文件不是带清单的章（用户导入的）：整本按导入的算。
      expect(
        classifyTtsExistingAudiobook(
          audiobook: Audiobook()
            ..bookKey = 'book'
            ..audioPaths = <String>[
              one.audioPath,
              p.join(persist.path, '02 imported.mp3'),
            ],
          stored: stored,
        ).kind,
        TtsExistingAudiobookKind.imported,
      );
      final TtsExistingAudiobook generated = classifyTtsExistingAudiobook(
        audiobook: Audiobook()
          ..bookKey = 'book'
          ..audioPaths = <String>[one.audioPath, three.audioPath],
        stored: stored,
      );
      expect(generated.kind, TtsExistingAudiobookKind.generated);
      expect(generated.sections, <int>{1, 3});
    });
  });

  group('merge plan', () {
    TtsExistingAudiobook generatedOf(List<TtsStoredChapter> chapters) =>
        classifyTtsExistingAudiobook(
          audiobook: Audiobook()
            ..bookKey = 'book'
            ..audioPaths = <String>[
              for (final TtsStoredChapter c in chapters) c.audioPath,
            ],
          stored: chapters,
        );

    test('keeps untouched chapters, replaces rendered ones, orders by '
        'section and remaps cue file indices', () {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final Directory work = Directory(p.join(tmp.path, 'work'));
      final TtsStoredChapter one = _store(persist, 'tts_s0001', _manifest(1));
      final TtsStoredChapter three = _store(persist, 'tts_s0003', _manifest(3));
      final TtsExistingAudiobook existing = generatedOf(<TtsStoredChapter>[
        one,
        three,
      ]);
      // 这次做第 2、3 章（任务内位置 0、1）。
      final TtsChapterCommitPlan plan = planTtsChapterCommit(
        existing: existing,
        existingCues: <AudioCue>[
          _cue(1, 0, 0, 500),
          _cue(1, 0, 600, 1000),
          _cue(3, 1, 0, 700),
        ],
        rendered: <TtsRenderedChapter>[
          _rendered(work, 2),
          _rendered(work, 3, runIndex: 1),
        ],
      );
      expect(plan.keptSections, <int>{1});
      expect(plan.replacesImported, isFalse);
      expect(plan.entries.map((TtsChapterCommitEntry e) => e.section), <int>[
        1,
        2,
        3,
      ]);
      expect(plan.entries[0].rendered, isFalse);
      expect(plan.entries[0].sourcePath, one.audioPath);
      expect(plan.entries[1].sourcePath, p.join(work.path, 'tts_s0002.m4a'));
      expect(plan.entries[2].sourcePath, p.join(work.path, 'tts_s0003.m4a'));
      // 保留章的 cue 原样（时间不变），文件下标换成新位置；旧的第 3 章 cue 不再出现。
      expect(
        plan.cues.map(
          (AudioCue c) => (c.chapterHref, c.audioFileIndex, c.startMs),
        ),
        <(String, int, int)>[
          ('c1.xhtml', 0, 0),
          ('c1.xhtml', 0, 600),
          ('c2.xhtml', 1, 100),
          ('c2.xhtml', 1, 1100),
          ('c3.xhtml', 2, 100),
          ('c3.xhtml', 2, 1100),
        ],
      );
      // 保留章的文件时长取清单（句音频 + 停顿）。
      expect(plan.fileDurationsMs.first, _manifest(1).fileDurationMs);
    });

    test('legacy manifest without gaps falls back to cue-derived duration', () {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final TtsStoredChapter one = _store(
        persist,
        'tts_000',
        _manifest(1, legacy: true),
      );
      final TtsChapterCommitPlan plan = planTtsChapterCommit(
        existing: generatedOf(<TtsStoredChapter>[one]),
        existingCues: <AudioCue>[_cue(1, 0, 0, 500), _cue(1, 0, 600, 1234)],
        rendered: const <TtsRenderedChapter>[],
      );
      expect(plan.fileDurationsMs, <int>[1234]);
    });

    test('an imported audiobook is replaced whole, never merged into', () {
      final Directory work = Directory(p.join(tmp.path, 'work'));
      final TtsChapterCommitPlan plan = planTtsChapterCommit(
        existing: const TtsExistingAudiobook.imported(),
        existingCues: <AudioCue>[_cue(1, 0, 0, 500)],
        rendered: <TtsRenderedChapter>[_rendered(work, 2)],
      );
      expect(plan.replacesImported, isTrue);
      expect(plan.keptSections, isEmpty);
      expect(plan.entries.map((TtsChapterCommitEntry e) => e.section), <int>[
        2,
      ]);
      expect(
        plan.cues.every((AudioCue c) => c.chapterHref == 'c2.xhtml'),
        true,
      );
    });

    test('the keep decision is the single source for studio and commit', () {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final TtsExistingAudiobook existing = generatedOf(<TtsStoredChapter>[
        _store(persist, 'tts_s0001', _manifest(1)),
        _store(persist, 'tts_s0003', _manifest(3)),
      ]);
      expect(ttsChaptersKeptByRun(existing, <int>{3, 4}), <int>{1});
      expect(ttsChaptersKeptByRun(existing, <int>{1, 2, 3, 4}), isEmpty);
      expect(
        ttsChaptersKeptByRun(const TtsExistingAudiobook.imported(), <int>{2}),
        isEmpty,
      );
    });

    test('merged health sums per-chapter verification', () {
      TtsChapterCommitEntry entry(int section, TtsChapterVerification? v) =>
          TtsChapterCommitEntry(
            section: section,
            sourcePath: 'x',
            manifest: _manifest(section, verification: v),
            cues: const <AudioCue>[],
            fileDurationMs: 0,
            rendered: true,
          );
      expect(
        ttsMergedHealth(<TtsChapterCommitEntry>[entry(1, null)]).reason,
        'tts render, not verified',
      );
      final AudiobookHealth partial = ttsMergedHealth(<TtsChapterCommitEntry>[
        entry(1, const TtsChapterVerification(checked: 10, flagged: 1)),
        entry(2, const TtsChapterVerification(checked: 10, flagged: 3)),
        entry(3, null),
      ]);
      expect(partial.ratePct, 80);
      expect(
        partial.reason,
        '16/20 sentences passed ASR check (tts render); '
        '1 of 3 chapters not checked',
      );
    });

    test('verification of this run is written per chapter', () {
      final Directory work = Directory(p.join(tmp.path, 'work'));
      final TtsRenderedChapter two = _rendered(work, 2);
      // 校对时从识别结果补上的逐字时间也进清单。
      two.cues.first.tokenTiming = CueTokenTiming(
        tokens: <String>['x'],
        offsetsMs: <int>[7],
      );
      final List<TtsRenderedChapter> out = ttsRenderedWithVerification(
        <TtsRenderedChapter>[two],
        verified: true,
        flags: <TtsRenderFlag>[
          TtsRenderFlag(
            sentence: two.cues.first.sentenceIndex,
            similarity: 0.1,
            heard: 'x',
          ),
        ],
      );
      expect(out.single.manifest.verification?.checked, 2);
      expect(out.single.manifest.timings?.first?.offsetsMs, <int>[7]);
      expect(out.single.manifest.timings?.last, isNull);
      expect(out.single.manifest.verification?.flagged, 2);
      expect(
        ttsRenderedWithVerification(
          <TtsRenderedChapter>[two],
          verified: false,
          flags: const <TtsRenderFlag>[],
        ).single.manifest.verification,
        isNull,
      );
    });
  });

  group('commit to disk and database', () {
    late Directory docs;
    late FushiDatabase db;
    const String bookKey = _bookKey;

    setUp(() {
      docs = Directory(p.join(tmp.path, 'docs'))..createSync();
      AudiobookStorage.documentsRootResolver = () async => docs;
      db = FushiDatabase.forTesting(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
      AudiobookStorage.documentsRootResolver = null;
    });

    Future<void> seedAudiobook(List<String> paths, List<AudioCue> cues) async {
      final AudiobookRepository repo = AudiobookRepository(db);
      await repo.ensureAudiobook(bookKey);
      await repo.replaceAudio(bookKey: bookKey, audioPaths: paths);
      await repo.saveCues(bookKey: bookKey, cues: cues);
    }

    Future<TtsChapterCommitPlan> planFor(
      Directory persist,
      List<TtsRenderedChapter> rendered,
    ) async {
      final TtsExistingAudiobook existing = await readTtsExistingAudiobook(
        db: db,
        bookKey: bookKey,
        persistDir: persist,
      );
      return planTtsChapterCommit(
        existing: existing,
        existingCues: existing.isGenerated
            ? await AudiobookRepository(db).cuesForBook(bookKey)
            : const <AudioCue>[],
        rendered: rendered,
      );
    }

    test('legacy library: kept chapters are renamed to section-keyed '
        'files without re-rendering, rendered chapter merged in', () async {
      final Directory persist = await AudiobookStorage.ensurePersistDir(
        bookKey,
      );
      final Directory work = Directory(p.join(tmp.path, 'work'));
      // 旧版本做的 {1,3}：tts_000 = 第 1 章，tts_001 = 第 3 章。
      final TtsStoredChapter one = _store(
        persist,
        'tts_000',
        _manifest(1),
        bytes: <int>[11],
      );
      final TtsStoredChapter three = _store(
        persist,
        'tts_001',
        _manifest(3),
        bytes: <int>[33],
      );
      await seedAudiobook(
        <String>[one.audioPath, three.audioPath],
        <AudioCue>[_cue(1, 0, 0, 500), _cue(3, 1, 0, 700)],
      );

      final TtsChapterCommitPlan plan = await planFor(
        persist,
        <TtsRenderedChapter>[_rendered(work, 2)],
      );
      expect(plan.keptSections, <int>{1, 3});
      final List<String> landed = await commitTtsChapterPlan(
        db: db,
        bookKey: bookKey,
        title: 'Book',
        author: null,
        persistDir: persist,
        workDir: work,
        plan: plan,
      );

      expect(landed.map(p.basename), <String>[
        'tts_s0001.m4a',
        'tts_s0002.m4a',
        'tts_s0003.m4a',
      ]);
      // 保留的章是原来的音频（改名，不重做）。
      expect(File(landed[0]).readAsBytesSync(), <int>[11]);
      expect(File(landed[1]).readAsBytesSync(), <int>[2, 2, 2]);
      expect(File(landed[2]).readAsBytesSync(), <int>[33]);
      final List<String> onDisk = <String>[
        for (final FileSystemEntity e in persist.listSync())
          if (e is File) p.basename(e.path),
      ]..sort();
      expect(onDisk, <String>[
        'tts_audiobook.srt',
        'tts_s0001.m4a',
        'tts_s0001.tts-chapter.json',
        'tts_s0002.m4a',
        'tts_s0002.tts-chapter.json',
        'tts_s0003.m4a',
        'tts_s0003.tts-chapter.json',
      ]);

      final Audiobook? row = await AudiobookRepository(
        db,
      ).registrationForBook(bookKey);
      expect(row!.audioPaths, landed);
      final List<AudioCue> cues = await AudiobookRepository(
        db,
      ).cuesForBook(bookKey);
      expect(
        <(String, int)>{
          for (final AudioCue c in cues) (c.chapterHref, c.audioFileIndex),
        },
        <(String, int)>{('c1.xhtml', 0), ('c2.xhtml', 1), ('c3.xhtml', 2)},
      );
      final SrtBookRow? paired = await db.getSrtBookByBookKey(bookKey);
      expect(paired, isNotNull);
      expect(rootRegistry.localPathsOrEmpty(paired!.audioPathsJson!), landed);
      // 下一次再读：整本都是按章命名的制作成品。
      final TtsExistingAudiobook again = await readTtsExistingAudiobook(
        db: db,
        bookKey: bookKey,
        persistDir: persist,
      );
      expect(again.isGenerated, isTrue);
      expect(again.sections, <int>{1, 2, 3});
      expect(again.chapters.every((TtsStoredChapter c) => c.canonical), isTrue);
    });

    test(
      'imported audiobook: replaced whole by the generated chapters',
      () async {
        final Directory persist = await AudiobookStorage.ensurePersistDir(
          bookKey,
        );
        final Directory work = Directory(p.join(tmp.path, 'work'));
        final File imported = File(p.join(persist.path, '01 chapter.mp3'))
          ..writeAsBytesSync(<int>[7]);
        await seedAudiobook(
          <String>[imported.path],
          <AudioCue>[_cue(1, 0, 0, 500)],
        );

        final TtsChapterCommitPlan plan = await planFor(
          persist,
          <TtsRenderedChapter>[_rendered(work, 2)],
        );
        expect(plan.replacesImported, isTrue);
        final List<String> landed = await commitTtsChapterPlan(
          db: db,
          bookKey: bookKey,
          title: 'Book',
          author: null,
          persistDir: persist,
          workDir: work,
          plan: plan,
        );
        expect(landed.map(p.basename), <String>['tts_s0002.m4a']);
        expect(imported.existsSync(), isFalse);
        final List<AudioCue> cues = await AudiobookRepository(
          db,
        ).cuesForBook(bookKey);
        expect(cues.every((AudioCue c) => c.chapterHref == 'c2.xhtml'), isTrue);
      },
    );

    // BUG-6374：渲染期间后台同步把 host 的新版本拉了下来。
    group('渲染期间被同步拉取', () {
      Future<List<String>> land(
        FushiDatabase into,
        String run,
        List<int> sections, {
        String? replaces,
      }) => landTtsRenderedChapters(
        db: into,
        bookKey: bookKey,
        title: 'Book',
        author: null,
        workDir: Directory(p.join(tmp.path, run)),
        rendered: <TtsRenderedChapter>[
          for (int i = 0; i < sections.length; i++)
            _rendered(
              Directory(p.join(tmp.path, run)),
              sections[i],
              runIndex: i,
            ),
        ],
        replaces: replaces,
      );

      /// 另一台设备做好 [sections] 之后打出来的包。
      Future<File> hostPackage(List<int> sections) async {
        final Directory hostDocs = Directory(p.join(tmp.path, 'host_docs'))
          ..createSync();
        final FushiDatabase host = FushiDatabase.forTesting(
          NativeDatabase.memory(),
        );
        AudiobookStorage.documentsRootResolver = () async => hostDocs;
        try {
          await land(host, 'host_work', sections);
          return await SyncAssetPackageService(
            db: host,
          ).exportAudioDatabasePackage(
            bookKey: bookKey,
            srtBookUid: (await host.getSrtBookByBookKey(bookKey))!.uid,
            outputFile: File(p.join(tmp.path, 'host.fushiaudio')),
          );
        } finally {
          AudiobookStorage.documentsRootResolver = () async => docs;
          await host.close();
        }
      }

      String installRoot() => p.join(tmp.path, 'support', 'audiobooks');

      Future<void> pull(File package) =>
          SyncAssetPackageService(db: db).importAudioDatabasePackage(
            packageFile: package,
            audioDatabaseRoot: Directory(installRoot()),
            bookKeyOverride: bookKey,
          );

      Future<Set<String>> hrefs() async => <String>{
        for (final AudioCue c in await AudiobookRepository(
          db,
        ).cuesForBook(bookKey))
          c.chapterHref,
      };

      test('拉来的也是制作成品：与新做的章合并，一章不丢，断点还在原处', () async {
        await land(db, 'work_a', <int>[1, 2]);
        // 排第 4 章时现有的是 1–2 章；渲染途中 host 那份（1–3 章）被拉了下来。
        await pull(await hostPackage(<int>[1, 2, 3]));
        final Directory persist = await AudiobookStorage.persistDirOf(bookKey);
        final TtsExistingAudiobook pulled = await readTtsExistingAudiobook(
          db: db,
          bookKey: bookKey,
          persistDir: persist,
        );
        expect(pulled.isGenerated, isTrue, reason: '章清单随包走');
        expect(pulled.sections, <int>{1, 2, 3});
        final List<AudioCue> before = await AudiobookRepository(
          db,
        ).cuesForBook(bookKey);
        final int inChapter2 =
            audiobookFileDurationsFromCues(before).first + 300;
        await AudiobookStateStore(db).recordLocalPosition(bookKey, inChapter2);

        final List<String> landed = await land(db, 'work_b', <int>[4]);

        expect(landed.map(p.basename), <String>[
          for (final int s in <int>[1, 2, 3, 4]) '${ttsChapterFileStem(s)}.m4a',
        ]);
        for (int i = 0; i < landed.length; i++) {
          expect(File(landed[i]).readAsBytesSync(), <int>[i + 1, i + 1, i + 1]);
        }
        expect(await hrefs(), <String>{
          'c1.xhtml',
          'c2.xhtml',
          'c3.xhtml',
          'c4.xhtml',
        });
        expect(
          (await AudiobookStateStore(db).position(bookKey)).positionMs,
          inChapter2,
        );
        final TtsExistingAudiobook now = await readTtsExistingAudiobook(
          db: db,
          bookKey: bookKey,
          persistDir: persist,
        );
        expect(now.sections, <int>{1, 2, 3, 4});
        expect((await db.getAudiobookByBookKey(bookKey))!.audioRoot, isNull);
      });

      test('拉来的合不进去（没有章清单）：任务失败，不整组替换；重试才替换', () async {
        await land(db, 'work_a', <int>[1, 2]);
        await pull(await hostPackage(<int>[1, 2, 3]));
        for (final FileSystemEntity e in Directory(
          installRoot(),
        ).listSync(recursive: true)) {
          if (e.path.endsWith(kTtsPersistedManifestSuffix)) e.deleteSync();
        }
        final List<StoredPathElement>? registered =
            (await db.getAudiobookByBookKey(bookKey))!.audioPathsJson;

        await expectLater(
          land(db, 'work_b', <int>[4]),
          throwsA(
            isA<TtsRenderFailure>().having(
              (TtsRenderFailure e) => e.code,
              'code',
              kTtsAudiobookChangedCode,
            ),
          ),
        );
        expect(
          (await db.getAudiobookByBookKey(bookKey))!.audioPathsJson,
          registered,
        );
        expect(await hrefs(), <String>{'c1.xhtml', 'c2.xhtml', 'c3.xhtml'});
        expect(
          rootRegistry
              .localPathsOrEmpty(registered!)
              .every((String path) => File(path).existsSync()),
          isTrue,
        );

        // 用户看过说明后重试：前提换成现在这一份，才整组替换。
        final String? replaces = await ttsReplacedAudiobook(
          db: db,
          bookKey: bookKey,
          persistDir: await AudiobookStorage.persistDirOf(bookKey),
        );
        expect(replaces, isNotNull);
        await land(db, 'work_c', <int>[4], replaces: replaces);
        expect(await hrefs(), <String>{'c4.xhtml'});
      });

      test('计划做好之后登记又换了：写库前核对出来，什么都不改', () async {
        await land(db, 'work_a', <int>[1, 2]);
        final Directory persist = await AudiobookStorage.persistDirOf(bookKey);
        final String registration = await ttsRegistrationStamp(db, bookKey);
        final TtsChapterCommitPlan plan = await planFor(
          persist,
          <TtsRenderedChapter>[
            _rendered(Directory(p.join(tmp.path, 'work_b')), 4),
          ],
        );
        await pull(await hostPackage(<int>[1, 2, 3]));
        await expectLater(
          commitTtsChapterPlan(
            db: db,
            bookKey: bookKey,
            title: 'Book',
            author: null,
            persistDir: persist,
            workDir: Directory(p.join(tmp.path, 'work_b')),
            plan: plan,
            registration: registration,
          ),
          throwsA(isA<TtsRenderFailure>()),
        );
        expect(await hrefs(), <String>{'c1.xhtml', 'c2.xhtml', 'c3.xhtml'});
      });
    });
  });

  group('unvoiced backfill re-renders only the affected chapters (bug 4)', () {
    TtsExistingAudiobook generated(Directory persist) {
      final List<TtsStoredChapter> chapters = <TtsStoredChapter>[
        for (final int s in <int>[1, 2, 3])
          _store(
            persist,
            ttsChapterFileStem(s),
            _manifest(s, presetId: 'voiceA'),
          ),
      ];
      return classifyTtsExistingAudiobook(
        audiobook: Audiobook()
          ..bookKey = 'book'
          ..audioPaths = <String>[
            for (final TtsStoredChapter c in chapters) c.audioPath,
          ],
        stored: chapters,
      );
    }

    TtsRenderJob job(List<int> sections, String presetId) => TtsRenderJob(
      id: 'j',
      bookKey: 'book',
      title: 'T',
      presetId: presetId,
      sections: sections,
      verify: false,
      createdAt: 0,
      updatedAt: 0,
      pausePreset: 'long',
      normalizeLoudness: true,
    );

    test('no job record: the chapter of the filled line, never the whole '
        'book', () {
      final TtsBackfillRender? render = planTtsBackfillRender(
        existing: generated(Directory(p.join(tmp.path, 'persist'))),
        filled: <TtsPlanSentence>[_plan[2]],
        last: null,
        fallbackPresetId: 'active',
      );
      expect(render, isNotNull);
      expect(render!.sections, <int>[2]);
      expect(render.presetId, 'voiceA');
      expect(render.pausePreset, TtsPausePreset.standard.name);
      expect(render.normalizeLoudness, isFalse);
    });

    test('an unrelated later job (other chapters, other voice) is ignored', () {
      final TtsBackfillRender? render = planTtsBackfillRender(
        existing: generated(Directory(p.join(tmp.path, 'persist'))),
        filled: <TtsPlanSentence>[_plan[2], _plan[3], _plan[5]],
        last: job(<int>[4], 'voiceB'),
        fallbackPresetId: 'active',
      );
      expect(render!.sections, <int>[2, 3]);
      expect(render.presetId, 'voiceA');
    });

    test('nothing generated to fill in: no render job', () {
      expect(
        planTtsBackfillRender(
          existing: const TtsExistingAudiobook.imported(),
          filled: <TtsPlanSentence>[_plan[2]],
          last: null,
          fallbackPresetId: 'active',
        ),
        isNull,
      );
      expect(
        planTtsBackfillRender(
          existing: generated(Directory(p.join(tmp.path, 'persist'))),
          filled: const <TtsPlanSentence>[],
          last: null,
          fallbackPresetId: 'active',
        ),
        isNull,
      );
    });

    test('regenerate selected: only the chapters of the chosen sentences', () {
      expect(ttsSectionsOfSentences(_plan, <int>{5, 0, 4, 99}), <int>[1, 3]);
    });
  });

  group('studio chapter state and default selection', () {
    test('only chapters without audio are preselected', () {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final TtsStoredChapter one = _store(persist, 'tts_s0001', _manifest(1));
      final TtsStoredChapter three = _store(persist, 'tts_s0003', _manifest(3));
      final TtsExistingAudiobook existing = classifyTtsExistingAudiobook(
        audiobook: Audiobook()
          ..bookKey = 'book'
          ..audioPaths = <String>[one.audioPath, three.audioPath],
        stored: <TtsStoredChapter>[one, three],
      );
      expect(
        ttsStudioDefaultSelection(
          sections: <int>[1, 2, 3, 4],
          existing: existing,
        ),
        <int>{2, 4},
      );
      expect(
        ttsStudioDefaultSelection(
          sections: <int>[1, 2, 3, 4],
          existing: const TtsExistingAudiobook.imported(),
        ),
        <int>{1, 2, 3, 4},
      );

      final Map<int, TtsChapterAudioState> states = ttsChapterAudioStates(
        existing: existing,
        sections: <int>[1, 2, 3, 4],
        upToDate: (TtsStoredChapter c) => c.section == 1,
      );
      expect(states, <int, TtsChapterAudioState>{
        1: TtsChapterAudioState.ready,
        2: TtsChapterAudioState.none,
        3: TtsChapterAudioState.stale,
        4: TtsChapterAudioState.none,
      });
      expect(
        ttsStudioChapterAudioState(
          existing: existing,
          states: states,
          section: 3,
        ),
        TtsChapterAudioState.stale,
      );
      expect(
        ttsChapterAudioStateText(TtsChapterAudioState.stale),
        t.audiobook_studio_chapter_audio_stale,
      );
      // 导入的有声书不按章显示。
      expect(
        ttsStudioChapterAudioState(
          existing: const TtsExistingAudiobook.imported(),
          states: const <int, TtsChapterAudioState>{},
          section: 1,
        ),
        isNull,
      );
    });
  });

  group('export of a merged partial audiobook', () {
    test('chapter markers follow the merged files, gaps in coverage are '
        'simply absent', () {
      final Directory persist = Directory(p.join(tmp.path, 'persist'));
      final Directory work = Directory(p.join(tmp.path, 'work'));
      final TtsStoredChapter one = _store(persist, 'tts_s0001', _manifest(1));
      // 已有第 1 章，这次做第 4 章：第 2、3 章没有音频。
      final TtsChapterCommitPlan plan = planTtsChapterCommit(
        existing: classifyTtsExistingAudiobook(
          audiobook: Audiobook()
            ..bookKey = 'book'
            ..audioPaths = <String>[one.audioPath],
          stored: <TtsStoredChapter>[one],
        ),
        existingCues: <AudioCue>[_cue(1, 0, 100, 900), _cue(1, 0, 1100, 1900)],
        rendered: <TtsRenderedChapter>[_rendered(work, 4)],
      );
      final List<int> durations = plan.fileDurationsMs;
      final int total = durations.fold(0, (int a, int b) => a + b);
      final List<AudioCue> timeline = ttsCuesOnSingleTimeline(
        plan.cues,
        fileDurationsMs: durations,
      );
      final List<AudiobookExportChapter> chapters =
          buildAudiobookExportChapters(
            timelineCues: timeline,
            totalMs: total,
            titleFor: (String href) => 'Title $href',
            fallbackTitle: 'Book',
          );
      expect(chapters.map((AudiobookExportChapter c) => c.title), <String>[
        'Title c1.xhtml',
        'Title c4.xhtml',
      ]);
      expect(chapters[0].startMs, 0);
      // 第 4 章从第 1 章文件结束处开始（含第 1 章的章尾停顿）。
      expect(chapters[1].startMs, durations[0] + 100);
      expect(chapters[1].endMs, total);
    });
  });
}
