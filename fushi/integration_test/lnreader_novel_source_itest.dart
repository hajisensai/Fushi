import 'dart:async';

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/main.dart' show FushiReaderApp;
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/novel/online/lnreader_host_access.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_book_descriptor.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_online_epub.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/novel/online/lnreader_book_download.dart';
import 'package:fushi/src/media/novel/online/lnreader_extensions_section.dart';
import 'package:fushi/src/media/novel/online/lnreader_installed_sources_section.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/media/novel/online/lnreader_novel_detail_page.dart';
import 'package:fushi/src/media/novel/online/lnreader_online_book.dart';
import 'package:fushi/src/media/novel/online/lnreader_source_browse_page.dart';
import 'package:fushi/src/media/online/host/online_source_kind.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/pages/implementations/browse_online_sources_view.dart';
import 'package:fushi/src/pages/implementations/reader_fushi_page.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_audio/fushi_audio.dart' show Bookmark;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:integration_test/integration_test.dart';
import 'package:fushi/src/media/online/host/online_sources_section.dart';

import 'helpers/library_fixture.dart';
import 'helpers/observe_capture.dart';
import 'support/test_app_launcher.dart';
import 'test_helpers.dart';

/// 小说在线源（LNReader）真 app 端到端取证：内置官方仓库 → 装真 Syosetu 插件 →
/// headless WebView 里跑插件（热门 / 详情 / 章节）→ 下载三章成 EPUB 真入库 →
/// 在线阅读：全章占位书入库，真阅读器开到第 2 章时经拦截层按需取正文。
///
/// 走**真网络**（官方仓库 + syosetu.com），只有显式跑它时才打；页面都用
/// `navigatorKey` 确定性压栈，截图证明版式与漫画 / 视频扩展 UI 一致。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<bool> until(
    WidgetTester tester,
    bool Function() condition, {
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final DateTime deadline = DateTime.now().add(timeout);
    while (!condition()) {
      if (DateTime.now().isAfter(deadline)) return false;
      await tester.pump(const Duration(milliseconds: 250));
    }
    await tester.pump(const Duration(milliseconds: 500));
    return true;
  }

  Future<T> settle<T>(WidgetTester tester, Future<T> future) async {
    bool done = false;
    late T value;
    Object? error;
    StackTrace? stack;
    unawaited(
      future.then(
        (T v) {
          value = v;
          done = true;
        },
        onError: (Object e, StackTrace s) {
          error = e;
          stack = s;
          done = true;
        },
      ),
    );
    await until(tester, () => done, timeout: const Duration(minutes: 3));
    if (error != null) Error.throwWithStackTrace(error!, stack!);
    if (!done) throw TimeoutException('future did not settle');
    return value;
  }

  Future<void> push(AppModel appModel, Widget page) async {
    unawaited(
      appModel.navigatorKey.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => page),
      ),
    );
  }

  Future<void> popAll(WidgetTester tester, AppModel appModel) async {
    appModel.navigatorKey.currentState!.popUntil(
      (Route<dynamic> route) => route.isFirst,
    );
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('LNReader：内置仓库 → 装 Syosetu → 浏览 / 详情 → 下载三章入书架', (
    WidgetTester tester,
  ) async {
    await launchFushiTestApp();
    expect(await waitForHome(tester), isTrue, reason: '主页应在 90s 内出现');
    await tester.pump(const Duration(seconds: 2));
    final AppModel appModel = await readyAppModel(tester);
    expect(OnlineSourceKind.novel.isAvailable, isTrue);

    // ① 「浏览」里小说域的扩展目录（书导入页的在线段已统一搬进「浏览」）。
    await push(
      appModel,
      const Scaffold(
        body: BrowseOnlineSourcesView(
          domain: OnlineSourceKind.novel,
          section: OnlineSourcesSection.extensions,
        ),
      ),
    );
    expect(
      await until(
        tester,
        () => find
            .byKey(
              const ValueKey<String>('book_lnreader_extensions_extensions'),
            )
            .evaluate()
            .isNotEmpty,
      ),
      isTrue,
      reason: '「浏览」小说扩展目录应出现',
    );
    await captureFlutterFrame(tester, 'lnreader-01-book-import-segments');
    await popAll(tester, appModel);

    // ② 内置官方仓库真刷新出目录。
    final LnReaderManager manager = appModel.onlineSourcesHost.lnReaderManager;
    final LnReaderReady ready = await settle(tester, manager.requireReady());
    await settle(tester, manager.refreshStores());
    debugPrint(
      '[lnreader-itest] stores=${ready.stores.map((LnReaderStore s) => '${s.indexUrl} err=${s.lastError}').toList()} '
      'available=${manager.available.length}',
    );
    final LnReaderRepoPlugin syosetu = manager.available.firstWhere(
      (LnReaderRepoPlugin p) => p.id == 'yomou.syosetu',
    );

    await push(
      appModel,
      Scaffold(
        body: CustomScrollView(
          slivers: <Widget>[
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverMainAxisGroup(
                slivers: <Widget>[
                  LnReaderExtensionsSection(
                    manager: manager,
                    showStores: true,
                    showCatalog: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    await captureFlutterFrame(tester, 'lnreader-02-stores-and-catalog');
    await popAll(tester, appModel);

    // ③ 安装真插件。
    await settle(tester, manager.install(syosetu));
    final LnReaderInstalledPlugin installed = ready.installedById(
      'yomou.syosetu',
    )!;
    await push(
      appModel,
      Scaffold(
        body: CustomScrollView(
          slivers: <Widget>[
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: LnReaderInstalledSourcesSection(
                manager: manager,
                onOpenSource: (_) {},
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await captureFlutterFrame(tester, 'lnreader-03-installed-sources');
    await popAll(tester, appModel);

    // ④ 浏览页：真 headless WebView 跑插件的 popularNovels。
    await push(
      appModel,
      LnReaderSourceBrowsePage(manager: manager, plugin: installed),
    );
    final Finder firstCard = find.byWidgetPredicate(
      (Widget w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('novel_browse_item_'),
    );
    expect(
      await until(tester, () => firstCard.evaluate().isNotEmpty),
      isTrue,
      reason: '热门列表应在 90s 内出现（插件真跑通）',
    );
    await captureFlutterFrame(tester, 'lnreader-04-browse');
    final LnReaderPluginInfo info = await settle(
      tester,
      manager.load(installed),
    );
    final List<LnReaderNovelItem> popular = await settle(
      tester,
      _popularPage(manager, installed),
    );
    debugPrint(
      '[lnreader-itest] popular=${popular.length} first=${popular.first.name} filters=${info.filters.length}',
    );
    await popAll(tester, appModel);

    // ⑤ 先不经 UI：运行时直调 parseNovel（Syosetu 用 Promise.all 并发取目录
    // 分页，桥上是多路并发 callHandler）→ 下载三章 → EPUB → 真入库。
    final LnReaderNovelItem item = popular.first;
    debugPrint('[lnreader-itest] step5 novel(${item.path}) start');
    final LnReaderNovel novel = await settle(
      tester,
      manager.runtime.novel(installed.id, item.path),
    );
    debugPrint(
      '[lnreader-itest] novel=${novel.name} chapters=${novel.chapters.length}',
    );
    final List<LnReaderChapter> first3 = novel.chapters.take(3).toList();
    final String bookKey = await settle(
      tester,
      LnReaderBookDownload(
        manager: manager,
        database: appModel.database,
        httpClientFactory: createAppHttpClient,
      ).run(
        plugin: installed,
        novel: novel,
        chapters: first3,
        policy: const DuplicatePolicy.suffix(),
        onProgress: (int done, int total) =>
            debugPrint('[lnreader-itest] download $done/$total'),
      ),
    );
    final EpubBookRow? row = await settle(
      tester,
      appModel.database.getEpubBook(bookKey),
    );
    debugPrint(
      '[lnreader-itest] imported bookKey=$bookKey chapters=${row?.chapterCount}',
    );
    expect(row, isNotNull);
    expect(row!.chapterCount, 3);

    // ⑥ 详情页 UI：每一轮 pump 后把框架吞下的异常打出来。
    debugPrint('[lnreader-itest] step6 detail page');
    await push(
      appModel,
      LnReaderNovelDetailPage(
        manager: manager,
        plugin: installed,
        item: item,
        imageHeaders: info.imageHeaders,
      ),
    );
    final bool detailReady = await until(tester, () {
      final Object? error = tester.takeException();
      if (error != null) {
        debugPrint('[lnreader-itest] detail exception: $error');
      }
      return find
              .byKey(const ValueKey<String>('novel_detail_library_add'))
              .evaluate()
              .isNotEmpty &&
          find.text(novel.chapters.first.name).evaluate().isNotEmpty;
    });
    debugPrint('[lnreader-itest] detailReady=$detailReady');
    await captureFlutterFrame(tester, 'lnreader-05-detail');
    expect(detailReady, isTrue);
    await popAll(tester, appModel);
    expect(t.novel_download_done(title: novel.name), isNotEmpty);

    // ⑦ 在线阅读：与详情页点章节同一条链（建占位书 → openMedia 带书签），
    // 断言真阅读器的 WebView 拦截层把第 2 章占位页换成了插件取回的正文、
    // 顺手预取了第 3 章、第 1 章没人要就没取，书行字数跟着补上。
    debugPrint('[lnreader-itest] step7 online read');
    final String onlineKey = await settle(
      tester,
      LnReaderOnlineLibrary(
        manager: manager,
        database: appModel.database,
        download: LnReaderBookDownload(
          manager: manager,
          database: appModel.database,
          httpClientFactory: createAppHttpClient,
        ),
      ).ensureBook(
        plugin: installed,
        novel: novel,
        pendingText: t.novel_online_chapter_pending,
      ),
    );
    final EpubBookRow onlineRow = (await settle(
      tester,
      appModel.database.getEpubBook(onlineKey),
    ))!;
    expect(onlineRow.chapterCount, novel.chapters.length);
    File chapterFile(int index) => lnReaderOnlineChapterFile(
      rootRegistry.localPathOrEmpty(onlineRow.extractDir),
      index,
    );
    bool pending(int index) => chapterFile(
      index,
    ).readAsStringSync().contains(kLnReaderPendingChapterAttribute);
    expect(pending(0) && pending(1) && pending(2), isTrue);

    final MediaItem? onlineItem = await settle(
      tester,
      ReaderFushiSource.instance.mediaItemForBookKey(onlineKey),
    );
    final WidgetRef ref =
        tester.element(find.byType(FushiReaderApp)) as ConsumerStatefulElement;
    unawaited(
      appModel.openMedia(
        ref: ref,
        mediaSource: ReaderFushiSource.instance,
        item: onlineItem,
        initialBookmarkJump: Bookmark(
          sectionIndex: 1,
          normCharOffset: 0,
          label: '',
          createdAt: DateTime.now(),
        ),
      ),
    );
    final bool chapterLoaded = await until(
      tester,
      () => !pending(1),
      timeout: const Duration(minutes: 2),
    );
    debugPrint('[lnreader-itest] online chapter2 loaded=$chapterLoaded');
    expect(chapterLoaded, isTrue, reason: '阅读器开到第 2 章应经拦截层取回正文');
    expect(
      await until(
        tester,
        () => !pending(2),
        timeout: const Duration(minutes: 1),
      ),
      isTrue,
      reason: '第 3 章应被预取',
    );
    await tester.pump(const Duration(seconds: 3));
    await captureFlutterFrame(tester, 'lnreader-06-online-reader');
    expect(pending(0), isTrue, reason: '没人要的第 1 章不该取');
    final List<Object?> counts =
        jsonDecode(
              (await settle(
                tester,
                appModel.database.getEpubBook(onlineKey),
              ))!.chaptersJson,
            )
            as List<Object?>;
    debugPrint('[lnreader-itest] online chapter chars=${counts[1]}');
    expect(
      ((counts[1]! as Map<String, Object?>)['characters']! as num) > 50,
      isTrue,
    );
    // BUG-4809：阅读器内存里那一章的字数也得换成正文的（进度 / 统计按它算），
    // 不能停在开书时读到的占位页字数。预取落盘的第 3 章还没翻到，内存里仍是
    // 占位页的字数（翻到它、当前单元结算之后才换，免得清掉阅读中的账本）。
    final List<int>? liveCounts = ReaderFushiPage.debugChapterCharCounts
        ?.call();
    debugPrint('[lnreader-itest] reader in-memory chars=$liveCounts');
    expect(liveCounts, isNotNull, reason: '阅读器应已挂上字数钩子');
    expect(
      liveCounts![1],
      (counts[1]! as Map<String, Object?>)['characters'],
      reason: '取章后内存字数应与书行里的新字数一致',
    );
    // 预取的那一章：文件落盘早于字数写库，所以等到书行里的字数换成正文的为止
    // 再比（只读一次会撞上「文件已是正文、书行还没写」的窗口）。
    num prefetchedChars = -1;
    final DateTime prefetchDeadline = DateTime.now().add(
      const Duration(seconds: 30),
    );
    while (true) {
      final List<Object?> latest =
          jsonDecode(
                (await settle(
                  tester,
                  appModel.database.getEpubBook(onlineKey),
                ))!.chaptersJson,
              )
              as List<Object?>;
      prefetchedChars =
          (latest[2]! as Map<String, Object?>)['characters']! as num;
      if (prefetchedChars > liveCounts[2] ||
          DateTime.now().isAfter(prefetchDeadline)) {
        break;
      }
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(
      ReaderFushiPage.debugChapterCharCounts!.call()[2],
      lessThan(prefetchedChars),
      reason: '预取的章要等翻到它时才换字数',
    );
    await popAll(tester, appModel);
  });
}

/// 热门第一页，经取数会话取（`LnReaderManager.runtime` 对外不带取目录）。
Future<List<LnReaderNovelItem>> _popularPage(
  LnReaderManager manager,
  LnReaderInstalledPlugin plugin,
) async {
  final LnReaderSourceSession session = LnReaderSourceSession(
    manager: manager,
    plugin: plugin,
  );
  await session.prepare();
  final OnlineBrowsePageResult<LnReaderNovelItem> page = await session.fetch(
    const OnlineBrowseQuery.listing(LnReaderSourceSession.popularListing),
    1,
  );
  return page.items;
}
