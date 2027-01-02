import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_controller.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/media/audiobook/tts/tts_read_along.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/kavita/kavita_api_registry.dart';
import 'package:fushi/src/media/kavita/kavita_book_binding.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/utils/components/fushi_mine_notice_stack.dart';
import 'package:fushi/src/utils/misc/jump_history.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/tts/providers/voicevox_tts_provider.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_resume_store.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';

import '../helpers/kavita_progress_dto.dart';
import '../helpers/driven_reader_page.dart';
import '../helpers/fake_just_audio.dart';

/// 每条用例都开一本真的阅读器页、按真时间等它的 IO 落定（[DrivenReaderPage.settle]），五到
/// 十几秒一条，全放一个文件要七八分钟。所以按排版模式和主题分成几个测试文件，各自调一次
/// [readerKavitaAdoptJumpTests]，能分到不同机器。
enum KavitaAdoptJump {
  /// 跟读、暂停、重开时采用服务器的章（三种排版模式各跑一遍）。
  adopting,

  /// 采用之后换章、朗读、单图片章（三种排版模式各跑一遍）。
  chapters,

  /// 与排版模式无关的开书情形，只跑一遍。
  anyMode,
}

/// 不分排版模式的几种开书情形。
void main() => readerKavitaAdoptJumpTests(KavitaAdoptJump.anyMode);

/// 有声书正在跟读时采用 Kavita 的进度：正文过去了、音频还留在旧章的话，念到下一句就把正文
/// 拉回旧章，再把旧章推上去，盖掉用户刚选的那一边。
void readerKavitaAdoptJumpTests(KavitaAdoptJump part, {ReaderViewMode? mode}) {
  late _Kavita server;
  late File audio;

  // [TtsServices] 是进程内单例、绑第一份偏好仓：先绑一份整个文件共用的，不然它拿着上一条
  // 用例已关掉的库。
  late FushiDatabase voicePrefsDb;
  late TtsPresetStore voices;
  setUpAll(() async {
    voicePrefsDb = FushiDatabase.forTesting(NativeDatabase.memory());
    final PreferencesRepository prefs = PreferencesRepository(voicePrefsDb);
    await prefs.loadFromDb();
    voices = TtsServices.of(prefs).store;
  });
  tearDownAll(() => voicePrefsDb.close());

  /// 给听书入口配一个声音，用完撤掉。它连的是假 Kavita，什么也合成不出来：用例只推播放
  /// 位置，不听声音。
  Future<void> configureVoice() async {
    await voices.savePresets(<TtsVoicePreset>[
      TtsVoicePreset(
        id: 'v',
        providerId: SharevoxTtsDescriptor.providerId,
        name: 'v',
        params: <String, String>{
          VoicevoxCompatibleTtsDescriptor.endpointKey: server.config.serverUrl
              .toString(),
          VoicevoxCompatibleTtsDescriptor.speakerKey: '1',
        },
      ),
    ]);
    await voices.setActivePresetId('v', selected: true);
    addTearDown(() async {
      await voices.setActivePresetId(null, selected: false);
      await voices.savePresets(const <TtsVoicePreset>[]);
    });
  }

  // 每句 10 秒；第 4 章（下标）是服务器那一侧停着的章。
  // 一句十分钟：在播时 just_audio 按真实时钟往前推位置，句子短了，慢机器上两步之间音频就自己
  // 念进下一章。
  const int kSentenceMs = 600000;
  List<AudioCue> cues({required bool serverChapterHasCues, int from = 2}) =>
      <AudioCue>[
        for (final (int i, (int section, int from)) in <(int, int)>[
          if (from == 2) ...<(int, int)>[(2, 0), (2, 10)],
          (3, 0),
          (3, 10),
          (3, 20),
          if (serverChapterHasCues) ...<(int, int)>[(4, 0), (4, 10), (4, 20)],
        ].indexed)
          AudioCue()
            ..bookKey = 'k'
            ..chapterHref = 'c$section.xhtml'
            ..sentenceIndex = i
            ..textFragmentId = SubtitleRematchCodec.encodeHit(
              sectionIndex: section,
              normCharStart: from,
              normCharEnd: from + 10,
            )
            ..text = '字' * 10
            ..startMs = i * kSentenceMs
            ..endMs = (i + 1) * kSentenceMs
            ..audioFileIndex = 0,
      ];

  Future<void> seed(
    FushiDatabase db,
    PreferencesRepository prefs, {
    required bool serverChapterHasCues,
    int at = 2,
    bool withAudiobook = true,
  }) async {
    server = await _Kavita.start(page: at);
    await prefs.setKavitaServers(<KavitaServerConfig>[server.config]);
    await (db.update(db.epubBooks)..where((t) => t.bookKey.equals('k'))).write(
      EpubBooksCompanion(
        sourceMetadata: Value<String?>(
          KavitaBookBinding(
            serverConfigId: 'srv',
            seriesId: 1,
            volumeId: 1,
            chapterId: 9,
            libraryId: 1,
            lastPushedPage: at,
          ).encode(),
        ),
      ),
    );
    await db.upsertReaderPosition(
      ReaderPositionsCompanion(
        bookUid: const Value<String>('u'),
        sectionIndex: Value<int>(at),
        normCharOffset: const Value<int>(0),
        updatedAt: const Value<int>(1000),
      ),
    );
    if (!withAudiobook) return;
    audio = File(
      '${Directory.systemTemp.createTempSync('kavita_audio_').path}/a.mp3',
    )..writeAsBytesSync(const <int>[0]);
    addTearDown(() => audio.parent.deleteSync(recursive: true));
    final AudiobookRepository repo = AudiobookRepository(db);
    await repo.replaceAudio(bookKey: 'k', audioPaths: <String>[audio.path]);
    await repo.saveCues(
      bookKey: 'k',
      cues: cues(serverChapterHasCues: serverChapterHasCues, from: at),
    );
  }

  void allowRealHttp() {
    final HttpOverrides? overrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    addTearDown(KavitaApiRegistry.instance.closeAll);
    addTearDown(() => server.stop());
  }

  /// 播放器自己播到 [ms]，页面跟上。
  Future<void> playTo(DrivenReaderPage reader, int ms) async {
    playFakeAudioTo(ms);
    await reader.settle(rounds: 4);
  }

  /// 播放器从现在的地方再往前播 [ms]，页面跟上。
  Future<void> playOn(DrivenReaderPage reader, int ms) async {
    playFakeAudioBy(ms);
    await reader.settle(rounds: 4);
  }

  /// 翻走、落库、防抖上报都走完。
  Future<void> flushSync(WidgetTester tester, DrivenReaderPage reader) async {
    await reader.settle(rounds: 12);
    await tester.pump(const Duration(seconds: 11));
    await reader.settle(rounds: 12);
  }

  Future<void> closeReader(
    WidgetTester tester,
    DrivenReaderPage reader, {
    bool reopening = false,
  }) async {
    reader.appModel.audiobookHost.audiobookSession.controller?.pause().ignore();
    await reader.settle();
    await (reopening ? reader.closePage() : reader.close());
    await tester.runAsync(ExitFlushRegistry.instance.flushAll);
    await reader.settle(rounds: 5);
  }

  final Finder conflict = find.byKey(
    const ValueKey<String>('kavita-progress-conflict'),
  );
  final Finder adopt = find.byKey(
    const ValueKey<String>('kavita-progress-conflict-server'),
  );

  Future<int> localSection(
    WidgetTester tester,
    DrivenReaderPage reader,
  ) async => (await tester.runAsync(
    () => reader.db.getReaderPosition('u'),
  ))!.sectionIndex;

  Future<bool> audioBehind(
    WidgetTester tester,
    DrivenReaderPage reader,
  ) async => KavitaBookBinding.tryParse(
    (await tester.runAsync(() => reader.db.getEpubBook('k')))!.sourceMetadata,
  )!.audioBehind;

  /// 音频文件回来了（外置盘插上），关书重开后按播放、念一句。
  Future<AudiobookPlayerController> reopenWithAudioAndPlay(
    WidgetTester tester,
    DrivenReaderPage reader, {
    required ReaderViewMode mode,
  }) async {
    await closeReader(tester, reader, reopening: true);
    expect(server.pushed, isEmpty);
    // 还在朗读的停掉：不停，重开就接回朗读，不接录音。
    reader.appModel.audiobookHost.audiobookSession.stop().ignore();
    await reader.settle();
    audio.writeAsBytesSync(const <int>[0]);
    await reader.open(viewMode: mode);
    await reader.completeRestore();
    await flushSync(tester, reader);
    final AudiobookPlayerController ctrl =
        reader.appModel.audiobookHost.audiobookSession.controller!;
    expect(await localSection(tester, reader), 4);
    ctrl.play().ignore();
    await reader.settle();
    await playOn(reader, kSentenceMs * 11 ~/ 10);
    await reader.completeRestore();
    await flushSync(tester, reader);
    return ctrl;
  }

  /// 有声书面板里点第 [section] 章那一行：与页面同序，先跳正文，再定音频。
  Future<void> tapPanelChapter(
    DrivenReaderPage reader,
    AudiobookPlayerController ctrl,
    int section,
  ) async {
    final AudioCue first = ctrl.sectionFirstCue(section)!;
    ctrl.holdCrossChapterUntilCallerSeek();
    ReaderFushiPage.debugJumpSection!(section).ignore();
    await reader.settle();
    ctrl
        .skipToCue(
          first,
          callerPositionsReader: true,
          jumpSource: JumpSource.chapter,
        )
        .ignore();
    await reader.settle();
    await reader.completeRestore();
  }

  /// 音频文件不在，开书采用了服务器的第 [adopted] 章；用户在听书入口点「继续上次」，朗读从
  /// 前一章的末句接着念，把正文带了回去。
  Future<(DrivenReaderPage, AudiobookPlayerController)> resumeNarrationBefore(
    WidgetTester tester, {
    required int adopted,
    int at = 2,
    ReaderViewMode mode = ReaderViewMode.paginated,
  }) async {
    allowRealHttp();
    installFakeJustAudio(duration: const Duration(hours: 2));
    final DrivenReaderPage reader = await DrivenReaderPage.pump(
      tester,
      viewMode: mode,
      seed: (FushiDatabase db, PreferencesRepository prefs) async {
        await seed(db, prefs, serverChapterHasCues: true, at: at);
        audio.deleteSync();
        server.page = adopted;
        await configureVoice();
        await TtsResumeStore(db).save(
          'k',
          TtsResumePoint(
            section: adopted - 1,
            matchStart: DrivenReaderPage.chapterChars - 1,
            offsetMs: 0,
            audioKey: '',
          ),
        );
      },
    );
    await reader.completeRestore();
    await flushSync(tester, reader);
    expect(await localSection(tester, reader), adopted, reason: '前提：已采用');
    expect(await audioBehind(tester, reader), isTrue, reason: '前提');

    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await reader.settle();
    await tester.tap(find.text(t.audiobook_tts_resume));
    await reader.settle(rounds: 8);
    await reader.completeRestore();
    await reader.settle(rounds: 4);
    final AudiobookPlayerController ctrl =
        reader.appModel.audiobookHost.audiobookSession.controller!;
    expect(
      TtsReadAlong.forController(ctrl)?.currentSentence?.section,
      adopted - 1,
      reason: '前提：朗读停在前一章',
    );
    expect(
      await localSection(tester, reader),
      adopted - 1,
      reason: '前提：正文被朗读带走了',
    );
    return (reader, ctrl);
  }

  /// 跟读念进第 3 章、别的设备读到第 [other] 章：上报被挡下，弹窗已开着。
  Future<(DrivenReaderPage, AudiobookPlayerController)> readIntoConflict(
    WidgetTester tester, {
    required bool hasCues,
    ReaderViewMode mode = ReaderViewMode.paginated,
    Set<int> imageChapters = const <int>{},
    int other = 4,
  }) async {
    allowRealHttp();
    installFakeJustAudio(duration: const Duration(hours: 2));
    final DrivenReaderPage reader = await DrivenReaderPage.pump(
      tester,
      viewMode: mode,
      imageChapters: imageChapters,
      seed: (FushiDatabase db, PreferencesRepository prefs) =>
          seed(db, prefs, serverChapterHasCues: hasCues),
    );
    await reader.completeRestore();
    final AudiobookPlayerController ctrl =
        reader.appModel.audiobookHost.audiobookSession.controller!;
    ctrl.play().ignore();
    await reader.settle();
    expect(ctrl.shouldRevealCurrentCue, isTrue, reason: '前提：正在跟读');
    server.page = other;
    await playTo(reader, kSentenceMs * 21 ~/ 10);
    await reader.completeRestore();
    await playTo(reader, kSentenceMs * 31 ~/ 10);
    return (reader, ctrl);
  }

  if (mode != null) {
    if (part == KavitaAdoptJump.adopting) {
      for (final bool hasCues in <bool>[true, false]) {
        testWidgets(
          '${mode.storedName}：跟读中选「使用 Kavita」（那一章${hasCues ? '有' : '没有'}句子）：'
          '正文留在那一章，旧章不推回去',
          (WidgetTester tester) async {
            final (DrivenReaderPage reader, AudiobookPlayerController ctrl) =
                await readIntoConflict(tester, hasCues: hasCues, mode: mode);
            await flushSync(tester, reader);
            expect(adopt, findsOneWidget);
            expect(server.pushed, isEmpty);

            await tester.tap(adopt);
            await reader.settle(rounds: 6);
            await reader.completeRestore();
            await reader.settle(rounds: 6);
            // 接着往下念一句。
            if (ctrl.isPlaying) {
              await playTo(
                reader,
                ctrl.currentCue!.startMs + kSentenceMs * 11 ~/ 10,
              );
              await reader.completeRestore();
            }
            await flushSync(tester, reader);
            expect(await localSection(tester, reader), 4);
            expect(ctrl.isPlaying, hasCues, reason: '那一章没有句子就停下音频');
            await closeReader(tester, reader);
            expect(server.pushed, isEmpty);
            expect(server.page, 4);
          },
        );
      }

      testWidgets('${mode.storedName}：有声书暂停着，选「使用 Kavita」后按播放：从那一章念起，旧章不推', (
        WidgetTester tester,
      ) async {
        final (DrivenReaderPage reader, AudiobookPlayerController ctrl) =
            await readIntoConflict(tester, hasCues: true, mode: mode);
        await flushSync(tester, reader);
        expect(adopt, findsOneWidget);
        ctrl.pause().ignore();
        await reader.settle();
        await tester.tap(adopt);
        await reader.settle(rounds: 6);
        await reader.completeRestore();
        await reader.settle(rounds: 6);
        expect(ctrl.isPlaying, isFalse, reason: '播放状态不变');
        ctrl.play().ignore();
        await reader.settle();
        await playOn(reader, kSentenceMs * 11 ~/ 10);
        await reader.completeRestore();
        await flushSync(tester, reader);
        expect(await localSection(tester, reader), 4);
        await closeReader(tester, reader);
        expect(server.pushed, isEmpty);
        expect(server.page, 4);
      });

      for (final bool hasCues in <bool>[true, false]) {
        testWidgets('${mode.storedName}：有声书停在第 2 章，开书采用服务器的第 4 章'
            '（${hasCues ? '有' : '没有'}句子）后按播放：'
            '${hasCues ? '从那一章念起' : '正文被带回旧章也先问，不静默推'}', (
          WidgetTester tester,
        ) async {
          allowRealHttp();
          installFakeJustAudio(duration: const Duration(hours: 2));
          final DrivenReaderPage reader = await DrivenReaderPage.pump(
            tester,
            viewMode: mode,
            seed: (FushiDatabase db, PreferencesRepository prefs) async {
              await seed(db, prefs, serverChapterHasCues: hasCues);
              server.page = 4;
            },
          );
          await reader.completeRestore();
          await flushSync(tester, reader);
          final AudiobookPlayerController ctrl =
              reader.appModel.audiobookHost.audiobookSession.controller!;
          expect(ctrl.isPlaying, isFalse, reason: '开书不自己播');
          ctrl.play().ignore();
          await reader.settle();
          await playOn(reader, kSentenceMs * 11 ~/ 10);
          await reader.completeRestore();
          await flushSync(tester, reader);
          expect(await localSection(tester, reader), hasCues ? 4 : 2);
          expect(conflict, hasCues ? findsNothing : findsOneWidget);
          expect(server.pushed, isEmpty);
          if (!hasCues) {
            await tester.tap(adopt);
            await reader.settle(rounds: 6);
            await reader.completeRestore();
            await flushSync(tester, reader);
            expect(await localSection(tester, reader), 4);
            expect(ctrl.isPlaying, isFalse);
          }
          await closeReader(tester, reader);
          expect(server.pushed, isEmpty);
          expect(server.page, 4);
        });
      }

      for (final bool hasCues in <bool>[true, false]) {
        testWidgets('${mode.storedName}：开书采用服务器的第 4 章'
            '（${hasCues ? '有' : '没有'}句子）时音频文件不在，文件回来后重开、按播放：'
            '${hasCues ? '从那一章念起' : '正文被带回旧章也先问，不静默推'}', (
          WidgetTester tester,
        ) async {
          allowRealHttp();
          installFakeJustAudio(duration: const Duration(hours: 2));
          final DrivenReaderPage reader = await DrivenReaderPage.pump(
            tester,
            viewMode: mode,
            seed: (FushiDatabase db, PreferencesRepository prefs) async {
              await seed(db, prefs, serverChapterHasCues: hasCues);
              audio.deleteSync();
              server.page = 4;
            },
          );
          await reader.completeRestore();
          await flushSync(tester, reader);
          expect(
            reader.appModel.audiobookHost.audiobookSession.controller,
            isNull,
            reason: '前提：这次没装上',
          );
          expect(await localSection(tester, reader), 4, reason: '前提：已采用');
          expect(await audioBehind(tester, reader), isTrue);

          await reopenWithAudioAndPlay(tester, reader, mode: mode);
          expect(await localSection(tester, reader), hasCues ? 4 : 2);
          expect(conflict, hasCues ? findsNothing : findsOneWidget);
          expect(server.pushed, isEmpty);
          if (!hasCues) Navigator.of(tester.element(conflict)).pop();
          await closeReader(tester, reader);
          expect(server.pushed, isEmpty);
          expect(server.page, 4);
        });
      }

      testWidgets('${mode.storedName}：音频文件不在时读到一半选「使用 Kavita」，'
          '文件回来后重开、按播放：从那一章念起', (WidgetTester tester) async {
        allowRealHttp();
        installFakeJustAudio(duration: const Duration(hours: 2));
        final DrivenReaderPage reader = await DrivenReaderPage.pump(
          tester,
          viewMode: mode,
          seed: (FushiDatabase db, PreferencesRepository prefs) async {
            await seed(db, prefs, serverChapterHasCues: true);
            audio.deleteSync();
          },
        );
        await reader.completeRestore();
        server.page = 4;
        ReaderFushiPage.debugJumpSection!(3).ignore();
        await reader.settle();
        await reader.completeRestore();
        await flushSync(tester, reader);
        expect(adopt, findsOneWidget);
        await tester.tap(adopt);
        await reader.settle(rounds: 6);
        await reader.completeRestore();
        await flushSync(tester, reader);
        expect(await localSection(tester, reader), 4, reason: '前提：已采用');
        expect(await audioBehind(tester, reader), isTrue);

        await reopenWithAudioAndPlay(tester, reader, mode: mode);
        expect(await localSection(tester, reader), 4);
        expect(conflict, findsNothing);
        await closeReader(tester, reader);
        expect(server.pushed, isEmpty);
        expect(server.page, 4);
      });
    }

    if (part == KavitaAdoptJump.chapters) {
      testWidgets('${mode.storedName}：采用了没有句子的第 1 章，按播放：'
          '音频带正文回第 3 章，途中停在第 2 章整页插图时先问，不推', (WidgetTester tester) async {
        allowRealHttp();
        installFakeJustAudio(duration: const Duration(hours: 2));
        final DrivenReaderPage reader = await DrivenReaderPage.pump(
          tester,
          viewMode: mode,
          imageChapters: const <int>{2},
          seed: (FushiDatabase db, PreferencesRepository prefs) async {
            await seed(db, prefs, serverChapterHasCues: false, at: 3);
            server.page = 1;
            // 停得比上报防抖久：停着的这段时间里就会上报。
            await prefs.setAudiobookImagePauseSec(30);
            await ReaderSettings.onCore(prefs.core).setMergeImagePages(false);
          },
        );
        await reader.completeRestore();
        await flushSync(tester, reader);
        expect(await localSection(tester, reader), 1, reason: '前提：已采用');
        final AudiobookPlayerController ctrl =
            reader.appModel.audiobookHost.audiobookSession.controller!;
        ctrl.play().ignore();
        await reader.settle();
        await playOn(reader, kSentenceMs ~/ 10);
        await reader.completeRestore();
        await reader.settle(rounds: 4);
        expect(await localSection(tester, reader), 2, reason: '前提：停在插图章');
        await flushSync(tester, reader);
        expect(server.pushed, isEmpty);
        expect(conflict, findsOneWidget);
        Navigator.of(tester.element(conflict)).pop();
        await tester.pump(const Duration(seconds: 31));
        await reader.completeRestore();
        await closeReader(tester, reader);
        expect(server.pushed, isEmpty);
        expect(server.page, 1);
      });

      for (final (String how, bool panel) in <(String, bool)>[
        ('有声书面板跳到第 3 章', true),
        ('点「下一句」跨进第 3 章', false),
      ]) {
        testWidgets('${mode.storedName}：采用了没有句子的第 4 章，$how：是用户挑的，照常推，不问', (
          WidgetTester tester,
        ) async {
          allowRealHttp();
          installFakeJustAudio(duration: const Duration(hours: 2));
          final DrivenReaderPage reader = await DrivenReaderPage.pump(
            tester,
            viewMode: mode,
            seed: (FushiDatabase db, PreferencesRepository prefs) async {
              await seed(db, prefs, serverChapterHasCues: false);
              server.page = 4;
            },
          );
          await reader.completeRestore();
          await flushSync(tester, reader);
          expect(await localSection(tester, reader), 4, reason: '前提：已采用');
          final AudiobookPlayerController ctrl =
              reader.appModel.audiobookHost.audiobookSession.controller!;
          if (panel) {
            await tapPanelChapter(reader, ctrl, 3);
            ctrl.play().ignore();
            await reader.settle();
          } else {
            // 按播放：音频把正文带回第 2 章，停在末句。
            ctrl.play().ignore();
            await reader.settle();
            await playTo(reader, kSentenceMs ~/ 2);
            await reader.completeRestore();
            await playTo(reader, kSentenceMs * 11 ~/ 10);
            await reader.settle(rounds: 4);
            expect(await localSection(tester, reader), 2, reason: '前提：被带走了');
            ctrl.skipToNextCue().ignore();
            await reader.settle();
            await reader.completeRestore();
          }
          await playTo(reader, kSentenceMs * 31 ~/ 10);
          await flushSync(tester, reader);
          expect(await localSection(tester, reader), 3);
          expect(conflict, findsNothing);
          await closeReader(tester, reader);
          expect(server.pushed, isNotEmpty);
          expect(server.page, 3);
        });
      }

      for (final (String how, bool panel) in <(String, bool)>[
        ('面板点第 4 章', true),
        ('点「下一句」跨进第 4 章', false),
      ]) {
        testWidgets('${mode.storedName}：音频文件不在、采用了第 4 章，朗读停在第 3 章时$how：'
            '朗读到了不算有声书到了，文件回来后重开、按播放仍从那一章念起', (WidgetTester tester) async {
          final (DrivenReaderPage reader, AudiobookPlayerController ctrl) =
              await resumeNarrationBefore(tester, adopted: 4, mode: mode);
          if (panel) {
            await tapPanelChapter(reader, ctrl, 4);
          } else {
            ctrl.skipToNextCue().ignore();
            await reader.settle();
            await reader.completeRestore();
          }
          await flushSync(tester, reader);
          expect(TtsReadAlong.forController(ctrl)?.currentSentence?.section, 4);
          expect(await localSection(tester, reader), 4);
          expect(conflict, findsNothing);
          expect(await audioBehind(tester, reader), isTrue);

          await reopenWithAudioAndPlay(tester, reader, mode: mode);
          expect(await localSection(tester, reader), 4);
          expect(conflict, findsNothing);
          await closeReader(tester, reader);
          expect(server.pushed, isEmpty);
          expect(server.page, 4);
        });
      }

      testWidgets('${mode.storedName}：正文在装载返回之前就恢复好了：照样算跳到位', (
        WidgetTester tester,
      ) async {
        final (DrivenReaderPage reader, AudiobookPlayerController _) =
            await readIntoConflict(tester, hasCues: true, mode: mode);
        await flushSync(tester, reader);
        reader.restoresBeforeLoadReturns = true;
        await tester.tap(adopt);
        await flushSync(tester, reader);
        expect(await localSection(tester, reader), 4);
        // 算数了：之后翻的页照推，不是「没跳成、本会话不推」。
        await playTo(reader, kSentenceMs * 11 ~/ 10);
        await flushSync(tester, reader);
        await closeReader(tester, reader);
        expect(server.pushed, isNotEmpty);
      });

      testWidgets('${mode.storedName}：服务器停在被并进后一章的单图片章：采用后关书、再打开都不改服务器', (
        WidgetTester tester,
      ) async {
        final (
          DrivenReaderPage reader,
          AudiobookPlayerController ctrl,
        ) = await readIntoConflict(
          tester,
          hasCues: true,
          mode: mode,
          imageChapters: const <int>{1},
          other: 1,
        );
        await flushSync(tester, reader);
        expect(adopt, findsOneWidget);
        await tester.tap(adopt);
        await reader.settle(rounds: 6);
        await reader.completeRestore();
        await flushSync(tester, reader);
        expect(await localSection(tester, reader), 2, reason: '图片并在第 2 章开头');
        expect(ctrl.currentCue?.chapterHref, 'c2.xhtml');
        await closeReader(tester, reader);
        expect(server.pushed, isEmpty);
        expect(server.page, 1);
      });
    }
  }

  if (part == KavitaAdoptJump.anyMode) {
    for (final (String what, bool withAudiobook) in <(String, bool)>[
      ('「听书」模块关着：有声书没核对过，标记留着', true),
      ('没有有声书的书：没有什么要跟过来，标记清掉', false),
    ]) {
      testWidgets('开书采用服务器的第 4 章，$what', (WidgetTester tester) async {
        allowRealHttp();
        installFakeJustAudio(duration: const Duration(hours: 2));
        final DrivenReaderPage reader = await DrivenReaderPage.pump(
          tester,
          seed: (FushiDatabase db, PreferencesRepository prefs) async {
            await seed(
              db,
              prefs,
              serverChapterHasCues: true,
              withAudiobook: withAudiobook,
            );
            await prefs.setModuleEnabled(ModuleId.listening, !withAudiobook);
            server.page = 4;
          },
        );
        await reader.completeRestore();
        await flushSync(tester, reader);
        expect(
          reader.appModel.audiobookHost.audiobookSession.controller,
          isNull,
          reason: '前提',
        );
        expect(await localSection(tester, reader), 4, reason: '前提：已采用');
        expect(await audioBehind(tester, reader), withAudiobook);
        await closeReader(tester, reader);
        expect(server.pushed, isEmpty);
      });
    }

    testWidgets('冲突没选就关掉：说明这次不再同步', (WidgetTester tester) async {
      final (DrivenReaderPage reader, _) = await readIntoConflict(
        tester,
        hasCues: true,
      );
      await flushSync(tester, reader);
      final List<String> notices = <String>[];
      final MineNoticeHost host = MineNoticeHost.claim(
        isForeground: () => true,
        showMine: (_) {},
        show: (HostedNotice notice) => notices.add(notice.message),
      );
      addTearDown(host.release);
      Navigator.of(tester.element(conflict)).pop();
      await reader.settle(rounds: 2);
      expect(notices, <String>[t.kavita_progress_conflict_paused]);
      await closeReader(tester, reader);
      expect(server.pushed, isEmpty);
    });

    // 歌词模式的阅读位置恒归当前句，不看是不是在播：暂停着也得把音频带过去。
    testWidgets('上次停在歌词模式、开书 / 读到一半采用服务器的章：歌词跟着过去，旧章不推回去', (
      WidgetTester tester,
    ) async {
      allowRealHttp();
      installFakeJustAudio(duration: const Duration(hours: 2));
      final DrivenReaderPage reader = await DrivenReaderPage.pump(
        tester,
        seed: (FushiDatabase db, PreferencesRepository prefs) async {
          await seed(db, prefs, serverChapterHasCues: true);
          server.page = 4;
        },
        beforeOpen: (_) =>
            ReaderFushiSource.instance.setLyricsModeForBook('k', true),
      );
      await reader.completeRestore();
      await reader.finishLoad();
      await flushSync(tester, reader);
      final AudiobookPlayerController ctrl =
          reader.appModel.audiobookHost.audiobookSession.controller!;
      expect(ctrl.readerDetached, isTrue, reason: '前提：已回到歌词模式');
      expect(ctrl.currentCue?.chapterHref, 'c4.xhtml');
      expect(server.pushed, isEmpty);

      // 接着在歌词里听别处，别的设备翻回了第 2 章：选它，歌词跟着跳过去。
      ctrl.play().ignore();
      await reader.settle();
      server.page = 2;
      await playTo(reader, kSentenceMs * 25 ~/ 10);
      await flushSync(tester, reader);
      await tester.tap(
        find.byKey(const ValueKey<String>('kavita-progress-conflict-server')),
      );
      await reader.settle(rounds: 6);
      await playTo(reader, ctrl.currentCue!.startMs + kSentenceMs * 11 ~/ 10);
      await flushSync(tester, reader);
      expect(ctrl.readerDetached, isTrue, reason: '仍在歌词模式');
      expect(ctrl.currentCue?.chapterHref, 'c2.xhtml');
      expect(
        (await tester.runAsync(
          () => reader.db.getReaderPosition('u'),
        ))!.sectionIndex,
        2,
      );
      await closeReader(tester, reader);
      expect(server.pushed, isEmpty);
      expect(server.page, 2);
    });

    testWidgets('后台还在念第 2 章时开书、采用了服务器的第 4 章：音频一起过去', (
      WidgetTester tester,
    ) async {
      allowRealHttp();
      installFakeJustAudio(duration: const Duration(hours: 2));
      final DrivenReaderPage reader = await DrivenReaderPage.pump(
        tester,
        seed: (FushiDatabase db, PreferencesRepository prefs) async {
          await seed(db, prefs, serverChapterHasCues: true);
          server.page = 4;
        },
        beforeOpen: (AppModel appModel) async {
          final AudiobookLaunchReady launch =
              await appModel.newAudiobookSessionLauncher().resolve('k')
                  as AudiobookLaunchReady;
          final AudiobookSessionStartRequest req = launch.request;
          final AudiobookSession session =
              appModel.audiobookHost.audiobookSession;
          final AudiobookPlayerController ctrl = (await session.start(
            info: req.info,
            audioFiles: req.audioFiles,
            prefs: req.prefs,
            persist: req.persist,
            cues: req.cues,
          ))!;
          ctrl.play().ignore();
          await pumpEventQueue();
        },
      );
      await reader.completeRestore();
      final AudiobookPlayerController ctrl =
          reader.appModel.audiobookHost.audiobookSession.controller!;
      await playTo(reader, ctrl.currentCue!.startMs + kSentenceMs * 11 ~/ 10);
      await reader.completeRestore();
      await playTo(reader, ctrl.currentCue!.startMs + kSentenceMs * 11 ~/ 10);
      await flushSync(tester, reader);
      expect(ctrl.isPlaying, isTrue);
      expect(ctrl.currentCue?.chapterHref, 'c4.xhtml');
      expect(
        (await tester.runAsync(
          () => reader.db.getReaderPosition('u'),
        ))!.sectionIndex,
        4,
      );
      await closeReader(tester, reader);
      expect(server.pushed, isEmpty);
      expect(server.page, 4);
    });

    testWidgets('音频文件不在、采用了第 2 章，点「下一句」把朗读从第 1 章挪过去后念进第 3 章：'
        '是用户在往下读，照常推，不问', (WidgetTester tester) async {
      final (DrivenReaderPage reader, AudiobookPlayerController ctrl) =
          await resumeNarrationBefore(tester, adopted: 2, at: 3);
      ctrl.skipToNextCue().ignore();
      await reader.settle();
      await reader.completeRestore();
      await reader.settle(rounds: 4);
      expect(await localSection(tester, reader), 2, reason: '前提');
      if (!ctrl.isPlaying) ctrl.play().ignore();
      await reader.settle();
      playFakeAudioToFile(
        TtsReadAlong.forController(
          ctrl,
        )!.plan.sentences.indexWhere((TtsPlanSentence s) => s.section == 3),
      );
      await reader.settle(rounds: 4);
      await reader.completeRestore();
      await flushSync(tester, reader);
      expect(await localSection(tester, reader), 3);
      expect(conflict, findsNothing);
      await closeReader(tester, reader);
      expect(server.page, 3);
    });

    testWidgets('音频文件不在、后台朗读着，开书采用服务器的第 1 章：'
        '朗读跟过去、念进第 2 章照常推不问，有声书没到就一直记着', (WidgetTester tester) async {
      allowRealHttp();
      installFakeJustAudio(duration: const Duration(hours: 2));
      late final TtsReadAlong reading;
      final DrivenReaderPage reader = await DrivenReaderPage.pump(
        tester,
        seed: (FushiDatabase db, PreferencesRepository prefs) async {
          await seed(db, prefs, serverChapterHasCues: true, at: 3);
          audio.deleteSync();
          server.page = 1;
        },
        beforeOpen: (AppModel appModel) async {
          final EpubBook book = (await loadEpubForStudio(
            appModel.database,
            'k',
          ))!.book;
          reading = await TtsReadAlong.start(
            session: appModel.audiobookHost.audiobookSession,
            services: TtsServices.of(appModel.prefsRepo),
            book: book,
            info: SessionBookInfo(
              bookKey: 'k',
              audiobook: Audiobook()
                ..bookKey = 'k'
                ..alignmentFormat = 'tts'
                ..alignmentPath = '',
              title: 't',
              mediaIdentifier: 'fushi://book/k',
              isTtsSource: true,
              statsMediaKey: 'k',
            ),
            startPoint: const TtsStartAtReader(section: 3, studyOffset: 0),
            voice: (
              preset: const TtsVoicePreset(
                id: 'v',
                providerId: 'silent',
                name: 'v',
              ),
              descriptor: const _SilentVoice(),
            ),
            autoplay: false,
            resume: TtsResumeStore(appModel.database),
          );
        },
      );
      await reader.completeRestore();
      await flushSync(tester, reader);
      final AudiobookSession session =
          reader.appModel.audiobookHost.audiobookSession;
      final AudiobookPlayerController ctrl = session.controller!;
      expect(TtsReadAlong.forController(ctrl), same(reading), reason: '前提');
      expect(await localSection(tester, reader), 1, reason: '前提：已采用');
      expect(reading.currentSentence!.section, 1, reason: '朗读跟过来了');
      expect(await audioBehind(tester, reader), isTrue);

      ctrl.play().ignore();
      await reader.settle();
      playFakeAudioToFile(
        reading.plan.sentences.indexWhere(
          (TtsPlanSentence s) => s.section == 2,
        ),
      );
      await reader.settle(rounds: 4);
      await reader.completeRestore();
      await flushSync(tester, reader);
      expect(await localSection(tester, reader), 2);
      expect(conflict, findsNothing);
      await closeReader(tester, reader);
      expect(server.page, 2);
    });
  }
}

/// 什么也合成不出来的声音：用例只推播放位置，不听声音。
class _SilentVoice extends TtsProviderDescriptor {
  const _SilentVoice();

  @override
  String get id => 'silent';

  @override
  TtsCapabilities get capabilities => const TtsCapabilities(
    timing: TtsTimingGranularity.sentence,
    online: false,
    needsCredential: false,
    maxConcurrency: 1,
  );

  @override
  List<TtsParamSpec> get params => const <TtsParamSpec>[];

  @override
  TtsProvider create(TtsVoicePreset preset, TtsHost host) => _SilentProvider();
}

class _SilentProvider extends TtsProvider {
  @override
  TtsCapabilities get capabilities => const _SilentVoice().capabilities;

  @override
  Future<TtsResult> synthesize(
    String text, {
    required String outputPath,
    required TtsCancelToken cancel,
  }) async {
    await File(outputPath).writeAsBytes(const <int>[0]);
    return const TtsResult(format: TtsAudioFormat.wav);
  }
}

/// 五章的 Kavita EPUB：进度有状态，章标识 9。
class _Kavita {
  _Kavita._(this._http, this.page) {
    _http.listen((HttpRequest request) async {
      final String body = await utf8.decodeStream(request);
      Object? reply;
      switch (request.uri.path) {
        case '/api/Plugin/authenticate':
          reply = <String, Object?>{'token': 'jwt'};
        case '/api/Reader/get-progress':
          reply = kavitaProgressDto(
            chapterId: 9,
            pageNum: page,
            modifiedAt: DateTime.now(),
          );
        case '/api/Reader/progress':
          page = (jsonDecode(body) as Map<String, Object?>)['pageNum']! as int;
          pushed.add(page);
        case '/api/Reader/mark-multiple-read':
          page = DrivenReaderPage.chapterCount;
        case '/api/Reader/chapter-info':
          reply = <String, Object?>{'pages': DrivenReaderPage.chapterCount};
      }
      request.response.headers.contentType = ContentType.json;
      if (reply != null) request.response.write(jsonEncode(reply));
      await request.response.close();
    });
  }

  static Future<_Kavita> start({required int page}) async =>
      _Kavita._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), page);

  final HttpServer _http;
  int page;
  final List<int> pushed = <int>[];

  KavitaServerConfig get config => KavitaServerConfig(
    id: 'srv',
    name: 'Kavita',
    serverUrl: Uri.parse('http://127.0.0.1:${_http.port}'),
    apiKey: 'K',
    allowInsecureHttp: true,
  );

  Future<void> stop() => _http.close(force: true);
}
