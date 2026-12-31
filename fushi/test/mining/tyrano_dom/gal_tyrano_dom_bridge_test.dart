import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/tyrano_dom/gal_tyrano_dom_bridge.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_frame.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_launch.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_session.dart';
import 'package:fushi/src/mining/tyrano_dom/tyrano_dom_voice.dart';
import 'package:fushi/src/sync/texthooker_service.dart';

class _FakeDomSource implements TyranoDomFrameSource {
  final StreamController<TyranoDomFrame> _frames =
      StreamController<TyranoDomFrame>();
  final StreamController<TyranoDomVoiceEvent> _voices =
      StreamController<TyranoDomVoiceEvent>();
  final Completer<TyranoDomEndReason> _done = Completer<TyranoDomEndReason>();

  TyranoDomFrame? _latest;
  bool closed = false;

  bool get hasFrameListener => _frames.hasListener;
  bool get hasVoiceListener => _voices.hasListener;

  @override
  Stream<TyranoDomFrame> get frames => _frames.stream;

  @override
  Stream<TyranoDomVoiceEvent> get voices => _voices.stream;

  @override
  TyranoDomFrame? get latest => _latest;

  @override
  Future<TyranoDomEndReason> get done => _done.future;

  void emitFrame(TyranoDomFrame frame) {
    _latest = frame;
    _frames.add(frame);
  }

  void emitVoice(TyranoDomVoiceEvent voice) {
    _voices.add(voice);
  }

  void disconnect([
    TyranoDomEndReason reason = TyranoDomEndReason.disconnected,
  ]) {
    if (!_done.isCompleted) _done.complete(reason);
  }

  @override
  Future<void> close() async {
    closed = true;
    if (!_done.isCompleted) _done.complete(TyranoDomEndReason.closed);
    await _frames.close();
    await _voices.close();
  }
}

TyranoDomFrame _frame({
  required String text,
  required int generation,
  bool complete = true,
  String documentId = 'doc-1',
  int lineSeq = 1,
  bool voiceDeclared = false,
}) => TyranoDomFrame(
  text: text,
  generation: generation,
  complete: complete,
  speaker: '',
  glyphs: const <TyranoDomGlyph>[],
  devicePixelRatio: 1.0,
  clientWidth: 1280,
  clientHeight: 720,
  vertical: false,
  documentId: documentId,
  lineSeq: lineSeq,
  voiceDeclared: voiceDeclared,
);

/// 语音取件卡在 [gates] 里的桥接（键 = 存储路径）；[stored] 记下真正落盘的文件名。
GalTyranoDomBridge _gatedVoiceBridge({
  required TexthookerService textService,
  required List<_FakeDomSource> sources,
  required Map<String, Completer<void>> gates,
  required List<String> fetched,
  required List<String> stored,
  required List<String> events,
}) => GalTyranoDomBridge(
  textService: textService,
  tickNow: () => 1000,
  currentGamePid: () => 1,
  isGameProcessAlive: (_) => false,
  isSessionGenerationCurrent: (_) => true,
  onStateChanged: () {},
  recordEvent:
      ({
        required GalTyranoDomLogLevel level,
        required String category,
        required String code,
        required String message,
        Map<String, Object?>? details,
      }) => events.add(code),
  isEngineResourceReadyForTick: (_) => true,
  storeDomVoiceResource:
      ({required String fileName, required Uint8List bytes}) async {
        stored.add(fileName);
        return (resourceId: fileName, failureReason: null);
      },
  onLineAppended: (_, {required int tick}) {},
  onPairNonDomVoice: (_, {required int tick, required bool resourceReady}) {},
  onScheduleLoopbackFreeze: (_) {},
  onLineFinalized: (_) {},
  connector: ({required int port, required Duration timeout}) async {
    final _FakeDomSource source = _FakeDomSource();
    sources.add(source);
    return source;
  },
  voiceFetcher: (TyranoDomVoiceEvent event) async {
    fetched.add(event.storagePath);
    await gates[event.storagePath]?.future;
    return (
      voice: TyranoDomVoiceBytes(
        bytes: Uint8List.fromList(<int>[0x4f, 0x67, 0x67, 0x53]),
        container: TyranoVoiceContainer.ogg,
        sourcePath: event.storagePath,
      ),
      skip: null,
    );
  },
);

TyranoDomVoiceEvent _voice(String storage, {required int lineSeq}) =>
    TyranoDomVoiceEvent(
      documentId: 'doc-1',
      lineSeq: lineSeq,
      buffer: '1',
      storagePath: storage,
    );

void main() {
  group('GalTyranoDomBridge（#5575 PR 2）', () {
    test('正常启停：逐字续写取首帧时刻、首句翻转 textOnline，stop 撤 feed 再通知并取消订阅', () async {
      final TexthookerService textService = TexthookerService.test();
      int tick = 1000;
      int sessionGen = 1;
      final List<String> events = <String>[];
      final List<bool> feedPresentOnNotify = <bool>[];
      final List<int> appendedTicks = <int>[];
      final List<String> finalizedIds = <String>[];
      final _FakeDomSource source = _FakeDomSource();
      late GalTyranoDomBridge bridge;

      bridge = GalTyranoDomBridge(
        textService: textService,
        tickNow: () => tick,
        currentGamePid: () => 4242,
        isGameProcessAlive: (_) => true,
        isSessionGenerationCurrent: (int g) => g == sessionGen,
        onStateChanged: () => feedPresentOnNotify.add(bridge.feed != null),
        recordEvent:
            ({
              required GalTyranoDomLogLevel level,
              required String category,
              required String code,
              required String message,
              Map<String, Object?>? details,
            }) => events.add(code),
        isEngineResourceReadyForTick: (_) => false,
        storeDomVoiceResource:
            ({required String fileName, required Uint8List bytes}) async =>
                (resourceId: null, failureReason: 'no_voice_store'),
        onLineAppended: (TexthookerLineEntry entry, {required int tick}) =>
            appendedTicks.add(tick),
        onPairNonDomVoice:
            (
              TexthookerLineEntry entry, {
              required int tick,
              required bool resourceReady,
            }) {},
        onScheduleLoopbackFreeze: (_) {},
        onLineFinalized: (TexthookerLineEntry entry) =>
            finalizedIds.add(entry.id),
        connector: ({required int port, required Duration timeout}) async =>
            source,
      );
      addTearDown(bridge.dispose);

      bridge.start(sessionGen, port: 9222, pid: 4242);
      await pumpEventQueue();
      expect(bridge.feed, isNotNull);
      expect(bridge.textOnline, isFalse);
      expect(bridge.debugHasActiveSubscriptions, isTrue);
      expect(source.hasFrameListener, isTrue);
      expect(source.hasVoiceListener, isTrue);
      expect(
        events,
        containsAllInOrder(<String>[
          'tyrano_dom.connecting',
          'tyrano_dom.connected',
        ]),
      );

      // 逐字显示：首帧 tick=1000，后续续写 tick=2500，完成帧应沿用首帧时刻 1000。
      source.emitFrame(_frame(text: 'おは', generation: 1, complete: false));
      await pumpEventQueue();
      expect(textService.entries, isEmpty);
      expect(bridge.textOnline, isFalse);

      tick = 2500;
      source.emitFrame(_frame(text: 'おはよう', generation: 2, complete: true));
      await pumpEventQueue();

      expect(bridge.textOnline, isTrue);
      expect(textService.entries, hasLength(1));
      expect(textService.entries.single.sourceLabel, kTyranoDomLineSourceLabel);
      expect(textService.entries.single.hookTimestampMs, 1000);
      expect(appendedTicks, <int>[1000]);
      expect(finalizedIds, <String>[textService.entries.single.id]);
      expect(feedPresentOnNotify, <bool>[true]);

      // stop() 必须先将 feed 置 null 再触发通知，并彻底取消两个订阅和关闭连接。
      await bridge.stop();
      expect(bridge.feed, isNull);
      expect(bridge.textOnline, isFalse);
      expect(bridge.debugHasActiveSubscriptions, isFalse);
      expect(source.hasFrameListener, isFalse);
      expect(source.hasVoiceListener, isFalse);
      expect(source.closed, isTrue);
      expect(feedPresentOnNotify, <bool>[true, false]);
    });

    test('planLaunch 异常降级返回 null，startForAttach 无端口记录告警不连接', () async {
      final TexthookerService textService = TexthookerService.test();
      final List<String> events = <String>[];
      int connectCalls = 0;

      final GalTyranoDomBridge bridge = GalTyranoDomBridge(
        textService: textService,
        tickNow: () => 100,
        currentGamePid: () => 100,
        isGameProcessAlive: (_) => true,
        isSessionGenerationCurrent: (_) => true,
        onStateChanged: () {},
        recordEvent:
            ({
              required GalTyranoDomLogLevel level,
              required String category,
              required String code,
              required String message,
              Map<String, Object?>? details,
            }) => events.add(code),
        isEngineResourceReadyForTick: (_) => false,
        storeDomVoiceResource:
            ({required String fileName, required Uint8List bytes}) async =>
                (resourceId: null, failureReason: 'no_voice_store'),
        onLineAppended: (_, {required int tick}) {},
        onPairNonDomVoice:
            (_, {required int tick, required bool resourceReady}) {},
        onScheduleLoopbackFreeze: (_) {},
        onLineFinalized: (_) {},
        launchPlanner:
            (String exePath, {required List<String> userArgs}) async {
              throw StateError('asar unreadable');
            },
        isTyranoGame: (String exePath) => exePath.contains('tyrano'),
        remoteDebuggingPortProbe: (_) => null,
        connector: ({required int port, required Duration timeout}) async {
          connectCalls++;
          return _FakeDomSource();
        },
      );
      addTearDown(bridge.dispose);

      final TyranoDomLaunchPlan? plan = await bridge.planLaunch(
        r'C:\games\tyrano\game.exe',
        const <String>[],
      );
      expect(plan, isNull);
      expect(events, contains('tyrano_dom.plan_failed'));

      // 非 Tyrano 游戏静默忽略。
      bridge.startForAttach(1, executablePath: r'C:\games\other.exe', pid: 10);
      expect(events, isNot(contains('tyrano_dom.attach_no_debug_port')));

      // Tyrano 游戏无调试端口：记告警且不尝试连接。
      bridge.startForAttach(
        1,
        executablePath: r'C:\games\tyrano\game.exe',
        pid: 10,
      );
      expect(events, contains('tyrano_dom.attach_no_debug_port'));
      expect(connectCalls, 0);
    });

    test('切游戏 / 停源打断在途连接：迟到完成的 source 立即关闭且不挂载订阅', () async {
      final TexthookerService textService = TexthookerService.test();
      final Completer<TyranoDomFrameSource> pendingConnect =
          Completer<TyranoDomFrameSource>();
      final _FakeDomSource staleSource = _FakeDomSource();
      int sessionGen = 1;

      final GalTyranoDomBridge bridge = GalTyranoDomBridge(
        textService: textService,
        tickNow: () => 100,
        currentGamePid: () => 50,
        isGameProcessAlive: (_) => true,
        isSessionGenerationCurrent: (int g) => g == sessionGen,
        onStateChanged: () {},
        recordEvent:
            ({
              required GalTyranoDomLogLevel level,
              required String category,
              required String code,
              required String message,
              Map<String, Object?>? details,
            }) {},
        isEngineResourceReadyForTick: (_) => false,
        storeDomVoiceResource:
            ({required String fileName, required Uint8List bytes}) async =>
                (resourceId: null, failureReason: 'no_voice_store'),
        onLineAppended: (_, {required int tick}) {},
        onPairNonDomVoice:
            (_, {required int tick, required bool resourceReady}) {},
        onScheduleLoopbackFreeze: (_) {},
        onLineFinalized: (_) {},
        connector: ({required int port, required Duration timeout}) =>
            pendingConnect.future,
      );
      addTearDown(bridge.dispose);

      bridge.start(sessionGen, port: 9222, pid: 50);
      await pumpEventQueue();

      // 切换游戏前停源（domGeneration++）。
      await bridge.stop();
      pendingConnect.complete(staleSource);
      await pumpEventQueue();

      expect(staleSource.closed, isTrue);
      expect(staleSource.hasFrameListener, isFalse);
      expect(staleSource.hasVoiceListener, isFalse);
      expect(bridge.feed, isNull);
      expect(bridge.debugHasActiveSubscriptions, isFalse);
    });

    test('异常断线重连：存活时按上限重连并放弃；进程已退出时不排重连定时器', () async {
      final TexthookerService textService = TexthookerService.test();
      final List<String> events = <String>[];
      bool processAlive = true;
      int attemptCount = 0;
      final _FakeDomSource firstSource = _FakeDomSource();

      final Completer<void> gaveUp = Completer<void>();

      final GalTyranoDomBridge bridge = GalTyranoDomBridge(
        textService: textService,
        tickNow: () => 100,
        currentGamePid: () => 99,
        isGameProcessAlive: (_) => processAlive,
        isSessionGenerationCurrent: (_) => true,
        onStateChanged: () {},
        recordEvent:
            ({
              required GalTyranoDomLogLevel level,
              required String category,
              required String code,
              required String message,
              Map<String, Object?>? details,
            }) {
              events.add(code);
              if (code == 'tyrano_dom.reconnect_gave_up' &&
                  !gaveUp.isCompleted) {
                gaveUp.complete();
              }
            },
        isEngineResourceReadyForTick: (_) => false,
        storeDomVoiceResource:
            ({required String fileName, required Uint8List bytes}) async =>
                (resourceId: null, failureReason: 'no_voice_store'),
        onLineAppended: (_, {required int tick}) {},
        onPairNonDomVoice:
            (_, {required int tick, required bool resourceReady}) {},
        onScheduleLoopbackFreeze: (_) {},
        onLineFinalized: (_) {},
        reconnectDelay: const Duration(milliseconds: 5),
        maxReconnects: 2,
        connector: ({required int port, required Duration timeout}) async {
          attemptCount++;
          if (attemptCount == 1) return firstSource;
          throw StateError('page gone');
        },
      );
      addTearDown(bridge.dispose);

      bridge.start(1, port: 9222, pid: 99);
      await pumpEventQueue();
      expect(bridge.feed, isNotNull);

      // 对端异常断开：触发 2 次重连，均失败后放弃，不留残留定时器。
      firstSource.disconnect();
      await gaveUp.future.timeout(const Duration(seconds: 2));
      await pumpEventQueue();

      expect(attemptCount, 3, reason: '首连 1 次 + 重连 2 次');
      expect(events, contains('tyrano_dom.disconnected'));
      expect(events, contains('tyrano_dom.reconnect_gave_up'));
      expect(bridge.feed, isNull);
      expect(bridge.debugHasActiveSubscriptions, isFalse);
      expect(bridge.debugHasReconnectTimer, isFalse);

      // 第二轮：进程已退出时断线，记录 game_gone 且绝不排重连定时器。
      final _FakeDomSource secondSource = _FakeDomSource();
      final List<String> exitEvents = <String>[];
      processAlive = true;
      final GalTyranoDomBridge exitBridge = GalTyranoDomBridge(
        textService: textService,
        tickNow: () => 200,
        currentGamePid: () => 88,
        isGameProcessAlive: (_) => processAlive,
        isSessionGenerationCurrent: (_) => true,
        onStateChanged: () {},
        recordEvent:
            ({
              required GalTyranoDomLogLevel level,
              required String category,
              required String code,
              required String message,
              Map<String, Object?>? details,
            }) => exitEvents.add(code),
        isEngineResourceReadyForTick: (_) => false,
        storeDomVoiceResource:
            ({required String fileName, required Uint8List bytes}) async =>
                (resourceId: null, failureReason: 'no_voice_store'),
        onLineAppended: (_, {required int tick}) {},
        onPairNonDomVoice:
            (_, {required int tick, required bool resourceReady}) {},
        onScheduleLoopbackFreeze: (_) {},
        onLineFinalized: (_) {},
        reconnectDelay: const Duration(seconds: 5),
        maxReconnects: 3,
        connector: ({required int port, required Duration timeout}) async =>
            secondSource,
      );
      addTearDown(exitBridge.dispose);

      exitBridge.start(1, port: 9223, pid: 88);
      await pumpEventQueue();
      processAlive = false;
      secondSource.disconnect();
      await pumpEventQueue();

      expect(exitEvents, contains('tyrano_dom.game_gone'));
      expect(exitBridge.debugHasReconnectTimer, isFalse);
      expect(exitBridge.debugHasActiveSubscriptions, isFalse);
    });

    test('DOM 语音按句序号绑定、无语音仲裁与取音失败降级，dispose 清理在途与定时器', () async {
      final TexthookerService textService = TexthookerService.test();
      int tick = 5000;
      final _FakeDomSource source = _FakeDomSource();
      final List<String> storedFiles = <String>[];
      final List<String> loopbackFallbackIds = <String>[];
      final List<String> events = <String>[];
      int storedCounter = 0;

      final GalTyranoDomBridge bridge = GalTyranoDomBridge(
        textService: textService,
        tickNow: () => tick,
        currentGamePid: () => 77,
        isGameProcessAlive: (_) => true,
        isSessionGenerationCurrent: (_) => true,
        onStateChanged: () {},
        recordEvent:
            ({
              required GalTyranoDomLogLevel level,
              required String category,
              required String code,
              required String message,
              Map<String, Object?>? details,
            }) => events.add(code),
        isEngineResourceReadyForTick: (_) => true,
        storeDomVoiceResource:
            ({required String fileName, required Uint8List bytes}) async {
              storedFiles.add(fileName);
              return (
                resourceId: 'res-${++storedCounter}',
                failureReason: null,
              );
            },
        voiceFetcher: (TyranoDomVoiceEvent event) async {
          if (event.storagePath.contains('bad')) {
            return (voice: null, skip: TyranoDomVoiceSkip.remote);
          }
          return (
            voice: TyranoDomVoiceBytes(
              bytes: Uint8List.fromList(<int>[0x4f, 0x67, 0x67, 0x53]),
              container: TyranoVoiceContainer.ogg,
              sourcePath: event.storagePath,
            ),
            skip: null,
          );
        },
        onLineAppended: (_, {required int tick}) {},
        onPairNonDomVoice:
            (_, {required int tick, required bool resourceReady}) {},
        onScheduleLoopbackFreeze: (TexthookerLineEntry entry) =>
            loopbackFallbackIds.add(entry.id),
        onLineFinalized: (_) {},
        reconnectDelay: const Duration(seconds: 30),
        connector: ({required int port, required Duration timeout}) async =>
            source,
      );

      bridge.start(1, port: 9222, pid: 77);
      await pumpEventQueue();

      // 句 1：语音先于正文到达，且同一路径重复播放被去重。
      source.emitVoice(
        const TyranoDomVoiceEvent(
          documentId: 'doc-1',
          lineSeq: 1,
          buffer: '1',
          storagePath: './data/sound/v001.ogg',
        ),
      );
      source.emitVoice(
        const TyranoDomVoiceEvent(
          documentId: 'doc-1',
          lineSeq: 1,
          buffer: '1',
          storagePath: './data/sound/v001.ogg',
        ),
      );
      await bridge.debugVoiceQueueIdle;
      await pumpEventQueue();

      source.emitFrame(
        _frame(text: '台詞一', generation: 1, lineSeq: 1, voiceDeclared: true),
      );
      await pumpEventQueue();

      final TexthookerLineEntry line1 = textService.entries.first;
      expect(bridge.isVoiceOwnedLine(line1.id), isTrue);
      expect(bridge.lineHasNoVoice(line1.id), isFalse);
      expect(line1.audioStatus, TexthookerLineAudioStatus.matched);
      expect(line1.audioResourceId, 'res-1');
      expect(storedFiles, hasLength(1));

      // 句 2：声明了语音缓冲区但没有语音事件 -> 权威仲裁为无语音，不触发 loopback。
      tick = 6000;
      source.emitFrame(
        _frame(text: '地の文', generation: 2, lineSeq: 2, voiceDeclared: true),
      );
      await pumpEventQueue();

      final TexthookerLineEntry line2 = textService.entries[1];
      expect(bridge.isVoiceOwnedLine(line2.id), isTrue);
      expect(bridge.lineHasNoVoice(line2.id), isTrue);
      expect(line2.audioStatus, TexthookerLineAudioStatus.unavailable);
      expect(loopbackFallbackIds, isEmpty);

      // 句 3：有语音事件但原件取不到 -> 记录 voice_unpaired 并走 loopback 降级。
      tick = 7000;
      source.emitFrame(
        _frame(text: '台詞三', generation: 3, lineSeq: 3, voiceDeclared: true),
      );
      source.emitVoice(
        const TyranoDomVoiceEvent(
          documentId: 'doc-1',
          lineSeq: 3,
          buffer: '1',
          storagePath: 'https://example.com/bad.ogg',
        ),
      );
      await bridge.debugVoiceQueueIdle;
      await pumpEventQueue();

      final TexthookerLineEntry line3 = textService.entries[2];
      expect(events, contains('tyrano_dom.voice_unpaired'));
      expect(loopbackFallbackIds, <String>[line3.id]);

      // 触发断线进入重连等待（30 秒定时器），随后直接 dispose：定时器与订阅必须全清。
      source.disconnect();
      await pumpEventQueue();
      expect(bridge.debugHasReconnectTimer, isTrue);

      bridge.dispose();
      await pumpEventQueue();
      expect(bridge.debugHasReconnectTimer, isFalse);
      expect(bridge.debugHasActiveSubscriptions, isFalse);
      expect(source.hasFrameListener, isFalse);
      expect(source.hasVoiceListener, isFalse);
      expect(bridge.feed, isNull);

      // 幂等二次 dispose 与 dispose 后再次 start 均为 no-op。
      bridge.dispose();
      bridge.start(1, port: 9222, pid: 77);
      await pumpEventQueue();
      expect(bridge.feed, isNull);
    });

    test('BUG-7021：停源作废在途原件——行收束、不落盘，也不堵下一局的语音', () async {
      final TexthookerService textService = TexthookerService.test();
      final List<_FakeDomSource> sources = <_FakeDomSource>[];
      final Completer<void> gate = Completer<void>();
      final List<String> fetched = <String>[];
      final List<String> stored = <String>[];
      final GalTyranoDomBridge bridge = _gatedVoiceBridge(
        textService: textService,
        sources: sources,
        gates: <String, Completer<void>>{'./data/sound/old.ogg': gate},
        fetched: fetched,
        stored: stored,
        events: <String>[],
      );
      addTearDown(bridge.dispose);
      bridge.start(1, port: 9222, pid: 1);
      await pumpEventQueue();
      sources.last.emitFrame(
        _frame(text: '旧い台詞', generation: 1, voiceDeclared: true),
      );
      await pumpEventQueue();
      sources.last.emitVoice(_voice('./data/sound/old.ogg', lineSeq: 1));
      sources.last.emitVoice(_voice('./data/sound/queued.ogg', lineSeq: 1));
      await pumpEventQueue();
      final String oldId = textService.entries.single.id;
      expect(bridge.lineVoiceAbandoned(oldId), isFalse);

      await bridge.stop();
      expect(bridge.isVoiceOwnedLine(oldId), isTrue);
      expect(bridge.lineHasNoVoice(oldId), isFalse, reason: '有语音，只是没取到');
      expect(bridge.lineVoiceAbandoned(oldId), isTrue);
      expect(
        textService.entryById(oldId)!.audioStatus,
        TexthookerLineAudioStatus.missing,
      );

      // 上一局的原件仍卡着，下一局的语音照样取到。
      bridge.start(1, port: 9223, pid: 1);
      await pumpEventQueue();
      sources.last.emitFrame(
        _frame(text: '新しい台詞', generation: 1, voiceDeclared: true),
      );
      sources.last.emitVoice(_voice('./data/sound/new.ogg', lineSeq: 1));
      await pumpEventQueue();
      expect(
        textService.entries.last.audioStatus,
        TexthookerLineAudioStatus.matched,
      );
      expect(stored, hasLength(1));

      gate.complete();
      await pumpEventQueue();
      expect(stored, hasLength(1), reason: '迟到的旧原件不写进下一局的目录');
      expect(fetched, isNot(contains('./data/sound/queued.ogg')));
      expect(textService.entryById(oldId)!.audioResourceId, isNull);
      expect(bridge.lineVoiceAbandoned(oldId), isTrue);
    });

    test('BUG-7021：dispose 不丢行的语音归属，迟到的在途原件不写行、不报事件', () async {
      final TexthookerService textService = TexthookerService.test();
      final List<_FakeDomSource> sources = <_FakeDomSource>[];
      final Completer<void> gate = Completer<void>();
      final List<String> stored = <String>[];
      final List<String> events = <String>[];
      final GalTyranoDomBridge bridge = _gatedVoiceBridge(
        textService: textService,
        sources: sources,
        gates: <String, Completer<void>>{'./data/sound/a.ogg': gate},
        fetched: <String>[],
        stored: stored,
        events: events,
      );
      bridge.start(1, port: 9222, pid: 1);
      await pumpEventQueue();
      sources.last.emitFrame(
        _frame(text: '台詞', generation: 1, voiceDeclared: true),
      );
      await pumpEventQueue();
      sources.last.emitVoice(_voice('./data/sound/a.ogg', lineSeq: 1));
      await pumpEventQueue();
      final String lineId = textService.entries.single.id;

      bridge.dispose();
      final int eventsAtDispose = events.length;
      expect(bridge.isVoiceOwnedLine(lineId), isTrue);
      expect(bridge.lineVoiceAbandoned(lineId), isTrue);
      gate.complete();
      await pumpEventQueue();
      expect(stored, isEmpty);
      expect(events, hasLength(eventsAtDispose));
      expect(textService.entryById(lineId)!.audioResourceId, isNull);
      expect(bridge.isVoiceOwnedLine(lineId), isTrue);
    });
  });
}
