import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/manga_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_pdf_source.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/source_guard.dart';

/// 漫画 OCR P1 的接线守卫（源码扫描 + 键不变量），与 PDF 的
/// `reader_pdf_routing_guard_test.dart` 同纪律。
///
/// 漫画作为「第三种书」复用 EpubBooks/书架/进度/删除管线，正确性依赖数处接线不能被
/// 后续重构悄悄改断——一旦断掉，漫画行会带 EPUB 源标识被打开、进 EPUB 阅读器的解压/
/// 解析路径 → 崩溃或白屏。MangaFushiPage 过重无法在纯 widget test 拉起完整链路
/// （WebView + 词典引擎），故守卫落在最强可落地的源码语料层。
void main() {
  String read(String relativePath) {
    final File file = File(relativePath);
    expect(file.existsSync(), isTrue, reason: '守卫目标文件应存在：$relativePath');
    return file.readAsStringSync();
  }

  test('MangaFushiSource.kUniqueKey 是独立键 reader_manga，与 EPUB/PDF 源互异', () {
    expect(MangaFushiSource.kUniqueKey, 'reader_manga');
    expect(MangaFushiSource.instance.uniqueKey, 'reader_manga');
    expect(
      MangaFushiSource.instance.uniqueKey,
      isNot(ReaderFushiSource.instance.uniqueKey),
    );
    expect(
      MangaFushiSource.instance.uniqueKey,
      isNot(ReaderPdfSource.instance.uniqueKey),
    );
  });

  test('书架列书按 format 路由：format==manga 的行带 MangaFushiSource 源标识', () {
    // BUG-1316：路由派生已收敛成公开的具名函数，故判据从「源码里有那串三元」升级
    // 成**直接调它**——行为断言比语料锚点强，也不会被等价改写绕过。
    expect(
      ReaderFushiSource.mediaSourceKeyFor(BookFormat.manga),
      MangaFushiSource.kUniqueKey,
      reason: '漫画行 mediaSourceIdentifier 应取 MangaFushiSource.kUniqueKey',
    );
    // PDF 分流不能被漫画分流破坏（向后兼容守卫）。
    expect(
      ReaderFushiSource.mediaSourceKeyFor(BookFormat.pdf),
      ReaderPdfSource.kUniqueKey,
    );
    expect(
      ReaderFushiSource.mediaSourceKeyFor(BookFormat.epub),
      ReaderFushiSource.instance.uniqueKey,
    );
  });

  test('_bookToMediaItem 走共享派生点，不得再内联自己的一套三元', () {
    final String src = read('lib/src/media/sources/reader_fushi_source.dart');
    expect(
      src.contains('mediaSourceIdentifier: mediaSourceKeyFor(format)'),
      isTrue,
      reason:
          '书架列书必须与「跳回原文」入口共用 mediaSourceKeyFor：'
          '两条各写各的，漫画/PDF 就会在其中一条上永远用错阅读器',
    );
  });

  test('AppModel 注册 MangaFushiSource.instance（否则打开漫画崩于 map 空断言）', () {
    final String src = read('lib/src/models/app_model.dart');
    expect(
      src.contains('MangaFushiSource.instance'),
      isTrue,
      reason:
          'populateMediaSources 必须注册 MangaFushiSource，'
          'item.getMediaSource 才能解析到它',
    );
  });

  test('media.dart 导出 manga_fushi_source（书架/路由处可见）', () {
    final String src = read('lib/media.dart');
    expect(src.contains('manga_fushi_source.dart'), isTrue);
  });

  // ── 身份：fushi://book/<bookKey>，无 manga:// 特例 ──────────────────

  test('漫画身份统一 fushi://book/<bookKey>，源与页面都不引入 manga:// 标识', () {
    final String source = read('lib/src/media/sources/manga_fushi_source.dart');
    final String page = read(
      'lib/src/media/manga/reader/manga_fushi_page.dart',
    );
    // 打开时从 fushi://book/ 标识解析 bookKey（与 PDF 完全同构），关书自动同步
    // （triggerAutoSyncAfterClose 的 fushi://book/ 前缀识别）天然工作。
    expect(
      source.contains('ReaderFushiSource.parseBookKey'),
      isTrue,
      reason: 'buildLaunchPage 必须用共享的 fushi://book/ 解析器',
    );
    expect(source.contains('manga://'), isFalse, reason: '不再有 manga:// 身份特例');
    expect(page.contains('manga://'), isFalse, reason: '页面也不得引入 manga:// 身份');
  });

  // ── 进度：章状态单表（设计 §3.9 L1） ─────────────────────────────────

  test('页码进度每本书一条写路径：单章作品经书级进度仓会话、章节式经章状态仓的章会话', () {
    // 进度唯一写入者是 MangaProgressRecorder（第 4 批拆漫画页 State）。
    final String page = read(
      'lib/src/media/manga/reader/manga_fushi_page.dart',
    );
    final String src = read(
      'lib/src/media/manga/reader/page/manga_progress_recorder.dart',
    );
    // 单章作品（本地卷、互联单卷）的书级进度归书级进度仓：会话裁决写入、跟随外部落地
    // （BUG-5655）。
    expect(
      src.contains('ReaderProgressStore(_database()).openSession('),
      isTrue,
    );
    expect(src.contains('onExternalLanding: _onVolumeLanding'), isTrue);
    expect(src.contains('session.commit('), isTrue);
    // 章节式作品各章进度归 MangaProgressStore 的章会话：同一条裁决、跟随外部落地。
    expect(src.contains('store.openChapterSession('), isTrue);
    expect(src.contains('onExternalLanding: _onChapterLanding'), isTrue);
    expect(src.contains('chapterSession.commit('), isTrue);
    expect('MangaProgressStore('.allMatches(src).length, 1);
    expect(
      page.contains('MangaProgressStore(appModel.database).save(') ||
          page.contains('.save(\n          bookUid:'),
      isFalse,
      reason: '页面不再自己写进度，只经 MangaProgressRecorder',
    );
    for (final String s in <String>[src, page]) {
      expect(
        s.contains('ReaderPositionRepository('),
        isFalse,
        reason: '漫画没有第二份书级位置，reader_positions 拒收漫画书',
      );
    }
    expect(src.contains('page: page,'), isTrue, reason: '章状态存 0-based 页码');
    // 翻页 / 双页存 0，webtoon 存页内滚动千分比；-1 只留给「重置阅读状态」。
    expect(src.contains('mangaWebtoonFractionToCharOffset'), isTrue);
    expect(
      page.contains('markEpubBookCompletedIfUnset'),
      isTrue,
      reason: '翻到末页写已读完',
    );
  });

  test('书架漫画进度按页计（与 PDF 共用 1-based 页序分支）', () {
    final String src = read('lib/src/media/sources/reader_fushi_source.dart');
    expect(
      src.contains('(pos.sectionIndex + 1)'),
      isTrue,
      reason: '页码型书进度用 1-based 页序，停在第 1 页也要计入在读',
    );
    // 钉去空白后的文本：`dart format` tall style 会把 `position:` 与条件拆成两行。
    expect(
      compactCode(src).contains('position:pos==null||'),
      isTrue,
      reason: '没有阅读记录的卷 position 必须是 0（未读），不能算停在第 1 页',
    );
    expect(src.contains('pageBased'), isTrue, reason: 'PDF/漫画共用页码型进度分支');
  });

  test('漫画阅读统计：字数走 OCR 记账、页数走独立列，两个量纲不交叉', () {
    // 时钟与账本归 MangaStudySession（第 4 批拆漫画页 State）。
    final String src = read(
      'lib/src/media/manga/reader/page/manga_study_session.dart',
    );
    // 旧守卫钉的是字面量 `charsRead: 0`，理由写「漫画无字数」+「页数塞进 charsRead
    // 会污染字数口径」。前半句在 schema v60 起**不再成立**：统计口径已按产品决策纳入
    // 漫画，漫画的字来自 mokuro / 内置 OCR 的实义字符（口径与 EPUB 同源的
    // japaneseCharCount），恒 0 反而是错的——统计页会永远显示漫画 0 字。
    //
    // 后半句仍然是真不变量，且是这条守卫真正要防的东西，所以原样保留并加强：页数有
    // 自己的 `pagesRead` 列（v60 新增），绝不能冒充字数，否则「字数」和「阅读速度」
    // 两个口径同时被污染。下面从「钉一个字面量」改成「钉两个量纲的接线不交叉」。
    expect(
      src.contains('mangaStatsForPages('),
      isTrue,
      reason: '字数必须来自 OCR 文本换算，不能凭页数现编',
    );
    // v92：字数 / 页数直接记进 StudyClock 的当前段（`study_segments.chars` /
    // `.pages` 两列），页面不再持有会话累计器。
    expect(
      src.contains('_clock?.addChars(added.chars)'),
      isTrue,
      reason: 'OCR 字符数经 addChars 落段的 chars 列',
    );
    expect(
      src.contains('_clock?.addPages(added.pages)'),
      isTrue,
      reason: '页数经 addPages 落段的 pages 独立列，不与字数混流',
    );
    // 交叉接线守卫：任何把页数喂给字数、或把字数喂给页数的写法都算口径污染。
    expect(
      src.contains('addChars(added.pages)'),
      isFalse,
      reason: '页数绝不能塞进 chars（会污染字数口径与阅读速度）',
    );
    expect(
      src.contains('addPages(added.chars)'),
      isFalse,
      reason: '字数绝不能塞进 pages',
    );
    expect(src.contains('StudyClock'), isTrue, reason: '复用时长统计');
  });

  // ── 阅读模式覆盖 ────────────────────────────────────────────────────

  test('阅读模式读写 EpubBooks.mangaReadingMode（null=自动判定）', () {
    // 打开时读列值在章装载（MangaChapterLoader），页内切换写列值在
    // MangaReaderNavigator，二者与设置重应用共用 mangaResolveReaderMode 判优先级。
    final String loader = read(
      'lib/src/media/manga/reader/page/manga_chapter_loader.dart',
    );
    final String navigator = read(
      'lib/src/media/manga/reader/page/manga_reader_navigator.dart',
    );
    final String pure = read(
      'lib/src/media/manga/reader/page/manga_reader_page_pure.dart',
    );
    expect(
      loader.contains('legacyMode: row.mangaReadingMode'),
      isTrue,
      reason: '打开时读列值',
    );
    expect(
      navigator.contains('EpubBooksCompanion(mangaReadingMode:'),
      isTrue,
      reason: '切换时写列值',
    );
    expect(
      pure.contains('preferences.autoMode ? detectReadingMode(payload)'),
      isTrue,
      reason: 'null 覆盖必须回落自动判定',
    );
  });

  // ── 查词/制卡接线 ────────────────────────────────────────────────────

  // 查词与制卡归 MangaLookupMiningController（第 5 批拆漫画页 State），页面只留
  // BaseSourcePageState 契约的一行转发；两份源码合起来判。
  // 卡图（当前页图文件路径）随翻页导航归 MangaReaderNavigator（L4 第三轮 2/2）。
  String pageWithLookup() =>
      read('lib/src/media/manga/reader/manga_fushi_page.dart') +
      read(
        'lib/src/media/manga/reader/page/manga_lookup_mining_controller.dart',
      ) +
      read('lib/src/media/manga/reader/page/manga_reader_navigator.dart');

  test('漫画页接在共享查词链路上（BaseSourcePage + buildDictionary + 弹窗入口）', () {
    final String src = pageWithLookup();
    expect(
      src.contains('class MangaFushiPage extends BaseSourcePage'),
      isTrue,
      reason: '漫画页必须是 BaseSourcePage 才能复用查词弹窗链路',
    );
    expect(src.contains('BaseSourcePageState<MangaFushiPage>'), isTrue);
    expect(
      src.contains('buildDictionary()'),
      isTrue,
      reason: '弹窗层必须在 widget 树里，否则查词结果不渲染',
    );
    expect(src.contains('searchDictionaryResult('), isTrue);
    expect(
      src.contains('setCurrentSentence('),
      isTrue,
      reason: '整句必须经 setCurrentSentence 送出，制卡/收藏才拿得到句子',
    );
  });

  test('制卡走 onMineFromPopup + AnkiMiningContext，卡图=当前页图文件路径', () {
    final String src = pageWithLookup();
    expect(src.contains('onMineFromPopup'), isTrue, reason: '制卡入口');
    expect(src.contains('AnkiMiningContext('), isTrue);
    expect(
      src.contains('coverPath'),
      isTrue,
      reason: '卡图经 coverPath 传**文件路径**（页图本就在盘上）',
    );
    // 反馈 uOanUXUIDt：漫画卡的分类标签是 `manga`，不再沿用书籍的 `book`。
    expect(
      src.contains('source: AnkiMiningSource.manga'),
      isTrue,
      reason: '漫画制卡必须声明 manga 来源，分类标签才是 manga',
    );
    expect(src.contains('AnkiMiningSource.book'), isFalse);
    expect(src.contains('mineEntry('), isTrue);
    expect(
      src.contains('_updateCurrentPageImagePath'),
      isTrue,
      reason: '卡图路径必须在加载/翻页/滚动/切模式全路径更新，否则封面恒 null',
    );
  });

  test('卡图更新在全部推进路径被调用（加载/翻页/滚动/切模式）', () {
    // 翻页导航归 MangaReaderNavigator（L4 第三轮 2/2）。
    final String src = read(
      'lib/src/media/manga/reader/page/manga_reader_navigator.dart',
    );
    // 至少 4 处调用点：documentLoaded（窗口装好）、commitSpread（翻页）、
    // onScroll（spread 变化）、toggleReadingMode。
    final int calls = '_updateCurrentPageImagePath()'.allMatches(src).length;
    expect(
      calls >= 4,
      isTrue,
      reason:
          '卡图更新调用点不足（$calls < 4）——旧分支修过的坑：'
          '漏路径会让制卡封面在该路径后恒为旧页/null',
    );
  });
}
