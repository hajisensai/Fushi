import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart' show TestWidgetsFlutterBinding;
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_passes.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_run.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_unvoiced_backfill.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudiobookStorage;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/cast/cast_voice_assignment.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 小说有声书挂系列：声音写入层、改名、角色表学回；未配音补回的计划。

TtsPlanSentence _s(int section, int start, String text) => TtsPlanSentence(
  section: section,
  href: 'c$section.xhtml',
  text: text,
  spokenText: '$text。',
  matchStart: start,
  matchEnd: start + text.length,
  studyStart: start,
  studyEnd: start + text.length,
);

TtsCastLine _line(String speaker, {String? voice, String? say}) => TtsCastLine(
  speaker: speaker,
  source: TtsCastSource.user,
  voice: voice,
  say: say,
);

void main() {
  group('ttsPlanWithSubstitutions', () {
    test('显示文字与念法都过表；行键不变；空表原样返回', () {
      final TtsBookPlan plan = TtsBookPlan(<TtsPlanSentence>[
        _s(0, 0, 'セーラー服の子'),
        TtsPlanSentence(
          section: 0,
          href: 'c0.xhtml',
          text: '服を着た',
          spokenText: '服を着た',
          matchStart: 10,
          matchEnd: 14,
          studyStart: 10,
          studyEnd: 14,
          endsParagraph: true,
        ),
      ]);
      expect(
        identical(
          ttsPlanWithSubstitutions(
            plan,
            const <CastTextSubstitution>[],
            cast: TtsCast(),
            roster: kTtsNoSeriesRoster,
          ),
          plan,
        ),
        isTrue,
      );
      final TtsBookPlan out = ttsPlanWithSubstitutions(
        plan,
        const <CastTextSubstitution>[
          CastTextSubstitution(source: 'セーラー服', replacement: '制服'),
          CastTextSubstitution(source: '服', replacement: 'ふく'),
          CastTextSubstitution(source: '子', replacement: 'こ', enabled: false),
        ],
        cast: TtsCast(),
        roster: kTtsNoSeriesRoster,
      );
      // 长的优先，一次扫描不重复替换；停用的不生效。
      expect(out.sentences[0].text, '制服の子');
      expect(out.sentences[0].spokenText, '制服の子。');
      expect(out.sentences[1].text, 'ふくを着た');
      expect(out.sentences[1].spokenText, 'ふくを着た');
      expect(out.sentences[1].matchStart, 10);
      expect(out.sentences[1].endsParagraph, isTrue);
    });

    test('人名读法只改念法，显示文字（cue / 制卡）不变（TW9ete_FHX）', () {
      final TtsBookPlan out = ttsPlanWithSubstitutions(
        TtsBookPlan(<TtsPlanSentence>[_s(0, 0, '祥子ちゃん、祥ちゃん')]),
        const <CastTextSubstitution>[
          CastTextSubstitution.name(written: '祥子', reading: 'さきこ'),
          CastTextSubstitution.name(written: '祥', reading: 'さき'),
        ],
        cast: TtsCast(),
        roster: kTtsNoSeriesRoster,
      );
      expect(out.sentences.single.text, '祥子ちゃん、祥ちゃん');
      expect(out.sentences.single.spokenText, 'さきこちゃん、さきちゃん。');
    });

    test('同一写法几个角色各有读法：按选角表里这一句记下的指代念（BUG-5271）', () {
      const List<CastTextSubstitution> table = <CastTextSubstitution>[
        CastTextSubstitution.name(
          written: '翼',
          reading: 'つばさ',
          character: '佐藤翼',
        ),
        CastTextSubstitution.name(
          written: '翼',
          reading: 'よく',
          character: '鈴木翼',
        ),
      ];
      final TtsCast cast = TtsCast()
        ..addLineNameRefs(0, 0, const <String, String>{'翼': '鈴木翼'})
        ..addLineNameRefs(0, 20, const <String, String>{'翼': '佐藤翼'});
      final TtsBookPlan out = ttsPlanWithSubstitutions(
        TtsBookPlan(<TtsPlanSentence>[
          _s(0, 0, '翼くんが来た'),
          _s(0, 20, '翼さんは笑った'),
          _s(0, 40, '翼くんは誰'),
        ]),
        table,
        cast: cast,
        roster: kTtsNoSeriesRoster,
      );
      // 旁白提到谁都有可能：只看这句指的是谁，不看说话人。
      expect(out.sentences[0].spokenText, 'よくくんが来た。');
      expect(out.sentences[1].spokenText, 'つばささんは笑った。');
      // 没判定的句子不套用任何一个角色的读法。
      expect(out.sentences[2].spokenText, '翼くんは誰。');
      expect(out.sentences[0].text, '翼くんが来た');
    });
  });

  group('setTtsCastVoice', () {
    test('series scope writes the profile and clears the book override', () {
      final TtsCast cast = TtsCast(voices: <String, String>{'アリス': 'book'});
      final SeriesCastProfile series = SeriesCastProfile(seriesKey: 's');
      final bool changed = setTtsCastVoice(
        cast: cast,
        series: series,
        speaker: 'アリス',
        presetId: 'v-series',
        scope: TtsVoiceScope.series,
      );
      expect(changed, isTrue);
      expect(series.voices.byCharacter['アリス'], 'v-series');
      expect(cast.voices.containsKey('アリス'), isFalse);
      expect(cast.voiceOf('アリス'), 'v-series');
      expect(cast.voiceInherited('アリス'), isTrue);
    });

    test('narrator goes to the series narration slot', () {
      final TtsCast cast = TtsCast();
      final SeriesCastProfile series = SeriesCastProfile(seriesKey: 's');
      setTtsCastVoice(
        cast: cast,
        series: series,
        speaker: kTtsNarrator,
        presetId: 'vn',
        scope: TtsVoiceScope.series,
      );
      expect(series.voices.narrationVoice, 'vn');
      expect(cast.voiceOf(kTtsNarrator), 'vn');
    });

    test('book scope (or no series) only touches the book', () {
      final TtsCast cast = TtsCast();
      final SeriesCastProfile series = SeriesCastProfile(
        seriesKey: 's',
        voices: CastVoiceAssignment(
          byCharacter: <String, String>{'ボブ': 'v-series'},
        ),
      );
      cast.series = series.voices;
      expect(
        setTtsCastVoice(
          cast: cast,
          series: series,
          speaker: 'ボブ',
          presetId: 'v-book',
          scope: TtsVoiceScope.book,
        ),
        isFalse,
      );
      expect(series.voices.byCharacter['ボブ'], 'v-series');
      expect(cast.voiceOf('ボブ'), 'v-book');
      expect(cast.voiceInherited('ボブ'), isFalse);
      // 清掉本书这一层：回落到系列。
      setTtsCastVoice(
        cast: cast,
        series: series,
        speaker: 'ボブ',
        presetId: null,
        scope: TtsVoiceScope.book,
      );
      expect(cast.voiceOf('ボブ'), 'v-series');

      final TtsCast solo = TtsCast();
      setTtsCastVoice(
        cast: solo,
        series: null,
        speaker: 'ボブ',
        presetId: 'v',
        scope: TtsVoiceScope.series,
      );
      expect(solo.voices['ボブ'], 'v');
    });
  });

  test('rename applies to the book and the series', () {
    final TtsCast cast = TtsCast(
      lines: <String, TtsCastLine>{'0:0': _line('昴')},
      roster: <String, TtsCastCharacter>{
        '昴': const TtsCastCharacter(name: '昴'),
      },
    );
    final SeriesCastProfile series = SeriesCastProfile(
      seriesKey: 's',
      roster: <String, TtsCastCharacter>{
        '昴': const TtsCastCharacter(name: '昴', gender: 'male'),
      },
      voices: CastVoiceAssignment(byCharacter: <String, String>{'昴': 'v1'}),
    );
    renameTtsCastSpeaker(cast: cast, series: series, from: '昴', to: 'スバル');
    expect(cast.lines['0:0']!.speaker, 'スバル');
    expect(series.roster.keys, <String>['スバル']);
    expect(series.roster['スバル']!.aliases, contains('昴'));
    expect(series.voices.byCharacter, <String, String>{'スバル': 'v1'});
  });

  test('roster seeds from the series and learns back new characters', () {
    final SeriesCastProfile series = SeriesCastProfile(
      seriesKey: 's',
      roster: <String, TtsCastCharacter>{
        'エミリア': const TtsCastCharacter(name: 'エミリア', gender: 'female'),
      },
    );
    final TtsCast cast = TtsCast();
    seedTtsRosterFromSeries(cast, series);
    expect(cast.roster.keys, <String>['エミリア']);
    // 本卷标注出新角色、并给老角色补了别名。
    cast.mergeRoster(<TtsCastCharacter>[
      const TtsCastCharacter(name: 'レム'),
      const TtsCastCharacter(name: 'エミリア', aliases: <String>['銀髪の少女']),
    ]);
    expect(learnTtsRosterIntoSeries(cast, series), isTrue);
    expect(series.roster.keys, unorderedEquals(<String>['エミリア', 'レム']));
    expect(series.roster['エミリア']!.aliases, <String>['銀髪の少女']);
    // 再学一次没有变化。
    expect(learnTtsRosterIntoSeries(cast, series), isFalse);
    expect(learnTtsRosterIntoSeries(cast, null), isFalse);
  });

  group('planTtsBackfill', () {
    final List<TtsPlanSentence> sentences = <TtsPlanSentence>[
      _s(1, 0, 'いち'),
      _s(1, 10, 'に'),
      _s(1, 20, 'さん'),
    ];

    CastVoicingLedger ledgerWith(Map<String, List<String?>> failedVoices) {
      final CastVoicingLedger ledger = CastVoicingLedger();
      failedVoices.forEach((String id, List<String?> voices) {
        for (final String? v in voices) {
          ledger.recordFailure(lineId: id, text: 'x', voice: v, code: 'net');
        }
      });
      return ledger;
    }

    test(
      'retry picks the first untried candidate (book first, then series)',
      () {
        final TtsCast cast = TtsCast(
          lines: <String, TtsCastLine>{'1:0': _line('アリス')},
          voices: <String, String>{'アリス': 'va'},
          retryVoices: <String>['r-book'],
        )..series = CastVoiceAssignment(retryVoices: <String>['r1', 'r2']);
        final TtsBackfillPlan plan = planTtsBackfill(
          cast: cast,
          ledger: ledgerWith(<String, List<String?>>{
            '1:0': <String?>['va', 'r-book'],
          }),
          sentences: sentences,
          requests: const <TtsBackfillRequest>[
            TtsBackfillRequest.retryNext('1:0'),
          ],
          defaultPresetId: 'd',
        );
        expect(plan.exhausted, isEmpty);
        final TtsBackfillAttempt a = plan.attempts.single;
        expect(a.presetId, 'r1');
        expect(a.voiceOverride, 'r1');
        expect(a.text, 'いち。');
        expect(a.sayOverride, isNull);
      },
    );

    test('retry with no untried candidate is reported as exhausted', () {
      final TtsCast cast = TtsCast(retryVoices: <String>['r1']);
      final TtsBackfillPlan plan = planTtsBackfill(
        cast: cast,
        ledger: ledgerWith(<String, List<String?>>{
          '1:10': <String?>['d', 'r1'],
        }),
        sentences: sentences,
        requests: const <TtsBackfillRequest>[
          TtsBackfillRequest.retryNext('1:10'),
        ],
        defaultPresetId: 'd',
      );
      expect(plan.attempts, isEmpty);
      expect(plan.exhausted, <String>['1:10']);
    });

    test('picked voice and typed text keep the other override', () {
      final TtsCast cast = TtsCast(
        lines: <String, TtsCastLine>{
          '1:0': _line('アリス', say: 'イチ'),
          '1:20': _line('アリス', voice: 'vx'),
        },
      );
      final TtsBackfillPlan plan = planTtsBackfill(
        cast: cast,
        ledger: ledgerWith(<String, List<String?>>{
          '1:0': <String?>['d'],
          '1:20': <String?>['vx'],
        }),
        sentences: sentences,
        requests: const <TtsBackfillRequest>[
          TtsBackfillRequest.voice('1:0', 'vp'),
          TtsBackfillRequest.say('1:20', '  サン  '),
        ],
        defaultPresetId: 'd',
      );
      final TtsBackfillAttempt voice = plan.attempts[0];
      expect(voice.presetId, 'vp');
      expect(voice.voiceOverride, 'vp');
      // 已经手动填写过的念法照用。
      expect(voice.text, 'イチ');
      expect(voice.sayOverride, 'イチ');
      final TtsBackfillAttempt say = plan.attempts[1];
      expect(say.presetId, 'vx');
      expect(say.voiceOverride, 'vx');
      expect(say.text, 'サン');
      expect(say.sayOverride, 'サン');
    });

    test('lines not in the ledger or no longer in the plan are ignored', () {
      final TtsBackfillPlan plan = planTtsBackfill(
        cast: TtsCast(),
        ledger: ledgerWith(<String, List<String?>>{
          '9:0': <String?>['d'],
        }),
        sentences: sentences,
        requests: const <TtsBackfillRequest>[
          TtsBackfillRequest.voice('9:0', 'v'),
          TtsBackfillRequest.voice('1:0', 'v'),
          TtsBackfillRequest.say('1:0', '   '),
        ],
        defaultPresetId: 'd',
      );
      expect(plan.attempts, isEmpty);
      expect(plan.exhausted, isEmpty);
    });
  });

  test('series run stops only on run-wide annotation failures', () {
    expect(ttsSeriesRunStopsOn('no_ai_provider'), isTrue);
    expect(ttsSeriesRunStopsOn('cancelled'), isTrue);
    expect(ttsSeriesRunStopsOn('bad_output'), isFalse);
    expect(
      TtsSeriesRunMode.both.annotates && TtsSeriesRunMode.both.renders,
      isTrue,
    );
    expect(TtsSeriesRunMode.annotate.renders, isFalse);
    expect(TtsSeriesRunMode.render.annotates, isFalse);
  });

  test('补回后队列此刻不收：带回原因，不当成补回失败', () async {
    final Directory tmp = await Directory.systemTemp.createTemp(
      'tts_backfill_q_',
    );
    String? admission = kTtsCastEditingCode;
    final TtsRenderQueue queue = TtsRenderQueue(
      store: File(p.join(tmp.path, 'jobs.json')),
      workRoot: Directory(p.join(tmp.path, 'work')),
      runner: _IdleRunner(),
      admission: (String _) => admission,
    );
    addTearDown(() async {
      await queue.close();
      queue.dispose();
      if (await tmp.exists()) await tmp.delete(recursive: true);
    });
    Future<String?> enqueue() => enqueueTtsBackfillRender(
      queue,
      bookKey: 'b1',
      title: 'B',
      render: (
        sections: <int>[1],
        presetId: 'v',
        pausePreset: 'standard',
        normalizeLoudness: true,
        opus: false,
        verify: false,
      ),
    );
    expect(await enqueue(), kTtsCastEditingCode);
    expect(queue.latestFor('b1'), isNull);
    admission = null;
    expect(await enqueue(), isNull);
    expect(queue.latestFor('b1')!.sections, <int>[1]);
  });

  group('并发写入选角表与未配音账本（BUG-6321）', () {
    test('backfillTtsUnvoiced 合成挂起期间并发写入账本失败 F 与选角表覆盖：双方增量都保留', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final Directory tmp = await Directory.systemTemp.createTemp(
        'tts_backfill_race_',
      );
      final FushiDatabase db = FushiDatabase.forTesting(
        NativeDatabase.memory(),
      );
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      AppPaths.debugDataRootReader = () async => tmp.path;
      final Future<Directory> Function()? prevDocs =
          AudiobookStorage.documentsRootResolver;
      AudiobookStorage.documentsRootResolver = () async =>
          Directory(p.join(tmp.path, 'docs'))..createSync(recursive: true);
      addTearDown(() async {
        AppPaths.debugDataRootReader = null;
        AudiobookStorage.documentsRootResolver = prevDocs;
        await db.close();
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      final Directory extractDir = Directory(p.join(tmp.path, 'epub'))
        ..createSync(recursive: true);
      _writeMinimalEpub(extractDir, <String>['最初の文です。二番目の文です。三番目の文です。']);
      const String bookKey = 'novel-race-1';
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: bookKey,
          title: 'Race Novel',
          epubPath: 'book.epub',
          extractDir: rootRegistry.toStored(extractDir.path),
          chapterCount: 1,
          chaptersJson: '[]',
          importedAt: 1000,
          format: const Value<String>('epub'),
        ),
      );

      final _BackfillHost host = _BackfillHost(
        database: db,
        databaseDirectory: Directory(p.join(tmp.path, 'db'))..createSync(),
        prefsRepo: prefs,
      );
      final TtsServices tts = TtsServices.of(prefs);
      await tts.store.savePresets(const <TtsVoicePreset>[
        TtsVoicePreset(id: 'v-default', providerId: 'edge', name: 'Default'),
        TtsVoicePreset(id: 'v-retry', providerId: 'edge', name: 'Retry'),
        TtsVoicePreset(id: 'v-other', providerId: 'edge', name: 'Other'),
      ]);
      await tts.store.setActivePresetId('v-default', selected: true);

      final ({EpubBookRow row, EpubBook book}) loaded =
          (await loadEpubForStudio(db, bookKey))!;
      final TtsBookPlan plan = await buildStudioPlan(loaded.book, tts);
      expect(plan.sentences.length, greaterThanOrEqualTo(3));
      final TtsPlanSentence line0 = plan.sentences[0];
      final TtsPlanSentence line1 = plan.sentences[1];
      final TtsPlanSentence line2 = plan.sentences[2];
      final String id0 = ttsSentenceLineId(line0);
      final String id1 = ttsSentenceLineId(line1);

      final CastVoicingStore voicingStore = ttsVoicingStoreFor(host);
      final TtsCastStore castStore = ttsCastStoreFor(host);
      await voicingStore.save(
        bookKey,
        CastVoicingLedger()..recordFailure(
          lineId: id0,
          text: line0.text,
          voice: 'v-default',
          code: 'network',
        ),
      );

      final Completer<void> inSynthesis = Completer<void>();
      final Completer<void> releaseSynthesis = Completer<void>();
      final Future<TtsBackfillResult> running = backfillTtsUnvoiced(
        appModel: host,
        bookKey: bookKey,
        requests: <TtsBackfillRequest>[
          TtsBackfillRequest.voice(id0, 'v-retry'),
        ],
        synthesize: (TtsBackfillAttempt attempt) async {
          if (!inSynthesis.isCompleted) inSynthesis.complete();
          await releaseSynthesis.future;
        },
      );

      await inSynthesis.future;

      // 补回期间占着这本书：标注与制作都不收，免得收尾时排不上重做。
      expect(ttsCastEditBlocker(bookKey), kTtsCastBackfillingCode);
      expect(ttsRenderAdmissionCode(bookKey), kTtsCastBackfillingCode);
      await expectLater(
        runTtsCastAiEdit(bookKey, () async {}),
        throwsA(
          isA<TtsCastEditBlocked>().having(
            (TtsCastEditBlocked e) => e.code,
            'code',
            kTtsCastBackfillingCode,
          ),
        ),
      );

      // 并发 1：渲染入库把另一句的失败 F 写入未配音账本。
      await voicingStore.update(
        bookKey,
        (CastVoicingLedger fresh) => reconcileTtsVoicingLedger(
          ledger: fresh,
          renderedLineIds: <String>{id1},
          liveLineIds: <String>{
            for (final TtsPlanSentence s in plan.sentences)
              ttsSentenceLineId(s),
          },
          failures: <TtsUnvoicedLine>[
            TtsUnvoicedLine(
              planIndex: 1,
              lineId: id1,
              text: line1.text,
              voice: 'v-default',
              code: 'rejected',
              detail: 'concurrent-F',
            ),
          ],
        ),
      );
      // 并发 2：制作台 / 别处给第三句写入单句覆盖。
      await castStore.update(bookKey, (TtsCast fresh) {
        fresh.setLineOverrides(
          line2.section,
          line2.matchStart,
          voice: 'v-other',
          say: 'さんばんめ',
        );
      });

      releaseSynthesis.complete();
      final TtsBackfillResult result = await running;
      expect(result.succeeded, 1);
      expect(result.failed, 0);
      expect(ttsCastEditBlocker(bookKey), isNull);

      // 反过来，选角表正被标注占着时补回一句都不试。
      await runTtsCastAiEdit(bookKey, () async {
        await expectLater(
          backfillTtsUnvoiced(
            appModel: host,
            bookKey: bookKey,
            requests: <TtsBackfillRequest>[
              TtsBackfillRequest.voice(id1, 'v-retry'),
            ],
            synthesize: (TtsBackfillAttempt attempt) async =>
                fail('must not synthesize'),
          ),
          throwsA(
            isA<TtsBackfillFailure>().having(
              (TtsBackfillFailure e) => e.code,
              'code',
              kTtsCastEditingCode,
            ),
          ),
        );
      });

      // 账本：id0 被补回销账，并发写入的失败 F (id1) 完整保留。
      final CastVoicingLedger ledgerAfter = await voicingStore.load(bookKey);
      expect(ledgerAfter.isPlaceholder(id0), isFalse);
      expect(ledgerAfter.isPlaceholder(id1), isTrue);
      expect(ledgerAfter.entries[id1]!.lastAttempt!.detail, 'concurrent-F');

      // 选角表：id0 的补回声音与 line2 的并发覆盖同时存在。
      final TtsCast castAfter = await castStore.load(bookKey);
      expect(castAfter.presetFor(line0.section, line0.matchStart), 'v-retry');
      expect(castAfter.presetFor(line2.section, line2.matchStart), 'v-other');
      expect(castAfter.sayFor(line2.section, line2.matchStart), 'さんばんめ');
    });

    test(
      'runTtsCastPasses 经 commit(store.update) 提交每章，不覆盖标注期间并发写进选角表的单句覆盖与种子',
      () async {
        final Directory tmp = await Directory.systemTemp.createTemp(
          'tts_annot_race_',
        );
        addTearDown(() async {
          if (await tmp.exists()) await tmp.delete(recursive: true);
        });
        final TtsCastStore store = TtsCastStore(tmp);
        const String bookKey = 'novel-annot-race';
        final List<TtsPlanSentence> sentences = <TtsPlanSentence>[
          _s(0, 0, 'スバルは振り返った。'),
          _s(0, 20, '「行くぞ」'),
        ];
        final TtsCast initial = await store.load(bookKey);
        bool injectedDuringLines = false;
        final TtsCast finalCast = await runTtsCastPasses(
          cast: initial,
          bySection: <int, List<TtsPlanSentence>>{0: sentences},
          todo: const <int>[0],
          substitutions: const <CastTextSubstitution>[],
          ask: (String system, String user) async {
            if (system.startsWith('You build the cast list')) {
              return (text: '[{"op":"add","name":"スバル"}]', truncated: false);
            }
            // 模拟第二遍请求模型期间，后台补回 / 制作台往磁盘选角表写了单句覆盖与种子。
            if (!injectedDuringLines) {
              injectedDuringLines = true;
              await store.update(bookKey, (TtsCast fresh) {
                fresh.setLineOverrides(0, 20, voice: 'v-backfill', say: 'いくぞ');
                fresh.setLineSeed(0, 20, 42);
                fresh.voices['スバル'] = 'v-subaru';
              });
            }
            return (text: '[{"i":2,"s":"スバル"}]', truncated: false);
          },
          commit: (void Function(TtsCast target) apply) =>
              store.update(bookKey, apply),
          onProgress: (int done, int total) {},
          isCancelled: () => false,
        );

        final TtsCast persisted = await store.load(bookKey);
        for (final TtsCast c in <TtsCast>[finalCast, persisted]) {
          expect(c.speakerOf(0, 20), 'スバル');
          expect(c.presetFor(0, 20), 'v-backfill');
          expect(c.sayFor(0, 20), 'いくぞ');
          expect(c.seedFor(0, 20), 42);
          expect(c.voices['スバル'], 'v-subaru');
        }
      },
    );
  });
}

void _writeMinimalEpub(Directory dir, List<String> chapters) {
  Directory(p.join(dir.path, 'META-INF')).createSync(recursive: true);
  Directory(p.join(dir.path, 'OEBPS')).createSync(recursive: true);
  File(p.join(dir.path, 'META-INF', 'container.xml')).writeAsStringSync(
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles>'
    '<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>'
    '</rootfiles>'
    '</container>',
  );
  final StringBuffer manifest = StringBuffer();
  final StringBuffer spine = StringBuffer();
  for (int i = 0; i < chapters.length; i++) {
    final String href = 'c$i.xhtml';
    manifest.writeln(
      '<item id="c$i" href="$href" media-type="application/xhtml+xml"/>',
    );
    spine.writeln('<itemref idref="c$i"/>');
    File(p.join(dir.path, 'OEBPS', href)).writeAsStringSync(
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<html xmlns="http://www.w3.org/1999/xhtml"><body>'
      '<p>${chapters[i]}</p>'
      '</body></html>',
    );
  }
  File(p.join(dir.path, 'OEBPS', 'content.opf')).writeAsStringSync(
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<package xmlns="http://www.idpf.org/2007/opf" version="3.0">'
    '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
    '<dc:title>Race Novel</dc:title>'
    '<dc:language>ja</dc:language>'
    '</metadata>'
    '<manifest>$manifest</manifest>'
    '<spine>$spine</spine>'
    '</package>',
  );
}

class _BackfillHost implements AudioProductionHost {
  _BackfillHost({
    required this.database,
    required this.databaseDirectory,
    required this.prefsRepo,
  });

  @override
  final FushiDatabase database;

  @override
  final Directory databaseDirectory;

  @override
  final PreferencesRepository prefsRepo;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _IdleRunner implements TtsRenderRunner {
  @override
  Future<({bool verified, List<TtsRenderFlag> flags})> run(
    TtsRenderJob job, {
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
  }) async => (verified: false, flags: const <TtsRenderFlag>[]);
}
