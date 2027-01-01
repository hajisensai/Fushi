import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/source_review_draft_store.dart';
import 'package:fushi/src/anki/source_review_session.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/mining/after_mining_popup_action.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_inappwebview_platform.dart';
import '../helpers/memory_prefs.dart';
import 'base_source_page_hot_popup_test.dart'
    show HotPopupHostPageState, HotPopupTestAppModel, buildHotPopupTestApp;
import 'dictionary_page_mixin_warm_slot_test.dart'
    show MixinHostPageState, MixinTestAppModel, wrap;

/// 回看卡片时改卡的结果要回到这个弹窗，偏好是「制卡后关闭」也不在提交时就收。两个基类自己判，
/// 阅读器、漫画、PDF……各页面不用（也不能）各写一遍——漫画就漏写过。
void main() {
  declareMemoryMediaSourceDb();
  setUpAll(installFakeInAppWebViewPlatform);

  late Directory scratch;
  late SourceReviewSession session;
  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    scratch = Directory.systemTemp.createTempSync('fushi_mining_review_');
    session = SourceReviewSession(
      link: CardSourceLink(
        kind: CardSourceKind.manga,
        uid: 'book',
        sourceId: CardSourceLink.newSourceId(),
        pageIndex: 0,
      ),
      repository: _Repository(),
      draftStore: SourceReviewDraftStore(scratch),
    );
  });
  tearDown(() {
    session.dispose();
    scratch.deleteSync(recursive: true);
  });

  Future<void> closeAfterMining(WidgetTester tester) => tester.runAsync(
    () => ReaderFushiSource.instance.setAfterMiningPopupAction(
      ModuleId.lookup,
      AfterMiningPopupAction.close,
    ),
  );

  bool settlesOnSubmit(WidgetTester tester) => tester
      .widget<DictionaryPopupWebView>(find.byType(DictionaryPopupWebView).first)
      .host
      .mining!
      .settlement!
      .settleOnSubmit!();

  for (final bool review in <bool>[false, true]) {
    testWidgets('BaseSourcePage（阅读器 / 漫画 / PDF / 音乐）review=$review', (
      WidgetTester tester,
    ) async {
      await closeAfterMining(tester);
      final HotPopupTestAppModel app = HotPopupTestAppModel();
      await ensureMemoryPrefs(app, tester: tester);
      final GlobalKey<HotPopupHostPageState> key =
          GlobalKey<HotPopupHostPageState>();
      final Widget page = buildHotPopupTestApp(appModel: app, hostKey: key);
      await tester.pumpWidget(
        review ? SourceReviewScope(session: session, child: page) : page,
      );
      await key.currentState!.search('一');
      await tester.pump();
      expect(settlesOnSubmit(tester), !review);
    });

    testWidgets('DictionaryPageMixin（视频 / 文本钩子……）review=$review', (
      WidgetTester tester,
    ) async {
      await closeAfterMining(tester);
      final MixinTestAppModel app = MixinTestAppModel();
      await ensureMemoryPrefs(app, tester: tester);
      final GlobalKey<MixinHostPageState> key = GlobalKey<MixinHostPageState>();
      final Widget page = wrap(app, key);
      await tester.pumpWidget(
        review ? SourceReviewScope(session: session, child: page) : page,
      );
      key.currentState!.seedWarmSlot();
      await key.currentState!.lookup('一');
      await tester.pump();
      expect(settlesOnSubmit(tester), !review);
    });
  }
}

class _Repository extends Fake implements BaseAnkiRepository {}
