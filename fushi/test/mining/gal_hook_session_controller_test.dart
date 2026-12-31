import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart'
    show AwaitExpression, Expression, MethodInvocation;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/mining/galgame_japanese_locale.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/gal_loopback_voice_detector.dart';
import 'package:fushi/src/mining/galgame_audio_encode.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/gal_voice_dump_index.dart';
import 'package:fushi/src/lookup/gal_ingame_mining_binding.dart';
import 'package:fushi/src/mining/galgame_play_tracker.dart';
import 'package:fushi/src/mining/galgame_text_process.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_feed.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_frame.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_launch.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_session.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_voice.dart';
import 'package:fushi/src/mining/gal_ocr_line_source.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/startup/exit_flush_registry.dart';
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi/src/sync/texthooker_ws_client.dart';
import 'package:path/path.dart' as p;

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import '../helpers/real_until.dart';

StatCalendar _kCal = const StatCalendar(
  dayResetHour: 0,
  weekStartDay: DateTime.monday,
);

void main() {
  // BUG-1027 音轨快照自动刷新会在会话激活后触发（未 mock 的）voice_hook channel 的
  // listAudioTracks——必须先初始化 binding，让调用以 MissingPluginException 收敛为
  // 空列表而不是在无 binding 下直接抛错。
  TestWidgetsFlutterBinding.ensureInitialized();
  _tyranoDomSessionTests();
  _tyranoDomVoiceTests();

  for (final String scenario in <String>[
    'already exported',
    'late export',
    'different event',
    'unmarked',
    'silent',
    'same event stale tick',
    'folded new silent event',
    'folded pending predecessor',
  ]) {
    test(
      'BUG-2346 recovered history pairs only owned resource: $scenario',
      () async {
        const int tick = 951860281;
        const String ownedName = '${tick}_fushi_textseq1_z0101.ovk_125.ogg';
        final List<GalVoiceDumpEntry> files = <GalVoiceDumpEntry>[];
        GalVoiceDumpEntry resource(String name) => GalVoiceDumpEntry(
          name: name,
          path: '${Directory.systemTemp.path}${Platform.pathSeparator}$name',
          // Selection takes place a minute later; wall-clock age is not ownership.
          modified: DateTime.now().subtract(const Duration(minutes: 1)),
          kind: GalVoiceDumpKind.oggLike,
        );
        if (scenario == 'already exported' ||
            scenario == 'folded new silent event') {
          files.add(resource(ownedName));
        }
        if (scenario == 'different event') {
          files.add(resource('${tick}_fushi_textseq2_z0101.ovk_125.ogg'));
        }
        if (scenario == 'unmarked') {
          files.add(resource('${tick}_z0101.ovk_125.ogg'));
        }
        if (scenario == 'same event stale tick') {
          files.add(
            resource('${tick - 10000}_fushi_textseq1_z0101.ovk_125.ogg'),
          );
        }
        final GalVoiceDumpIndex index = GalVoiceDumpIndex(
          directory: Directory.systemTemp,
          loader: (_) async => List<GalVoiceDumpEntry>.of(files),
          watcher: (_) => const Stream<FileSystemEvent>.empty(),
        );
        await index.startSession();
        final TexthookerService service = TexthookerService.test();
        final ChangeNotifier endpoints = ChangeNotifier();
        final _FakeEngineSource engine = _FakeEngineSource(
          pairedBytes: Uint8List.fromList(<int>[1, 2, 3]),
          rawReady: true,
          voiceDumpIndex: index,
          replayBufferedLines: true,
          polledLines: <GalHookedLine>[
            GalHookedLine(
              seq: 1,
              timestampMs: tick,
              text: 'synthetic history line',
              threadId: 5,
              sourceKind: scenario.startsWith('folded') ? 4 : 0,
              hookName: scenario.startsWith('folded')
                  ? 'SiglusEngine message'
                  : 'TestScenario',
            ),
          ],
        );
        final GalHookSessionController controller = GalHookSessionController(
          textService: service,
          isWindows: true,
          targetWow64Probe: (_) async => true,
          injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
          engineSourceFactory:
              ({
                required int targetPid,
                required String? launchExe,
                required String injectorPath,
                required bool lunaPcHooks,
                int? lunaCodepage,
                List<String> launchArguments = const <String>[],
                String launchWorkdir = '',
                GalJapaneseLocaleMode japaneseLocaleMode =
                    kGalDefaultJapaneseLocaleMode,
                String? contentLanguage,
              }) => engine,
          loopbackSourceFactory: _FakeLoopbackSource.new,
          textPollInterval: const Duration(milliseconds: 5),
          resourceAudioWait: Duration.zero,
          endpointListenable: endpoints,
          endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
        );
        addTearDown(() async {
          await controller.close();
          await index.stopSession();
          endpoints.dispose();
        });
        await controller.startAttachedCapture(
          const ExternalWindowInfo(hwnd: 9, pid: 4242, title: 'synthetic game'),
        );
        await untilReal(
          () => engine.pollCursors.contains(1),
          what: 'engine.pollCursors.contains(1)',
        );
        expect(engine.pollCursors, contains(1));
        expect(
          service.entries,
          isEmpty,
          reason: 'Unselected native events only populate the thread directory',
        );
        expect(
          await controller.selectTextThread(
            5,
            threadKey: engine.polledLines.first.textThreadKey,
          ),
          isTrue,
        );
        expect(
          controller.events.map((e) => e.code),
          contains('text.thread_history_recovered'),
        );
        expect(service.entries.single.sourceSequence, 1);
        expect(service.entries.single.hookTimestampMs, tick);
        final String rowId = service.entries.single.id;
        if (scenario == 'late export') {
          expect(service.entries.single.audioResourceId, isNull);
          files.add(resource(ownedName));
          index.invalidate();
          await index.synchronize();
          await untilReal(
            () => service.entries.single.audioResourceId != null,
            what: 'service.entries.single.audioResourceId != null',
          );
        }
        final bool shouldMatch =
            scenario == 'already exported' ||
            scenario == 'late export' ||
            scenario == 'folded new silent event';
        expect(service.entries.single.id, rowId);
        expect(
          service.entries.single.audioResourceId,
          shouldMatch ? ownedName : isNull,
        );
        expect(
          service.entries.single.audioStatus,
          shouldMatch
              ? TexthookerLineAudioStatus.matched
              : TexthookerLineAudioStatus.unavailable,
        );
        expect(
          engine.findEventIds,
          isEmpty,
          reason: 'History must never call the permissive matching API',
        );
        expect(
          engine.utteranceTimestamps,
          isEmpty,
          reason: 'History must not recapture old PCM',
        );
        if (scenario == 'folded pending predecessor') {
          const String nextName = '${tick + 2000}_fushi_textseq2_voice.ogg';
          // Publish both files inside the next poll, after the prior pending
          // request exists and before seq 2 immediately matches its own file.
          engine.beforePoll = () async {
            files.addAll(<GalVoiceDumpEntry>[
              resource(ownedName),
              resource(nextName),
            ]);
            index.invalidate();
            await index.synchronize();
            engine.polledLines.add(
              const GalHookedLine(
                seq: 2,
                timestampMs: tick + 2000,
                text: 'synthetic\nhistory line',
                threadId: 5,
                sourceKind: 4,
                hookName: 'SiglusEngine message',
              ),
            );
          };
          await untilReal(
            () => service.entries.single.sourceSequence == 2,
            what: 'service.entries.single.sourceSequence == 2',
          );
          expect(service.entries.single.sourceSequence, 2);
          expect(
            service.entries.single.audioResourceId,
            nextName,
            reason: 'Old pending request cannot overwrite a new matched event',
          );
        }
        if (scenario == 'folded new silent event') {
          // Neither an unmarked time-near WAV nor another event's WAV may
          // satisfy the strict native message request for seq 2.
          for (final String name in <String>[
            '${tick + 2000}_voice.wav',
            '${tick + 2000}_fushi_textseq99_voice.wav',
          ]) {
            files.add(
              GalVoiceDumpEntry(
                name: name,
                path:
                    '${Directory.systemTemp.path}${Platform.pathSeparator}$name',
                modified: DateTime.now(),
                kind: GalVoiceDumpKind.wav,
              ),
            );
          }
          index.invalidate();
          await index.synchronize();
          final GalIngameMiningBinding popup = GalIngameMiningBinding(
            textEventId: 1,
            sessionStartedAt: controller.state.sessionStartedAt,
            targetHwnd: 9,
            selectedLines: controller.selectedSessionLines,
          );
          engine.polledLines.add(
            const GalHookedLine(
              seq: 2,
              timestampMs: tick + 2000,
              text: 'synthetic\nhistory line',
              threadId: 5,
              sourceKind: 4,
              hookName: 'SiglusEngine message',
            ),
          );
          await untilReal(
            () => service.entries.single.sourceSequence == 2,
            what: 'service.entries.single.sourceSequence == 2',
          );
          expect(service.entries.single.id, rowId);
          expect(service.entries.single.sourceSequence, 2);
          expect(
            service.entries.single.audioResourceId,
            isNull,
            reason: 'New native event must not inherit old typed audio',
          );
          expect(
            popup.resolve(
              currentSessionStartedAt: controller.state.sessionStartedAt,
              currentTargetHwnd: 9,
              selectedLines: controller.selectedSessionLines,
            ),
            rowId,
            reason: 'Existing popup keeps its original occurrence binding',
          );
          final GalIngameMiningBinding nextPopup = GalIngameMiningBinding(
            textEventId: 2,
            sessionStartedAt: controller.state.sessionStartedAt,
            targetHwnd: 9,
            selectedLines: controller.selectedSessionLines,
          );
          expect(
            await controller.captureAudioForOccurrence(
              occurrence: nextPopup,
              outputExtension: 'aac',
            ),
            isNull,
          );
          expect(
            await controller.captureAudioForOccurrence(
              occurrence: popup,
              outputExtension: 'aac',
            ),
            <int>[1, 2, 3],
          );
          expect(engine.pairedResourceIds.last, ownedName);
          expect(engine.pairedEventIds.last, 1);
          expect(
            service.entries.single.audioResourceId,
            isNull,
            reason: 'Mining the old popup cannot rewrite the new row audio',
          );
          const String nextName =
              '${tick + 2000}_fushi_textseq2_z0101.ovk_126.ogg';
          files.add(resource(nextName));
          index.invalidate();
          await index.synchronize();
          await untilReal(
            () => service.entries.single.audioResourceId != null,
            what: 'service.entries.single.audioResourceId != null',
          );
          expect(service.entries.single.audioResourceId, nextName);
          expect(
            await controller.captureAudioForOccurrence(
              occurrence: nextPopup,
              outputExtension: 'aac',
            ),
            <int>[1, 2, 3],
          );
          expect(engine.pairedResourceIds.last, nextName);
          expect(engine.pairedEventIds.last, 2);
          await controller.captureAudioForOccurrence(
            occurrence: popup,
            outputExtension: 'aac',
          );
          expect(engine.pairedResourceIds.last, ownedName);
          expect(
            engine.findEventIds,
            isEmpty,
            reason:
                'Strict Native message live events must use event-only pairing',
          );
        }
      },
    );
  }

  test(
    'window binding is app-level state and stop keeps binding by default',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: false,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );
      const ExternalWindowInfo window = ExternalWindowInfo(
        hwnd: 77,
        pid: 1234,
        title: 'Test Game',
      );

      await controller.bindWindow(window);
      expect(controller.state.boundWindow, window);
      expect(controller.state.gamePid, 1234);
      expect(
        controller.events.map((event) => event.code),
        contains('window.bound'),
      );

      await controller.stopCapture();
      expect(controller.state.phase, GalHookSessionPhase.idle);
      expect(controller.state.boundWindow, window);

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'new external line is observed after the text ring buffer is full',
    () async {
      final TexthookerService service = TexthookerService.test();
      for (int i = 0; i < TexthookerService.maxLines; i++) {
        service.appendLine('line $i');
      }
      final ChangeNotifier endpoints = ChangeNotifier();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: false,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );
      expect(controller.state.hasText, isTrue);

      service.appendLine(
        'newest',
        source: TexthookerLineSource.websocket,
        sourceLabel: 'ws://localhost:6677',
      );

      expect(service.entries, hasLength(TexthookerService.maxLines));
      expect(
        controller.events.map((event) => event.code),
        contains('text.external_line_received'),
      );

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'captureAudioBytes asks paired voice even without a text timestamp',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => true,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      expect(
        (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
        isTrue,
      );
      final TexthookerLineEntry entry = service.appendLine('siglus line')!;
      final Uint8List? bytes = await controller.captureAudioBytes(
        lineId: entry.id,
        sentence: entry.text,
        outputExtension: 'aac',
      );

      expect(bytes, <int>[1, 2, 3, 4]);
      expect(engine.pairedTimestamps, <int>[0]);
      expect(
        service.entries.single.audioStatus,
        TexthookerLineAudioStatus.encoded,
      );
      expect(service.entries.single.audioBackend, 'game_resource');

      await controller.close();
      endpoints.dispose();
    },
  );

  test('BUG-7021: a capture in flight keeps its text event identity when the '
      'session stops', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      textReady: true,
      rawReady: true,
      polledLines: const <GalHookedLine>[
        GalHookedLine(
          seq: 7,
          timestampMs: 123456,
          text: 'identity line',
          threadId: 5,
        ),
      ],
      replayBufferedLines: true,
    );
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      textPollInterval: const Duration(milliseconds: 5),
      resourceAudioWait: const Duration(seconds: 2),
      // 冻结窗远超制卡的耐心上限：取音直接进资源等待循环，不先等回环冻结。
      loopbackFreezeDelay: const Duration(minutes: 1),
      resourceAudioPollInterval: const Duration(milliseconds: 1),
      loopbackSourceFactory: _FakeLoopbackSource.new,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );
    await controller.launchGame(r'D:\games\game.exe');
    await controller.selectTextThread(5);
    await _until(() => service.entries.isNotEmpty);
    final TexthookerLineEntry line = service.entries.single;
    final Future<Uint8List?> capture = controller.captureAudioBytes(
      lineId: line.id,
      sentence: line.text,
      outputExtension: 'aac',
    );
    await _until(() => engine.pairedEventIds.isNotEmpty);
    await controller.stopCapture();
    final int callsAtStop = engine.findEventIds.length;
    await capture;

    expect(engine.findEventIds.length, greaterThan(callsAtStop));
    expect(engine.findEventIds.toSet(), <int?>{7});
    expect(engine.pairedEventIds.toSet(), <int?>{7});
    await controller.close();
    endpoints.dispose();
  });

  test('capture waits for a late resource file before falling back', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List.fromList(<int>[9, 8, 7]),
      pairedReadyAfterCalls: 2,
      rawReady: true,
    );
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      resourceAudioWait: const Duration(milliseconds: 50),
      resourceAudioPollInterval: const Duration(milliseconds: 1),
      loopbackSourceFactory: _FakeLoopbackSource.new,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    expect(
      (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
      isTrue,
    );
    final TexthookerLineEntry entry = service.appendLine('late resource line')!;
    final Uint8List? bytes = await controller.captureAudioBytes(
      lineId: entry.id,
      sentence: entry.text,
      outputExtension: 'aac',
    );

    expect(bytes, <int>[9, 8, 7]);
    expect(engine.pairedTimestamps, <int>[0, 0]);
    expect(service.entries.single.audioBackend, 'game_resource');
    expect(
      controller.events.map((GalHookEvent event) => event.code),
      isNot(contains('audio.paired_voice_not_found')),
    );

    await controller.close();
    endpoints.dispose();
  });

  test(
    'fallback can be disabled and then missing resource refuses PCM capture',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        rawReady: true,
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => true,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        resourceAudioWait: Duration.zero,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      expect(
        (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
        isTrue,
      );
      final TexthookerLineEntry entry = service.appendLine('resource only')!;
      controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.resourceOnly);
      expect(
        controller.state.audioFallbackPolicy,
        GalAudioFallbackPolicy.resourceOnly,
      );

      final Uint8List? bytes = await controller.captureAudioBytes(
        lineId: entry.id,
        sentence: entry.text,
        outputExtension: 'aac',
      );

      expect(bytes, isNull);
      // 没配上原件就没有 game_resource 来源：backend 只在真拿到资源时才写。
      expect(service.entries.single.audioBackend, isNull);
      expect(
        service.entries.single.fallbackReason,
        'paired_voice_not_found_fallback_disabled',
      );
      expect(
        controller.events.map((GalHookEvent event) => event.code),
        contains('audio.fallback_disabled'),
      );

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'clean-source policy refuses loopback mix for a line with no voice',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        rawReady: true,
      );
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => true,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: () => loopback,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        resourceAudioWait: Duration.zero,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      expect(
        (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
        isTrue,
      );
      // v13：采集期不再按选定线程丢行，过滤挪到消费期，
      // 「选了哪条线程」因此成了本用例的显式前提。
      await controller.selectTextThread(3);
      // 资源模式会话把 `_audioSource` 指向 loopback（原始资源是首选，混音只是兜底），
      // 于是没有配对资源的句子在旧实现里必然拿到一段整机混音 = 纯 BGM。
      final TexthookerLineEntry entry = service.appendLine('無声のモノローグ')!;
      controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.cleanOnly);

      final Uint8List? bytes = await controller.captureAudioBytes(
        lineId: entry.id,
        sentence: entry.text,
        outputExtension: 'aac',
      );

      expect(bytes, isNull, reason: '干净源策略下不得拿混音冒充这句的语音');
      expect(loopback.grabRecentCalls, 0, reason: '一次都不该去环形缓冲取混音——取了就说明降级链还活着');
      // 这条会话拿不到任何证据（无原件配对在途、引擎枚举不出候选轨），所以只能如实
      // 说「策略挡掉了唯一可用音源」。**绝不能**说成「这句没配音」：那是有证据才能下
      // 的结论，冒充它会把纯 loopback 降级会话的每一行都说成游戏没配音，也会把资源
      // 模式下的真漏抓一起盖掉。
      expect(
        service.entries.single.fallbackReason,
        kGalCleanSourceSuppressedReason,
        reason: '零证据时必须报「已按策略抑制」，不得冒充「无配音」',
      );
      expect(
        service.entries.single.fallbackReason,
        isNot(kGalLineNoVoiceReason),
      );
      expect(
        controller.events.map((GalHookEvent event) => event.code),
        contains('audio.loopback_suppressed'),
      );

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'only full policy owns process-loopback lifecycle in a live text-only session',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        textReady: true,
      );
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => true,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: () => loopback,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      expect(
        (await controller.launchGame(r'D:\sgre\sgre_steam.exe')).launched,
        isTrue,
      );
      expect(loopback.startCalls, 1);
      expect(engine.rememberedNativePolicies, <GalNativeLoopbackPolicy>[
        GalNativeLoopbackPolicy.allow,
      ], reason: '只有 full 会话可在 injector start 前记住 allow');
      expect(controller.state.audioBackend, GalHookAudioBackend.systemLoopback);

      controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.cleanOnly);
      await controller.debugWaitForAudioFallbackPolicy();
      expect(engine.nativePolicyRequests.last, GalNativeLoopbackPolicy.deny);
      expect(loopback.stopCalls, 1, reason: 'full -> cleanOnly 必须立即停掉活跃回环');
      expect(controller.state.audioBackend, GalHookAudioBackend.none);
      final TexthookerLineEntry line = service.appendLine('回环禁止时不得录音')!;
      expect(await controller.startLineRecapture(line.id), isFalse);
      expect(loopback.startCalls, 1, reason: '手动补录也不得绕过 cleanOnly 重启 WASAPI');

      controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.full);
      await controller.debugWaitForAudioFallbackPolicy();
      expect(engine.nativePolicyRequests.last, GalNativeLoopbackPolicy.allow);
      expect(
        loopback.startCalls,
        2,
        reason: 'cleanOnly -> full 在 text-only 活跃会话才按需重启',
      );
      expect(controller.state.audioBackend, GalHookAudioBackend.systemLoopback);

      controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.resourceOnly);
      await controller.debugWaitForAudioFallbackPolicy();
      expect(engine.nativePolicyRequests.last, GalNativeLoopbackPolicy.deny);
      expect(loopback.stopCalls, 2, reason: 'full -> resourceOnly 同样必须停掉回环');
      expect(controller.state.audioBackend, GalHookAudioBackend.none);
      expect(await controller.startLineRecapture(line.id), isFalse);
      expect(loopback.startCalls, 2);

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'clean switch reaches an engine while injection is still in flight',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final Completer<PcmFormat?> startGate = Completer<PcmFormat?>();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        textReady: true,
        startGate: startGate,
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => true,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      final Future<GalHookLaunchResult> launch = controller.launchGame(
        r'D:\sgre\sgre_steam.exe',
      );
      await untilReal(
        () => engine.rememberedNativePolicies.isNotEmpty,
        what: 'engine.rememberedNativePolicies.isNotEmpty',
      );
      expect(
        engine.rememberedNativePolicies.single,
        GalNativeLoopbackPolicy.allow,
      );
      controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.cleanOnly);
      await controller.debugWaitForAudioFallbackPolicy();
      expect(
        engine.nativePolicyRequests,
        contains(GalNativeLoopbackPolicy.deny),
      );
      startGate.complete(null);
      expect((await launch).launched, isTrue);

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'full to clean denies native capture without stopping engine PCM',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => true,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      expect(
        (await controller.launchGame(r'D:\sgre\sgre_steam.exe')).launched,
        isTrue,
      );
      expect(controller.state.audioBackend, GalHookAudioBackend.enginePcm);
      controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.cleanOnly);
      await controller.debugWaitForAudioFallbackPolicy();
      expect(engine.nativePolicyRequests.last, GalNativeLoopbackPolicy.deny);
      expect(
        engine.stopCalls,
        0,
        reason: 'policy controls capture only; engine/playback stays alive',
      );
      expect(controller.state.audioBackend, GalHookAudioBackend.enginePcm);

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'remembered clean policies never start resource-mode loopback',
    () async {
      for (final GalAudioFallbackPolicy policy in <GalAudioFallbackPolicy>[
        GalAudioFallbackPolicy.cleanOnly,
        GalAudioFallbackPolicy.resourceOnly,
      ]) {
        final TexthookerService service = TexthookerService.test();
        final ChangeNotifier endpoints = ChangeNotifier();
        final _FakeEngineSource engine = _FakeEngineSource(
          pairedBytes: Uint8List(0),
          rawReady: true,
        );
        final _FakeLoopbackSource loopback = _FakeLoopbackSource();
        final GalHookSessionController controller = GalHookSessionController(
          textService: service,
          isWindows: true,
          exe32BitProbe: (_) async => true,
          injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
          engineSourceFactory:
              ({
                required int targetPid,
                required String? launchExe,
                required String injectorPath,
                required bool lunaPcHooks,
                int? lunaCodepage,
                List<String> launchArguments = const <String>[],
                String launchWorkdir = '',
                GalJapaneseLocaleMode japaneseLocaleMode =
                    kGalDefaultJapaneseLocaleMode,
                String? contentLanguage,
              }) => engine,
          loopbackSourceFactory: () => loopback,
          windowListLoader: () async => const <ExternalWindowInfo>[],
          windowPollAttempts: 1,
          endpointListenable: endpoints,
          endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
        );
        controller.attachCaptureMemory(
          load: (String gameKey) =>
              GalCaptureMemory(audioFallbackPolicy: policy),
          save: (String gameKey, GalCaptureMemory memory) {},
        );

        expect(
          (await controller.launchGame(r'D:\sgre\sgre_steam.exe')).launched,
          isTrue,
        );
        expect(controller.state.audioFallbackPolicy, policy);
        expect(engine.rememberedNativePolicies, <GalNativeLoopbackPolicy>[
          GalNativeLoopbackPolicy.deny,
        ], reason: '$policy 必须在 injector start 前把 injected loopback 置 deny');
        expect(controller.state.audioBackend, GalHookAudioBackend.gameResource);
        expect(
          loopback.startCalls,
          0,
          reason: '$policy 必须在 factory/start 之前就截断 process loopback',
        );

        await controller.close();
        endpoints.dispose();
      }
    },
  );

  test('attach remembers clean policy before engine start', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
    );
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );
    controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.cleanOnly);
    await controller.debugWaitForAudioFallbackPolicy();
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 1, pid: 2468, title: 'SGRE'),
    );
    expect(engine.rememberedNativePolicies, <GalNativeLoopbackPolicy>[
      GalNativeLoopbackPolicy.deny,
    ]);

    await controller.close();
    endpoints.dispose();
  });

  test('旧停止清理未完成时重新附着不会回收新会话', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource first = _FakeEngineSource(
      pairedBytes: Uint8List(0),
    );
    final Completer<void> secondStartEntered = Completer<void>();
    final Completer<PcmFormat?> secondStartGate = Completer<PcmFormat?>();
    final _FakeEngineSource second = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      startGate: secondStartGate,
      onStart: () {
        if (!secondStartEntered.isCompleted) secondStartEntered.complete();
      },
    );
    final List<_FakeEngineSource> engines = <_FakeEngineSource>[first, second];
    final Completer<void> oldStopStarted = Completer<void>();
    final Completer<void> allowOldStop = Completer<void>();
    final _GatedLoopbackSource recaptureSource = _GatedLoopbackSource(
      stopStarted: oldStopStarted,
      allowStop: allowOldStop,
    );
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engines.removeAt(0),
      loopbackSourceFactory: () => recaptureSource,
      textPollInterval: const Duration(milliseconds: 50),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 11, pid: 101, title: 'first game'),
    );
    final Future<bool> recapturing = controller.startLineRecapture(
      service.appendLine('line to hold the old stop')!.id,
    );
    expect(await recapturing, isTrue);

    final Future<void> stopping = controller.stopCapture();
    await oldStopStarted.future;

    final Future<void> attaching = controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 22, pid: 202, title: 'second game'),
    );
    // With the old implementation, the second attach can begin while the old
    // stop is still waiting. That lets the old stop publish its terminal state
    // over the new session (and makes source ownership timing-dependent).
    // Serialized teardown keeps the new attach behind the old source cleanup.
    await Future.any<void>(<Future<void>>[
      secondStartEntered.future,
      Future<void>.delayed(const Duration(milliseconds: 50)),
    ]);
    final bool startedBeforeOldStopReleased = secondStartEntered.isCompleted;
    allowOldStop.complete();
    await stopping;
    await secondStartEntered.future;
    secondStartGate.complete(second.audioFormat);
    await attaching;

    expect(controller.state.phase, GalHookSessionPhase.waitingSignals);
    expect(controller.state.gamePid, 202);
    expect(controller.hasEngineSource, isTrue);
    expect(
      startedBeforeOldStopReleased,
      isFalse,
      reason: '重新附着必须等待旧 stop 完成源清理，不能与其并行启动',
    );
    expect(second.stopCalls, 0, reason: '旧 stop 不得停掉新附着的 engine');

    await controller.close();
    endpoints.dispose();
  });

  test('旧文本 poll 完成时不会清掉新会话的 in-flight 标志', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final Completer<void> firstPollEntered = Completer<void>();
    final Completer<void> releaseFirstPoll = Completer<void>();
    final Completer<void> secondPollEntered = Completer<void>();
    final Completer<void> releaseSecondPoll = Completer<void>();
    final _FakeEngineSource first = _FakeEngineSource(pairedBytes: Uint8List(0))
      ..beforePoll = () async {
        if (!firstPollEntered.isCompleted) firstPollEntered.complete();
        await releaseFirstPoll.future;
      };
    final _FakeEngineSource second =
        _FakeEngineSource(pairedBytes: Uint8List(0))
          ..beforePoll = () async {
            if (!secondPollEntered.isCompleted) secondPollEntered.complete();
            await releaseSecondPoll.future;
          };
    final List<_FakeEngineSource> engines = <_FakeEngineSource>[first, second];
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engines.removeAt(0),
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      textPollInterval: const Duration(milliseconds: 5),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 11, pid: 101, title: 'first game'),
    );
    await firstPollEntered.future;

    final Future<void> attaching = controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 22, pid: 202, title: 'second game'),
    );
    await secondPollEntered.future;

    // The old poll is still completing after the new session has already
    // entered its own poll. It must not release the new session's gate.
    releaseFirstPoll.complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(second.pollInvocations, 1, reason: '旧 poll 完成不得让新 poll 在仍未返回时被重复启动');

    releaseSecondPoll.complete();
    await attaching;
    await controller.close();
    endpoints.dispose();
  });

  test('同一 engine 复用时旧文本 poll 结果被丢弃', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final Completer<void> firstPollEntered = Completer<void>();
    final Completer<void> releaseFirstPoll = Completer<void>();
    final GalHookedLine staleLine = GalHookedLine(
      seq: 1,
      timestampMs: 1234,
      text: 'stale thread discovery',
      threadId: 7,
      eventKind: GalTextEventKind.threadDiscovered,
      hookName: 'stale-hook',
    );
    final _FakeEngineSource engine =
        _FakeEngineSource(
            pairedBytes: Uint8List(0),
            pollLinesForInvocation: (int invocation) => invocation == 1
                ? <GalHookedLine>[staleLine]
                : const <GalHookedLine>[],
          )
          ..beforePoll = () async {
            if (!firstPollEntered.isCompleted) firstPollEntered.complete();
            await releaseFirstPoll.future;
          };
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      textPollInterval: const Duration(milliseconds: 5),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 11, pid: 101, title: 'first game'),
    );
    await firstPollEntered.future;

    final Future<void> attaching = controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 22, pid: 202, title: 'second game'),
    );
    await untilReal(
      () => !(engine.pollInvocations < 2),
      what: '!(engine.pollInvocations < 2)',
    );
    expect(engine.pollInvocations, greaterThanOrEqualTo(2));
    releaseFirstPoll.complete();
    await attaching;
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(
      service.textThreads,
      isEmpty,
      reason: '复用同一 engine 时，旧 generation 的 thread preview/text 结果不得落地',
    );
    expect(service.entries, isEmpty);
    await controller.close();
    endpoints.dispose();
  });

  test(
    'clean-source policy still reports a missed utterance as a miss',
    () async {
      // 「有配音但漏抓」在 cleanOnly 下必须仍然报疑似漏抓：原件通道是活的、这行还挂着
      // 配对在途，就是证据。把它也说成「无配音」等于用「我没抓到」冒充「它没有」，
      // 用户报的「部分句子有配音」那类游戏首当其冲。
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        textReady: true,
        rawReady: true,
        polledLines: const <GalHookedLine>[
          GalHookedLine(
            seq: 1,
            timestampMs: 987654,
            text: '声のあるはずの台詞',
            threadId: 3,
            threadAddress: 0xabcdef,
            sourceKind: 2,
            hookName: 'TextRender',
            hookCode: 'HS932@abcdef',
          ),
        ],
      );
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => true,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: () => loopback,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        resourceAudioWait: Duration.zero,
        textPollInterval: const Duration(milliseconds: 5),
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      expect(
        (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
        isTrue,
      );
      // v13：采集期不再按选定线程丢行，过滤挪到消费期，
      // 「选了哪条线程」因此成了本用例的显式前提。
      await controller.selectTextThread(3);
      controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.cleanOnly);
      await untilReal(
        () => service.entries.isNotEmpty,
        what: 'service.entries.isNotEmpty',
      );
      expect(service.entries, hasLength(1));
      final TexthookerLineEntry entry = service.entries.single;

      final Uint8List? bytes = await controller.captureAudioBytes(
        lineId: entry.id,
        sentence: entry.text,
        outputExtension: 'aac',
      );

      expect(bytes, isNull);
      expect(loopback.grabRecentCalls, 0, reason: '策略仍然禁止取整机混音');
      expect(
        service.entries.single.fallbackReason,
        'utterance_not_found',
        reason: '原件配对在途 = 有证据说明这行本该有语音，必须报漏抓而不是无配音',
      );

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'audio fallback policy is remembered per game and restored on launch',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final Map<String, GalCaptureMemory> store = <String, GalCaptureMemory>{};
      GalHookSessionController build() {
        final GalHookSessionController controller = GalHookSessionController(
          textService: service,
          isWindows: true,
          exe32BitProbe: (_) async => true,
          injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
          engineSourceFactory:
              ({
                required int targetPid,
                required String? launchExe,
                required String injectorPath,
                required bool lunaPcHooks,
                int? lunaCodepage,
                List<String> launchArguments = const <String>[],
                String launchWorkdir = '',
                GalJapaneseLocaleMode japaneseLocaleMode =
                    kGalDefaultJapaneseLocaleMode,
                String? contentLanguage,
              }) =>
                  _FakeEngineSource(pairedBytes: Uint8List(0), rawReady: true),
          loopbackSourceFactory: _FakeLoopbackSource.new,
          windowListLoader: () async => const <ExternalWindowInfo>[],
          windowPollAttempts: 1,
          resourceAudioWait: Duration.zero,
          endpointListenable: endpoints,
          endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
        );
        controller.attachCaptureMemory(
          load: (String gameKey) => store[gameKey] ?? const GalCaptureMemory(),
          save: (String gameKey, GalCaptureMemory memory) =>
              store[gameKey] = memory,
        );
        return controller;
      }

      final GalHookSessionController first = build();
      expect(
        (await first.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
        isTrue,
      );
      first.setAudioFallbackPolicy(GalAudioFallbackPolicy.cleanOnly);
      expect(
        store[r'd:\anemoi\siglusengine.exe']?.audioFallbackPolicy,
        GalAudioFallbackPolicy.cleanOnly,
      );
      await first.close();

      final GalHookSessionController second = build();
      expect(
        (await second.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
        isTrue,
      );
      expect(
        second.state.audioFallbackPolicy,
        GalAudioFallbackPolicy.cleanOnly,
        reason: '策略必须在会话启动时就恢复——资源模式不枚举音轨，等音轨快照就等不到',
      );

      // 另一个游戏不得继承上一个游戏的策略（`_beginActivitySession` 重置记忆会话）。
      expect((await second.launchGame(r'D:\other\Game.exe')).launched, isTrue);
      expect(
        second.state.audioFallbackPolicy,
        GalAudioFallbackPolicy.full,
        reason: '换游戏必须按新 exe 重新加载记忆，不能串上一个游戏的选择',
      );

      await second.close();
      endpoints.dispose();
    },
  );

  test(
    'BUG-4247: audio fallback policy is restored when attaching to a running '
    'game, sharing the per-game memory with launch',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final Map<String, GalCaptureMemory> store = <String, GalCaptureMemory>{};
      const Map<int, String> exeByPid = <int, String>{
        101: r'D:\anemoi\SiglusEngine.exe',
        202: r'D:\other\Game.exe',
      };
      GalHookSessionController build() {
        final GalHookSessionController controller = GalHookSessionController(
          textService: service,
          isWindows: true,
          exe32BitProbe: (_) async => true,
          injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
          targetImagePathProbe: (int pid) => exeByPid[pid],
          engineSourceFactory:
              ({
                required int targetPid,
                required String? launchExe,
                required String injectorPath,
                required bool lunaPcHooks,
                int? lunaCodepage,
                List<String> launchArguments = const <String>[],
                String launchWorkdir = '',
                GalJapaneseLocaleMode japaneseLocaleMode =
                    kGalDefaultJapaneseLocaleMode,
                String? contentLanguage,
              }) =>
                  _FakeEngineSource(pairedBytes: Uint8List(0), rawReady: true),
          loopbackSourceFactory: _FakeLoopbackSource.new,
          windowListLoader: () async => const <ExternalWindowInfo>[],
          windowPollAttempts: 1,
          resourceAudioWait: Duration.zero,
          endpointListenable: endpoints,
          endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
        );
        controller.attachCaptureMemory(
          load: (String gameKey) => store[gameKey] ?? const GalCaptureMemory(),
          save: (String gameKey, GalCaptureMemory memory) =>
              store[gameKey] = memory,
        );
        return controller;
      }

      const ExternalWindowInfo anemoi = ExternalWindowInfo(
        hwnd: 11,
        pid: 101,
        title: 'anemoi',
      );
      const ExternalWindowInfo other = ExternalWindowInfo(
        hwnd: 22,
        pid: 202,
        title: 'other game',
      );

      // 附着会话里做的选择按 PID 反查出的 exe 落到该游戏的记忆。
      final GalHookSessionController first = build();
      await first.startAttachedCapture(anemoi);
      first.setAudioFallbackPolicy(GalAudioFallbackPolicy.cleanOnly);
      expect(
        store[r'd:\anemoi\siglusengine.exe']?.audioFallbackPolicy,
        GalAudioFallbackPolicy.cleanOnly,
      );
      await first.close();

      // 下一次附着同一游戏：会话一起就恢复，不等音轨快照。
      final GalHookSessionController second = build();
      await second.startAttachedCapture(anemoi);
      expect(
        second.state.audioFallbackPolicy,
        GalAudioFallbackPolicy.cleanOnly,
        reason: '附着已运行游戏必须与启动游戏走同一恢复入口，读回该游戏上次的降级选择',
      );

      // 换附着另一个游戏：按新 exe 重新加载记忆，不串上一个游戏（不做跨游戏全局默认）。
      await second.startAttachedCapture(other);
      expect(second.state.audioFallbackPolicy, GalAudioFallbackPolicy.full);

      // launch 与 attach 共用同一份按游戏记忆：附着时选的，启动同一 exe 时也读回。
      expect(
        (await second.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
        isTrue,
      );
      expect(
        second.state.audioFallbackPolicy,
        GalAudioFallbackPolicy.cleanOnly,
      );

      await second.close();
      endpoints.dispose();
    },
  );

  test(
    'text process pipeline is remembered per game and restored on launch',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final Map<String, GalCaptureMemory> store = <String, GalCaptureMemory>{};
      GalHookSessionController build() {
        final GalHookSessionController controller = GalHookSessionController(
          textService: service,
          isWindows: true,
          exe32BitProbe: (_) async => true,
          injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
          engineSourceFactory:
              ({
                required int targetPid,
                required String? launchExe,
                required String injectorPath,
                required bool lunaPcHooks,
                int? lunaCodepage,
                List<String> launchArguments = const <String>[],
                String launchWorkdir = '',
                GalJapaneseLocaleMode japaneseLocaleMode =
                    kGalDefaultJapaneseLocaleMode,
                String? contentLanguage,
              }) =>
                  _FakeEngineSource(pairedBytes: Uint8List(0), rawReady: true),
          loopbackSourceFactory: _FakeLoopbackSource.new,
          windowListLoader: () async => const <ExternalWindowInfo>[],
          windowPollAttempts: 1,
          resourceAudioWait: Duration.zero,
          endpointListenable: endpoints,
          endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
        );
        controller.attachCaptureMemory(
          load: (String gameKey) => store[gameKey] ?? const GalCaptureMemory(),
          save: (String gameKey, GalCaptureMemory memory) =>
              store[gameKey] = memory,
        );
        return controller;
      }

      const GalTextProcessPipeline pipeline = GalTextProcessPipeline(
        steps: <GalTextProcessStep>[
          GalTextProcessStep(
            id: 'dedupeAscending',
            kind: GalTextProcessKind.dedupeAscending,
          ),
          GalTextProcessStep(
            id: 'replace',
            kind: GalTextProcessKind.replace,
            pattern: r'\s+',
            replacement: '',
          ),
        ],
      );

      final GalHookSessionController first = build();
      expect(
        (await first.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
        isTrue,
      );
      expect(
        first.textProcessPipeline,
        kGalDefaultTextProcessPipeline,
        reason: '没存过管线的游戏用默认管线',
      );
      await first.setTextProcessPipeline(pipeline);
      expect(
        store[r'd:\anemoi\siglusengine.exe']?.textProcess.steps,
        pipeline.steps,
        reason: '设置管线必须当场落进这个游戏的捕获记忆',
      );
      await first.close();

      final GalHookSessionController second = build();
      expect(
        (await second.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
        isTrue,
      );
      expect(
        second.textProcessPipeline.steps,
        pipeline.steps,
        reason: '重开同一个游戏必须把上次编排的管线恢复到会话内存态',
      );
      expect(
        second.textProcessPipeline.apply('AABABCABCD'),
        'ABCD',
        reason: '恢复的是可执行管线本体，不只是一份存档结构',
      );

      // 换游戏不得继承上一个游戏的管线（`_beginActivitySession` 复位记忆会话）。
      expect((await second.launchGame(r'D:\other\Game.exe')).launched, isTrue);
      expect(second.textProcessPipeline, kGalDefaultTextProcessPipeline);

      await second.close();
      endpoints.dispose();
    },
  );

  test('launchGame passes Luna PC hooks for Unity IL2CPP layout', () async {
    final Directory dir = await Directory.systemTemp.createTemp(
      'gal_manosaba_',
    );
    final File exe = File('${dir.path}${Platform.pathSeparator}manosaba.exe');
    await exe.writeAsBytes(<int>[0], flush: true);
    // 判据是 Unity 目录结构，不是 exe 名：manosaba 的真实布局是
    // UnityPlayer.dll + GameAssembly.dll。
    await File(
      '${dir.path}${Platform.pathSeparator}UnityPlayer.dll',
    ).writeAsBytes(<int>[1], flush: true);
    await File(
      '${dir.path}${Platform.pathSeparator}GameAssembly.dll',
    ).writeAsBytes(<int>[1], flush: true);
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
    );
    bool? capturedLunaPcHooks;
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) {
            capturedLunaPcHooks = lunaPcHooks;
            return engine;
          },
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    try {
      expect((await controller.launchGame(exe.path)).launched, isTrue);
      expect(capturedLunaPcHooks, isTrue);
      final GalHookEvent launch = controller.events.firstWhere(
        (GalHookEvent event) => event.code == 'game.launch_started',
      );
      expect(launch.details['lunaPcHooks'], isTrue);
      expect(launch.details['arch'], 'x64');
    } finally {
      await controller.close();
      endpoints.dispose();
      if (dir.existsSync()) await dir.delete(recursive: true);
    }
  });

  test(
    'thread discovery reaches selector without becoming a captured line',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        textReady: true,
        polledLines: const <GalHookedLine>[
          GalHookedLine(
            seq: 1,
            timestampMs: 123456,
            text: '',
            threadId: 9,
            threadAddress: 0xf94600,
            sourceKind: 2,
            eventKind: GalTextEventKind.threadDiscovered,
            hookName: 'TextRender',
            hookCode: 'HS932@f94600',
          ),
        ],
      );
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: () => loopback,
        textPollInterval: const Duration(milliseconds: 5),
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 8, pid: 909, title: '9nine'),
      );
      // v13：采集期不再按选定线程丢行，过滤挪到消费期，
      // 「选了哪条线程」因此成了本用例的显式前提。
      await controller.selectTextThread(9);
      await untilReal(
        () => service.textThreads.isNotEmpty,
        what: 'service.textThreads.isNotEmpty',
      );

      expect(service.entries, isEmpty);
      expect(service.textThreads, hasLength(1));
      expect(service.textThreads.single.label, 'TextRender · 0xf94600');
      expect(service.textThreads.single.lineCount, 0);
      expect(service.textThreads.single.nativeThreadId, 9);

      await controller.close();
      endpoints.dispose();
    },
  );

  test('系统 UI 文字行被 poll 剔除，只有真台词进入文本服务', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
      polledLines: const <GalHookedLine>[
        // 读档确认句（系统 UI）——必须被剔除，不进查词面板。
        GalHookedLine(
          seq: 1,
          timestampMs: 111,
          text: 'No.05のデータをロードします',
          threadId: 9,
          hookName: 'TextRender',
        ),
        // 真台词——必须放行。
        GalHookedLine(
          seq: 2,
          timestampMs: 222,
          text: 'やめろ化け物め！',
          threadId: 9,
          hookName: 'TextRender',
        ),
      ],
    );
    final _FakeLoopbackSource loopback = _FakeLoopbackSource();
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: () => loopback,
      textPollInterval: const Duration(milliseconds: 5),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: 909, title: 'Test Game'),
    );
    // v13：采集期不再按选定线程丢行，过滤挪到消费期，
    // 「选了哪条线程」因此成了本用例的显式前提。
    await controller.selectTextThread(9);
    await untilReal(
      () => service.entries.isNotEmpty,
      what: 'service.entries.isNotEmpty',
    );

    expect(
      service.entries.map((TexthookerLineEntry e) => e.text).toList(),
      <String>['やめろ化け物め！'],
      reason: '系统 UI 文字（读档确认句）应被剔除，只放行真台词',
    );

    await controller.close();
    endpoints.dispose();
  });

  test(
    'BUG-1060 text-only engine ignores stale PCM and caches loopback audio',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        textReady: true,
        polledLines: const <GalHookedLine>[
          GalHookedLine(
            seq: 1,
            timestampMs: 123456,
            text: 'やめろ化け物め！',
            threadId: 99,
            hookName: 'Unity',
          ),
        ],
        // 真实故障里 helper 虽未通过 PCM readiness，旧 DirectSound 段仍可被
        // grabUtterance 读到。降级会话必须忽略它，不能把碎片伪装成 Loopback。
        utteranceSlice: GalAudioSlice(
          pcm: Uint8List(192000),
          format: const PcmFormat(
            sampleRate: 48000,
            channels: 2,
            bitsPerSample: 16,
            isFloat: false,
          ),
        ),
      );
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: () => loopback,
        textPollInterval: const Duration(milliseconds: 5),
        // BUG-1101：逐行 loopback 改成「延迟冻结」（台词到达后等本句语音进环再抓）。
        // 单测把等待压到 10ms，断言的仍是同一条链路。
        loopbackFreezeDelay: const Duration(milliseconds: 10),
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 7, pid: 19332, title: 'manosaba'),
      );

      expect(controller.state.phase, GalHookSessionPhase.degraded);
      expect(controller.state.audioBackend, GalHookAudioBackend.systemLoopback);
      expect(controller.state.fallbackReason, 'engine_pcm_unavailable');
      expect(
        engine.stopCalls,
        0,
        reason: 'text helper must remain alive when only engine PCM is absent',
      );
      expect(loopback.startCalls, 1);
      expect(
        await controller.selectTextThread(99),
        isTrue,
        reason: 'retained engine helper must still accept Luna thread choices',
      );

      // 等这一行的回环取音落定（取到切片 → 标 fallback → 人声检测改写 reason）：
      // grabRecentCalls 在 grabRecent 一被调用就涨，那时行还停在 pending。
      await untilReal(
        () => _loopbackVoiceSettled(service),
        what: '回环语音落定到唯一一行',
      );
      expect(service.entries, hasLength(1));
      expect(service.entries.single.text, 'やめろ化け物め！');
      expect(
        service.entries.single.audioStatus,
        TexthookerLineAudioStatus.fallback,
        reason: 'loopback availability must not be mislabeled as no audio',
      );
      expect(service.entries.single.audioBackend, 'system_loopback');
      expect(
        loopback.grabRecentCalls,
        1,
        reason: 'loopback audio is cached when the exact line arrives',
      );
      expect(
        engine.utteranceTimestamps,
        isEmpty,
        reason: 'failed engine PCM readiness must remain authoritative',
      );

      await controller.captureAudioBytes(
        lineId: service.entries.single.id,
        sentence: service.entries.single.text,
        outputExtension: 'aac',
      );
      expect(
        loopback.grabRecentCalls,
        2,
        reason:
            'the line is still current (no next line yet), so mining closes '
            'its window at "now" once (BUG-3575); a line already superseded '
            'is never re-recorded (gal_audio_degrade_track_test)',
      );
      expect(
        engine.utteranceTimestamps,
        isEmpty,
        reason: 'mining must not revive stale engine PCM in a loopback session',
      );

      await controller.close();
      expect(engine.stopCalls, 1);
      expect(loopback.stopCalls, 1);
      endpoints.dispose();
    },
  );

  // BUG-5550（反馈 T3n0B8tO7F）：loopback 切片只证明电脑在出声，不证明这句有配音。
  // 锁定切片后必须经人声检测落定 fallbackReason，旧实现一律写死
  // `engine_utterance_unavailable`，朗读裁决因此把旁白句也当成「有原声」。
  GalHookSessionController bug5550Controller({
    required TexthookerService service,
    required ChangeNotifier endpoints,
    required _FakeLoopbackSource loopback,
    GalLoopbackVoiceDetector? detector,
  }) {
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
      polledLines: const <GalHookedLine>[
        GalHookedLine(
          seq: 1,
          timestampMs: 123456,
          text: 'やめろ化け物め！',
          threadId: 99,
          hookName: 'Unity',
        ),
      ],
    );
    return GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: () => loopback,
      loopbackVoiceDetector: detector,
      textPollInterval: const Duration(milliseconds: 5),
      loopbackFreezeDelay: const Duration(milliseconds: 10),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );
  }

  for (final (bool?, String) c in <(bool?, String)>[
    (false, kGalLineNoVoiceReason),
    (true, kGalLoopbackVoiceDetectedReason),
    (null, kGalLoopbackVoiceUnverifiedReason),
  ]) {
    test('BUG-5550 loopback slice voice detection speech=${c.$1} '
        '-> ${c.$2}', () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final _FakeVoiceDetector detector = _FakeVoiceDetector(c.$1);
      final GalHookSessionController controller = bug5550Controller(
        service: service,
        endpoints: endpoints,
        loopback: loopback,
        detector: detector,
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 7, pid: 19332, title: 'manosaba'),
      );
      // v13：采集期不按线程丢行，消费期才过滤，选线程是本用例的显式前提。
      expect(await controller.selectTextThread(99), isTrue);
      await untilReal(() => detector.calls != 0, what: 'detector.calls != 0');
      expect(detector.calls, 1, reason: 'the locked slice must be checked');
      expect(
        detector.leadInMs,
        1000,
        reason: 'the pre-roll belongs to the previous line',
      );
      expect(
        service.entries.single.fallbackReason,
        kGalLoopbackVoiceCheckingReason,
        reason: 'until the detector answers, the line has no voice evidence',
      );
      detector.answer();
      await Future<void>.delayed(Duration.zero);
      expect(
        service.entries.single.audioStatus,
        TexthookerLineAudioStatus.fallback,
        reason: 'the slice stays usable for mining either way',
      );
      expect(service.entries.single.fallbackReason, c.$2);

      await controller.close();
      endpoints.dispose();
    });
  }

  test(
    'BUG-5550 without a detector the loopback slice is unverified',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final GalHookSessionController controller = bug5550Controller(
        service: service,
        endpoints: endpoints,
        loopback: loopback,
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 7, pid: 19332, title: 'manosaba'),
      );
      expect(await controller.selectTextThread(99), isTrue);
      // 等人声检测改写完 reason（不是等 grabRecent 被调用、再睡 5ms 猜它写完了）。
      await untilReal(
        () => _loopbackVoiceSettled(service),
        what: '回环语音落定到唯一一行',
      );
      expect(
        service.entries.single.fallbackReason,
        kGalLoopbackVoiceUnverifiedReason,
      );

      await controller.close();
      endpoints.dispose();
    },
  );

  test('resource voice is primary while loopback remains a fallback', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List.fromList(<int>[7, 8, 9]),
      rawReady: true,
      pairedCandidate: true,
      polledLines: const <GalHookedLine>[
        GalHookedLine(
          seq: 1,
          timestampMs: 609653421,
          text: '「ひょ、とっ、ほあたぁ！」',
          threadId: 5,
          hookName: 'SiglusEngine exact',
        ),
      ],
    );
    final _FakeLoopbackSource loopback = _FakeLoopbackSource();
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: () => loopback,
      textPollInterval: const Duration(milliseconds: 5),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 9, pid: 28140, title: 'anemoi'),
    );
    // v13：采集期不再按选定线程丢行，过滤挪到消费期，
    // 「选了哪条线程」因此成了本用例的显式前提。
    await controller.selectTextThread(5);
    expect(controller.state.audioBackend, GalHookAudioBackend.gameResource);
    expect(
      controller.state.audioFormat,
      isNull,
      reason: 'resource-only readiness must not be presented as fake PCM',
    );
    expect(
      loopback.startCalls,
      1,
      reason: 'loopback must remain available behind the resource source',
    );

    await untilReal(
      () => service.entries.isNotEmpty,
      what: 'service.entries.isNotEmpty',
    );
    expect(
      service.entries.single.audioStatus,
      TexthookerLineAudioStatus.matched,
    );
    expect(service.entries.single.audioBackend, 'game_resource');
    expect(service.entries.single.audioResourceId, 'fake-609653421.ogg');

    final TexthookerLineEntry historicalLine = service.entries.single;
    final Uint8List? historicalAudio = await controller.captureAudioBytes(
      lineId: historicalLine.id,
      sentence: historicalLine.text,
      outputExtension: 'aac',
    );
    expect(historicalAudio, <int>[7, 8, 9]);
    expect(engine.pairedResourceIds, <String?>[
      'fake-609653421.ogg',
    ], reason: '历史句必须按行内固化的资源 ID 直接导出，不能重新猜最新语音');
    expect(engine.findEventIds, <int?>[1]);
    expect(engine.pairedEventIds, <int?>[1]);

    await controller.close();
    expect(engine.stopCalls, 1);
    expect(loopback.stopCalls, 1);
    endpoints.dispose();
  });

  test(
    'RealLive replay fixture selects resource audio through production pairing',
    () async {
      final Map<String, dynamic> fixture =
          jsonDecode(
                await File(
                  'test/fixtures/galhook/reallive_replay.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      final Map<String, dynamic> expected =
          fixture['expected'] as Map<String, dynamic>;
      final Map<String, dynamic> card =
          (expected['cards'] as List<dynamic>).single as Map<String, dynamic>;

      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List.fromList(<int>[11, 12, 13]),
        rawReady: true,
        pairedCandidate: true,
        polledLines: const <GalHookedLine>[
          GalHookedLine(
            seq: 1,
            timestampMs: 2000,
            text: 'synthetic reallive line',
            threadId: 19,
            hookName: 'RealLive fixture',
          ),
        ],
      );
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => true,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: () => loopback,
        textPollInterval: const Duration(milliseconds: 5),
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(
          hwnd: 21,
          pid: 2200,
          title: 'RealLive fixture',
        ),
      );
      // v13：采集期不再按选定线程丢行，过滤挪到消费期，
      // 「选了哪条线程」因此成了本用例的显式前提。
      await controller.selectTextThread(19);
      await untilReal(
        () => service.entries.isNotEmpty,
        what: 'service.entries.isNotEmpty',
      );
      expect(service.entries.single.audioBackend, 'game_resource');
      expect(card['audio_backend'], 'resource_audio');
      expect(
        service.entries.single.audioStatus,
        TexthookerLineAudioStatus.matched,
      );
      expect(
        loopback.startCalls,
        1,
        reason: 'loopback stays available as fallback',
      );

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'late KiriKiri resource hook upgrades loopback and pairs the line',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List.fromList(<int>[4, 5, 6]),
        audioFormat: null,
        textReady: true,
        lateRawReady: true,
        pairedCandidate: true,
        polledLines: const <GalHookedLine>[
          GalHookedLine(
            seq: 1,
            timestampMs: 611165750,
            text: 'これからたくさんデートもできる。',
            threadId: 4948456556519461331,
            hookName: 'EmbedKrkrZ',
          ),
        ],
      );
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => true,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: () => loopback,
        textPollInterval: const Duration(milliseconds: 5),
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 11, pid: 22812, title: '9-nine'),
      );
      // v13：采集期不再按选定线程丢行，过滤挪到消费期，
      // 「选了哪条线程」因此成了本用例的显式前提。
      await controller.selectTextThread(4948456556519461331);
      expect(controller.state.audioBackend, GalHookAudioBackend.systemLoopback);

      await untilReal(
        () =>
            !(service.entries.isEmpty ||
                controller.state.audioBackend !=
                    GalHookAudioBackend.gameResource),
        what:
            '!(service.entries.isEmpty || controller.state.audioBackend != GalHookAudioBackend.gameResource)',
      );

      expect(engine.readinessRefreshCalls, greaterThan(0));
      expect(controller.state.audioBackend, GalHookAudioBackend.gameResource);
      expect(controller.state.fallbackReason, isNull);
      expect(
        loopback.stopCalls,
        0,
        reason: 'loopback remains alive only as the per-line fallback',
      );
      expect(
        service.entries.single.audioStatus,
        TexthookerLineAudioStatus.matched,
      );
      expect(service.entries.single.audioBackend, 'game_resource');
      expect(
        controller.events.map((event) => event.code),
        contains('audio.game_resource_late_ready'),
      );

      await controller.close();
      endpoints.dispose();
    },
  );

  test(
    'engine PCM is frozen on line arrival and reused for that line',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        polledLines: const <GalHookedLine>[
          GalHookedLine(
            seq: 7,
            timestampMs: 654321,
            text: 'エンジン音声の台詞',
            threadId: 5,
            hookName: 'Siglus',
          ),
        ],
        utteranceSlice: GalAudioSlice(
          pcm: Uint8List(17640),
          format: const PcmFormat(
            sampleRate: 44100,
            channels: 1,
            bitsPerSample: 16,
            isFloat: false,
          ),
        ),
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        textPollInterval: const Duration(milliseconds: 5),
        // 本例守的是「首取即冻结 + 制卡复用缓存」这半条契约，与 BUG-1109 的增长收敛无关。
        // 关掉收敛让 grab 次数确定为 1，否则断言会随机器快慢抖动（收敛见
        // gal_utterance_settle_test.dart）。
        utteranceSettleMax: Duration.zero,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 13, pid: 777, title: 'Engine game'),
      );
      // v13：采集期不再按选定线程丢行，过滤挪到消费期，
      // 「选了哪条线程」因此成了本用例的显式前提。
      await controller.selectTextThread(5);
      await untilReal(
        () => service.entries.isNotEmpty,
        what: 'service.entries.isNotEmpty',
      );
      final TexthookerLineEntry entry = service.entries.single;
      expect(entry.audioStatus, TexthookerLineAudioStatus.matched);
      expect(entry.audioBackend, 'engine_pcm');
      expect(engine.utteranceTimestamps, <int>[654321]);

      await controller.captureAudioBytes(
        lineId: entry.id,
        sentence: entry.text,
        outputExtension: 'aac',
      );
      expect(
        engine.utteranceTimestamps,
        <int>[654321, 654321],
        reason:
            'mining does one closing grab for this exact line timestamp '
            '(BUG-3575: tail that arrived after settle stopped); it never '
            'grabs any other line',
      );

      await controller.close();
      endpoints.dispose();
    },
  );

  test('mine 阶段解析语音一律禁用「最新语音」兜底（BUG-955 ①）', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
    );
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    expect(
      (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
      isTrue,
    );
    final TexthookerLineEntry entry = service.appendLine('siglus line')!;
    await controller.captureAudioBytes(
      lineId: entry.id,
      sentence: entry.text,
      outputExtension: 'aac',
    );

    expect(
      engine.grabFallbackFlags,
      isNotEmpty,
      reason: 'mine 路径应真的调用了 grabPairedVoiceBytes',
    );
    expect(
      engine.grabFallbackFlags.every((bool f) => f == false),
      isTrue,
      reason: 'BUG-955：mine 阶段绝不允许最新语音兜底（防历史行借当前语音）',
    );

    await controller.close();
    endpoints.dispose();
  });

  test('BUG-1049：窗口迟到时会话继续重绑，不停在 window_not_found', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
    );
    // 启动那一刻游戏窗口还没建好（带启动器/壳解包的真实情况）；几秒后才出现。
    List<ExternalWindowInfo> windows = const <ExternalWindowInfo>[];
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => windows,
      windowPollAttempts: 1,
      windowRebindInterval: const Duration(milliseconds: 10),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    expect(
      (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
      isTrue,
    );
    // v13：采集期不再按选定线程丢行，过滤挪到消费期，
    // 「选了哪条线程」因此成了本用例的显式前提。
    await controller.selectTextThread(1);
    expect(controller.state.boundWindow, isNull);
    expect(controller.state.phase, GalHookSessionPhase.degraded);
    expect(controller.state.fallbackReason, 'window_not_found');

    // 窗口出现（pid 与 hook 注入的目标一致）。
    windows = const <ExternalWindowInfo>[
      ExternalWindowInfo(hwnd: 12, pid: 9, title: '别的窗口'),
      ExternalWindowInfo(hwnd: 34, pid: 4242, title: '天使☆騒々 RE-BOOT!'),
    ];
    await untilReal(
      () => controller.state.boundWindow != null,
      what: 'controller.state.boundWindow != null',
    );

    expect(
      controller.state.boundWindow?.hwnd,
      34,
      reason: '游戏窗口一出现就该自动绑上，不必用户手动去选',
    );
    expect(controller.state.fallbackReason, isNull);
    expect(controller.state.phase, isNot(GalHookSessionPhase.degraded));
    expect(
      controller.events.map((GalHookEvent event) => event.code),
      contains('window.auto_bound_late'),
    );

    await controller.close();
    endpoints.dispose();
  });

  test('BUG-2890：启动设置对话框关掉后改绑到随后出现的主窗口', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
    );
    // CatSystem2 / CMVS：进程第一个可见窗口是「画面モード / 起動時の設定」对话框。
    const ExternalWindowInfo dialog = ExternalWindowInfo(
      hwnd: 21,
      pid: 4242,
      title: '起動時の設定',
    );
    const ExternalWindowInfo main = ExternalWindowInfo(
      hwnd: 34,
      pid: 4242,
      title: 'リアライブ・体験版',
    );
    List<ExternalWindowInfo> windows = const <ExternalWindowInfo>[
      ExternalWindowInfo(hwnd: 12, pid: 9, title: '别的窗口'),
      dialog,
    ];
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => windows,
      windowPollAttempts: 1,
      windowRebindInterval: const Duration(milliseconds: 10),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    expect(
      (await controller.launchGame(r'D:\realive\cmvs32.exe')).launched,
      isTrue,
    );
    expect(controller.state.boundWindow?.hwnd, dialog.hwnd);

    // 对话框关掉、主窗口还没建：没有替代窗口时保留原绑定，不清空。
    windows = const <ExternalWindowInfo>[];
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(controller.state.boundWindow?.hwnd, dialog.hwnd);

    // 主窗口出现：改绑过去。
    windows = const <ExternalWindowInfo>[main];
    await untilReal(
      () => !(controller.state.boundWindow?.hwnd != 34),
      what: '!(controller.state.boundWindow?.hwnd != 34)',
    );
    expect(
      controller.state.boundWindow?.hwnd,
      main.hwnd,
      reason: '绑定必须跟着窗口生命周期走，不能永远指着已销毁的对话框',
    );
    expect(
      controller.events.map((GalHookEvent event) => event.code),
      contains('window.rebound'),
    );

    // 主窗口还活着时，同进程再冒出别的窗口（如游戏内的退出确认框）不得抢走绑定。
    windows = const <ExternalWindowInfo>[
      ExternalWindowInfo(hwnd: 56, pid: 4242, title: '終了'),
      main,
    ];
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(controller.state.boundWindow?.hwnd, main.hwnd);

    await controller.close();
    endpoints.dispose();
  });

  test('BUG-1049：会话停止后不再继续重绑窗口', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
    );
    List<ExternalWindowInfo> windows = const <ExternalWindowInfo>[];
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => windows,
      windowPollAttempts: 1,
      windowRebindInterval: const Duration(milliseconds: 10),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    expect(
      (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
      isTrue,
    );
    // v13：采集期不再按选定线程丢行，过滤挪到消费期，
    // 「选了哪条线程」因此成了本用例的显式前提。
    await controller.selectTextThread(1);
    await controller.stopCapture(keepBinding: false);
    windows = const <ExternalWindowInfo>[
      ExternalWindowInfo(hwnd: 34, pid: 4242, title: '天使☆騒々 RE-BOOT!'),
    ];
    await Future<void>.delayed(const Duration(milliseconds: 60));

    expect(
      controller.state.boundWindow,
      isNull,
      reason: '会话已停，迟到的窗口不该把 app 拉回一条死会话',
    );

    await controller.close();
    endpoints.dispose();
  });

  test('旧窗口重绑完成时不会清掉新会话的 in-flight 标志', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final Completer<void> firstRebindEntered = Completer<void>();
    final Completer<void> releaseFirstRebind = Completer<void>();
    final Completer<void> secondRebindEntered = Completer<void>();
    final Completer<void> releaseSecondRebind = Completer<void>();
    final _FakeEngineSource first = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      launched: 4242,
    );
    final _FakeEngineSource second = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      launched: 5252,
    );
    final List<_FakeEngineSource> engines = <_FakeEngineSource>[first, second];
    int windowCalls = 0;
    Future<List<ExternalWindowInfo>> loadWindows() async {
      windowCalls++;
      if (windowCalls == 2) {
        if (!firstRebindEntered.isCompleted) firstRebindEntered.complete();
        await releaseFirstRebind.future;
      } else if (windowCalls == 4) {
        if (!secondRebindEntered.isCompleted) secondRebindEntered.complete();
        await releaseSecondRebind.future;
      }
      return const <ExternalWindowInfo>[];
    }

    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engines.removeAt(0),
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: loadWindows,
      windowPollAttempts: 1,
      windowRebindInterval: const Duration(milliseconds: 5),
      engineRetryBackoff: const <Duration>[],
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    expect(
      (await controller.launchGame(r'D:\first\game.exe')).launched,
      isTrue,
    );
    await firstRebindEntered.future;

    final Future<GalHookLaunchResult> relaunch = controller.launchGame(
      r'D:\second\game.exe',
    );
    await secondRebindEntered.future;

    // Let the old generation finish while the new generation is still inside
    // its window query. An unowned completion would clear the new gate and
    // cause duplicate queries on the next timer tick.
    releaseFirstRebind.complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(windowCalls, 4, reason: '旧重绑完成不得让新重绑在仍未返回时被重复启动');

    releaseSecondRebind.complete();
    await relaunch;
    await controller.close();
    endpoints.dispose();
  });

  // BUG-2564：hook 字数写入 StudyClock，去抖后不等停止监听即可见。
  // 无稳定身份的台词不落段，由下一条 DB 用例守。
  test('BUG-2564：hook 台词字数经 StudyClock 落 game 段，去抖后不等停止监听即可见', () async {
    final FushiDatabase db = await _openDbWithLibraryGame();
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
      polledLines: const <GalHookedLine>[
        GalHookedLine(
          seq: 1,
          timestampMs: 1000,
          text: 'あいうえお', // 5 字
          threadId: 1,
          hookName: 'Unity',
        ),
        GalHookedLine(
          seq: 2,
          timestampMs: 2000,
          text: 'かきくけこさ', // 6 字
          threadId: 1,
          hookName: 'Unity',
        ),
      ],
    );
    // 统计日边界 4 点、当前 02:30 → 段应记到「昨日」的 dateKey。
    final int savedResetHour = _kCal.dayResetHour;
    _kCal = StatCalendar(dayResetHour: 4, weekStartDay: _kCal.weekStartDay);
    addTearDown(
      () => _kCal = StatCalendar(
        dayResetHour: savedResetHour,
        weekStartDay: _kCal.weekStartDay,
      ),
    );
    final DateTime now = DateTime(2026, 9, 16, 2, 30);
    final GalHookSessionController controller = _buildAttachedLibraryController(
      service: service,
      endpoints: endpoints,
      engine: engine,
      db: db,
      now: () => now,
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: 909, title: '窗口标题'),
    );
    await controller.selectTextThread(1);
    await untilReal(
      () => !(service.entries.length < 2),
      what: '!(service.entries.length < 2)',
    );
    expect(service.entries, hasLength(2));

    // 不停止监听：去抖（测试注入 5ms）后段已写穿，两行合计 5 + 6 = 11 字。
    List<StudySegmentRow> rows = const <StudySegmentRow>[];
    await untilRealAsync(() async {
      rows = await db.getStudySegments();
      return rows.isNotEmpty && rows.single.chars >= 11;
    }, what: 'study_segments 写穿到 11 字');
    expect(rows, hasLength(1), reason: '两行记到同一段（同 uid 绝对值 upsert）');
    final StudySegmentRow live = rows.single;
    expect(live.chars, 11);
    expect(live.mediaKind, kActivityMediaGame);
    expect(live.mediaKey, _kLiveGameId, reason: 'attach 经 PID→exe 反查到库内身份');
    expect(live.title, _kLiveGameName);
    expect(live.durationMs, 0, reason: 'hook 文本路径只记字数，时长真相源是 galgame_sessions');
    expect(live.dateKey, '2026-09-15', reason: 'dateKey 按统计日边界 statDateKeyOf');
    expect(live.hour, 2);

    // 停止监听 = 停表：同 uid 同值，不会多出一行、不会翻倍。
    await controller.stopCapture();
    final List<StudySegmentRow> after = await db.getStudySegments();
    expect(after, hasLength(1));
    expect(after.single.uid, live.uid);
    expect(after.single.chars, 11);
    expect(
      await db.getRecentActivityEvents(eventTypes: <String>[kActivityGame]),
      isEmpty,
      reason: 'v92 起 hook 字数不再写 activity_events（第二本账）',
    );

    await controller.close();
    endpoints.dispose();
  });

  // 控制通道 / AI 按「这些数据是哪个游戏产生的」判锁：停止清了身份，缓冲还在。
  test('停止、解绑之后，缓冲里的台词与事件仍认得出来自哪个游戏；换游戏另记一笔', () async {
    final FushiDatabase db = await _openDbWithLibraryGame();
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final GalHookSessionController controller = _buildAttachedLibraryController(
      service: service,
      endpoints: endpoints,
      engine: _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        textReady: true,
      ),
      db: db,
    );
    addTearDown(() async {
      await controller.close();
      endpoints.dispose();
    });
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: 909, title: '窗口标题'),
    );
    final TexthookerLineEntry line = service.appendLine('台詞')!;
    await controller.stopCapture(keepBinding: false);

    String? ownerAt(DateTime at) =>
        GalHookCaptureOrigin.at(controller.captureOrigins, at)?.executable;
    expect(controller.currentCaptureExecutable, isNull);
    expect(service.entries, isNotEmpty);
    expect(controller.captureOrigins, hasLength(1));
    expect(ownerAt(line.receivedAt), _kLiveGameExe);
    expect(ownerAt(controller.events.last.timestamp), _kLiveGameExe);

    await controller.bindWindow(
      const ExternalWindowInfo(hwnd: 9, pid: 910, title: '别的窗口'),
    );
    expect(controller.captureOrigins, hasLength(2));
    expect(controller.captureOrigins.last.executable, isNull);
    expect(ownerAt(line.receivedAt), _kLiveGameExe);
  });

  // OCR 游戏模式（拍板台 v5GSgDau9u）：打字机停顿先识别到半句、再识别到整句，台词流把续写
  // 折进同一行（行 id 不变）。字数必须按整句计，不能停在第一次识别到的半句上。
  test('OCR 续写折进同一行后字数按整句计（不停在半句）', () async {
    final FushiDatabase db = await _openDbWithLibraryGame();
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    late void Function(String text) emitLine;
    final GalHookSessionController controller = _buildAttachedLibraryController(
      service: service,
      endpoints: endpoints,
      engine: _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        textReady: true,
      ),
      db: db,
      ocrSourceFactory:
          ({
            required int hwnd,
            required GalOcrRegion region,
            required bool binarize,
            required GalOcrRecognize recognize,
            required void Function(String text) onLine,
            required void Function(GalOcrSourceIssue issue, Object? detail)
            onIssue,
          }) {
            emitLine = onLine;
            return GalOcrLineSource(
              hwnd: hwnd,
              region: region,
              binarize: binarize,
              recognize: recognize,
              onLine: onLine,
              interval: const Duration(hours: 1),
              capture: (int _) async =>
                  const WindowCaptureResult(error: 'test'),
            );
          },
    );

    await controller.startOcrCapture(
      const ExternalWindowInfo(hwnd: 8, pid: 909, title: '窗口标题'),
      region: GalOcrRegion.defaultDialogue,
      recognize: (Uint8List rgba, int width, int height) async =>
          const GalOcrRecognition(''),
    );
    emitLine('今日はとても'); // 6 字
    emitLine('今日はとてもいい天気ですね'); // 整句 13 字
    expect(service.entries, hasLength(1), reason: '续写折进同一行');

    List<StudySegmentRow> rows = const <StudySegmentRow>[];
    await untilRealAsync(() async {
      rows = await db.getStudySegments();
      return rows.isNotEmpty && rows.single.chars >= 13;
    }, what: 'study_segments 写穿到 13 字');
    expect(rows, hasLength(1));
    expect(rows.single.chars, 13, reason: '续写的新尾巴也要计入，不能只计第一次识别到的半句');

    await controller.stopCapture();
    await controller.close();
    endpoints.dispose();
  });

  test('v92：无稳定身份（attach 未识别游戏）时默认写入方不落段、不写 activity 行', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
      polledLines: const <GalHookedLine>[
        GalHookedLine(
          seq: 1,
          timestampMs: 1000,
          text: 'あいうえお',
          threadId: 1,
          hookName: 'Unity',
        ),
      ],
    );
    final _FakeLoopbackSource loopback = _FakeLoopbackSource();
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: () => loopback,
      textPollInterval: const Duration(milliseconds: 5),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );
    controller.attachActivityDatabase(() => db, calendar: () => _kCal);

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: 909, title: 'サノバウィッチ'),
    );
    await controller.selectTextThread(1);
    await untilReal(
      () => service.entries.isNotEmpty,
      what: 'service.entries.isNotEmpty',
    );
    expect(service.entries, hasLength(1));

    await controller.stopCapture();
    // 没有任何写入可等，给 unawaited 的 flush 一个足够的窗口后再断言「确实没写」。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      await db.getStudySegments(),
      isEmpty,
      reason: 'mediaKey 空 = 没有可归属的媒体身份，统计永不按 title 认身份',
    );
    expect(
      await db.getRecentActivityEvents(eventTypes: <String>[kActivityGame]),
      isEmpty,
      reason: 'v92 起 hook 字数不再写 activity_events（第二本账）',
    );

    await controller.close();
    endpoints.dispose();
  });

  test('游戏库启动活动统一写 galgames.id 与当前显示名，不再把 exePath 当 mediaKey', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
      polledLines: const <GalHookedLine>[
        GalHookedLine(
          seq: 1,
          timestampMs: 1000,
          text: '統一された活動',
          threadId: 1,
          hookName: 'Unity',
        ),
      ],
    );
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      textPollInterval: const Duration(milliseconds: 5),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );
    controller.attachActivityDatabase(() => db, calendar: () => _kCal);

    final GalHookLaunchResult result = await controller.launchGame(
      r'D:\Games\LegacyName.exe',
      gameId: 'galgame-row-42',
      gameTitle: '统一后的显示名',
    );
    // v13：采集期不再按选定线程丢行，过滤挪到消费期，
    // 「选了哪条线程」因此成了本用例的显式前提。
    await controller.selectTextThread(1);
    expect(result.launched, isTrue);
    await untilReal(
      () => service.entries.isNotEmpty,
      what: 'service.entries.isNotEmpty',
    );
    expect(service.entries, hasLength(1));

    await controller.stopCapture();
    // v92：默认写入方落 study_segments 一条 chars-only 段（时长恒 0：时长真相源
    // 是 galgame_sessions）。flush 内写入是 unawaited，轮询等其完成。
    List<StudySegmentRow> rows = const <StudySegmentRow>[];
    await untilRealAsync(() async {
      rows = await db.getStudySegments();
      return rows.isNotEmpty;
    }, what: 'flush 写出 study_segments 行');
    expect(rows, hasLength(1));
    expect(rows.single.mediaKind, kActivityMediaGame);
    expect(rows.single.title, '统一后的显示名');
    expect(rows.single.mediaKey, 'galgame-row-42');
    expect(rows.single.mediaKey, isNot(r'D:\Games\LegacyName.exe'));
    expect(rows.single.chars, '統一された活動'.length);
    expect(rows.single.durationMs, 0, reason: 'hook 文本路径只记字数，不记时长');
    expect(
      await db.getRecentActivityEvents(eventTypes: <String>[kActivityGame]),
      isEmpty,
      reason: 'v92 起 hook 字数不再写 activity_events（第二本账）',
    );

    await controller.close();
    endpoints.dispose();
  });

  test('BUG-1085：重复台词/标点不计入字数，引擎计数后外部通道行不再双计', () async {
    final FushiDatabase db = await _openDbWithLibraryGame();
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
      polledLines: const <GalHookedLine>[
        GalHookedLine(
          seq: 1,
          timestampMs: 1000,
          text: '「こんにちは。」', // 5 字（括号句号不计）
          threadId: 1,
          hookName: 'Unity',
        ),
        GalHookedLine(
          seq: 2,
          timestampMs: 2000,
          text: '「こんにちは。」', // 引擎重发同句 → 0
          threadId: 1,
          hookName: 'Unity',
        ),
        GalHookedLine(
          seq: 3,
          timestampMs: 3000,
          text: 'ありがとう', // 5 字
          threadId: 1,
          hookName: 'Unity',
        ),
      ],
    );
    final GalHookSessionController controller = _buildAttachedLibraryController(
      service: service,
      endpoints: endpoints,
      engine: engine,
      db: db,
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: 909, title: 'サノバウィッチ'),
    );
    // v13：采集期不再按选定线程丢行，过滤挪到消费期，
    // 「选了哪条线程」因此成了本用例的显式前提。
    await controller.selectTextThread(1);
    await untilReal(
      () => !(service.entries.length < 3),
      what: '!(service.entries.length < 3)',
    );
    expect(service.entries, hasLength(3));

    // 引擎已计数后，外部 WS 通道送来的同游戏台词不得再计（Luna 并行双计场景）。
    service.appendLine('外部フックの台詞', source: TexthookerLineSource.websocket);

    // stopCapture 停表并 await 最后一笔写完成。
    await controller.stopCapture();
    final List<StudySegmentRow> rows = await db.getStudySegments();
    expect(rows, hasLength(1));
    // 5（首句去标点）+ 0（重发）+ 5（ありがとう）；外部行被单计数源门挡下。
    expect(rows.single.chars, 10);

    await controller.close();
    endpoints.dispose();
  });

  // 反馈 LUgHjyc8By：快进流与 Backlog 回看的台词不进 study_segments。
  test('LUgHjyc8By：hook 快进连发与回看重复台词不计入字数，正常节奏照计', () async {
    final FushiDatabase db = await _openDbWithLibraryGame();
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final List<GalHookedLine> lines = <GalHookedLine>[
      const GalHookedLine(
        seq: 1,
        timestampMs: 1000,
        text: 'ゆっくり読む台詞', // 8 字，停留 4s
        threadId: 1,
        hookName: 'Unity',
      ),
      // Ctrl 跳过：hook 时间戳每 40ms 一行。
      for (int i = 0; i < 10; i++)
        GalHookedLine(
          seq: 2 + i,
          timestampMs: 5000 + i * 40,
          text: '飛ばした台詞${'あいうえおかきくけこ'[i]}だよ',
          threadId: 1,
          hookName: 'Unity',
        ),
      const GalHookedLine(
        seq: 20,
        timestampMs: 5400, // 快进最后一行也只停了 40ms
        text: '止めて読む', // 5 字，停留 4s
        threadId: 1,
        hookName: 'Unity',
      ),
      // Backlog 回看：旧台词再进来一次。
      const GalHookedLine(
        seq: 21,
        timestampMs: 10000,
        text: 'ゆっくり読む台詞',
        threadId: 1,
        hookName: 'Unity',
      ),
    ];
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
      polledLines: lines,
    );
    final GalHookSessionController controller = _buildAttachedLibraryController(
      service: service,
      endpoints: endpoints,
      engine: engine,
      db: db,
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: 909, title: 'サノバウィッチ'),
    );
    await controller.selectTextThread(1);
    await untilReal(
      () => !(service.entries.length < lines.length),
      what: '!(service.entries.length < lines.length)',
    );
    expect(service.entries, hasLength(lines.length));

    await controller.stopCapture();
    final List<StudySegmentRow> rows = await db.getStudySegments();
    expect(rows, hasLength(1));
    expect(rows.single.chars, 8 + 5, reason: '快进的 10 行与回看的重复行一字不计');

    await controller.close();
    endpoints.dispose();
  });

  test('BUG-1085：引擎无文本时外部通道是唯一计数源，照常计数', () async {
    final FushiDatabase db = await _openDbWithLibraryGame();
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
    );
    final GalHookSessionController controller = _buildAttachedLibraryController(
      service: service,
      endpoints: endpoints,
      engine: engine,
      db: db,
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: 909, title: 'サノバウィッチ'),
    );
    service.appendLine(
      '「こんにちは、世界。」', // 7 字
      source: TexthookerLineSource.websocket,
    );

    await controller.stopCapture();
    final List<StudySegmentRow> rows = await db.getStudySegments();
    expect(rows, hasLength(1));
    expect(rows.single.chars, 7);

    await controller.close();
    endpoints.dispose();
  });

  _playTrackerLaunchWiring();
  _playTrackerAttachWiring();
  _playTrackerWiringGuard();
  _bug950Guard();
  _gameExitWatchTests();
}

/// P4 B1：游玩时长账本接线（`GalgamePlayTracker` → `galgame_sessions` +
/// 带时长的 game 活动行）。计时语义按状态机既有设计 = 前台聚焦计时（playtime），
/// 与 `galgame_sessions` 表注释「前台窗口计时器」一致。
void _playTrackerLaunchWiring() {
  final String gameDir = p.join(p.rootPrefix(p.current), 'Games', 'Anemoi');
  final String gameExe = p.join(gameDir, 'game.exe');

  /// 与库页启动同参的 launch 用控制器：真 [GalgamePlayTracker]（假 probe +
  /// 1ms 双定时器，1 个 accrual tick = 1「前台秒」）驱动，工厂调用与实例可断言。
  ({
    GalHookSessionController controller,
    _FakePlayProbe probe,
    List<({String gameId, String gameDirectory})> factoryCalls,
    ChangeNotifier endpoints,
  })
  buildHarness(
    FushiDatabase db, {
    void Function(TexthookerService service)? onPlaySettling,
  }) {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakePlayProbe probe = _FakePlayProbe(
      processes: <int, String>{4242: gameExe},
      foregroundPid: 4242,
    );
    final List<({String gameId, String gameDirectory})> factoryCalls =
        <({String gameId, String gameDirectory})>[];
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => _FakeEngineSource(
            pairedBytes: Uint8List(0),
            audioFormat: null,
            textReady: true,
          ),
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      // 游戏进程存活只有会话的退出监视一路（计时器不判活）：与计时器同一个假 probe。
      gameProcessProbe: probe,
      gameExitPollInterval: const Duration(milliseconds: 1),
      playTrackerFactory:
          ({
            required String gameId,
            required String gameDirectory,
            required GalgamePlaySessionSink onSessionEnded,
          }) {
            factoryCalls.add((gameId: gameId, gameDirectory: gameDirectory));
            return GalgamePlayTracker(
              gameId: gameId,
              gameDirectory: gameDirectory,
              onSessionEnded: (GalgamePlaySessionResult result) async {
                onPlaySettling?.call(service);
                await onSessionEnded(result);
              },
              probe: probe,
              isWindows: true,
              foregroundInterval: const Duration(milliseconds: 1),
              accrualInterval: const Duration(milliseconds: 1),
            );
          },
    );
    controller.attachActivityDatabase(() => db, calendar: () => _kCal);
    return (
      controller: controller,
      probe: probe,
      factoryCalls: factoryCalls,
      endpoints: endpoints,
    );
  }

  Future<FushiDatabase> openDbWithGame() async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.upsertGalgame(
      GalgamesCompanion.insert(
        id: 'galgame-row-42',
        name: '统一后的显示名',
        exePath: rootRegistry.toStored(gameExe),
        workdir: rootRegistry.toStored(gameDir),
        addedAt: 0,
      ),
    );
    return db;
  }

  Future<void> accrueUntil(GalgamePlayTracker tracker, int seconds) async {
    await untilReal(
      () => !((tracker.machine?.activeSeconds ?? 0) < seconds),
      what: '!((tracker.machine?.activeSeconds ?? 0) < seconds)',
    );
    expect(tracker.machine?.activeSeconds ?? 0, greaterThanOrEqualTo(seconds));
  }

  test('P4 B1：库页启动接线游玩计时，游戏进程退出自动结算落库', () async {
    // 重置整点设成 23：除 23 点那一小时外，统计日都比日历日早一天，按日历日写的
    // 日键会和 statDateKeyOf 对不上（BUG-5700）。
    final int savedResetHour = _kCal.dayResetHour;
    _kCal = StatCalendar(dayResetHour: 23, weekStartDay: _kCal.weekStartDay);
    addTearDown(
      () => _kCal = StatCalendar(
        dayResetHour: savedResetHour,
        weekStartDay: _kCal.weekStartDay,
      ),
    );
    final FushiDatabase db = await openDbWithGame();
    // 游玩会话行的日键由 DB 按激活配置的偏好派生（resolveActiveStatCalendar），时钟段按
    // 注入的历法——两边是同一份设置。
    await db.setPref(kStatDayResetHourPrefKey, PrefCodec.encode(23));
    final harness = buildHarness(db);

    final GalHookLaunchResult result = await harness.controller.launchGame(
      gameExe,
      gameId: 'galgame-row-42',
      gameTitle: '统一后的显示名',
    );
    expect(result.launched, isTrue);
    // 工厂拿到的是 galgames.id + 由 exe 路径派生的游戏目录（候选进程组判归属用）。
    expect(harness.factoryCalls, hasLength(1));
    expect(harness.factoryCalls.single.gameId, 'galgame-row-42');
    expect(
      harness.factoryCalls.single.gameDirectory,
      File(gameExe).parent.path,
    );
    final GalgamePlayTracker tracker = harness.controller.playTracker!;
    expect(tracker.isRunning, isTrue);

    await accrueUntil(tracker, kMinSessionSeconds);

    // 游戏进程退出 → 连续判活失败 → 状态机自行结束并结算（无需任何 UI 动作）。
    harness.probe.processes.clear();
    harness.probe.deadPids.add(4242);
    List<GalgameSessionRow> sessions = const <GalgameSessionRow>[];
    await untilRealAsync(() async {
      sessions = await db.getGalgameSessions('galgame-row-42');
      return sessions.isNotEmpty;
    }, what: '游戏进程退出后结算出 galgame_sessions 行');
    expect(sessions, hasLength(1));
    final GalgameSessionRow session = sessions.single;
    expect(session.durationSeconds, greaterThanOrEqualTo(kMinSessionSeconds));
    expect(session.endMs, greaterThanOrEqualTo(session.startMs));
    expect(
      session.dateKey,
      // 与学习段同一语义：endMs 所属的统计日（跟随重置整点，BUG-5700）。
      _kCal.dateKeyOf(DateTime.fromMillisecondsSinceEpoch(session.endMs)),
    );

    // v92：游玩时长只落 galgame_sessions 这一张事实表；首页活动流 / 热力图从它
    // 派生，不再另写带 durationMs 的 game 活动行（那是第二本账）。
    expect(session.gameId, 'galgame-row-42');
    expect(
      await db.getRecentActivityEvents(eventTypes: <String>[kActivityGame]),
      isEmpty,
      reason: 'v92 起会话结算不写 activity_events，时长只有 galgame_sessions 一本账',
    );

    // 统计事实面从 galgame_sessions 现算 GROUP BY (game, day)——时长不再恒 0
    // （B1 缺口本体）。
    final List<(String, String, int)> totals = await db
        .getGalgameDailySecondsByGame();
    expect(totals, hasLength(1));
    expect(totals.single.$1, 'galgame-row-42');
    expect(totals.single.$2, session.dateKey);
    expect(totals.single.$3, session.durationSeconds);

    await harness.controller.close();
    harness.endpoints.dispose();
  });

  test('P4 B1：重复启动 → 上一场先结算落库、旧计时器停止不泄漏', () async {
    final FushiDatabase db = await openDbWithGame();
    final harness = buildHarness(db);

    expect(
      (await harness.controller.launchGame(
        gameExe,
        gameId: 'galgame-row-42',
        gameTitle: '统一后的显示名',
      )).launched,
      isTrue,
    );
    final GalgamePlayTracker first = harness.controller.playTracker!;
    await accrueUntil(first, kMinSessionSeconds);

    expect(
      (await harness.controller.launchGame(
        gameExe,
        gameId: 'galgame-row-42',
        gameTitle: '统一后的显示名',
      )).launched,
      isTrue,
    );
    // 入口先 stop 旧计时器并 await 结算写穿，无需轮询即可读到上一场。
    expect(first.isRunning, isFalse);
    expect(await db.getGalgameSessions('galgame-row-42'), hasLength(1));
    final GalgamePlayTracker second = harness.controller.playTracker!;
    expect(identical(first, second), isFalse);
    expect(second.isRunning, isTrue);
    expect(harness.factoryCalls, hasLength(2));

    // 第二场未达门槛即关闭：计时器停止、不落第二行。
    await harness.controller.close();
    expect(second.isRunning, isFalse);
    expect(await db.getGalgameSessions('galgame-row-42'), hasLength(1));
    harness.endpoints.dispose();
  });

  test('P4 B1：app 退出（close / 退出 flush 登记）结算在跑会话', () async {
    final FushiDatabase db = await openDbWithGame();
    final harness = buildHarness(db);
    final int flushBaseline = ExitFlushRegistry.instance.callbackCount;

    expect(
      (await harness.controller.launchGame(
        gameExe,
        gameId: 'galgame-row-42',
        gameTitle: '统一后的显示名',
      )).launched,
      isTrue,
    );
    // 桌面点 X 走 exit(0) 快杀，close 不可靠——启动即登记退出 flush（与超分同款）。
    // 两条：游玩计时器 + 字数时钟（BUG-2564，hook 字数经 StudyClock，退出时停表落库）。
    expect(ExitFlushRegistry.instance.callbackCount, flushBaseline + 2);
    final GalgamePlayTracker tracker = harness.controller.playTracker!;
    await accrueUntil(tracker, kMinSessionSeconds);

    await harness.controller.close();
    expect(tracker.isRunning, isFalse);
    expect(ExitFlushRegistry.instance.callbackCount, flushBaseline);
    expect(await db.getGalgameSessions('galgame-row-42'), hasLength(1));
    harness.endpoints.dispose();
  });

  test('close 收尾期间到的外部台词不重建字数时钟、不重新登记退出回调', () async {
    final FushiDatabase db = await openDbWithGame();
    bool settled = false;
    final harness = buildHarness(
      db,
      onPlaySettling: (TexthookerService service) {
        settled = true;
        service.appendLine(
          '収尾の最中に届いた一行。',
          source: TexthookerLineSource.websocket,
        );
      },
    );
    final int flushBaseline = ExitFlushRegistry.instance.callbackCount;
    await harness.controller.launchGame(
      gameExe,
      gameId: 'galgame-row-42',
      gameTitle: '统一后的显示名',
    );
    await accrueUntil(harness.controller.playTracker!, kMinSessionSeconds);

    await harness.controller.close();
    expect(settled, isTrue);
    expect(ExitFlushRegistry.instance.callbackCount, flushBaseline);
    harness.endpoints.dispose();
  });

  test('BUG-3616：串流远端在场时游戏留在主机后台也计时，结算落 galgame_sessions', () async {
    final FushiDatabase db = await openDbWithGame();
    final harness = buildHarness(db);
    // 串流默认只把输入投递到游戏窗口，主机前台是别的进程（不在游戏目录下）。
    harness.probe.foregroundPid = 9999;

    expect(
      (await harness.controller.launchGame(
        gameExe,
        gameId: 'galgame-row-42',
        gameTitle: '统一后的显示名',
      )).launched,
      isTrue,
    );
    final GalgamePlayTracker tracker = harness.controller.playTracker!;
    for (int i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(
      tracker.machine?.activeSeconds ?? 0,
      0,
      reason: '无远端在场时主机后台不计时（既有前台语义不变）',
    );

    // 接收端连上：串流宿主转告在场，计时器按前台同等计时。
    harness.controller.setRemotePlayPresence(true);
    expect(tracker.remotePresent, isTrue);
    await accrueUntil(tracker, kMinSessionSeconds);

    // 断开：不再计时。
    harness.controller.setRemotePlayPresence(false);
    expect(tracker.remotePresent, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final int frozen = tracker.machine!.activeSeconds;
    for (int i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(tracker.machine!.activeSeconds, frozen);

    await harness.controller.close();
    final List<GalgameSessionRow> sessions = await db.getGalgameSessions(
      'galgame-row-42',
    );
    expect(sessions, hasLength(1));
    expect(
      sessions.single.durationSeconds,
      greaterThanOrEqualTo(kMinSessionSeconds),
    );
    harness.endpoints.dispose();
  });

  test('BUG-3616：在场标记先于计时器设置时，新启动的计时器起步即带上', () async {
    final FushiDatabase db = await openDbWithGame();
    final harness = buildHarness(db);
    harness.probe.foregroundPid = 9999;

    harness.controller.setRemotePlayPresence(true);
    expect(
      (await harness.controller.launchGame(
        gameExe,
        gameId: 'galgame-row-42',
        gameTitle: '统一后的显示名',
      )).launched,
      isTrue,
    );
    final GalgamePlayTracker tracker = harness.controller.playTracker!;
    expect(tracker.remotePresent, isTrue);
    expect(tracker.machine?.remotePresent, isTrue);
    await accrueUntil(tracker, 1);

    await harness.controller.close();
    harness.endpoints.dispose();
  });

  test('P4 B1：裸 exe 启动（无 galgames.id）不建计时器', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final harness = buildHarness(db);

    expect((await harness.controller.launchGame(gameExe)).launched, isTrue);
    expect(harness.factoryCalls, isEmpty);
    expect(harness.controller.playTracker, isNull);

    await harness.controller.close();
    harness.endpoints.dispose();
  });
}

/// P4 B1 源码守卫：钉死「时长账本有人写」。缺口形状（data-layer-p4-plan.md §4）：
/// `GalgamePlayTracker` 在 lib 无构造点、`insertGalgameSession` 无生产调用方——
/// 账本断供后 UI 不红不报，`getGalgameDailySecondsByGame()` 只是空表、游戏时长恒 0。
void _playTrackerWiringGuard() {
  test('P4 B1 守卫：launch 路径必须接线游玩计时器并落 galgame_sessions', () {
    final File src = File('lib/src/mining/gal_hook_session_controller.dart');
    expect(src.existsSync(), isTrue);
    final File accountingSrc = File(
      'lib/src/mining/gal_hook_session_accounting.dart',
    );
    expect(accountingSrc.existsSync(), isTrue);
    // 注释里出现的同名字面量不算接线：先过共享词法掩码（行注释 + 块注释一起掩，
    // 字符串字面量原样保留）再匹配。掩码等长，下面 indexOf/substring 的下标仍与
    // 原文对齐。
    final String body = maskComments(src.readAsStringSync());
    final String accountingBody = maskComments(
      accountingSrc.readAsStringSync(),
    );
    expect(
      accountingBody.contains('GalgamePlayTracker('),
      isTrue,
      reason: '生产构造点（默认工厂）不得移除；接线挪家请同步更新本守卫',
    );
    expect(
      accountingBody.contains('.insertGalgameSession('),
      isTrue,
      reason: 'galgame_sessions 事实表必须由会话结算 sink 落库（B1）',
    );
    final controller = DartSource(body);
    final String launchBody = controller.bodyCode('launchGame');
    expect(
      RegExp(r'_startPlayTracker\(').allMatches(launchBody).length,
      2,
      reason: 'launch 的两条成功路径（正常 / 注入失败但游戏在跑）都必须起计时',
    );
    expect(
      launchBody.contains('_stopPlayTracker('),
      isTrue,
      reason: '重复启动必须先结算上一场，否则旧计时器泄漏',
    );

    // BUG-1892：附着捕获与启动捕获是同一件事的两条入口，计时接线必须对称。
    final String attachBody = controller.bodyCode('startAttachedCapture');
    expect(
      attachBody.contains('_startPlayTracker('),
      isTrue,
      reason: 'attach（附着并捕获）同样是一局游玩，必须起计时（BUG-1892）',
    );
    expect(
      attachBody.contains('_stopPlayTracker('),
      isTrue,
      reason: 'launch→attach 切换必须先结算上一场，否则旧 gameId 继续累加',
    );
    expect(
      attachBody.contains('_resolveSessionIdentity('),
      isTrue,
      reason: 'attach 的身份必须走与 launch 共用的解析，不得另写一份',
    );

    expect(
      controller.bodyCode('stopCapture').contains('_stopPlayTracker('),
      isTrue,
      reason: '「停止捕获」就是这局游玩的终点，必须当场结算（BUG-1892）',
    );
  });
}

/// BUG-1892：附着并捕获（游戏已在跑，Fushi 只是挂上去）同样要产生游玩记录。
/// 身份链是 `window.pid → exe 全路径 → galgames 行`，与库页启动共用同一套解析。
void _playTrackerAttachWiring() {
  final String gameDir = p.join(p.rootPrefix(p.current), 'Games', 'Attached');
  final String gameExe = p.join(gameDir, 'attached.exe');
  const int gamePid = 4242;

  ({
    GalHookSessionController controller,
    _FakePlayProbe probe,
    List<({String gameId, String gameDirectory})> factoryCalls,
    ChangeNotifier endpoints,
  })
  buildHarness(FushiDatabase db, {String? imagePathForPid}) {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakePlayProbe probe = _FakePlayProbe(
      processes: <int, String>{gamePid: gameExe},
      foregroundPid: gamePid,
    );
    final List<({String gameId, String gameDirectory})> factoryCalls =
        <({String gameId, String gameDirectory})>[];
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      // attach 唯一的身份抓手：PID → exe 全路径（生产是
      // QueryFullProcessImageNameW）。传 null 模拟查不到路径的进程。
      targetImagePathProbe: (int pid) =>
          pid == gamePid ? imagePathForPid : null,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => _FakeEngineSource(
            pairedBytes: Uint8List(0),
            audioFormat: null,
            textReady: true,
          ),
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      // 游戏进程存活只有会话的退出监视一路（计时器不判活）：与计时器同一个假 probe。
      gameProcessProbe: probe,
      gameExitPollInterval: const Duration(milliseconds: 1),
      playTrackerFactory:
          ({
            required String gameId,
            required String gameDirectory,
            required GalgamePlaySessionSink onSessionEnded,
          }) {
            factoryCalls.add((gameId: gameId, gameDirectory: gameDirectory));
            return GalgamePlayTracker(
              gameId: gameId,
              gameDirectory: gameDirectory,
              onSessionEnded: onSessionEnded,
              probe: probe,
              isWindows: true,
              foregroundInterval: const Duration(milliseconds: 1),
              accrualInterval: const Duration(milliseconds: 1),
            );
          },
    );
    controller.attachActivityDatabase(() => db, calendar: () => _kCal);
    return (
      controller: controller,
      probe: probe,
      factoryCalls: factoryCalls,
      endpoints: endpoints,
    );
  }

  Future<FushiDatabase> openDb({bool withGame = true}) async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    if (withGame) {
      await db.upsertGalgame(
        GalgamesCompanion.insert(
          id: 'galgame-attached-7',
          name: '附着的游戏',
          exePath: rootRegistry.toStored(gameExe),
          workdir: rootRegistry.toStored(gameDir),
          addedAt: 0,
        ),
      );
    }
    return db;
  }

  Future<void> accrueUntil(GalgamePlayTracker tracker, int seconds) async {
    await untilReal(
      () => !((tracker.machine?.activeSeconds ?? 0) < seconds),
      what: '!((tracker.machine?.activeSeconds ?? 0) < seconds)',
    );
    expect(tracker.machine?.activeSeconds ?? 0, greaterThanOrEqualTo(seconds));
  }

  test('BUG-1892：附着并捕获接线游玩计时，游戏进程退出自动结算落库', () async {
    final FushiDatabase db = await openDb();
    final harness = buildHarness(db, imagePathForPid: gameExe);

    await harness.controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: gamePid, title: '窗口标题（会变）'),
    );
    // 身份不是猜的：PID → exe 全路径 → galgames 行，与库页启动同一套判据。
    expect(harness.factoryCalls, hasLength(1));
    expect(harness.factoryCalls.single.gameId, 'galgame-attached-7');
    expect(
      harness.factoryCalls.single.gameDirectory,
      File(gameExe).parent.path,
    );
    final GalgamePlayTracker tracker = harness.controller.playTracker!;
    expect(tracker.isRunning, isTrue);

    await accrueUntil(tracker, kMinSessionSeconds);
    harness.probe.processes.clear();
    harness.probe.deadPids.add(gamePid);
    List<GalgameSessionRow> sessions = const <GalgameSessionRow>[];
    await untilRealAsync(() async {
      sessions = await db.getGalgameSessions('galgame-attached-7');
      return sessions.isNotEmpty;
    }, what: '游戏进程退出后结算出 galgame_sessions 行');
    expect(sessions, hasLength(1));
    expect(
      sessions.single.durationSeconds,
      greaterThanOrEqualTo(kMinSessionSeconds),
    );

    // 会话身份是 galgames.id（窗口标题会变，不能当身份用）；v92 起时长只落
    // galgame_sessions，不再另写 game 活动行。
    expect(sessions.single.gameId, 'galgame-attached-7');
    expect(
      await db.getRecentActivityEvents(eventTypes: <String>[kActivityGame]),
      isEmpty,
      reason: 'v92 起会话结算不写 activity_events（第二本账）',
    );

    await harness.controller.close();
    harness.endpoints.dispose();
  });

  test('BUG-1892：附着的进程不在游戏库里 → 不落游玩账（唯一降级）', () async {
    final FushiDatabase db = await openDb(withGame: false);
    final harness = buildHarness(db, imagePathForPid: gameExe);

    await harness.controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: gamePid, title: '库外的游戏'),
    );
    expect(harness.factoryCalls, isEmpty);
    expect(harness.controller.playTracker, isNull);

    await harness.controller.close();
    harness.endpoints.dispose();
  });

  test('BUG-1892：PID 查不到 exe 路径 → 没有归属判据，不落游玩账', () async {
    final FushiDatabase db = await openDb();
    final harness = buildHarness(db, imagePathForPid: null);

    await harness.controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: gamePid, title: '查不到路径'),
    );
    expect(harness.factoryCalls, isEmpty);
    expect(harness.controller.playTracker, isNull);

    await harness.controller.close();
    harness.endpoints.dispose();
  });

  test('BUG-1892：「停止捕获」当场结算，不拖到进程死或 App 退出', () async {
    final FushiDatabase db = await openDb();
    final harness = buildHarness(db, imagePathForPid: gameExe);

    await harness.controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: gamePid, title: '附着的游戏'),
    );
    final GalgamePlayTracker tracker = harness.controller.playTracker!;
    await accrueUntil(tracker, kMinSessionSeconds);

    // 游戏还活着（probe 里进程仍在），用户只是点了「停止捕获」。
    await harness.controller.stopCapture();
    expect(tracker.isRunning, isFalse);
    // stopCapture 内部 await 了结算写穿，无需轮询即可读到。
    expect(await db.getGalgameSessions('galgame-attached-7'), hasLength(1));

    await harness.controller.close();
    harness.endpoints.dispose();
  });

  test('BUG-1892：launch→attach 切换先结算上一场，旧计时器不带着旧 gameId 继续跑', () async {
    final FushiDatabase db = await openDb();
    await db.upsertGalgame(
      GalgamesCompanion.insert(
        id: 'galgame-launched-1',
        name: '先启动的游戏',
        exePath: rootRegistry.toStored(p.join(gameDir, 'launched.exe')),
        workdir: rootRegistry.toStored(gameDir),
        addedAt: 0,
      ),
    );
    final harness = buildHarness(db, imagePathForPid: gameExe);
    final int flushBaseline = ExitFlushRegistry.instance.callbackCount;

    expect(
      (await harness.controller.launchGame(
        p.join(gameDir, 'launched.exe'),
        gameId: 'galgame-launched-1',
        gameTitle: '先启动的游戏',
      )).launched,
      isTrue,
    );
    final GalgamePlayTracker first = harness.controller.playTracker!;
    await accrueUntil(first, kMinSessionSeconds);

    await harness.controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: gamePid, title: '附着的游戏'),
    );
    expect(first.isRunning, isFalse);
    expect(await db.getGalgameSessions('galgame-launched-1'), hasLength(1));
    final GalgamePlayTracker second = harness.controller.playTracker!;
    expect(identical(first, second), isFalse);
    expect(second.isRunning, isTrue);
    expect(second.gameId, 'galgame-attached-7');
    // 桌面点 X 走 exit(0)：attach 起的计时器同样要有退出结算登记（登记点在
    // _startPlayTracker 内，两条路径共用）。
    // 游玩计时器 + 字数时钟（BUG-2564）各一条退出 flush，换场只换不加。
    expect(ExitFlushRegistry.instance.callbackCount, flushBaseline + 2);

    await harness.controller.close();
    expect(ExitFlushRegistry.instance.callbackCount, flushBaseline);
    harness.endpoints.dispose();
  });
}

/// 假游玩 probe：进程表 = `{pid: exe 路径}`；前台恒返回 [foregroundPid]，
/// [deadPids] 里的 pid 判活失败。
class _FakePlayProbe implements GalgameProcessProbe {
  _FakePlayProbe({required this.processes, this.foregroundPid});

  final Map<int, String> processes;
  int? foregroundPid;
  final Set<int> deadPids = <int>{};

  @override
  int? foregroundProcessId() => foregroundPid;

  @override
  bool isProcessAlive(int pid) =>
      processes.containsKey(pid) && !deadPids.contains(pid);

  @override
  String? processImagePath(int pid) => processes[pid];

  @override
  List<GalgameProcessInfo> listProcesses() => processes.entries
      .map(
        (MapEntry<int, String> entry) =>
            GalgameProcessInfo(pid: entry.key, imagePath: entry.value),
      )
      .toList(growable: false);

  @override
  String? canonicalize(String path) => path;
}

void _bug950Guard() {
  test('文本 poll 主路径零阻塞 + 语音抓取内复检 engine（BUG-950 / BUG-1063 守卫）', () {
    // BUG-1063：文本主循环里一旦重新出现语音抓取的 await，同批后续台词就要排在前一句
    // 的语音之后，_pollInFlight 还会让下一个 tick 整轮跳过——台词显示被自己的语音配对
    // 拖慢。BUG-950：抓取的 await 跨越 stop/重启时，恢复后必须复检 engine == _engineSource，
    // 否则旧会话的数据写进新会话的行。两者都是跨异步 gap 的时序不变量，用源码守卫钉住。
    final File src = File('lib/src/mining/gal_hook_session_controller.dart');
    expect(src.existsSync(), isTrue);
    final String body = src.readAsStringSync();
    final controller = DartSource(body);
    List<String> awaitedIn(String name) =>
        nodesOf<AwaitExpression>(controller.body(name)).map((node) {
          final call = node.expression as MethodInvocation;
          final Expression? recv = receiverOf(call);
          return <String>[
            if (recv != null) recv.toSource(),
            call.methodName.name,
          ].join('.');
        }).toList();
    expect(awaitedIn('_pollHookedText'), <String>[
      '_refreshReadinessThrottled',
      '_pollThreadPreviews',
      '_consumeTextLane',
    ], reason: 'v12 的线程预览必须先于文本环轮询');
    expect(awaitedIn('_consumeTextLane'), <String>[
      'engine.pollText',
    ], reason: 'BUG-1063 仍要求语音抓取走 _scheduleLineAudioAttach 的后台队列');

    final attach = controller.body('_attachLineAudio');
    // BUG 编号位于注释中。用分析器给出的范围读取原文，代码断言仍排除注释。
    final raw = body
        .replaceAll('\r\n', '\n')
        .substring(attach.offset, attach.end);
    expect(
      controller.code(attach).contains('if (engine != _engineSource)') &&
          raw.contains('BUG-950'),
      isTrue,
      reason: 'BUG-950：语音抓取 await 归来后必须复检 engine generation',
    );
  });

  test('BUG-2858：选定线程后回捞的旧句必须排在新句之前，最后一行是最新台词', () async {
    GalHookedLine line(int seq, String text) => GalHookedLine(
      seq: seq,
      timestampMs: 1790000000000 + seq,
      text: text,
      threadId: 5,
      hookName: 'TestScenario',
    );
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final List<GalHookedLine> ring = <GalHookedLine>[
      line(1, '選ぶ前の一行目'),
      line(2, '選ぶ前の二行目'),
    ];
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List.fromList(<int>[1, 2, 3]),
      replayBufferedLines: true,
      polledLines: ring,
    );
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      textPollInterval: const Duration(milliseconds: 5),
      resourceAudioWait: Duration.zero,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );
    addTearDown(() async {
      await controller.close();
      endpoints.dispose();
    });
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 9, pid: 4242, title: 'synthetic game'),
    );
    await untilReal(
      () => engine.pollCursors.contains(2),
      what: 'engine.pollCursors.contains(2)',
    );
    expect(engine.pollCursors, contains(2), reason: '选择前两行已被消费为未选定');
    expect(service.entries, isEmpty);

    // 选中之后玩家翻到下一句；全量回放（回捞）被拖住，增量轮询照常跑。
    // 旧实现里回捞是独立的第二个轮询者：定时轮询先收进第 3 句，回捞再把第 1、2 句
    // 接在它后面，工作台最后一行变成旧句。
    ring.add(line(3, '選んだ後の最新の台詞'));
    final Completer<void> gate = Completer<void>();
    engine.fullReplayGate = gate;
    final Future<bool> selecting = controller.selectTextThread(
      5,
      threadKey: ring.first.textThreadKey,
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    gate.complete();
    expect(await selecting, isTrue);
    await untilReal(
      () => !(service.entries.length < 3),
      what: '!(service.entries.length < 3)',
    );
    expect(
      service.entries.map((TexthookerLineEntry e) => e.sourceSequence),
      <int>[1, 2, 3],
      reason: '回捞与新行必须在同一次按 seq 升序的消费里落地',
    );
    expect(service.entries.last.text, '選んだ後の最新の台詞');
    expect(
      controller.events.map((e) => e.code),
      contains('text.thread_history_recovered'),
    );
  });

  group('exportLineAudioPreview（实时台词行内试听）', () {
    test('PCM 缓存路径：冻结切片拼 WAV 落临时目录，时长>0，不改行状态', () async {
      final TexthookerService service = TexthookerService.test();
      final TexthookerLineEntry line = service.appendLine('試聴の台詞')!;
      final ChangeNotifier endpoints = ChangeNotifier();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: false,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );
      controller.debugCacheLineVoice(
        line.id,
        GalAudioSlice(
          pcm: Uint8List(44100), // 单声道 16bit 44.1kHz 下 0.5s
          format: const PcmFormat(
            sampleRate: 44100,
            channels: 1,
            bitsPerSample: 16,
            isFloat: false,
          ),
        ),
      );

      final GalTrackPreview? preview = await controller.exportLineAudioPreview(
        line.id,
      );
      expect(preview, isNotNull);
      expect(File(preview!.filePath).existsSync(), isTrue);
      expect(preview.durationMs, greaterThan(0));
      // 只读试听：不得动行的音频状态（制卡链路语义不受影响）。
      expect(
        service.entryById(line.id)!.audioStatus,
        TexthookerLineAudioStatus.unavailable,
      );

      try {
        File(preview.filePath).deleteSync();
      } catch (_) {}
      await controller.close();
      endpoints.dispose();
    });

    test('无任何已配音频：返回 null 并记结构化事件（不静默）', () async {
      final TexthookerService service = TexthookerService.test();
      final TexthookerLineEntry line = service.appendLine('音無しの台詞')!;
      final ChangeNotifier endpoints = ChangeNotifier();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: false,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      expect(await controller.exportLineAudioPreview(line.id), isNull);
      expect(
        controller.events.map((GalHookEvent e) => e.code),
        contains('audio.line_preview_unavailable'),
      );

      await controller.close();
      endpoints.dispose();
    });
  });

  // 引擎 hook 失败后的处置。旧实现：attach 一次失败就永久 Loopback（`_engineSource=null`，
  // 没有任何重试），launch 注入失败就把整个会话判成终态错误——哪怕游戏其实已经在跑。
  group('engine hook failure handling', () {
    /// 等某个会话事件出现（重试走真实计时器，固定睡眠在忙机器上会假失败）。
    Future<void> waitForEvent(
      GalHookSessionController controller,
      String code,
    ) async {
      await untilReal(
        () => controller.events.any((GalHookEvent e) => e.code == code),
        what: '会话事件 $code',
        interval: const Duration(milliseconds: 10),
      );
    }

    test('BUG-2131 文本 hook 缺席时不得宣称 engine.hook_ready', () async {
      // 真机 WoH 的精确形态：注入编排在装 LunaHook 之前就中止，于是游戏内 DLL 自装的
      // 音频 hook 全部存活（PCM 格式拿得到），而文本 hook 一次都没装。
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource audioOnly = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        textReady: false,
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => audioOnly,
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 3, pid: 20096, title: 'WoH'),
      );

      // phase 本来就是诚实的：没有台词就停在 waitingSignals。
      expect(controller.state.phase, GalHookSessionPhase.waitingSignals);

      final List<String> codes = controller.events
          .map((GalHookEvent e) => e.code)
          .toList();
      expect(
        codes,
        isNot(contains('engine.hook_ready')),
        reason: '文本 hook 未安装时不得发出宣称「hook and IPC are ready」的事件',
      );
      final GalHookEvent audioOnlyEvent = controller.events.firstWhere(
        (GalHookEvent e) => e.code == 'engine.audio_hook_ready_text_missing',
      );
      expect(audioOnlyEvent.severity, GalHookEventSeverity.warning);
      expect(audioOnlyEvent.details['textHookReady'], isFalse);

      await controller.close();
      endpoints.dispose();
    });

    test('BUG-2131 文本 hook 就绪时照常发 engine.hook_ready（不得过度收紧）', () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource full = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        textReady: true,
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => full,
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 3, pid: 20097, title: 'WoH'),
      );

      final GalHookEvent ready = controller.events.firstWhere(
        (GalHookEvent e) => e.code == 'engine.hook_ready',
      );
      expect(ready.severity, GalHookEventSeverity.success);
      expect(ready.details['textHookReady'], isTrue);

      await controller.close();
      endpoints.dispose();
    });

    test('可自愈的附着失败会在 Loopback 期间重试并升级回引擎源', () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      // 第一次 attach：无 PCM 无文本，且 native 报「未收到就绪信号」（可自愈）。
      final _FakeEngineSource failing = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        failure: const GalHookInjectorDiagnostics(
          failure: GalHookInjectorFailure.readyTimeout,
          exitCode: 2,
          stderrTail: '注入完成但未收到就绪信号（30000ms 超时）；hooked=0',
        ),
      );
      // 重试那次：引擎 PCM 就绪。
      final _FakeEngineSource recovered = _FakeEngineSource(
        pairedBytes: Uint8List(0),
      );
      final List<_FakeEngineSource> queue = <_FakeEngineSource>[
        failing,
        recovered,
      ];
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => queue.isEmpty ? recovered : queue.removeAt(0),
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        engineRetryBackoff: const <Duration>[Duration(milliseconds: 100)],
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 3, pid: 20096, title: 'manosaba'),
      );

      // 降级发生了，但失败原因必须是结构化的、可执行的，而不是只有一句代码。
      expect(controller.state.phase, GalHookSessionPhase.degraded);
      expect(controller.state.audioBackend, GalHookAudioBackend.systemLoopback);
      expect(
        controller.state.injectorFailure,
        GalHookInjectorFailure.readyTimeout,
      );
      final GalHookEvent failedEvent = controller.events.firstWhere(
        (GalHookEvent e) => e.code == 'audio.engine_attach_failed',
      );
      expect(failedEvent.details['reason'], 'readyTimeout');
      expect(failedEvent.details['exitCode'], 2);
      expect(failedEvent.details['detail'], contains('未收到就绪信号'));
      expect(
        controller.events.map((GalHookEvent e) => e.code),
        contains('engine.retry_scheduled'),
      );

      controller.setAudioFallbackPolicy(GalAudioFallbackPolicy.cleanOnly);
      await controller.debugWaitForAudioFallbackPolicy();

      // 退避到期后自动重试，成功即把音源升级回引擎，不再停在整机混音。
      await waitForEvent(controller, 'engine.attach_recovered');
      expect(recovered.rememberedNativePolicies, <GalNativeLoopbackPolicy>[
        GalNativeLoopbackPolicy.deny,
      ], reason: 'retry 必须读取切换后的策略，不能复用首次 attach 的 allow');
      expect(controller.state.audioBackend, GalHookAudioBackend.enginePcm);
      expect(controller.state.phase, GalHookSessionPhase.waitingSignals);
      expect(controller.state.injectorFailure, GalHookInjectorFailure.none);
      expect(controller.hasEngineSource, isTrue);

      await controller.close();
      endpoints.dispose();
    });

    test('需要用户处置的失败一次都不重试（提权/位数）', () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      int factoryCalls = 0;
      final _FakeEngineSource denied = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        failure: const GalHookInjectorDiagnostics(
          failure: GalHookInjectorFailure.accessDenied,
          exitCode: 1,
          stderrTail: 'OpenProcess(20096) failed: 5',
        ),
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) {
              factoryCalls++;
              return denied;
            },
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        engineRetryBackoff: const <Duration>[Duration(milliseconds: 10)],
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 3, pid: 20096, title: 'game'),
      );
      // 不可自愈的失败：确认跳过事件已落，且给足时间也没有任何重试发生。
      await waitForEvent(controller, 'engine.retry_skipped');
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(
        controller.state.injectorFailure,
        GalHookInjectorFailure.accessDenied,
      );
      final List<String> codes = controller.events
          .map((GalHookEvent e) => e.code)
          .toList();
      expect(codes, contains('engine.retry_skipped'));
      expect(codes, isNot(contains('engine.retry_scheduled')));
      expect(factoryCalls, 1);

      await controller.close();
      endpoints.dispose();
    });

    test('residentHookMismatch 要求重启游戏，对同一 PID 不自动重试', () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      int factoryCalls = 0;
      final _FakeEngineSource stale = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        failure: const GalHookInjectorDiagnostics(
          failure: GalHookInjectorFailure.residentHookMismatch,
          exitCode: 2,
          stderrTail: '已存在但不可复用的 hook 会话；请重启游戏',
        ),
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) {
              factoryCalls++;
              return stale;
            },
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        engineRetryBackoff: const <Duration>[Duration(milliseconds: 10)],
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 3, pid: 20096, title: 'game'),
      );
      await waitForEvent(controller, 'engine.retry_skipped');
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(
        controller.state.injectorFailure,
        GalHookInjectorFailure.residentHookMismatch,
      );
      expect(controller.state.injectorDetail, contains('exit=2'));
      final List<String> codes = controller.events
          .map((GalHookEvent e) => e.code)
          .toList();
      expect(codes, contains('engine.retry_skipped'));
      expect(codes, isNot(contains('engine.retry_scheduled')));
      expect(factoryCalls, 1);

      await controller.close();
      endpoints.dispose();
    });

    test('staleSession 的旧映射消失后会有界重试并恢复', () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      int factoryCalls = 0;
      final _FakeEngineSource stale = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        failure: const GalHookInjectorDiagnostics(
          failure: GalHookInjectorFailure.staleSession,
          exitCode: 2,
          stderrTail: '已存在但暂不可复用的 hook 会话；将由宿主有界重试',
        ),
      );
      final _FakeEngineSource recovered = _FakeEngineSource(
        pairedBytes: Uint8List(0),
      );
      final List<_FakeEngineSource> queue = <_FakeEngineSource>[
        stale,
        recovered,
      ];
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) {
              factoryCalls++;
              return queue.isEmpty ? recovered : queue.removeAt(0);
            },
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        engineRetryBackoff: const <Duration>[Duration(milliseconds: 10)],
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 3, pid: 20096, title: 'game'),
      );
      await waitForEvent(controller, 'engine.retry_scheduled');
      await waitForEvent(controller, 'engine.attach_recovered');

      expect(factoryCalls, 2);
      expect(controller.state.injectorFailure, GalHookInjectorFailure.none);
      expect(controller.state.audioBackend, GalHookAudioBackend.enginePcm);

      await controller.close();
      endpoints.dispose();
    });

    test('启动注入失败但游戏已在跑：保留会话降级重试，不报「启动失败」', () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource failing = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        launched: 20096,
        failure: const GalHookInjectorDiagnostics(
          failure: GalHookInjectorFailure.readyTimeout,
          exitCode: 2,
          stderrTail: '注入完成但未收到就绪信号',
        ),
      );
      final _FakeEngineSource recovered = _FakeEngineSource(
        pairedBytes: Uint8List(0),
      );
      final List<_FakeEngineSource> queue = <_FakeEngineSource>[
        failing,
        recovered,
      ];
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => false,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => queue.isEmpty ? recovered : queue.removeAt(0),
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        engineRetryBackoff: const <Duration>[Duration(milliseconds: 10)],
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      // 游戏确实被拉起来了（injector 回报 LAUNCH pid），只是注入没成：会话必须活着。
      expect(
        (await controller.launchGame(r'D:\gal\manosaba\manosaba.exe')).launched,
        isTrue,
      );
      expect(controller.state.phase, GalHookSessionPhase.degraded);
      expect(controller.state.gamePid, 20096);
      expect(controller.state.fallbackReason, 'launch_injection_failed');
      final List<String> codes = controller.events
          .map((GalHookEvent e) => e.code)
          .toList();
      expect(codes, contains('engine.launch_injection_degraded'));
      expect(codes, isNot(contains('engine.launch_or_inject_failed')));

      await waitForEvent(controller, 'engine.attach_recovered');
      expect(controller.state.audioBackend, GalHookAudioBackend.enginePcm);

      await controller.close();
      endpoints.dispose();
    });

    test('injector 未回报 PID（旧 helper）时仍是明确的启动失败，且带结构化原因', () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource failing = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        failure: const GalHookInjectorDiagnostics(
          failure: GalHookInjectorFailure.elevationRequired,
          exitCode: 1,
          stderrTail: 'CreateProcessW failed: 740',
        ),
      );
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => failing,
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      final GalHookLaunchResult result = await controller.launchGame(
        r'D:\gal\x\x.exe',
      );
      expect(result.launched, isFalse);
      // BUG-1142：注入失败必须带结构化原因 + native 诊断，不能退化成无信息兜底。
      expect(result.reason, GalHookLaunchFailureReason.injectionFailed);
      expect(
        result.diagnostics.failure,
        GalHookInjectorFailure.elevationRequired,
      );
      expect(controller.state.phase, GalHookSessionPhase.error);
      expect(
        controller.state.injectorFailure,
        GalHookInjectorFailure.elevationRequired,
      );
      final GalHookEvent failed = controller.events.firstWhere(
        (GalHookEvent e) => e.code == 'engine.launch_or_inject_failed',
      );
      expect(failed.details['reason'], 'elevationRequired');

      await controller.close();
      endpoints.dispose();
    });
  });
  test(
    'engine exact text thread is selected automatically without memory',
    () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      GalHookedLine exact(int seq, String text) => GalHookedLine(
        seq: seq,
        timestampMs: 1000 + seq,
        text: text,
        threadId: 77,
        threadAddress: 0x35aa0,
        sourceKind: 2,
        eventKind: text.isEmpty
            ? GalTextEventKind.threadDiscovered
            : GalTextEventKind.line,
        hookName: 'SGRE exact',
        hookCode: 'ENGINE:SGRE:wind3d11',
      );
      GalHookedLine luna(int seq, String text) => GalHookedLine(
        seq: seq,
        timestampMs: 1000 + seq,
        text: text,
        threadId: 5,
        threadAddress: 0xf94600,
        sourceKind: 2,
        eventKind: text.isEmpty
            ? GalTextEventKind.threadDiscovered
            : GalTextEventKind.line,
        hookName: 'TextRender',
        hookCode: 'HS932@f94600',
      );
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        textReady: true,
        polledLines: <GalHookedLine>[
          luna(1, ''),
          exact(2, ''),
          // Luna 启发式线程出行更多也不能被自动选中：只有引擎精确线程可以。
          luna(3, 'メニュー'),
          luna(4, 'セーブ'),
          luna(5, 'ロード'),
          luna(6, 'コンフィグ'),
          exact(7, 'エル'),
          exact(8, 'エル・プ'),
          exact(9, 'エル・プサイ'),
        ],
      );
      final _FakeLoopbackSource loopback = _FakeLoopbackSource();
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: () => loopback,
        textPollInterval: const Duration(milliseconds: 5),
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );

      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 8, pid: 909, title: 'SGRE'),
      );
      // 不手选线程：session 应在引擎精确线程真出过行之后自己选中它。
      await untilReal(
        () => controller.selectedNativeTextThreadId == 77,
        what: 'controller.selectedNativeTextThreadId == 77',
      );

      expect(controller.selectedNativeTextThreadId, 77);
      final TexthookerTextThread chosen = service.textThreads.firstWhere(
        (TexthookerTextThread thread) => thread.nativeThreadId == 77,
      );
      expect(isEngineExactTextThread(chosen), isTrue);
      expect(controller.selectedTextThreadKey, chosen.key);
      expect(
        controller.events.map((GalHookEvent event) => event.code),
        contains('text.thread_engine_exact_selected'),
      );
      expect(
        controller.events.map((GalHookEvent event) => event.code),
        isNot(contains('text.thread_memory_restored')),
      );

      await controller.close();
      endpoints.dispose();
    },
  );

  test('引擎精确线程出行不足阈值时不自动选中（只登记未出行的线程不算数）', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    GalHookedLine exact(int seq, String text) => GalHookedLine(
      seq: seq,
      timestampMs: 1000 + seq,
      text: text,
      threadId: 77,
      threadAddress: 0x35aa0,
      sourceKind: 2,
      eventKind: text.isEmpty
          ? GalTextEventKind.threadDiscovered
          : GalTextEventKind.line,
      hookName: 'SGRE exact',
      hookCode: 'ENGINE:SGRE:wind3d11',
    );
    final _FakeEngineSource engine = _FakeEngineSource(
      pairedBytes: Uint8List(0),
      audioFormat: null,
      textReady: true,
      // 只出 2 行 —— 低于 _textThreadRestoreMinLines(3)。上一条测试里恰好是 3 行，
      // 所以那条测试**结构上分辨不出**这道门在不在；这条才是它唯一的覆盖。
      polledLines: <GalHookedLine>[
        exact(1, ''),
        exact(2, 'エル'),
        exact(3, 'エル・プ'),
      ],
    );
    final _FakeLoopbackSource loopback = _FakeLoopbackSource();
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: () => loopback,
      textPollInterval: const Duration(milliseconds: 5),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 8, pid: 909, title: 'SGRE'),
    );
    // 等到那 2 行确实被摄入（自动选线程的判定就在同一轮 poll 里跑完），
    // 再断言「没有选中」——不靠固定睡眠，避免只是没等够就绿。
    TexthookerTextThread? thread77() {
      final Iterable<TexthookerTextThread> found = service.textThreads.where(
        (TexthookerTextThread t) => t.nativeThreadId == 77,
      );
      return found.isEmpty ? null : found.first;
    }

    await untilReal(
      () => (thread77()?.observedLineCount ?? 0) >= 2,
      what: 'native text thread 77 observed 2 lines',
    );
    final TexthookerTextThread? exactThread = thread77();
    expect(exactThread, isNotNull);
    expect(exactThread!.observedLineCount, 2);
    expect(isEngineExactTextThread(exactThread), isTrue);

    expect(controller.selectedNativeTextThreadId, isNull);
    expect(
      controller.events.map((GalHookEvent event) => event.code),
      isNot(contains('text.thread_engine_exact_selected')),
    );

    await controller.close();
    endpoints.dispose();
  });

  group('Unity 对白面道自动选中（kTextEventFlagDialogueSurface）', () {
    // 三种真机证据形状的合成重放（不含真实台词）。Unity 画布文本一组件一道：
    // sourceKind 3（unity_tmp）、thread id = 组件指针 + setter hook code。
    const int kUnityTmp = 3;
    const String kSetText = 'Mono:TMPro.TMP_Text.set_text';
    const String kSetTextBool = 'Mono:TMPro.TMP_Text.SetText(string,bool)';
    const String kSetTextSingle = 'Mono:TMPro.TMP_Text.SetText(string)';
    const String kUiText = 'Mono:UnityEngine.UI.Text.set_text';

    GalHookedLine unity(
      int seq,
      int threadId,
      String hookCode,
      String text, {
      bool dialogue = false,
    }) => GalHookedLine(
      seq: seq,
      timestampMs: 1000 + seq,
      text: text,
      threadId: threadId,
      threadAddress: 0x7ff000000000 + threadId,
      sourceKind: kUnityTmp,
      eventKind: text.isEmpty
          ? GalTextEventKind.threadDiscovered
          : GalTextEventKind.line,
      eventFlags: dialogue ? GalHookedLine.flagDialogueSurface : 0,
      hookName: hookCode == kUiText
          ? 'Unity Mono UI.Text'
          : 'Unity Mono TMP_Text',
      hookCode: hookCode,
    );

    GalHookSessionController controllerFor(
      TexthookerService service,
      ChangeNotifier endpoints,
      _FakeEngineSource engine,
    ) => GalHookSessionController(
      textService: service,
      isWindows: true,
      targetWow64Probe: (_) async => false,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      textPollInterval: const Duration(milliseconds: 5),
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    // 形状 1（TMP）：~50 条 set_text UI 标签各 1 行 + 对白在一条
    // SetText(string,bool) 道上；第 4 句时 native 判定成对白面。
    List<GalHookedLine> manyLabelsShape({required bool promoted}) {
      int seq = 0;
      const int dialogue = 9001;
      return <GalHookedLine>[
        for (int i = 0; i < 50; i++) unity(++seq, 100 + i, kSetText, 'ラベル$i'),
        for (int n = 1; n <= 4; n++)
          unity(++seq, dialogue, kSetTextBool, '「合成の台詞その$nです」'),
        if (promoted) unity(++seq, dialogue, kSetTextBool, '', dialogue: true),
        if (promoted)
          unity(++seq, dialogue, kSetTextBool, '「合成の台詞その5です」', dialogue: true),
      ];
    }

    // 形状 2（TMP 3.2）：设置页 UI.Text 打字机预览逐字增长、循环同一句——观测数
    // 最多（这里 1000+ 行）；对白在 SetText(string) 道上逐字增长，后来被判成对白面。
    List<GalHookedLine> loopingPreviewShape() {
      int seq = 0;
      const int preview = 300;
      const int dialogue = 9002;
      const String sentence = 'プレビュー用の合成文です';
      final List<GalHookedLine> lines = <GalHookedLine>[];
      for (int cycle = 0; cycle < 90; cycle++) {
        for (int n = 1; n <= sentence.length; n++) {
          lines.add(unity(++seq, preview, kUiText, sentence.substring(0, n)));
        }
      }
      for (int line = 1; line <= 5; line++) {
        final String text = '「合成の台詞その$lineです」';
        for (int n = 1; n <= text.length; n++) {
          lines.add(
            unity(
              ++seq,
              dialogue,
              kSetTextSingle,
              text.substring(0, n),
              dialogue: line == 5,
            ),
          );
        }
        if (line == 4) {
          lines.add(unity(++seq, dialogue, kSetTextSingle, '', dialogue: true));
        }
      }
      return lines;
    }

    // 形状 3（UI.Text）：只有一条 UI.Text 道出叙述。
    List<GalHookedLine> singleNarrationShape() {
      int seq = 0;
      const int narration = 9003;
      return <GalHookedLine>[
        for (int n = 1; n <= 4; n++)
          unity(++seq, narration, kUiText, '合成の地の文その$n。'),
        unity(++seq, narration, kUiText, '', dialogue: true),
        unity(++seq, narration, kUiText, '合成の地の文その5。', dialogue: true),
      ];
    }

    for (final (String name, List<GalHookedLine> Function() shape, int wanted)
        in <(String, List<GalHookedLine> Function(), int)>[
          ('many TMP labels', () => manyLabelsShape(promoted: true), 9001),
          ('looping UI.Text preview', loopingPreviewShape, 9002),
          ('single UI.Text narration', singleNarrationShape, 9003),
        ]) {
      test('$name：native 标成对白面的道被自动选中', () async {
        final TexthookerService service = TexthookerService.test();
        final ChangeNotifier endpoints = ChangeNotifier();
        final _FakeEngineSource engine = _FakeEngineSource(
          pairedBytes: Uint8List(0),
          audioFormat: null,
          textReady: true,
          polledLines: shape(),
        );
        final GalHookSessionController controller = controllerFor(
          service,
          endpoints,
          engine,
        );
        await controller.startAttachedCapture(
          const ExternalWindowInfo(hwnd: 8, pid: 909, title: 'Unity'),
        );
        await untilReal(
          () => controller.selectedNativeTextThreadId == wanted,
          what: 'controller.selectedNativeTextThreadId == wanted',
        );

        expect(controller.selectedNativeTextThreadId, wanted);
        final TexthookerTextThread chosen = service.textThreads.firstWhere(
          (TexthookerTextThread thread) => thread.nativeThreadId == wanted,
        );
        expect(chosen.dialogueSurface, isTrue);
        expect(isEngineExactTextThread(chosen), isTrue);
        expect(controller.selectedTextThreadKey, chosen.key);
        // 其它 Unity 道（含观测数最多的预览道）都没有被当成对白面。
        for (final TexthookerTextThread other in service.textThreads) {
          if (other.nativeThreadId == wanted) continue;
          expect(other.dialogueSurface, isFalse, reason: other.key);
          expect(isEngineExactTextThread(other), isFalse, reason: other.key);
        }
        expect(
          controller.events.map((GalHookEvent event) => event.code),
          contains('text.thread_engine_exact_selected'),
        );

        await controller.close();
        endpoints.dispose();
      });
    }

    test('没有对白面标记时，几十条 Unity 道一条都不自动选（频率不是判据）', () async {
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final List<GalHookedLine> lines = <GalHookedLine>[
        ...manyLabelsShape(promoted: false),
        // 再叠一条出行最多的打字机预览道。
        for (int n = 1; n <= 12; n++)
          unity(54 + n, 300, kUiText, 'プレビュー用の合成文です'.substring(0, n)),
      ];
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        textReady: true,
        polledLines: lines,
      );
      final GalHookSessionController controller = controllerFor(
        service,
        endpoints,
        engine,
      );
      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 8, pid: 909, title: 'Unity'),
      );
      // 等到最后一行确实被摄入（自动选线程的判定就在同一轮 poll 里跑完）。
      await untilReal(
        () => service.textThreads.any(
          (TexthookerTextThread t) =>
              t.nativeThreadId == 300 && t.observedLineCount >= 12,
        ),
        what: 'native text thread 300 observed 12 lines',
      );
      final TexthookerTextThread preview = service.textThreads.firstWhere(
        (TexthookerTextThread t) => t.nativeThreadId == 300,
      );
      expect(preview.observedLineCount, 12);
      expect(controller.selectedNativeTextThreadId, isNull);
      expect(
        controller.events.map((GalHookEvent event) => event.code),
        isNot(contains('text.thread_engine_exact_selected')),
      );

      await controller.close();
      endpoints.dispose();
    });
  });

  group('engine exact thread versus remembered Luna thread', () {
    GalHookedLine exact(int seq, String text) => GalHookedLine(
      seq: seq,
      timestampMs: 1000 + seq,
      text: text,
      threadId: 77,
      threadAddress: 0x4b414733,
      sourceKind: 19,
      eventKind: text.isEmpty
          ? GalTextEventKind.threadDiscovered
          : GalTextEventKind.line,
      hookName: 'KiriKiri KAG exact',
      hookCode: 'ENGINE:KIRIKIRI:kag_message',
    );
    GalHookedLine luna(int seq, String text) => GalHookedLine(
      seq: seq,
      timestampMs: 1000 + seq,
      text: text,
      threadId: 5,
      threadAddress: 0x1feb30,
      sourceKind: 2,
      eventKind: text.isEmpty
          ? GalTextEventKind.threadDiscovered
          : GalTextEventKind.line,
      hookName: 'KiriKiriZX',
      hookCode: 'HQX8@1FEB30',
    );
    // 真机 Role player とろろ姉妹 的时序：Luna 线程开局就出行（标题 / 序章的宏名），
    // 引擎精确线程几十秒后第一页对白才出现。分两次 poll 交付，记忆恢复先发生。
    // 精确线程的那批由测试在看到记忆恢复后显式放行（[releaseExact]），不按 poll 次数
    // 计时：Windows 定时器粒度约 15 ms，按次数交付时几轮 poll 会挤进一次等待，
    // 「恢复到 Luna」这一瞬态可能还没被观察到就被接管覆盖。
    bool releaseExact = false;
    bool exactDelivered = false;
    List<GalHookedLine> staged(int invocation) {
      if (invocation == 1) {
        return <GalHookedLine>[
          luna(1, ''),
          luna(2, 'my_pagebreak'),
          luna(3, 'g_frame_l'),
          luna(4, 'my_pagebreak_a'),
        ];
      }
      if (releaseExact && !exactDelivered) {
        exactDelivered = true;
        return <GalHookedLine>[
          exact(5, ''),
          exact(6, '一ページ目'),
          exact(7, '二ページ目'),
          exact(8, '三ページ目'),
        ];
      }
      return const <GalHookedLine>[];
    }

    Future<
      ({
        GalHookSessionController controller,
        TexthookerService service,
        ChangeNotifier endpoints,
      })
    >
    start(
      Map<String, GalCaptureMemory> store, {
      List<GalHookedLine> Function(int invocation)? poll,
      Future<bool> Function(int? threadId)? onSelect,
      List<int?>? selectCalls,
    }) async {
      releaseExact = false;
      exactDelivered = false;
      final TexthookerService service = TexthookerService.test();
      final ChangeNotifier endpoints = ChangeNotifier();
      final _FakeEngineSource engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        audioFormat: null,
        textReady: true,
        pollLinesForInvocation: poll ?? staged,
      );
      engine.onSelectTextThread = (int? threadId) async {
        selectCalls?.add(threadId);
        return await onSelect?.call(threadId) ?? true;
      };
      final GalHookSessionController controller = GalHookSessionController(
        textService: service,
        isWindows: true,
        targetWow64Probe: (_) async => false,
        targetImagePathProbe: (int pid) => r'D:\gal\rp\rpsisters2.exe',
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: _FakeLoopbackSource.new,
        textPollInterval: const Duration(milliseconds: 5),
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      );
      controller.attachCaptureMemory(
        load: (String gameKey) => store[gameKey] ?? const GalCaptureMemory(),
        save: (String gameKey, GalCaptureMemory memory) =>
            store[gameKey] = memory,
      );
      await controller.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 8, pid: 29856, title: 'rpsisters2'),
      );
      return (controller: controller, service: service, endpoints: endpoints);
    }

    Future<void> waitForSelected(
      GalHookSessionController controller,
      int threadId,
    ) async {
      await untilReal(
        () => controller.selectedNativeTextThreadId == threadId,
        what: 'controller.selectedNativeTextThreadId == threadId',
      );
    }

    Future<TexthookerTextThread> waitForLines(
      TexthookerService service,
      int threadId,
      int lines,
    ) async {
      TexthookerTextThread? reached;
      await untilReal(() {
        final Iterable<TexthookerTextThread> found = service.textThreads.where(
          (TexthookerTextThread t) => t.nativeThreadId == threadId,
        );
        if (found.isNotEmpty && found.first.observedLineCount >= lines) {
          reached = found.first;
        }
        return reached != null;
      }, what: 'thread $threadId 到达 $lines 行');
      return reached!;
    }

    test(
      'a remembered thread is restored again after native rejects the first select',
      () async {
        // 7vGmtj4A1t：冷启动时记忆线程第一次被选中，native 还没接受（返回 false）。
        // 旧实现在发起前就把「已恢复」钉死，失败后本会话再也不重试。
        final Map<String, GalCaptureMemory> store = <String, GalCaptureMemory>{
          r'd:\gal\rp\rpsisters2.exe': const GalCaptureMemory(
            textThreadFingerprint: 'code:HQX8@1FEB30',
          ),
        };
        int lunaSeq = 100;
        bool rejectFirst = true;
        final TexthookerService service = TexthookerService.test();
        final ChangeNotifier endpoints = ChangeNotifier();
        final _FakeEngineSource engine = _FakeEngineSource(
          pairedBytes: Uint8List(0),
          audioFormat: null,
          textReady: true,
          pollLinesForInvocation: (int invocation) {
            if (invocation == 1) return staged(1);
            // 之后每轮再出一行，给恢复留下重试的时机（与真机台词持续推进一致）。
            if (invocation < 40) {
              return <GalHookedLine>[luna(++lunaSeq, '台詞$lunaSeq')];
            }
            return const <GalHookedLine>[];
          },
        );
        engine.onSelectTextThread = (int? threadId) async {
          if (rejectFirst) {
            rejectFirst = false;
            return false;
          }
          return true;
        };
        final GalHookSessionController controller = GalHookSessionController(
          textService: service,
          isWindows: true,
          targetWow64Probe: (_) async => false,
          targetImagePathProbe: (int pid) => r'D:\gal\rp\rpsisters2.exe',
          injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
          engineSourceFactory:
              ({
                required int targetPid,
                required String? launchExe,
                required String injectorPath,
                required bool lunaPcHooks,
                int? lunaCodepage,
                List<String> launchArguments = const <String>[],
                String launchWorkdir = '',
                GalJapaneseLocaleMode japaneseLocaleMode =
                    kGalDefaultJapaneseLocaleMode,
                String? contentLanguage,
              }) => engine,
          loopbackSourceFactory: _FakeLoopbackSource.new,
          textPollInterval: const Duration(milliseconds: 5),
          endpointListenable: endpoints,
          endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
        );
        controller.attachCaptureMemory(
          load: (String gameKey) => store[gameKey] ?? const GalCaptureMemory(),
          save: (String gameKey, GalCaptureMemory memory) =>
              store[gameKey] = memory,
        );
        await controller.startAttachedCapture(
          const ExternalWindowInfo(hwnd: 8, pid: 29856, title: 'rpsisters2'),
        );

        await waitForSelected(controller, 5);
        expect(controller.selectedNativeTextThreadId, 5);
        expect(
          engine.selectTextThreadCalls.where((int? id) => id == 5).length,
          greaterThanOrEqualTo(2),
        );
        expect(
          controller.events.map((GalHookEvent e) => e.code),
          contains('text.thread_memory_restored'),
        );
        // 自动恢复不是用户表态：记忆保持原值。
        expect(
          store[r'd:\gal\rp\rpsisters2.exe']?.textThreadFingerprint,
          'code:HQX8@1FEB30',
        );

        await controller.close();
        endpoints.dispose();
      },
    );

    test(
      'a later engine exact thread takes over a selection restored from memory',
      () async {
        final Map<String, GalCaptureMemory> store = <String, GalCaptureMemory>{
          r'd:\gal\rp\rpsisters2.exe': const GalCaptureMemory(
            textThreadFingerprint: 'code:HQX8@1FEB30',
          ),
        };
        final session = await start(store);
        final GalHookSessionController controller = session.controller;

        // 先被记忆恢复到 Luna 线程——这一步正是真机看到的「Luna 是当前线程」。
        await waitForSelected(controller, 5);
        expect(controller.selectedNativeTextThreadId, 5);
        final String lunaKey = controller.selectedTextThreadKey!;
        releaseExact = true;

        // 引擎精确线程出满阈值后接管。
        await waitForSelected(controller, 77);
        expect(controller.selectedNativeTextThreadId, 77);
        expect(isEngineExactTextThread(controller.selectedTextThread!), isTrue);
        final GalHookEvent takeover = controller.events.lastWhere(
          (GalHookEvent e) => e.code == 'text.thread_engine_exact_selected',
        );
        expect(takeover.details['replacedThreadKey'], lunaKey);
        // 自动接管不是用户表态：不改写记忆。
        expect(
          store[r'd:\gal\rp\rpsisters2.exe']?.textThreadFingerprint,
          'code:HQX8@1FEB30',
        );
        expect(
          store[r'd:\gal\rp\rpsisters2.exe']?.engineExactDeclined,
          isFalse,
        );

        // 用户在两者并存时亲手选回 Luna = 否决引擎精确线程，记进记忆；本会话也不再接管。
        final TexthookerTextThread lunaThread = session.service.textThreads
            .firstWhere((TexthookerTextThread t) => t.nativeThreadId == 5);
        expect(
          await controller.selectTextThread(
            5,
            threadKey: lunaThread.key,
            remember: true,
          ),
          isTrue,
        );
        expect(store[r'd:\gal\rp\rpsisters2.exe']?.engineExactDeclined, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(controller.selectedNativeTextThreadId, 5);

        // 再选回引擎精确线程：否决撤销。
        final TexthookerTextThread exactThread = session.service.textThreads
            .firstWhere((TexthookerTextThread t) => t.nativeThreadId == 77);
        await controller.selectTextThread(
          77,
          threadKey: exactThread.key,
          remember: true,
        );
        expect(
          store[r'd:\gal\rp\rpsisters2.exe']?.engineExactDeclined,
          isFalse,
        );
        expect(
          store[r'd:\gal\rp\rpsisters2.exe']?.textThreadFingerprint,
          'code:ENGINE:KIRIKIRI:kag_message',
        );

        await controller.close();
        session.endpoints.dispose();
      },
    );

    test(
      'a rejected engine exact takeover lets memory restore, then retries on new lines',
      () async {
        // 引擎精确线程先出满行数、接管被 native 拒绝：必须把「已恢复」还原，并且在它
        // 出新行前不再抢先重试，否则记忆恢复永远轮不到、两条自动路径一起卡死。
        final Map<String, GalCaptureMemory> store = <String, GalCaptureMemory>{
          r'd:\gal\rp\rpsisters2.exe': const GalCaptureMemory(
            textThreadFingerprint: 'code:HQX8@1FEB30',
          ),
        };
        bool releaseLuna = false;
        bool lunaDelivered = false;
        bool releaseMoreExact = false;
        bool moreExactDelivered = false;
        List<GalHookedLine> poll(int invocation) {
          if (invocation == 1) {
            return <GalHookedLine>[
              exact(1, ''),
              exact(2, '一ページ目'),
              exact(3, '二ページ目'),
              exact(4, '三ページ目'),
            ];
          }
          if (releaseLuna && !lunaDelivered) {
            lunaDelivered = true;
            return <GalHookedLine>[
              luna(5, ''),
              luna(6, '台詞一'),
              luna(7, '台詞二'),
              luna(8, '台詞三'),
            ];
          }
          if (releaseMoreExact && !moreExactDelivered) {
            moreExactDelivered = true;
            return <GalHookedLine>[exact(9, '四ページ目')];
          }
          return const <GalHookedLine>[];
        }

        bool rejectExact = true;
        final List<int?> selectCalls = <int?>[];
        final session = await start(
          store,
          poll: poll,
          selectCalls: selectCalls,
          onSelect: (int? threadId) async => !(threadId == 77 && rejectExact),
        );
        final GalHookSessionController controller = session.controller;

        // 第一次接管被拒：没有任何选择，也没发生接管。
        await untilReal(
          () => selectCalls.contains(77),
          what: 'selectCalls.contains(77)',
        );
        expect(selectCalls, contains(77));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(controller.selectedNativeTextThreadId, isNull);
        rejectExact = false;

        // 记忆线程出满行数后照常恢复；被拒的引擎线程没出新行，期间不再重试。
        releaseLuna = true;
        await waitForSelected(controller, 5);
        expect(controller.selectedNativeTextThreadId, 5);
        expect(
          controller.events.map((GalHookEvent e) => e.code),
          contains('text.thread_memory_restored'),
        );
        expect(selectCalls.where((int? id) => id == 77).length, 1);

        // 引擎线程再出新行：重试接管并成功。
        releaseMoreExact = true;
        await waitForSelected(controller, 77);
        expect(controller.selectedNativeTextThreadId, 77);
        expect(
          controller.events.map((GalHookEvent e) => e.code),
          contains('text.thread_engine_exact_selected'),
        );
        expect(
          store[r'd:\gal\rp\rpsisters2.exe']?.textThreadFingerprint,
          'code:HQX8@1FEB30',
        );

        await controller.close();
        session.endpoints.dispose();
      },
    );

    test('a remembered refusal keeps the remembered Luna thread', () async {
      final Map<String, GalCaptureMemory> store = <String, GalCaptureMemory>{
        r'd:\gal\rp\rpsisters2.exe': const GalCaptureMemory(
          textThreadFingerprint: 'code:HQX8@1FEB30',
          engineExactDeclined: true,
        ),
      };
      final session = await start(store);
      final GalHookSessionController controller = session.controller;
      await waitForSelected(controller, 5);
      expect(controller.selectedNativeTextThreadId, 5);
      releaseExact = true;
      // 等引擎精确线程真的出满阈值（接管判定在同一轮 poll 里跑完）再断言没被换掉。
      await waitForLines(session.service, 77, 3);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controller.selectedNativeTextThreadId, 5);
      expect(
        controller.events.map((GalHookEvent e) => e.code),
        isNot(contains('text.thread_engine_exact_selected')),
      );
      await controller.close();
      session.endpoints.dispose();
    });

    test('engineExactDeclined round-trips through the memory json', () {
      const GalCaptureMemory declined = GalCaptureMemory(
        textThreadFingerprint: 'code:HQX8@1FEB30',
        engineExactDeclined: true,
      );
      final GalCaptureMemory back = GalCaptureMemory.fromJson(
        declined.toJson(),
      );
      expect(back.engineExactDeclined, isTrue);
      expect(back.textThreadFingerprint, 'code:HQX8@1FEB30');
      expect(
        const GalCaptureMemory().toJson(),
        isNot(contains('engineExactDeclined')),
      );
      expect(
        const GalCaptureMemory(engineExactDeclined: true).isEmpty,
        isFalse,
      );
    });
  });

  test('BUG-2069：配对到的资源语音必须把整句时长写回行条目（制卡动图靠它决定抓多长）', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    // 43 帧 AAC-LC @44100 Hz = 998 ms（与 adts_duration_test 同一算法，但这里测的是
    // **生产接线**：`_waitForPairedResourceAudio` 之后那次 updateLineAudio 有没有
    // 真的带上 durationMs。此前把它改成 null 全套测试照样绿。）
    final Uint8List paired = _adtsBytes(frames: 43, frequencyIndex: 4);
    final _FakeEngineSource engine = _FakeEngineSource(pairedBytes: paired);
    final GalHookSessionController controller = GalHookSessionController(
      textService: service,
      isWindows: true,
      exe32BitProbe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) => engine,
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    );

    expect(
      (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
      isTrue,
    );
    final TexthookerLineEntry entry = service.appendLine('siglus line')!;
    final Uint8List? bytes = await controller.captureAudioBytes(
      lineId: entry.id,
      sentence: entry.text,
      outputExtension: 'aac',
    );

    expect(bytes, paired);
    expect(service.entries.single.audioBackend, 'game_resource');
    expect(service.entries.single.audioDurationMs, 998);

    await controller.close();
    endpoints.dispose();
  });
}

/// 合成 [frames] 个 ADTS 帧（7 字节头 + 20 字节负载），采样率索引 [frequencyIndex]。
Uint8List _adtsBytes({required int frames, required int frequencyIndex}) {
  const int payload = 20;
  const int length = 7 + payload;
  final Uint8List out = Uint8List(length * frames);
  for (int i = 0; i < frames; i++) {
    final int base = i * length;
    out[base] = 0xFF;
    out[base + 1] = 0xF1; // syncword 尾 + MPEG-4 + no CRC
    out[base + 2] = (1 << 6) | (frequencyIndex << 2); // AAC-LC + 采样率索引
    out[base + 3] = (length >> 11) & 0x03;
    out[base + 4] = (length >> 3) & 0xFF;
    out[base + 5] = (length & 0x07) << 5;
    out[base + 6] = 0xFC;
  }
  return out;
}

class _FakeEngineSource extends EngineHookGalAudioSource {
  _FakeEngineSource({
    required this.pairedBytes,
    this.audioFormat = const PcmFormat(
      sampleRate: 44100,
      channels: 1,
      bitsPerSample: 16,
      isFloat: false,
    ),
    this.textReady = false,
    this.rawReady = false,
    this.lateRawReady = false,
    this.pairedCandidate = false,
    this.pairedReadyAfterCalls = 1,
    this.polledLines = const <GalHookedLine>[],
    this.utteranceSlice,
    this.failure = const GalHookInjectorDiagnostics(),
    this.launched,
    this.startGate,
    this.voiceDumpIndex,
    this.replayBufferedLines = false,
    this.pollLinesForInvocation,
    this.onStart,
  }) : super(
         targetPid: 0,
         launchExe: 'fake.exe',
         injectorPath: 'fake.exe',
         voiceDumpIndex: voiceDumpIndex,
         voiceDumpSupported: true,
       );

  final Uint8List pairedBytes;
  final PcmFormat? audioFormat;
  final bool textReady;
  bool rawReady;
  final bool lateRawReady;
  final bool pairedCandidate;
  final int pairedReadyAfterCalls;
  final List<GalHookedLine> polledLines;
  final bool replayBufferedLines;
  final GalVoiceDumpIndex? voiceDumpIndex;
  final List<GalHookedLine> Function(int invocation)? pollLinesForInvocation;
  Future<void> Function()? beforePoll;

  /// 非空时，`pollText(0)`（全量回放）卡在这里直到它完成；增量轮询不受影响。
  Completer<void>? fullReplayGate;
  final List<int> pollCursors = <int>[];
  int pollInvocations = 0;
  final GalAudioSlice? utteranceSlice;

  /// 本次 start 失败时 native 侧的结构化诊断（成功路径为 [GalHookInjectorFailure.none]）。
  final GalHookInjectorDiagnostics failure;

  /// injector 已 `CreateProcess` 出来的游戏 PID；null 模拟不回报该行的旧 helper。
  final int? launched;
  final Completer<PcmFormat?>? startGate;
  final void Function()? onStart;
  final List<int> pairedTimestamps = <int>[];
  final List<int?> pairedEventIds = <int?>[];
  final List<int?> findEventIds = <int?>[];
  final List<int> utteranceTimestamps = <int>[];
  final List<String?> pairedResourceIds = <String?>[];
  final List<bool> grabFallbackFlags = <bool>[];
  int stopCalls = 0;
  int readinessRefreshCalls = 0;
  int _pollCalls = 0;
  final List<GalNativeLoopbackPolicy> rememberedNativePolicies =
      <GalNativeLoopbackPolicy>[];
  final List<GalNativeLoopbackPolicy> nativePolicyRequests =
      <GalNativeLoopbackPolicy>[];

  @override
  int? get gamePid => 4242;

  @override
  GalHookInjectorDiagnostics get lastFailure => failure;

  @override
  int? get launchedPid => launched;

  @override
  bool get gameLaunchConfirmed => launched != null;

  @override
  bool get textHookReady => textReady;

  @override
  bool get rawVoiceReady => rawReady;

  @override
  bool get pcmReady => !rawReady && audioFormat != null;

  @override
  Future<PcmFormat?> start() async {
    onStart?.call();
    return startGate == null ? audioFormat : await startGate!.future;
  }

  @override
  void rememberNativeLoopbackPolicy(GalNativeLoopbackPolicy policy) {
    rememberedNativePolicies.add(policy);
    super.rememberNativeLoopbackPolicy(policy);
  }

  @override
  Future<bool> requestNativeLoopbackPolicy(
    GalNativeLoopbackPolicy policy,
  ) async {
    nativePolicyRequests.add(policy);
    return true;
  }

  @override
  Future<bool> refreshReadiness() async {
    readinessRefreshCalls++;
    if (lateRawReady) rawReady = true;
    return rawReady;
  }

  @override
  Future<Uint8List?> grabPairedVoiceBytes(
    int textTsMs, {
    required String outputExtension,
    int? textEventId,
    String? resourceId,
    bool allowLatestSessionFallback = true,
  }) async {
    pairedTimestamps.add(textTsMs);
    pairedEventIds.add(textEventId);
    pairedResourceIds.add(resourceId);
    grabFallbackFlags.add(allowLatestSessionFallback);
    if (pairedTimestamps.length < pairedReadyAfterCalls) return null;
    return pairedBytes;
  }

  @override
  bool hasPairedVoiceCandidate(
    int textTsMs, {
    int? textEventId,
    bool allowLatestSessionFallback = true,
  }) => pairedCandidate;

  @override
  String? findPairedVoiceResourceId(
    int textTsMs, {
    int? textEventId,
    bool allowLatestSessionFallback = true,
  }) {
    findEventIds.add(textEventId);
    return pairedCandidate ? 'fake-$textTsMs.ogg' : null;
  }

  @override
  Future<GalAudioSlice?> grabUtterance(
    int tsMs, {
    int? sourcePtr,
    List<int>? exclude,
    int? endTsMs,
  }) async {
    utteranceTimestamps.add(tsMs);
    return utteranceSlice;
  }

  @override
  Future<GalAudioSlice?> grabClipNear(
    int tsMs, {
    int tolMs = 8000,
    int? sourcePtr,
    List<int>? exclude,
  }) async => null;

  @override
  Future<GalTextPoll?> pollText(int sinceSeq) async {
    final int invocation = ++pollInvocations;
    final Future<void> Function()? callback = beforePoll;
    beforePoll = null;
    if (callback != null) await callback();
    final Completer<void>? gate = fullReplayGate;
    if (sinceSeq == 0 && gate != null) await gate.future;
    _pollCalls++;
    pollCursors.add(sinceSeq);
    final List<GalHookedLine> lines =
        pollLinesForInvocation?.call(invocation) ??
        (replayBufferedLines
            ? polledLines.where((line) => line.seq > sinceSeq).toList()
            : _pollCalls == 1
            ? polledLines
            : const <GalHookedLine>[]);
    return GalTextPoll(count: lines.length, lines: lines);
  }

  /// 非空时由它决定 native 是否接受这次线程选择（默认一律接受）。
  Future<bool> Function(int? threadId)? onSelectTextThread;
  final List<int?> selectTextThreadCalls = <int?>[];

  @override
  Future<bool> selectTextThread(int? threadId) async {
    selectTextThreadCalls.add(threadId);
    return await onSelectTextThread?.call(threadId) ?? true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }
}

class _FakeVoiceDetector implements GalLoopbackVoiceDetector {
  _FakeVoiceDetector(this._speech);

  final bool? _speech;
  final Completer<void> _gate = Completer<void>();
  int calls = 0;
  int? leadInMs;

  void answer() => _gate.complete();

  @override
  Future<bool?> hasSpeech(GalAudioSlice slice, {required int leadInMs}) async {
    calls++;
    this.leadInMs = leadInMs;
    await _gate.future;
    return _speech;
  }
}

class _FakeLoopbackSource extends LoopbackGalAudioSource {
  int startCalls = 0;
  int stopCalls = 0;
  int grabRecentCalls = 0;

  @override
  Future<PcmFormat?> start() async {
    startCalls++;
    return const PcmFormat(
      sampleRate: 44100,
      channels: 2,
      bitsPerSample: 32,
      isFloat: true,
    );
  }

  @override
  Future<void> stop() async {
    stopCalls++;
  }

  @override
  Future<GalAudioSlice?> grabRecent(int backMs) async {
    grabRecentCalls++;
    return GalAudioSlice(
      pcm: Uint8List.fromList(<int>[0, 0, 1, 1]),
      format: const PcmFormat(
        sampleRate: 44100,
        channels: 2,
        bitsPerSample: 16,
        isFloat: false,
      ),
    );
  }
}

// ── BUG-2564：attach 到「在库里」的进程的测试装置 ──────────────────────────
// PID 反查 exe 路径 → `galgames.id`，hook 字数才有可归属的 media_key。

const String _kLiveGameId = 'galgame-live-1';
const String _kLiveGameExe = r'C:\Games\Live\game.exe';
const String _kLiveGameName = 'ライブ計上のゲーム';

Future<FushiDatabase> _openDbWithLibraryGame() async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  await db.upsertGalgame(
    GalgamesCompanion.insert(
      id: _kLiveGameId,
      name: _kLiveGameName,
      exePath: rootRegistry.toStored(_kLiveGameExe),
      workdir: rootRegistry.toStored(r'C:\Games\Live'),
      addedAt: 0,
    ),
  );
  return db;
}

/// 去抖注入 5ms；游玩计时器给非 Windows 替身（start 空操作），本装置只看字数侧。
GalHookSessionController _buildAttachedLibraryController({
  required TexthookerService service,
  required ChangeNotifier endpoints,
  required _FakeEngineSource engine,
  required FushiDatabase db,
  DateTime Function()? now,
  GalOcrLineSourceFactory? ocrSourceFactory,
}) {
  final GalHookSessionController controller = GalHookSessionController(
    textService: service,
    isWindows: true,
    now: now,
    ocrSourceFactory: ocrSourceFactory,
    targetWow64Probe: (_) async => false,
    targetImagePathProbe: (int pid) => pid == 909 ? _kLiveGameExe : null,
    injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
    engineSourceFactory:
        ({
          required int targetPid,
          required String? launchExe,
          required String injectorPath,
          required bool lunaPcHooks,
          int? lunaCodepage,
          List<String> launchArguments = const <String>[],
          String launchWorkdir = '',
          GalJapaneseLocaleMode japaneseLocaleMode =
              kGalDefaultJapaneseLocaleMode,
          String? contentLanguage,
        }) => engine,
    loopbackSourceFactory: _FakeLoopbackSource.new,
    textPollInterval: const Duration(milliseconds: 5),
    activityFlushDebounce: const Duration(milliseconds: 5),
    endpointListenable: endpoints,
    endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
    playTrackerFactory:
        ({
          required String gameId,
          required String gameDirectory,
          required GalgamePlaySessionSink onSessionEnded,
        }) => GalgamePlayTracker(
          gameId: gameId,
          gameDirectory: gameDirectory,
          onSessionEnded: onSessionEnded,
          isWindows: false,
        ),
  );
  controller.attachActivityDatabase(() => db, calendar: () => _kCal);
  return controller;
}

class _GatedLoopbackSource extends _FakeLoopbackSource {
  _GatedLoopbackSource({required this.stopStarted, required this.allowStop});

  final Completer<void> stopStarted;
  final Completer<void> allowStop;

  @override
  Future<void> stop() async {
    if (!stopStarted.isCompleted) stopStarted.complete();
    await allowStop.future;
    await super.stop();
  }
}

/// BUG-4002 用的假进程表：`alive` 里的 PID 活着，`processes` 是全量枚举结果。
class _FakeGameProcessProbe implements GalgameProcessProbe {
  final Set<int> alive = <int>{};
  final List<GalgameProcessInfo> processes = <GalgameProcessInfo>[];

  @override
  bool isProcessAlive(int pid) => alive.contains(pid);

  @override
  List<GalgameProcessInfo> listProcesses() => processes;

  @override
  String? processImagePath(int pid) => null;

  @override
  int? foregroundProcessId() => null;

  @override
  String? canonicalize(String path) => null;
}

/// BUG-4002：游戏进程退出后捕获会话自动结束（附着与启动两条路径都要）。
void _gameExitWatchTests() {
  GalHookSessionController buildController({
    required _FakeGameProcessProbe probe,
    required ChangeNotifier endpoints,
    String? imagePath,
    List<int>? engineTargetPids,
  }) {
    return GalHookSessionController(
      textService: TexthookerService.test(),
      isWindows: true,
      targetWow64Probe: (_) async => false,
      targetImagePathProbe: (_) => imagePath,
      exe32BitProbe: (_) async => true,
      injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
      engineSourceFactory:
          ({
            required int targetPid,
            required String? launchExe,
            required String injectorPath,
            required bool lunaPcHooks,
            int? lunaCodepage,
            List<String> launchArguments = const <String>[],
            String launchWorkdir = '',
            GalJapaneseLocaleMode japaneseLocaleMode =
                kGalDefaultJapaneseLocaleMode,
            String? contentLanguage,
          }) {
            engineTargetPids?.add(targetPid);
            return _FakeEngineSource(
              pairedBytes: Uint8List(0),
              audioFormat: null,
              textReady: true,
            );
          },
      loopbackSourceFactory: _FakeLoopbackSource.new,
      windowListLoader: () async => const <ExternalWindowInfo>[],
      windowPollAttempts: 1,
      endpointListenable: endpoints,
      endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
      gameProcessProbe: probe,
      gameExitPollInterval: const Duration(milliseconds: 5),
      gameExitConfirmSamples: 2,
    );
  }

  Future<void> pumpUntil(bool Function() done) async {
    await untilReal(done, what: 'done()');
  }

  Iterable<String> codes(GalHookSessionController controller) =>
      controller.events.map((GalHookEvent event) => event.code);

  test('BUG-4002：附着的游戏关掉后会话回到 idle 并通知回首页', () async {
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeGameProcessProbe probe = _FakeGameProcessProbe()
      ..alive.add(2468);
    final GalHookSessionController controller = buildController(
      probe: probe,
      endpoints: endpoints,
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 1, pid: 2468, title: 'Game'),
    );
    expect(controller.state.isActive, isTrue);
    // 先让监视至少见它活一次，再关游戏。
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(controller.state.isActive, isTrue);

    probe.alive.remove(2468);
    await pumpUntil(() => controller.gameExitedCount.value > 0);

    expect(controller.state.phase, GalHookSessionPhase.idle);
    expect(controller.state.boundWindow, isNull);
    expect(controller.state.gamePid, isNull);
    expect(controller.gameExitedCount.value, 1);
    expect(codes(controller), contains('session.game_exited'));

    await controller.close();
    endpoints.dispose();
  });

  test('BUG-4002：启动的游戏关掉后会话同样结束', () async {
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeGameProcessProbe probe = _FakeGameProcessProbe()
      ..alive.add(4242);
    final GalHookSessionController controller = buildController(
      probe: probe,
      endpoints: endpoints,
    );
    expect(
      (await controller.launchGame(r'D:\anemoi\SiglusEngine.exe')).launched,
      isTrue,
    );
    expect(controller.state.isActive, isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    probe.alive.remove(4242);
    await pumpUntil(() => controller.gameExitedCount.value > 0);

    expect(controller.state.phase, GalHookSessionPhase.idle);
    expect(codes(controller), contains('session.game_exited'));

    await controller.close();
    endpoints.dispose();
  });

  test('BUG-4002：从没判活成功（进程打不开）时不擅自结束会话', () async {
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeGameProcessProbe probe = _FakeGameProcessProbe();
    final GalHookSessionController controller = buildController(
      probe: probe,
      endpoints: endpoints,
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 1, pid: 2468, title: 'Game'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(controller.state.isActive, isTrue);
    expect(controller.gameExitedCount.value, 0);
    expect(codes(controller), isNot(contains('session.game_exited')));

    await controller.close();
    endpoints.dispose();
  });

  test('同目录启动器 stub 在第一次采样前就退出：launch 会话交接给它拉起的本体', () async {
    // ファタモルガーナ：原始入口 fata_jp.exe 只 CreateProcessW 拉起同目录的
    // fata.exe -language=jp 就退出，注入器回报的 LAUNCH pid（假引擎 4242）一次也
    // 没被判活过。旧实现套「从没见过活着就永不判死」，会话永远停在已退出的 stub 上。
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeGameProcessProbe probe = _FakeGameProcessProbe()
      ..alive.add(5001)
      ..processes.add(
        const GalgameProcessInfo(
          pid: 5001,
          imagePath: r'D:\Games\Fata\fata.exe',
        ),
      );
    final List<int> engineTargetPids = <int>[];
    final GalHookSessionController controller = buildController(
      probe: probe,
      endpoints: endpoints,
      engineTargetPids: engineTargetPids,
    );
    expect(
      (await controller.launchGame(r'D:\Games\Fata\fata_jp.exe')).launched,
      isTrue,
    );
    await pumpUntil(
      () => codes(controller).contains('session.game_process_handoff'),
    );
    expect(codes(controller), contains('session.game_process_handoff'));
    await pumpUntil(() => engineTargetPids.contains(5001));
    expect(engineTargetPids.last, 5001);
    expect(controller.state.gamePid, 5001);
    expect(controller.state.isActive, isTrue);
    expect(controller.gameExitedCount.value, 0);
    expect(codes(controller), isNot(contains('session.game_exited')));

    await controller.close();
    endpoints.dispose();
  });

  test('BUG-4002：游戏目录下有接手进程（自重启）时整条会话跟到新进程', () async {
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeGameProcessProbe probe = _FakeGameProcessProbe()
      ..alive.add(2468);
    final List<int> engineTargetPids = <int>[];
    final GalHookSessionController controller = buildController(
      probe: probe,
      endpoints: endpoints,
      imagePath: r'D:\Games\Title\Game.exe',
      engineTargetPids: engineTargetPids,
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 1, pid: 2468, title: 'Game'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    probe
      ..alive.remove(2468)
      ..alive.add(3001)
      ..processes.add(
        const GalgameProcessInfo(
          pid: 3001,
          imagePath: r'D:\Games\Title\Game.exe',
        ),
      );
    await pumpUntil(
      () => codes(controller).contains('session.game_process_handoff'),
    );
    expect(codes(controller), contains('session.game_process_handoff'));
    // 不是只换监视器盯的 PID：hook 重新注入接手进程，会话的 gamePid 跟过去，
    // 指着死进程的窗口绑定被清掉（交给窗口监视按新 PID 重绑）。
    await pumpUntil(() => engineTargetPids.length >= 2);
    expect(engineTargetPids, <int>[2468, 3001]);
    expect(controller.state.gamePid, 3001);
    expect(controller.state.boundWindow, isNull);
    expect(controller.state.isActive, isTrue);
    expect(controller.gameExitedCount.value, 0);

    // 接手的进程也退出，才算游戏真的关了。
    probe.alive.remove(3001);
    await pumpUntil(() => controller.gameExitedCount.value > 0);
    expect(controller.state.phase, GalHookSessionPhase.idle);

    await controller.close();
    endpoints.dispose();
  });

  test('BUG-4002：手动停止后旧监视不再动作', () async {
    final ChangeNotifier endpoints = ChangeNotifier();
    final _FakeGameProcessProbe probe = _FakeGameProcessProbe()
      ..alive.add(2468);
    final GalHookSessionController controller = buildController(
      probe: probe,
      endpoints: endpoints,
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 1, pid: 2468, title: 'Game'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await controller.stopCapture();

    probe.alive.remove(2468);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(controller.gameExitedCount.value, 0, reason: '手动停止不送回首页');
    expect(codes(controller), isNot(contains('session.game_exited')));

    await controller.close();
    endpoints.dispose();
  });
}

// ── TyranoScript（Electron / NW.js）DOM 源接线 ─────────────────────────────────
// 文本一律是合成串，不含任何游戏台词。

class _FakeTyranoDomSource implements TyranoDomFrameSource {
  final StreamController<TyranoDomFrame> _controller =
      StreamController<TyranoDomFrame>();
  final StreamController<TyranoDomVoiceEvent> _voices =
      StreamController<TyranoDomVoiceEvent>();
  final Completer<TyranoDomEndReason> _done = Completer<TyranoDomEndReason>();
  TyranoDomFrame? _latest;
  int closeCalls = 0;

  @override
  Stream<TyranoDomVoiceEvent> get voices => _voices.stream;

  void emitVoice(TyranoDomVoiceEvent voice) => _voices.add(voice);

  @override
  Stream<TyranoDomFrame> get frames => _controller.stream;

  @override
  TyranoDomFrame? get latest => _latest;

  @override
  Future<TyranoDomEndReason> get done => _done.future;

  void emit(TyranoDomFrame frame) {
    _latest = frame;
    _controller.add(frame);
  }

  void disconnect() {
    if (!_done.isCompleted) _done.complete(TyranoDomEndReason.disconnected);
    unawaited(_controller.close());
    unawaited(_voices.close());
  }

  @override
  Future<void> close() async {
    closeCalls++;
    if (!_done.isCompleted) _done.complete(TyranoDomEndReason.closed);
    unawaited(_controller.close());
    unawaited(_voices.close());
  }
}

TyranoDomFrame _domFrame(
  String text, {
  required int generation,
  bool complete = true,
}) => TyranoDomFrame(
  text: text,
  generation: generation,
  complete: complete,
  speaker: '',
  glyphs: const <TyranoDomGlyph>[],
  devicePixelRatio: 1,
  clientWidth: 1280,
  clientHeight: 720,
  vertical: false,
);

Future<void> _until(bool Function() condition) async {
  await untilReal(condition, what: 'condition()');
}

/// 唯一一行的回环取音已落定：取到切片标成 fallback，且人声检测已把「检测中」改写成
/// 结论（[GalHookSessionController] 的 `_classifyLoopbackLineVoice`）。
bool _loopbackVoiceSettled(TexthookerService service) {
  final TexthookerLineEntry? line = service.entries.singleOrNull;
  return line != null &&
      line.audioStatus == TexthookerLineAudioStatus.fallback &&
      line.fallbackReason != kGalLoopbackVoiceCheckingReason;
}

void _tyranoDomSessionTests() {
  group('TyranoScript DOM source wiring', () {
    late TexthookerService service;
    late ChangeNotifier endpoints;
    late List<List<String>> launchedArguments;
    late List<int> connectedPorts;
    late List<_FakeTyranoDomSource> sources;
    late _FakeEngineSource engine;
    late int tick;

    GalHookSessionController buildController({
      bool tyrano = true,
      int? attachDebugPort,
      List<GalHookedLine>? polledLines,
      String? runningImagePath,
    }) {
      engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        replayBufferedLines: true,
        polledLines: polledLines ?? <GalHookedLine>[],
      );
      return GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => false,
        targetWow64Probe: (_) async => false,
        // 默认游戏进程查不到映像 = 已不在：断开后不重连。
        targetImagePathProbe: (_) => runningImagePath,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) {
              launchedArguments.add(launchArguments);
              return engine;
            },
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        textPollInterval: const Duration(milliseconds: 5),
        resourceAudioWait: Duration.zero,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
        tyranoDomLaunchPlanner:
            (String exe, {required List<String> userArgs}) =>
                planTyranoDomLaunch(
                  exe,
                  userArgs: userArgs,
                  isTyranoGame: (_) => tyrano,
                  pickPort: () async => 9333,
                ),
        tyranoDomConnector:
            ({required int port, required Duration timeout}) async {
              connectedPorts.add(port);
              final _FakeTyranoDomSource source = _FakeTyranoDomSource();
              sources.add(source);
              return source;
            },
        isTyranoGame: (_) => tyrano,
        remoteDebuggingPortProbe: (_) => attachDebugPort,
        tickNow: () => tick,
      );
    }

    setUp(() {
      service = TexthookerService.test();
      endpoints = ChangeNotifier();
      launchedArguments = <List<String>>[];
      connectedPorts = <int>[];
      sources = <_FakeTyranoDomSource>[];
      tick = 0;
    });

    tearDown(() => endpoints.dispose());

    test('launch 只给这一次启动追加调试端口，不改用户参数、不叠两份', () async {
      final GalHookSessionController controller = buildController();
      final List<String> userArgs = <String>['-windowed'];
      expect(
        (await controller.launchGame(
          r'D:\games\tyrano\game.exe',
          launchArguments: userArgs,
        )).launched,
        isTrue,
      );
      expect(launchedArguments.single, <String>[
        '-windowed',
        '--remote-debugging-port=9333',
      ]);
      expect(userArgs, <String>['-windowed'], reason: '用户保存的参数不能被改');
      await _until(() => controller.tyranoDomFeed != null);
      expect(connectedPorts, <int>[9333]);

      // 用户自己已经带了端口：沿用它，不再追加第二份。
      expect(
        (await controller.launchGame(
          r'D:\games\tyrano\game.exe',
          launchArguments: const <String>['--remote-debugging-port=9555'],
        )).launched,
        isTrue,
      );
      expect(launchedArguments.last, <String>['--remote-debugging-port=9555']);
      expect(sources.first.closeCalls, 1, reason: '换一次启动必须关掉上一场的 DOM 连接');
      await _until(() => connectedPorts.length == 2);
      expect(connectedPorts.last, 9555);
      await controller.close();
      expect(sources.last.closeCalls, 1);
      expect(controller.tyranoDomFeed, isNull);
    });

    test('非 Tyrano 游戏零影响：不追加参数、不连接', () async {
      final GalHookSessionController controller = buildController(
        tyrano: false,
      );
      await controller.launchGame(
        r'D:\games\other\game.exe',
        launchArguments: const <String>['-a'],
      );
      expect(launchedArguments.single, <String>['-a']);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(connectedPorts, isEmpty);
      expect(controller.tyranoDomFeed, isNull);
      await controller.close();
    });

    test('DOM 正文在线后不再要求选台词线程，并通知工作台刷新', () async {
      final GalHookSessionController controller = buildController();
      await controller.launchGame(r'D:\games\tyrano\game.exe');
      await _until(() => controller.tyranoDomFeed != null);
      expect(controller.hasEngineSource, isTrue);
      expect(controller.selectedTextThreadKey, isNull);
      expect(
        controller.requiresTextThreadSelection,
        isTrue,
        reason: 'DOM 还没给出正文时仍靠引擎文本道，未选线程就是在等用户选',
      );

      int notifications = 0;
      void listener() => notifications++;
      controller.addListener(listener);
      tick = 7000;
      sources.single.emit(_domFrame('synthetic dom line', generation: 1));
      await _until(() => service.entries.isNotEmpty);
      expect(service.entries.single.sourceLabel, kTyranoDomLineSourceLabel);
      expect(controller.tyranoDomTextOnline, isTrue);
      expect(controller.requiresTextThreadSelection, isFalse);
      expect(notifications, greaterThan(0), reason: '工作台状态由会话通知驱动');
      controller.removeListener(listener);
      await controller.close();
    });

    test('DOM complete 帧作为正文进 texthooker，在线后引擎文本道被仲裁掉', () async {
      final List<GalHookedLine> lunaLines = <GalHookedLine>[];
      final GalHookSessionController controller = buildController(
        polledLines: lunaLines,
      );
      await controller.launchGame(r'D:\games\tyrano\game.exe');
      await _until(() => controller.tyranoDomFeed != null);
      await controller.selectTextThread(5);

      // DOM 还没产出正文：引擎文本照常进来（DOM 观察不到消息层时不能两头落空）。
      lunaLines.add(
        const GalHookedLine(
          seq: 1,
          timestampMs: 100,
          text: 'synthetic engine line one',
          threadId: 5,
        ),
      );
      await _until(() => service.entries.isNotEmpty);
      expect(service.entries.single.text, 'synthetic engine line one');
      expect(controller.tyranoDomTextOnline, isFalse);

      final List<TyranoDomFrame> forwarded = <TyranoDomFrame>[];
      final StreamSubscription<TyranoDomFrame> sub = controller
          .tyranoDomFeed!
          .frames
          .listen(forwarded.add);
      // 句子开始（逐字显示中）记下开始时刻；完成帧才入库，时间戳取开始时刻。
      tick = 7000;
      sources.single.emit(
        _domFrame('synthetic dom', generation: 1, complete: false),
      );
      await pumpEventQueue();
      tick = 7400;
      sources.single.emit(
        _domFrame('synthetic dom line', generation: 2, complete: false),
      );
      await pumpEventQueue();
      tick = 9000;
      sources.single.emit(_domFrame('synthetic dom line', generation: 2));
      await pumpEventQueue();
      // 同一句的重排帧（尺寸变化等）不重复入库。
      sources.single.emit(_domFrame('synthetic dom line', generation: 2));
      await _until(() => service.entries.length == 2);
      final TexthookerLineEntry dom = service.entries.last;
      expect(dom.text, 'synthetic dom line');
      expect(dom.source, TexthookerLineSource.engineHook);
      expect(dom.sourceLabel, kTyranoDomLineSourceLabel);
      expect(dom.sourceSequence, isNull);
      expect(dom.hookTimestampMs, 7000, reason: '逐字显示是同一句的延续，时间戳取句子开始');
      expect(controller.tyranoDomTextOnline, isTrue);
      await _until(() => forwarded.length == 4);
      expect(forwarded, hasLength(4), reason: '每一帧都要转给查词几何');

      // 在线后 LunaHook 文本道的正文不再进 texthooker。
      lunaLines.add(
        const GalHookedLine(
          seq: 2,
          timestampMs: 200,
          text: 'synthetic engine line two',
          threadId: 5,
        ),
      );
      // 屏障：轮询串行，以 seq 2 为起点的下一轮 poll 发出时，含 seq 2 的那批已整批
      // 消费完（_consumeTextLane 持 _pollInFlight 同步走完一批）。
      await _until(() => engine.pollCursors.contains(2));
      expect(
        service.entries.map((TexthookerLineEntry e) => e.text),
        isNot(contains('synthetic engine line two')),
      );

      // 新一句（不是上一句的延续）重新取开始时刻。
      tick = 12000;
      sources.single.emit(_domFrame('another dom line', generation: 3));
      await _until(() => service.entries.length == 3);
      expect(service.entries.last.hookTimestampMs, 12000);

      await sub.cancel();
      await controller.close();
    });

    test('DOM 断开：撤 feed、记事件；游戏已不在就不重连', () async {
      final GalHookSessionController controller = buildController();
      await controller.launchGame(r'D:\games\tyrano\game.exe');
      await _until(() => controller.tyranoDomFeed != null);
      final TyranoDomFeed feed = controller.tyranoDomFeed!;
      bool feedDone = false;
      feed.frames.listen((_) {}, onDone: () => feedDone = true);

      sources.single.disconnect();
      await _until(() => controller.tyranoDomFeed == null);
      await _until(() => feedDone);
      expect(feedDone, isTrue, reason: 'feed 结束 = 查词几何收到 detach 信号');
      final List<String> codes = controller.events
          .map((GalHookEvent e) => e.code)
          .toList();
      expect(codes, contains('tyrano_dom.disconnected'));
      expect(codes, contains('tyrano_dom.game_gone'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(connectedPorts, hasLength(1));
      await controller.close();
    });

    test('attach：命令行有调试端口就复用，没有就记诊断、不连接', () async {
      final GalHookSessionController withPort = buildController(
        attachDebugPort: 9444,
        runningImagePath: r'D:\games\tyrano\game.exe',
      );
      await withPort.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 9, pid: 4242, title: 'synthetic'),
      );
      await _until(() => withPort.tyranoDomFeed != null);
      expect(connectedPorts, <int>[9444]);
      await withPort.close();

      connectedPorts.clear();
      final GalHookSessionController withoutPort = buildController(
        runningImagePath: r'D:\games\tyrano\game.exe',
      );
      await withoutPort.startAttachedCapture(
        const ExternalWindowInfo(hwnd: 9, pid: 4242, title: 'synthetic'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(connectedPorts, isEmpty);
      expect(
        withoutPort.events.map((GalHookEvent e) => e.code),
        contains('tyrano_dom.attach_no_debug_port'),
      );
      await withoutPort.close();
    });
  });
}

// ── TyranoScript DOM 语音：句序号归属与仲裁 ───────────────────────────────────
// 字节是合成的 OggS 头，文本是合成串。

TyranoDomFrame _voicedFrame(
  String text, {
  required int generation,
  required int lineSeq,
  String documentId = 'doc1',
  bool voiceDeclared = true,
  bool complete = true,
}) => TyranoDomFrame(
  text: text,
  generation: generation,
  complete: complete,
  speaker: '',
  glyphs: const <TyranoDomGlyph>[],
  devicePixelRatio: 1,
  clientWidth: 1280,
  clientHeight: 720,
  vertical: false,
  documentId: documentId,
  lineSeq: lineSeq,
  voiceDeclared: voiceDeclared,
);

TyranoDomVoiceEvent _voiceEvent(
  String storage, {
  required int lineSeq,
  String documentId = 'doc1',
  String buffer = '1',
}) => TyranoDomVoiceEvent(
  documentId: documentId,
  lineSeq: lineSeq,
  buffer: buffer,
  storagePath: storage,
  pageUrl: 'file:///D:/games/tyrano/resources/app.asar/index.html',
);

void _tyranoDomVoiceTests() {
  group('TyranoScript DOM voice pairing', () {
    late TexthookerService service;
    late ChangeNotifier endpoints;
    late List<_FakeTyranoDomSource> sources;
    late _FakeEngineSource engine;
    late Directory dumpDir;
    late GalVoiceDumpIndex index;
    late List<String> fetched;
    late Set<String> unreadable;
    late int tick;

    /// 非空时取原件卡在这里：制造「语音事件已到、原件还没取完」的在途窗口。
    Completer<void>? fetchGate;

    GalHookSessionController buildController({
      Duration resourceAudioWait = Duration.zero,
    }) {
      engine = _FakeEngineSource(
        pairedBytes: Uint8List(0),
        replayBufferedLines: true,
        rawReady: true,
        // 时间戳配对「总能命中」：用来证明声明了语音缓冲区的 DOM 行不走这条路。
        pairedCandidate: true,
        voiceDumpIndex: index,
      );
      return GalHookSessionController(
        textService: service,
        isWindows: true,
        exe32BitProbe: (_) async => false,
        targetWow64Probe: (_) async => false,
        targetImagePathProbe: (_) => null,
        injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
        engineSourceFactory:
            ({
              required int targetPid,
              required String? launchExe,
              required String injectorPath,
              required bool lunaPcHooks,
              int? lunaCodepage,
              List<String> launchArguments = const <String>[],
              String launchWorkdir = '',
              GalJapaneseLocaleMode japaneseLocaleMode =
                  kGalDefaultJapaneseLocaleMode,
              String? contentLanguage,
            }) => engine,
        loopbackSourceFactory: _FakeLoopbackSource.new,
        windowListLoader: () async => const <ExternalWindowInfo>[],
        windowPollAttempts: 1,
        textPollInterval: const Duration(milliseconds: 5),
        resourceAudioWait: resourceAudioWait,
        endpointListenable: endpoints,
        endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
        tyranoDomLaunchPlanner:
            (String exe, {required List<String> userArgs}) =>
                planTyranoDomLaunch(
                  exe,
                  userArgs: userArgs,
                  isTyranoGame: (_) => true,
                  pickPort: () async => 9333,
                ),
        tyranoDomConnector:
            ({required int port, required Duration timeout}) async {
              final _FakeTyranoDomSource source = _FakeTyranoDomSource();
              sources.add(source);
              return source;
            },
        tyranoDomVoiceFetcher: (TyranoDomVoiceEvent event) async {
          fetched.add(event.storagePath);
          await fetchGate?.future;
          if (unreadable.contains(event.storagePath)) {
            return (voice: null, skip: TyranoDomVoiceSkip.badSignature);
          }
          return (
            voice: TyranoDomVoiceBytes(
              bytes: Uint8List.fromList(<int>[
                0x4f,
                0x67,
                0x67,
                0x53,
                ...utf8.encode(event.storagePath),
              ]),
              container: TyranoVoiceContainer.ogg,
              sourcePath:
                  r'D:\games\tyrano\resources\app.asar\'
                  '${event.storagePath.substring(2).replaceAll('/', r'\')}',
              asarPath: r'D:\games\tyrano\resources\app.asar',
              asarMember: event.storagePath.substring(2),
            ),
            skip: null,
          );
        },
        isTyranoGame: (_) => true,
        remoteDebuggingPortProbe: (_) => null,
        tickNow: () => tick,
      );
    }

    setUp(() async {
      service = TexthookerService.test();
      endpoints = ChangeNotifier();
      sources = <_FakeTyranoDomSource>[];
      fetched = <String>[];
      unreadable = <String>{};
      fetchGate = null;
      tick = 1000;
      dumpDir = await Directory.systemTemp.createTemp('tyrano_dom_voice_');
      index = GalVoiceDumpIndex(directory: dumpDir);
    });

    tearDown(() async {
      endpoints.dispose();
      await index.stopSession();
      await dumpDir.delete(recursive: true);
    });

    Future<GalHookSessionController> started({
      Duration resourceAudioWait = Duration.zero,
    }) async {
      final GalHookSessionController controller = buildController(
        resourceAudioWait: resourceAudioWait,
      );
      await controller.launchGame(r'D:\games\tyrano\game.exe');
      await _until(() => controller.tyranoDomFeed != null);
      return controller;
    }

    TexthookerLineEntry domLine(String text) => service.entries.lastWhere(
      (TexthookerLineEntry e) =>
          e.sourceLabel == kTyranoDomLineSourceLabel && e.text == text,
    );

    test('语音先到（vostart 自动语音）：原件落盘，行入库即绑定，不走时间戳配对', () async {
      final GalHookSessionController controller = await started();
      final _FakeTyranoDomSource dom = sources.single;
      final int pairingCallsBefore = engine.findEventIds.length;
      tick = 2000;
      dom.emitVoice(_voiceEvent('./data/sound/vo/lily/1.ogg', lineSeq: 1));
      await _until(() => fetched.isNotEmpty);
      tick = 2010;
      dom.emit(
        _voicedFrame(
          'synthetic one',
          generation: 1,
          lineSeq: 1,
          complete: false,
        ),
      );
      tick = 3000;
      dom.emit(_voicedFrame('synthetic one', generation: 1, lineSeq: 1));
      await _until(
        () =>
            service.entries.isNotEmpty &&
            domLine('synthetic one').audioStatus ==
                TexthookerLineAudioStatus.matched,
      );
      final TexthookerLineEntry line = domLine('synthetic one');
      expect(line.audioBackend, 'game_resource');
      final String resourceId = line.audioResourceId!;
      expect(resourceId, startsWith('2000_fushi_domvoice'));
      expect(resourceId, endsWith('_vo-lily-1.ogg'));
      expect(
        File(p.join(dumpDir.path, resourceId)).readAsBytesSync().sublist(0, 4),
        <int>[0x4f, 0x67, 0x67, 0x53],
      );
      expect(
        engine.findEventIds.length,
        pairingCallsBefore,
        reason: '声明了语音缓冲区的 DOM 行不按时间戳去 native dump 里猜',
      );
      expect(
        controller.events.map((GalHookEvent e) => e.code),
        contains('tyrano_dom.voice_stored'),
      );
      await controller.close();
    });

    test('正文先到、语音后到：行先 unavailable，语音落盘后改绑', () async {
      final GalHookSessionController controller = await started();
      final _FakeTyranoDomSource dom = sources.single;
      dom.emit(_voicedFrame('synthetic two', generation: 1, lineSeq: 2));
      await _until(() => service.entries.isNotEmpty);
      expect(
        domLine('synthetic two').audioStatus,
        TexthookerLineAudioStatus.unavailable,
      );
      expect(domLine('synthetic two').audioResourceId, isNull);
      dom.emitVoice(_voiceEvent('./data/sound/vo/alice/7.ogg', lineSeq: 2));
      await _until(
        () =>
            domLine('synthetic two').audioStatus ==
            TexthookerLineAudioStatus.matched,
      );
      expect(
        domLine('synthetic two').audioResourceId,
        endsWith('vo-alice-7.ogg'),
      );
      await controller.close();
    });

    test('同一句多条语音：主语音为最先播放的一条，全部落进同一组', () async {
      final GalHookSessionController controller = await started();
      final _FakeTyranoDomSource dom = sources.single;
      tick = 5000;
      dom.emitVoice(_voiceEvent('./data/sound/vo/lily/3.ogg', lineSeq: 3));
      tick = 5001;
      dom.emitVoice(
        _voiceEvent('./data/sound/vo/alice/3.ogg', lineSeq: 3, buffer: '2'),
      );
      // 同一原件在同一句里重放不算第二条语音。
      dom.emitVoice(_voiceEvent('./data/sound/vo/lily/3.ogg', lineSeq: 3));
      dom.emit(_voicedFrame('synthetic three', generation: 1, lineSeq: 3));
      // 屏障：两条语音都已落库（voice_stored ×2），两次取件必已完成。
      await _until(
        () =>
            service.entries.isNotEmpty &&
            controller.events
                    .where(
                      (GalHookEvent e) => e.code == 'tyrano_dom.voice_stored',
                    )
                    .length ==
                2 &&
            domLine('synthetic three').audioStatus ==
                TexthookerLineAudioStatus.matched,
      );
      expect(fetched, hasLength(2));
      final String primary = domLine('synthetic three').audioResourceId!;
      expect(primary, endsWith('vo-lily-3.ogg'));
      final List<String> names =
          dumpDir
              .listSync()
              .whereType<File>()
              .map((File f) => p.basename(f.path))
              .toList()
            ..sort();
      final int group = parseGalVoiceResourceName(primary)!.domVoiceGroup!;
      for (final String name in names) {
        expect(parseGalVoiceResourceName(name)!.domVoiceGroup, group);
      }
      expect(
        companionVoiceResourceNames(
          primaryName: primary,
          candidateNames: names,
        ),
        <String>[names.firstWhere((String n) => n.endsWith('alice-3.ogg'))],
      );
      await controller.close();
    });

    test('仲裁：声明了语音缓冲区但这句没有语音事件 → 无语音，不借时间邻近的 native 资源', () async {
      final GalHookSessionController controller = await started();
      sources.single.emit(
        _voicedFrame('synthetic narration', generation: 1, lineSeq: 4),
      );
      await _until(() => service.entries.isNotEmpty);
      await pumpEventQueue();
      final TexthookerLineEntry line = domLine('synthetic narration');
      expect(line.audioStatus, TexthookerLineAudioStatus.unavailable);
      expect(line.audioResourceId, isNull);
      // 制卡取音同样不补猜：既不按时间戳找资源，也不拿无 resourceId 的原件。
      final int pairingCalls = engine.findEventIds.length;
      await controller.captureAudioBytes(
        lineId: line.id,
        sentence: line.text,
        outputExtension: 'aac',
      );
      expect(engine.findEventIds.length, pairingCalls);
      expect(engine.pairedResourceIds, isNot(contains(null)));
      expect(domLine('synthetic narration').audioResourceId, isNull);
      await controller.close();
    });

    test('DOM 已定论无语音：制卡取音立即返回，不空等资源窗、不走兜底链', () async {
      // 真机：无语音行点浮窗「制卡」按钮一直转——取音先空等资源等待窗，再走 PCM /
      // Loopback 兜底，而动图采样要等音频有结论才收口。等待窗拉到 30s，若仍空等，
      // 下面 5s 的上限必然超时。
      final GalHookSessionController controller = await started(
        resourceAudioWait: const Duration(seconds: 30),
      );
      sources.single.emit(
        _voicedFrame('synthetic silent', generation: 1, lineSeq: 6),
      );
      await _until(() => service.entries.isNotEmpty);
      await pumpEventQueue();
      final TexthookerLineEntry line = domLine('synthetic silent');
      expect(line.audioStatus, TexthookerLineAudioStatus.unavailable);
      final Uint8List? bytes = await controller
          .captureAudioBytes(
            lineId: line.id,
            sentence: line.text,
            outputExtension: 'aac',
          )
          .timeout(const Duration(seconds: 5));
      expect(bytes, isNull);
      expect(
        controller.events.map((GalHookEvent e) => e.code),
        contains('audio.dom_no_voice'),
      );
      expect(
        domLine('synthetic silent').audioStatus,
        TexthookerLineAudioStatus.unavailable,
        reason: '无语音是定论，不能被兜底链改写成 missing',
      );
      await controller.close();
    });

    test('没声明语音缓冲区的游戏保持按时间戳配对（旧路径不变）', () async {
      final GalHookSessionController controller = await started();
      tick = 7000;
      sources.single.emit(
        _voicedFrame(
          'synthetic legacy',
          generation: 1,
          lineSeq: 0,
          voiceDeclared: false,
        ),
      );
      await _until(
        () =>
            service.entries.isNotEmpty &&
            domLine('synthetic legacy').audioResourceId != null,
      );
      expect(domLine('synthetic legacy').audioResourceId, 'fake-7000.ogg');
      await controller.close();
    });

    test('原件取不到（签名不符等）：不配对、记诊断', () async {
      final GalHookSessionController controller = await started();
      unreadable.add('./data/sound/vo/bad.ogg');
      sources.single.emitVoice(
        _voiceEvent('./data/sound/vo/bad.ogg', lineSeq: 5),
      );
      sources.single.emit(
        _voicedFrame('synthetic bad', generation: 1, lineSeq: 5),
      );
      // 屏障：记下 voice_unpaired 诊断即这一句的配对已判定为不配。
      await _until(
        () => controller.events.any(
          (GalHookEvent e) => e.code == 'tyrano_dom.voice_unpaired',
        ),
      );
      await pumpEventQueue();
      final TexthookerLineEntry line = domLine('synthetic bad');
      expect(line.audioResourceId, isNull);
      expect(line.audioStatus, isNot(TexthookerLineAudioStatus.matched));
      expect(dumpDir.listSync(), isEmpty);
      await controller.close();
    });

    test('页面重载（文档 id 变了）后旧句序号的语音不会绑到新页面同号的句子上', () async {
      final GalHookSessionController controller = await started();
      final _FakeTyranoDomSource dom = sources.single;
      dom.emitVoice(
        _voiceEvent('./data/sound/vo/old.ogg', lineSeq: 0, documentId: 'old'),
      );
      await _until(() => fetched.isNotEmpty);
      await _until(
        () => controller.events.any(
          (GalHookEvent e) => e.code == 'tyrano_dom.voice_stored',
        ),
      );
      dom.emit(
        _voicedFrame(
          'synthetic reloaded',
          generation: 1,
          lineSeq: 0,
          documentId: 'new',
        ),
      );
      await _until(() => service.entries.isNotEmpty);
      await pumpEventQueue();
      expect(domLine('synthetic reloaded').audioResourceId, isNull);
      await controller.close();
    });

    /// 一句「行已入库、语音事件已到、原件卡在取」的台词。
    Future<TexthookerLineEntry> lineWithVoiceInFlight(
      String text, {
      required int lineSeq,
      required String storage,
    }) async {
      final _FakeTyranoDomSource dom = sources.last;
      dom.emit(_voicedFrame(text, generation: 1, lineSeq: lineSeq));
      dom.emitVoice(_voiceEvent(storage, lineSeq: lineSeq));
      await _until(
        () =>
            fetched.contains(storage) &&
            domLine(text).audioStatus == TexthookerLineAudioStatus.pending,
      );
      return domLine(text);
    }

    test('BUG-7021：退出瞬间原件还在取 → 在途制卡取音不改按时间猜，直接以没拿到收口', () async {
      fetchGate = Completer<void>();
      final GalHookSessionController controller = await started(
        resourceAudioWait: const Duration(seconds: 2),
      );
      final TexthookerLineEntry line = await lineWithVoiceInFlight(
        'synthetic exit',
        lineSeq: 1,
        storage: './data/sound/vo/exit.ogg',
      );
      final int pairingCalls = engine.findEventIds.length;
      final Future<Uint8List?> capture = controller.captureAudioBytes(
        lineId: line.id,
        sentence: line.text,
        outputExtension: 'aac',
      );
      await pumpEventQueue();
      await controller.close();

      expect(await capture, isNull);
      expect(engine.findEventIds.length, pairingCalls);
      expect(engine.pairedResourceIds, isNot(contains(null)));
      expect(engine.utteranceTimestamps, isEmpty);
      final TexthookerLineEntry settled = domLine('synthetic exit');
      expect(settled.audioResourceId, isNull);
      expect(settled.audioStatus, TexthookerLineAudioStatus.missing);
      expect(settled.fallbackReason, kTyranoDomVoiceAbandonedReason);

      fetchGate!.complete();
      await pumpEventQueue();
      expect(domLine('synthetic exit').audioResourceId, isNull);
      expect(dumpDir.listSync(), isEmpty, reason: '停源后取到的原件不再落盘');
    });

    test('BUG-7021：断线时会话还在，在途原件照样取完并绑到它自己那句', () async {
      fetchGate = Completer<void>();
      final GalHookSessionController controller = await started();
      await lineWithVoiceInFlight(
        'synthetic cut',
        lineSeq: 1,
        storage: './data/sound/vo/cut.ogg',
      );
      final int pairingCalls = engine.findEventIds.length;
      sources.single.disconnect();
      await _until(() => controller.tyranoDomFeed == null);

      fetchGate!.complete();
      await _until(
        () =>
            domLine('synthetic cut').audioStatus ==
            TexthookerLineAudioStatus.matched,
      );
      expect(domLine('synthetic cut').audioResourceId, endsWith('vo-cut.ogg'));
      expect(engine.findEventIds.length, pairingCalls);
      await controller.close();
    });

    test('BUG-7021：断线后「这句无语音」的结论不丢，制卡取音不改走按时间的兜底链', () async {
      final GalHookSessionController controller = await started();
      sources.single.emit(
        _voicedFrame('synthetic mute', generation: 1, lineSeq: 1),
      );
      await _until(() => service.entries.isNotEmpty);
      sources.single.disconnect();
      await _until(() => controller.tyranoDomFeed == null);
      final TexthookerLineEntry line = domLine('synthetic mute');
      final Uint8List? bytes = await controller.captureAudioBytes(
        lineId: line.id,
        sentence: line.text,
        outputExtension: 'aac',
      );
      expect(bytes, isNull);
      expect(
        controller.events.map((GalHookEvent e) => e.code),
        contains('audio.dom_no_voice'),
      );
      expect(engine.utteranceTimestamps, isEmpty);
      await controller.close();
    });
  });
}
