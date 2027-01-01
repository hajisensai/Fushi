import 'package:flutter_inappwebview_platform_interface/flutter_inappwebview_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/mining_sentence_draft.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/memory_prefs.dart';
import 'dictionary_popup_push_dedup_test.dart'
    show
        PushDedupAppModel,
        RecordingInAppWebViewPlatform,
        RecordingWebViewHarness,
        makeResult,
        wrapPopup;

/// 归宿主的状态（上下文草稿的句数、词头行里的控件）只有宿主一份真值：弹窗订阅它、变了就推，
/// 重推与换订阅对象都不丢、不重复、不听旧的。
void main() {
  declareMemoryMediaSourceDb();
  late RecordingWebViewHarness harness;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    harness = RecordingWebViewHarness();
    InAppWebViewPlatform.instance = RecordingInAppWebViewPlatform(harness);
  });
  tearDownAll(installFakeInAppWebViewPlatform);

  final RegExp countsPattern = RegExp(
    r'window\.setSentenceContextMirror\((\d+), (\d+)\);',
  );

  /// 至今推给页面的句数，按次序。
  List<SentenceContextCounts> pushedCounts() => <SentenceContextCounts>[
    for (final String script in harness.scripts)
      for (final Match m in countsPattern.allMatches(script))
        (prev: int.parse(m.group(1)!), next: int.parse(m.group(2)!)),
  ];

  Future<Future<void> Function(DictionaryPopupLayer Function() build)> mounter(
    WidgetTester tester,
  ) async {
    final PushDedupAppModel model = PushDedupAppModel();
    await ensureMemoryDictionaries(model, tester: tester);
    wireTempAppDirectory(model);
    return (DictionaryPopupLayer Function() build) async {
      await tester.pumpWidget(wrapPopup(appModel: model, popup: build()));
      await tester.pump();
      await tester.pump();
    };
  }

  DictionaryPopupLayer layer({
    required GlobalKey<DictionaryPopupWebViewState> webViewKey,
    required DictionarySearchResult result,
    MiningSentenceDraft? draft,
    Listenable? actionsListenable,
    List<DictionaryPopupHostAction> Function()? hostActions,
    Future<bool> Function(Map<String, String>)? onFavoriteEntry,
  }) => DictionaryPopupLayer(
    result: result,
    webViewKey: webViewKey,
    onClose: () {},
    hostActions: hostActions,
    hostActionsListenable: actionsListenable,
    onFavoriteEntry: onFavoriteEntry,
    onSetSentenceContext: draft == null ? null : (_, _) async => 0,
    onClearSentenceDraft: draft == null ? null : () async => 0,
    sentenceContextCounts: draft?.contextCounts,
    sentenceContextLocked: draft?.locked,
    onDismiss: () {},
    onTextSelected: (_, _, _, _) {},
    onLinkClick: (_, _) {},
    onMineEntry: (_) async => const MinePopupResult.told(),
    onDuplicateCheck: (_, _, _) async => false,
  );

  testWidgets('上下文句数：草稿变就推，换结果 / 能力变化的全量重推带的是草稿现值', (
    WidgetTester tester,
  ) async {
    final MiningSentenceDraft draft = MiningSentenceDraft();
    final GlobalKey<DictionaryPopupWebViewState> key =
        GlobalKey<DictionaryPopupWebViewState>();
    final mount = await mounter(tester);
    final DictionarySearchResult first = makeResult('語');
    await mount(() => layer(webViewKey: key, result: first, draft: draft));
    expect(pushedCounts().last, kNoSentenceContext);

    draft.setContext(
      prev: const <MiningDraftSentence>[
        MiningDraftSentence(sentence: '前二'),
        MiningDraftSentence(sentence: '前'),
      ],
      next: const <MiningDraftSentence>[MiningDraftSentence(sentence: '後')],
    );
    expect(pushedCounts().last, (prev: 2, next: 1));

    // 同一次查词里原地跳转到另一个词：草稿没动，新画面也要显示它。
    int renders = harness.renderPopupCount;
    final DictionarySearchResult second = makeResult('別');
    await mount(() => layer(webViewKey: key, result: second, draft: draft));
    expect(harness.renderPopupCount, renders + 1);
    expect(pushedCounts().last, (prev: 2, next: 1));

    // 能力变化触发的全量重推。
    renders = harness.renderPopupCount;
    await mount(
      () => layer(
        webViewKey: key,
        result: second,
        draft: draft,
        onFavoriteEntry: (_) async => true,
      ),
    );
    expect(harness.renderPopupCount, renders + 1);
    expect(pushedCounts().last, (prev: 2, next: 1));

    draft.clear();
    expect(pushedCounts().last, kNoSentenceContext);
  });

  testWidgets('上下文锁：锁上 / 解开都推给页面，重推带现值', (WidgetTester tester) async {
    final RegExp lockPattern = RegExp(
      r'window\.setSentenceContextLocked\((true|false)\);',
    );
    String lastPushed() => <String>[
      for (final String script in harness.scripts)
        for (final Match m in lockPattern.allMatches(script)) m.group(1)!,
    ].last;
    final MiningSentenceDraft draft = MiningSentenceDraft();
    final GlobalKey<DictionaryPopupWebViewState> key =
        GlobalKey<DictionaryPopupWebViewState>();
    final mount = await mounter(tester);
    await mount(
      () => layer(webViewKey: key, result: makeResult('語'), draft: draft),
    );
    expect(lastPushed(), 'false');
    draft.lock(const MiningDraftSentence(sentence: '乙。'));
    expect(lastPushed(), 'true');
    await mount(
      () => layer(webViewKey: key, result: makeResult('別'), draft: draft),
    );
    expect(lastPushed(), 'true');
    draft.unlock();
    expect(lastPushed(), 'false');
  });

  testWidgets('嵌套层后挂上来，第一次渲染就带着草稿现值', (WidgetTester tester) async {
    final MiningSentenceDraft draft = MiningSentenceDraft()
      ..setContext(
        prev: const <MiningDraftSentence>[MiningDraftSentence(sentence: '前')],
      );
    final mount = await mounter(tester);
    final GlobalKey<DictionaryPopupWebViewState> key =
        GlobalKey<DictionaryPopupWebViewState>();
    final DictionarySearchResult result = makeResult('語');
    await mount(() => layer(webViewKey: key, result: result, draft: draft));
    expect(pushedCounts().last, (prev: 1, next: 0));
  });

  testWidgets('换了宿主动作的 listenable：旧的不再触发推送，新的触发', (WidgetTester tester) async {
    final ValueNotifier<int> oldState = ValueNotifier<int>(0);
    final ValueNotifier<int> newState = ValueNotifier<int>(0);
    addTearDown(oldState.dispose);
    addTearDown(newState.dispose);
    final GlobalKey<DictionaryPopupWebViewState> key =
        GlobalKey<DictionaryPopupWebViewState>();
    final DictionarySearchResult result = makeResult('語');
    int reads = 0;
    List<DictionaryPopupHostAction> actions() {
      reads++;
      return const <DictionaryPopupHostAction>[];
    }

    final mount = await mounter(tester);
    Future<void> use(Listenable listenable) => mount(
      () => layer(
        webViewKey: key,
        result: result,
        actionsListenable: listenable,
        hostActions: actions,
      ),
    );
    await use(oldState);
    reads = 0;
    oldState.value++;
    expect(reads, greaterThan(0), reason: '前置：挂着的那个会触发重推');

    await use(newState);
    reads = 0;
    oldState.value++;
    expect(reads, 0, reason: '换掉的那个不能还连着');
    newState.value++;
    expect(reads, greaterThan(0));

    await tester.pumpWidget(const SizedBox.shrink());
    reads = 0;
    newState.value++;
    expect(reads, 0, reason: '弹窗拆掉后全部摘掉');
  });
}
