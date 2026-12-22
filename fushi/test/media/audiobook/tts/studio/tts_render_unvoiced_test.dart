import 'dart:async';
import 'dart:io';

import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/render/tts_unvoiced.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 制作流程里没配上音的句子：占位、记账、熔断，以及沿用已入库章的清单。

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

TtsUnvoicedLine _fail(String lineId, {String code = 'network'}) =>
    TtsUnvoicedLine(
      planIndex: 0,
      lineId: lineId,
      text: 'こんにちは',
      voice: 'v1',
      code: code,
    );

void main() {
  group('per-line failure classification', () {
    test('engine failures become placeholders, cancel and others do not', () {
      expect(
        ttsFailureIsPerLine(const TtsFailure(TtsFailureCode.rejected)),
        isTrue,
      );
      expect(
        ttsFailureIsPerLine(const TtsFailure(TtsFailureCode.network)),
        isTrue,
      );
      expect(
        ttsFailureIsPerLine(const TtsFailure(TtsFailureCode.cancelled)),
        isFalse,
      );
      expect(
        ttsFailureIsPerLine(
          const TtsFailure.unsupportedParameter(param: 'instructions'),
        ),
        isFalse,
      );
      expect(
        ttsFailureIsPerLine(const TtsFailure(TtsFailureCode.quotaExceeded)),
        isFalse,
      );
      expect(
        ttsFailureIsPerLine(
          const TtsFailure(TtsFailureCode.irodoriServerNeedsV5),
        ),
        isFalse,
      );
      expect(ttsFailureIsPerLine(const FileSystemException('x')), isFalse);
      expect(ttsFailureIsPerLine(StateError('bug')), isFalse);
    });

    test(
      'every failure code has a declared scope that decides placeholders',
      () {
        const Set<TtsFailureCode> taskLevel = <TtsFailureCode>{
          TtsFailureCode.notConfigured,
          TtsFailureCode.unauthorized,
          TtsFailureCode.rateLimited,
          TtsFailureCode.unsupportedParameter,
          TtsFailureCode.irodoriServerNeedsV5,
          // 本机托管服务起不来：每一句都一样（BUG-6286）。
          TtsFailureCode.localServiceUnavailable,
          TtsFailureCode.quotaExceeded,
          TtsFailureCode.planRequired,
          TtsFailureCode.cancelled,
        };
        for (final TtsFailureCode code in TtsFailureCode.values) {
          expect(
            ttsFailureIsPerLine(TtsFailure(code)),
            !taskLevel.contains(code),
            reason: '${code.name}: 任务级失败不能写静音占位，单句失败可以',
          );
        }
      },
    );

    test('codes recorded in the ledger', () {
      expect(
        ttsUnvoicedCode(const TtsFailure(TtsFailureCode.rejected, 'bad')),
        'rejected',
      );
      expect(
        ttsUnvoicedDetail(const TtsFailure(TtsFailureCode.busy, 'd')),
        'd',
      );
      expect(
        ttsUnvoicedCode(const TtsRenderFailure('voice_missing')),
        'voice_missing',
      );
      expect(ttsUnvoicedCode(StateError('x')), 'internal');
    });
  });

  group('TtsVoiceBreaker', () {
    test(
      'trips only after a streak with no success of that voice in between',
      () {
        final TtsVoiceBreaker breaker = TtsVoiceBreaker(threshold: 3);
        expect(breaker.recordFailure('a'), isFalse);
        expect(breaker.recordFailure('a'), isFalse);
        breaker.recordSuccess('a');
        expect(breaker.streakOf('a'), 0);
        expect(breaker.recordFailure('a'), isFalse);
        expect(breaker.recordFailure('a'), isFalse);
        expect(breaker.recordFailure('a'), isTrue);
      },
    );

    test('another voice succeeding does not reset a dead voice', () {
      final TtsVoiceBreaker breaker = TtsVoiceBreaker(threshold: 3);
      for (int i = 0; i < 2; i++) {
        expect(breaker.recordFailure('dead'), isFalse);
        breaker.recordSuccess('alive');
      }
      expect(breaker.recordFailure('dead'), isTrue);
      expect(breaker.streakOf('alive'), 0);
    });
  });

  group('placeholder durations', () {
    test('voiced keep measured time, placeholders get the estimate', () {
      final List<int> durations = ttsChapterDurationsWithPlaceholders(
        placeholder: const <bool>[false, true, false],
        voicedDurationsMs: const <int>[1200, 900],
        texts: const <String>['a', 'あいうえお', 'b'],
      );
      expect(durations, <int>[1200, estimatePlaceholderMs('あいうえお'), 900]);
    });

    test('mismatched mask is a programming error', () {
      expect(
        () => ttsChapterDurationsWithPlaceholders(
          placeholder: const <bool>[true],
          voicedDurationsMs: const <int>[100],
          texts: const <String>['a'],
        ),
        throwsArgumentError,
      );
    });

    test('placeholder keys never match the expected chapter keys', () {
      const TtsChapterManifest manifest = TtsChapterManifest(
        section: 1,
        keys: <String>['k1', '${kTtsPlaceholderKeyPrefix}k2'],
        durationsMs: <int>[100, 800],
        pausePreset: 'standard',
        loudnorm: true,
      );
      expect(ttsPlaceholderManifestKey('k2'), '${kTtsPlaceholderKeyPrefix}k2');
      // 重跑时期望键里没有前缀：含占位的章不会被当作已完成跳过。
      expect(
        manifest.matches(
          1,
          const <String>['k1', 'k2'],
          pausePreset: 'standard',
          loudnorm: true,
          gapsMs: const <int>[800, 600, 2000],
          legacyGapsMs: const <int>[800, 600, 2000],
        ),
        isFalse,
      );
    });
  });

  group('spoken text and line identity', () {
    test('typed say overrides the planned reading', () {
      final TtsCast cast = TtsCast();
      final TtsPlanSentence s = _s(2, 40, '本文');
      expect(ttsSentenceSpokenText(cast, s), '本文');
      cast.setLineOverrides(2, 40, voice: null, say: 'ほんぶん');
      expect(ttsSentenceSpokenText(cast, s), 'ほんぶん');
      expect(ttsSentenceLineId(s), ttsLineKey(2, 40));
    });
  });

  group('reconcileTtsVoicingLedger', () {
    test('records failures, resolves rendered lines, drops dead lines', () {
      final CastVoicingLedger ledger = CastVoicingLedger();
      ledger.recordFailure(
        lineId: '1:0',
        text: 'a',
        voice: 'v1',
        code: 'network',
      );
      ledger.recordFailure(
        lineId: '2:0',
        text: 'b',
        voice: 'v1',
        code: 'network',
      );
      ledger.recordFailure(
        lineId: '9:0',
        text: 'gone',
        voice: 'v1',
        code: 'network',
      );
      reconcileTtsVoicingLedger(
        ledger: ledger,
        // 本次渲染了第 1、3 章：1:0 这次配上了，3:5 失败；第 2 章没渲染，原样保留。
        renderedLineIds: <String>{'1:0', '3:5'},
        liveLineIds: <String>{'1:0', '2:0', '3:5'},
        failures: <TtsUnvoicedLine>[_fail('3:5', code: 'rejected')],
      );
      expect(ledger.entries.keys, unorderedEquals(<String>['2:0', '3:5']));
      expect(ledger.entries['3:5']!.lastAttempt!.code, 'rejected');
      expect(ledger.entries['3:5']!.lastAttempt!.voice, 'v1');
      expect(
        ledger.entries['3:5']!.placeholderMs,
        estimatePlaceholderMs('こんにちは'),
      );
    });

    test('a failing line keeps accumulating attempts across renders', () {
      final CastVoicingLedger ledger = CastVoicingLedger();
      for (int i = 0; i < 2; i++) {
        reconcileTtsVoicingLedger(
          ledger: ledger,
          renderedLineIds: <String>{'1:0'},
          liveLineIds: <String>{'1:0'},
          failures: <TtsUnvoicedLine>[_fail('1:0')],
        );
      }
      expect(ledger.entries['1:0']!.attempts, hasLength(2));
    });
  });

  group('persisted chapter manifests', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('tts_persist_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test(
      'import writes sidecars, a new job adopts matching chapters',
      () async {
        final Directory persist = Directory(p.join(tmp.path, 'persist'))
          ..createSync();
        const TtsRenderChapter chapter = TtsRenderChapter(
          fileIndex: 0,
          section: 3,
          planIndices: <int>[0, 1],
        );
        const TtsChapterManifest manifest = TtsChapterManifest(
          section: 3,
          keys: <String>['a', 'b'],
          durationsMs: <int>[100, 200],
          pausePreset: 'standard',
          loudnorm: false,
        );
        // 持久目录里：本章成品（入库时由 syncAudioFiles 拷入）+ 一个旧章的孤儿清单。
        File(
          p.join(persist.path, '${chapter.stem}.m4a'),
        ).writeAsBytesSync(<int>[1, 2, 3]);
        final File stale = File(
          p.join(persist.path, 'tts_s0999$kTtsPersistedManifestSuffix'),
        )..writeAsStringSync('{}');

        await writeTtsPersistedManifests(
          persistDir: persist,
          manifests: <String, TtsChapterManifest>{chapter.stem: manifest},
        );
        expect(stale.existsSync(), isFalse);

        final TtsStoredChapter? read = ttsStoredChaptersBySection(
          readTtsStoredChapters(
            persist,
            manifestSuffix: kTtsPersistedManifestSuffix,
          ),
        )[3];
        expect(read, isNotNull);
        expect(read!.manifest.keys, <String>['a', 'b']);

        final Directory next = Directory(p.join(tmp.path, 'next'));
        await adoptTtsStoredChapter(read, next);
        final TtsStoredChapter? adopted = ttsStoredChaptersBySection(
          readTtsStoredChapters(next, manifestSuffix: kTtsWorkManifestSuffix),
        )[3];
        expect(adopted?.manifest.durationsMs, <int>[100, 200]);
        expect(
          File(p.join(next.path, '${chapter.stem}.m4a')).readAsBytesSync(),
          <int>[1, 2, 3],
        );
      },
    );

    test('no persisted audio means nothing to adopt', () async {
      File(
        p.join(tmp.path, 'tts_s0004$kTtsPersistedManifestSuffix'),
      ).writeAsStringSync(
        const TtsChapterManifest(
          section: 4,
          keys: <String>['a'],
          durationsMs: <int>[100],
          pausePreset: 'standard',
          loudnorm: false,
        ).encode(),
      );
      expect(
        readTtsStoredChapters(tmp, manifestSuffix: kTtsPersistedManifestSuffix),
        isEmpty,
      );
    });
  });

  group('纯标点句（「！」）', () {
    const List<String> keys = <String>['a', 'bang', 'c', 'bad'];

    test('成品里放静音，但不当成没配上：清单记真键，键序没变就沿用这章', () {
      expect(
        ttsChapterPlaceholderMask(
          keys: keys,
          failures: <String>{'bad'},
          silent: <String>{'bang'},
        ),
        <bool>[false, true, false, true],
      );
      final List<String> manifestKeys = ttsChapterManifestKeys(
        keys: keys,
        failures: <String>{'bad'},
      );
      expect(manifestKeys, <String>[
        'a',
        'bang',
        'c',
        ttsPlaceholderManifestKey('bad'),
      ]);

      // 只有纯标点句、没有失败句的章：重跑时与期望键序一致，直接沿用。
      final TtsChapterManifest clean = TtsChapterManifest(
        section: 1,
        keys: ttsChapterManifestKeys(keys: keys, failures: <String>{}),
        durationsMs: const <int>[100, 800, 100, 100],
        pausePreset: 'standard',
        loudnorm: false,
        gapsMs: const <int>[0, 0, 0, 0, 0],
      );
      expect(
        clean.matches(
          1,
          keys,
          pausePreset: 'standard',
          loudnorm: false,
          gapsMs: const <int>[0, 0, 0, 0, 0],
        ),
        isTrue,
      );
    });

    test('停顿长度按占位估算（纯标点 = 最短 0.8 秒）', () {
      expect(
        ttsChapterDurationsWithPlaceholders(
          placeholder: const <bool>[false, true],
          voicedDurationsMs: const <int>[1200],
          texts: const <String>['あいう', '「！」'],
        ),
        <int>[1200, 800],
      );
    });
  });

  test(
    'CastVoicingStore.update 与 reconcileTtsVoicingLedger 并发对账不丢失补回结果（BUG-6321）',
    () async {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'tts_voicing_reconcile_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final CastVoicingStore store = CastVoicingStore(tmp);
      const String bookKey = 'novel-1';
      await store.save(
        bookKey,
        CastVoicingLedger()
          ..recordFailure(
            lineId: '1:0',
            text: 'a',
            voice: 'v1',
            code: 'network',
          )
          ..recordFailure(
            lineId: '2:0',
            text: 'b',
            voice: 'v1',
            code: 'network',
          ),
      );

      final Completer<void> entered = Completer<void>();
      final Completer<void> release = Completer<void>();
      // 模拟补回与渲染结束后的 reconcile 并发落在同一账本上：
      final Future<CastVoicingLedger> backfillResolve = store.update(bookKey, (
        CastVoicingLedger fresh,
      ) async {
        entered.complete();
        await release.future;
        fresh.resolve('1:0');
      });
      await entered.future;
      final Future<CastVoicingLedger> renderReconcile = store.update(
        bookKey,
        (CastVoicingLedger fresh) => reconcileTtsVoicingLedger(
          ledger: fresh,
          renderedLineIds: const <String>{'3:0'},
          liveLineIds: const <String>{'1:0', '2:0', '3:0'},
          failures: <TtsUnvoicedLine>[_fail('3:0', code: 'rejected')],
        ),
      );
      release.complete();
      await Future.wait(<Future<CastVoicingLedger>>[
        backfillResolve,
        renderReconcile,
      ]);

      final CastVoicingLedger after = await store.load(bookKey);
      expect(after.entries.keys, unorderedEquals(<String>['2:0', '3:0']));
      expect(after.entries['3:0']!.lastAttempt!.code, 'rejected');
    },
  );
}
