import 'dart:convert';

import 'package:material_ui/material_ui.dart';
// ignore: depend_on_referenced_packages  — 测试桩需直接实现该平台接口（flutter_inappwebview 的传递依赖）
import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/mine_failure_notice.dart';
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart' show MineToastStatus;
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi_anki/fushi_anki.dart';

import '../helpers/fake_inappwebview_platform.dart';
import 'dictionary_popup_push_dedup_test.dart'
    show PushDedupAppModel, makeResult, wrapPopup, testPopupHost;
import '../helpers/memory_prefs.dart';

/// 「高级制卡」往返：[DictionaryPopupWebViewState.mineEntryByIndex] 带上的
/// [MiningRequestOverrides] 只并进**这一次**回点触发的制卡桥调用（mineEntry /
/// minedCardAction / updateEntry），往返结束即清——普通点「+」绝不带。
///
/// 记录桩模拟 popup.js 的回点：`callAsyncJavaScript` 收到
/// `fushiPopupMineEntryByIndex` 时，按当前模式同步调用生产代码注册的那个制卡桥
/// handler（真实 popup.js 里那颗「+」的 onclick 做的正是这件事），再回 true。
void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  late _MineHarness harness;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    harness = _MineHarness();
    InAppWebViewPlatform.instance = _MinePlatform(harness);
  });

  tearDownAll(installFakeInAppWebViewPlatform);

  const MiningRequestOverrides overrides = MiningRequestOverrides(
    deckName: 'Mining::Novel',
    omitAudio: true,
    audioStartDeltaMs: -250,
  );

  Future<DictionaryPopupWebViewState> pumpPopup(
    WidgetTester tester, {
    required List<Map<String, String>> mined,
    required List<Map<String, String>> actions,
    required List<(AnkiNoteHandle, Map<String, String>)> updated,
    List<Map<String, String>>? queued,
    MinePopupResult? forcedResult,
    QueuedOverwriteReply queueReply = const QueuedOverwriteReply(
      accepted: true,
      message: 'queued',
    ),
  }) async {
    final PushDedupAppModel hostApp = PushDedupAppModel();
    await ensureMemoryDictionaries(hostApp, tester: tester);
    wireTempAppDirectory(hostApp);
    await tester.pumpWidget(
      wrapPopup(
        appModel: hostApp,
        popup: DictionaryPopupWebView(
          result: makeResult('語'),
          host: testPopupHost(
            mining: PopupMiningBridge(
              settlement: null,
              onDuplicateCheck: null,
              onOverwriteTargetNoteId: null,
              onOpenInAnki: null,
              onOpenAdvancedMining: null,
              deckChoice: true,
              onMineEntry: (Map<String, String> fields) async {
                mined.add(fields);
                if (forcedResult != null) return forcedResult;
                return const MinePopupResult(
                  ankiConnect: true,
                  note: AnkiNoteHandle(collection: 'test', noteId: 1),
                );
              },
              onMinedCardAction:
                  (
                    Map<String, String> fields, {
                    bool openChooser = false,
                  }) async {
                    actions.add(fields);
                    return const MinePopupResult(
                      ankiConnect: true,
                      note: AnkiNoteHandle(collection: 'test', noteId: 2),
                    );
                  },
              onUpdateEntry:
                  (AnkiNoteHandle note, Map<String, String> fields) async {
                    updated.add((note, fields));
                    return MinePopupResult(ankiConnect: true, note: note);
                  },
              onQueueOverwrite: queued == null
                  ? null
                  : (Map<String, String> fields) async {
                      queued.add(fields);
                      return queueReply;
                    },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return tester.state<DictionaryPopupWebViewState>(
      find.byType(DictionaryPopupWebView),
    );
  }

  testWidgets('手动关窗后宿主失败只提示一次，JS 不再重复报错', (WidgetTester tester) async {
    final List<String> messages = [];
    MineFailureNotice.debugToastSink = (String message, MineToastStatus _) =>
        messages.add(message);
    addTearDown(() => MineFailureNotice.debugToastSink = null);
    final DictionaryPopupWebViewState state = await pumpPopup(
      tester,
      mined: [],
      actions: [],
      updated: [],
      forcedResult: MinePopupResult.failed(
        const MineOutcome(MineResult.error),
        message: 'Anki offline',
      ),
    );
    await tester.runAsync(() async {
      final AdvancedMiningSubmission handoff = AdvancedMiningSubmission(
        () => true,
      );
      handoff.begin(overrides);
      final Future<bool> task = state.mineEntryByIndex(
        0,
        releaseWhenPayloadConsumed: false,
        handoff: handoff,
        overrides: overrides,
      );
      final Future<void> release = handoff.releaseAfterDismissal();
      expect(await task, isTrue);
      await release;
      await Future<void>.delayed(Duration.zero);
    });
    expect(messages, ['Anki offline']);
    expect(
      harness.lastReply,
      containsPair(MineFailureNotice.hostReportedKey, true),
    );
    expect(harness.lastReply, isNot(contains('message')));
  });

  testWidgets('并行回点各取自己的卡组和发音，普通 + 不读在途选择', (WidgetTester tester) async {
    final List<Map<String, String>> mined = [];
    final DictionaryPopupWebViewState state = await pumpPopup(
      tester,
      mined: mined,
      actions: [],
      updated: [],
    );
    await tester.runAsync(() async {
      final Future<bool> a = state.mineEntryByIndex(
        0,
        releaseWhenPayloadConsumed: false,
        overrides: overrides,
        wordAudioUrl: 'a',
      );
      final Future<bool> b = state.mineEntryByIndex(
        1,
        releaseWhenPayloadConsumed: false,
        overrides: const MiningRequestOverrides(deckName: 'B'),
        wordAudioUrl: 'b',
      );
      await harness.handlers['mineEntry']!(<dynamic>[harness.entryFields]);
      expect(await Future.wait([a, b]), [true, true]);
    });
    expect(mined, hasLength(3));
    final Map<String?, String?> decks = {
      for (final fields in mined)
        fields['audio']: MiningRequestOverrides.readFrom(fields)?.deckName,
    };
    expect(decks, {'a': 'Mining::Novel', 'b': 'B', null: null});
  });

  testWidgets('mineEntry：带覆盖项的往返把它并进 fields，之后的普通「+」不带', (
    WidgetTester tester,
  ) async {
    final List<Map<String, String>> mined = <Map<String, String>>[];
    final DictionaryPopupWebViewState state = await pumpPopup(
      tester,
      mined: mined,
      actions: <Map<String, String>>[],
      updated: <(AnkiNoteHandle, Map<String, String>)>[],
    );
    harness.mode = _ClickMode.mineEntry;

    final bool clicked =
        await tester.runAsync(
              () => state.mineEntryByIndex(
                0,
                releaseWhenPayloadConsumed: false,
                overrides: overrides,
              ),
            )
            as bool;
    expect(clicked, isTrue);
    expect(mined, hasLength(1));
    expect(mined.single, isNot(contains('__fushiConfirmId')));
    expect(mined.single['expression'], '語', reason: '原有字段原样保留');
    final MiningRequestOverrides? read = MiningRequestOverrides.readFrom(
      mined.single,
    );
    expect(read, isNotNull);
    expect(read!.deckName, 'Mining::Novel');
    expect(read.omitAudio, isTrue);
    expect(read.audioStartDeltaMs, -250);
    // 后端读同一份 fields（AnkiMiningPayload.fromJson）也认得出来。
    expect(
      AnkiMiningPayload.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(mined.single)) as Map),
      ).overrides?.deckName,
      'Mining::Novel',
    );

    // 往返结束：用户再普通点一次「+」（popup.js 直接 callHandler mineEntry），不得带。
    await tester.runAsync(
      () => harness.handlers['mineEntry']!(<dynamic>[harness.entryFields]),
    );
    expect(mined, hasLength(2));
    expect(mined.last.containsKey(MiningRequestOverrides.wireKey), isFalse);
  });

  testWidgets('不带覆盖项（或覆盖项为空）的往返不留键', (WidgetTester tester) async {
    final List<Map<String, String>> mined = <Map<String, String>>[];
    final DictionaryPopupWebViewState state = await pumpPopup(
      tester,
      mined: mined,
      actions: <Map<String, String>>[],
      updated: <(AnkiNoteHandle, Map<String, String>)>[],
    );
    harness.mode = _ClickMode.mineEntry;
    await tester.runAsync(
      () => state.mineEntryByIndex(0, releaseWhenPayloadConsumed: true),
    );
    await tester.runAsync(
      () => state.mineEntryByIndex(
        0,
        releaseWhenPayloadConsumed: true,
        overrides: const MiningRequestOverrides(),
      ),
    );
    expect(mined, hasLength(2));
    for (final Map<String, String> fields in mined) {
      expect(fields.containsKey(MiningRequestOverrides.wireKey), isFalse);
    }
  });

  testWidgets('minedCardAction：覆盖项进 fields，mineNew / overwrite 两条分支都带着', (
    WidgetTester tester,
  ) async {
    final List<Map<String, String>> actions = <Map<String, String>>[];
    final DictionaryPopupWebViewState state = await pumpPopup(
      tester,
      mined: <Map<String, String>>[],
      actions: actions,
      updated: <(AnkiNoteHandle, Map<String, String>)>[],
    );
    harness.mode = _ClickMode.minedCardAction;
    final bool clicked =
        await tester.runAsync(
              () => state.mineEntryByIndex(
                0,
                releaseWhenPayloadConsumed: false,
                overrides: overrides,
              ),
            )
            as bool;
    expect(clicked, isTrue);
    expect(actions, hasLength(1));
    final Map<String, String> fields = actions.single;
    // 宿主（base_source_page / dictionary_page_mixin 的 onMinedCardAction*）两条分支
    // 都从这一份 fields 出发：mineNew 走 withAllowDuplicate 展开，overwrite 原样转交。
    final Map<String, String> mineNew = AnkiMiningPayload.withAllowDuplicate(
      fields,
    );
    expect(MiningRequestOverrides.readFrom(mineNew)?.deckName, 'Mining::Novel');
    expect(MiningRequestOverrides.readFrom(fields)?.omitAudio, isTrue);
  });

  testWidgets('updateEntry（绿 ✓ 覆写）：覆盖项同样并进 fields', (
    WidgetTester tester,
  ) async {
    final List<(AnkiNoteHandle, Map<String, String>)> updated =
        <(AnkiNoteHandle, Map<String, String>)>[];
    final DictionaryPopupWebViewState state = await pumpPopup(
      tester,
      mined: <Map<String, String>>[],
      actions: <Map<String, String>>[],
      updated: updated,
    );
    harness.mode = _ClickMode.updateEntry;
    await tester.runAsync(
      () => state.mineEntryByIndex(
        0,
        releaseWhenPayloadConsumed: false,
        overrides: overrides,
      ),
    );
    expect(updated, hasLength(1));
    expect(updated.single.$1.noteId, 42);
    expect(updated.single.$1.collection, 'test');
    expect(
      MiningRequestOverrides.readFrom(updated.single.$2)?.audioStartDeltaMs,
      -250,
    );
  });

  // BUG-3492：卡还在后台写入时从「高级制卡」确认 → 回点落到 queueOverwrite 桥。覆盖项
  // 必须跟着这次排队的请求走（落地后执行的覆盖用的就是它），回执原样给 popup.js。
  testWidgets('queueOverwrite（后台写入中排队覆盖）：覆盖项并进 fields，回执带 accepted', (
    WidgetTester tester,
  ) async {
    final List<Map<String, String>> queued = <Map<String, String>>[];
    final DictionaryPopupWebViewState state = await pumpPopup(
      tester,
      mined: <Map<String, String>>[],
      actions: <Map<String, String>>[],
      updated: <(AnkiNoteHandle, Map<String, String>)>[],
      queued: queued,
    );
    harness.mode = _ClickMode.queueOverwrite;
    final bool clicked =
        await tester.runAsync(
              () => state.mineEntryByIndex(
                0,
                releaseWhenPayloadConsumed: true,
                overrides: overrides,
              ),
            )
            as bool;
    expect(clicked, isTrue);
    expect(queued, hasLength(1));
    expect(
      MiningRequestOverrides.readFrom(queued.single)?.deckName,
      'Mining::Novel',
    );
    expect(harness.lastReply, <String, Object?>{
      'accepted': true,
      'message': 'queued',
    });
  });

  // 赛跑窗口：宿主拒收（那次后台写入刚落地，settled:'landed'）时 payload 没被读走——
  // 不能提前关对话框、清掉本次往返的覆盖项，否则同一次点击接着走的 minedCardAction
  // 会丢掉用户在「高级制卡」里的调整。
  testWidgets('queueOverwrite 被拒收（settled）：覆盖项留给同一次点击的 minedCardAction', (
    WidgetTester tester,
  ) async {
    final List<Map<String, String>> queued = <Map<String, String>>[];
    final List<Map<String, String>> actions = <Map<String, String>>[];
    final DictionaryPopupWebViewState state = await pumpPopup(
      tester,
      mined: <Map<String, String>>[],
      actions: actions,
      updated: <(AnkiNoteHandle, Map<String, String>)>[],
      queued: queued,
      queueReply: const QueuedOverwriteReply(
        settled: QueuedOverwriteSettled.landed,
      ),
    );
    harness.mode = _ClickMode.queueOverwriteThenMinedCardAction;
    final bool clicked =
        await tester.runAsync(
              () => state.mineEntryByIndex(
                0,
                releaseWhenPayloadConsumed: true,
                overrides: overrides,
              ),
            )
            as bool;
    expect(clicked, isTrue);
    expect(queued, hasLength(1));
    expect(harness.lastReply, <String, Object?>{
      'accepted': false,
      'settled': 'landed',
    });
    expect(actions, hasLength(1));
    expect(
      MiningRequestOverrides.readFrom(actions.single)?.deckName,
      'Mining::Novel',
      reason: '拒收不算读走 payload：覆盖项必须还在',
    );
  });

  testWidgets('queueOverwrite：宿主没接线时回 accepted:false 而不是 null（BUG-1918）', (
    WidgetTester tester,
  ) async {
    await pumpPopup(
      tester,
      mined: <Map<String, String>>[],
      actions: <Map<String, String>>[],
      updated: <(AnkiNoteHandle, Map<String, String>)>[],
    );
    final Object? reply = await tester.runAsync(
      () => harness.handlers['queueOverwrite']!(<dynamic>[harness.entryFields]),
    );
    expect(reply, <String, Object?>{'accepted': false});
  });
}

enum _ClickMode {
  mineEntry,
  minedCardAction,
  updateEntry,
  queueOverwrite,

  /// popup.js 的赛跑窗口：queueOverwrite 被宿主以 settled:'landed' 拒收后，同一次
  /// 点击接着走 minedCardAction（已制卡的正常覆盖路径）。
  queueOverwriteThenMinedCardAction,
}

class _MineHarness {
  final Map<String, JavaScriptHandlerCallback> handlers =
      <String, JavaScriptHandlerCallback>{};
  _ClickMode mode = _ClickMode.mineEntry;

  /// 最近一次 queueOverwrite 桥的回执（popup.js 拿到的那份）。
  Object? lastReply;
  late PlatformInAppWebViewWidgetCreationParams params;
  dynamic controller;

  /// popup.js 那颗「+」交给制卡桥的字段（应用内桥：JS 对象，值是字符串）。
  final Map<String, Object?> entryFields = <String, Object?>{
    'expression': '語',
    'reading': 'ご',
    'glossary': 'word',
  };

  void attach(PlatformInAppWebViewWidgetCreationParams p) {
    params = p;
    final _MineController platform = _MineController(this);
    controller = p.controllerFromPlatform?.call(platform) ?? platform;
    p.onWebViewCreated?.call(controller);
    p.onLoadStart?.call(controller, null);
    p.onLoadStop?.call(controller, null);
  }

  /// 模拟 `fushiPopupMineEntryByIndex`：点那颗按钮 → 按模式调对应的制卡桥。
  Future<CallAsyncJavaScriptResult> click(String id) async {
    final Map<String, Object?> payload = {
      ...entryFields,
      '__fushiConfirmId': id,
    };
    switch (mode) {
      case _ClickMode.mineEntry:
        lastReply = await handlers['mineEntry']!(<dynamic>[payload]);
      case _ClickMode.minedCardAction:
        await handlers['minedCardAction']!(<dynamic>[payload]);
      case _ClickMode.updateEntry:
        await handlers['updateEntry']!(<dynamic>[
          <String, Object?>{
            'noteId': 42,
            'noteCollection': 'test',
            'fields': payload,
          },
        ]);
      case _ClickMode.queueOverwrite:
        lastReply = await handlers['queueOverwrite']!(<dynamic>[payload]);
      case _ClickMode.queueOverwriteThenMinedCardAction:
        lastReply = await handlers['queueOverwrite']!(<dynamic>[payload]);
        // 真实 popup.js 两次桥调用之间隔着一次 JS ↔ 原生往返（回执过桥、onclick 继续、
        // 再发下一根桥）：让出真实事件循环，[mineEntryByIndex] 若已收到「payload 已读走」
        // 就会在这期间结束往返、清掉覆盖项——这正是要钉住的赛跑。
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await handlers['minedCardAction']!(<dynamic>[payload]);
    }
    return CallAsyncJavaScriptResult(value: true, error: null);
  }
}

class _MinePlatform extends InAppWebViewPlatform {
  _MinePlatform(this.harness);
  final _MineHarness harness;

  @override
  PlatformInAppWebViewWidget createPlatformInAppWebViewWidget(
    PlatformInAppWebViewWidgetCreationParams params,
  ) => _MineWebViewWidget(params, harness);
}

class _MineWebViewWidget extends PlatformInAppWebViewWidget {
  _MineWebViewWidget(super.params, this.harness) : super.implementation();
  final _MineHarness harness;

  @override
  Widget build(BuildContext context) =>
      _MineLifecycle(params: params, harness: harness);

  @override
  T controllerFromPlatform<T>(PlatformInAppWebViewController controller) {
    throw UnimplementedError('not used by the fake');
  }

  @override
  void dispose() {}
}

class _MineLifecycle extends StatefulWidget {
  const _MineLifecycle({required this.params, required this.harness});
  final PlatformInAppWebViewWidgetCreationParams params;
  final _MineHarness harness;

  @override
  State<_MineLifecycle> createState() => _MineLifecycleState();
}

class _MineLifecycleState extends State<_MineLifecycle> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.harness.attach(widget.params);
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _MineController extends PlatformInAppWebViewController {
  _MineController(this.harness)
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 0),
      );
  final _MineHarness harness;

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async => null;

  @override
  Future<CallAsyncJavaScriptResult?> callAsyncJavaScript({
    required String functionBody,
    Map<String, dynamic> arguments = const <String, dynamic>{},
    ContentWorld? contentWorld,
  }) async {
    if (functionBody.contains('fushiPopupMineEntryByIndex')) {
      final RegExpMatch id = RegExp(
        r', "([0-9a-f]+)"\) : false',
      ).firstMatch(functionBody)!;
      return harness.click(id[1]!);
    }
    return null;
  }

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required JavaScriptHandlerCallback callback,
  }) {
    harness.handlers[handlerName] = callback;
  }

  @override
  void dispose({bool isKeepAlive = false}) {}
}
