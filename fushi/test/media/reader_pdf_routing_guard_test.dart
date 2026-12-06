import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/media/sources/reader_pdf_source.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/source_guard.dart';

/// PDF 阅读器 Phase 1 的接线守卫（源码扫描 + 键不变量）。
///
/// PDF 作为「第二种书」复用 EpubBooks/书架/进度/删除管线，正确性依赖四处接线不能被
/// 后续重构悄悄改断——一旦断掉，PDF 行会带 EPUB 源标识被打开、进 EPUB 阅读器的解压/
/// 解析路径 → 崩溃或白屏。ReaderPdfPage 过重无法在纯 widget test 拉起（读 appProvider +
/// pdfrx native），故守卫落在最强可落地的源码语料层，与 BUG 守卫同纪律。
void main() {
  String read(String relativePath) {
    final File file = File(relativePath);
    expect(file.existsSync(), isTrue, reason: '守卫目标文件应存在：$relativePath');
    return file.readAsStringSync();
  }

  test(
    'ReaderPdfSource.kUniqueKey 是独立键 reader_pdf，绝不复用 EPUB 的 reader_fushi',
    () {
      expect(ReaderPdfSource.kUniqueKey, 'reader_pdf');
      expect(ReaderPdfSource.instance.uniqueKey, 'reader_pdf');
      // reader_fushi 是 EPUB 源的冻结持久化键；两源键必须互异，否则 mediaSources map 覆盖、
      // 路由塌缩到单一源。
      expect(
        ReaderPdfSource.instance.uniqueKey,
        isNot(ReaderFushiSource.instance.uniqueKey),
      );
    },
  );

  test('书架列书按 format 路由：format==pdf 的行带 ReaderPdfSource 源标识', () {
    // _bookToMediaItem 必须按 format 分流 mediaSourceIdentifier；缺这条 → PDF 行用
    // 'reader_fushi' 打开 → EPUB 阅读器解析 PDF → 崩。
    // BUG-1316：派生已收敛成公开具名函数，判据从源码语料升级成直接调它。
    expect(
      ReaderFushiSource.mediaSourceKeyFor(BookFormat.pdf),
      ReaderPdfSource.kUniqueKey,
      reason: 'PDF 行 mediaSourceIdentifier 应取 ReaderPdfSource.kUniqueKey',
    );
    expect(
      ReaderFushiSource.mediaSourceKeyFor(BookFormat.epub),
      isNot(ReaderPdfSource.kUniqueKey),
      reason: 'EPUB 不得塌缩到 PDF 源',
    );
  });

  test('AppModel 注册 ReaderPdfSource.instance（否则打开 PDF 崩于 map 空断言）', () {
    final String src = read('lib/src/models/app_model.dart');
    expect(
      src.contains('ReaderPdfSource.instance'),
      isTrue,
      reason:
          'populateMediaSources 必须注册 ReaderPdfSource，'
          'item.getMediaSource 才能解析到它',
    );
  });

  test('导入对话框把 .pdf 路由到 PdfImporter（不经 TextToEpub 文本转换）', () {
    // 载体分家（漫画导入从书籍导入拆出）后，「.pdf 是什么载体」的判定从
    // _importEpubOnly 的扩展名早退挪到了 classifyImportCarrier 这个纯函数；
    // 对话框只按分类结果分派。守卫跟着锚点走，两段各守一半，强度不放宽。
    final String carrier = read(
      '../packages/fushi_engine/lib/media/import/import_carrier.dart',
    );
    expect(
      carrier.contains("ext == '.pdf'"),
      isTrue,
      reason: 'classifyImportCarrier 必须早退分流 .pdf',
    );
    expect(
      carrier.contains('ImportCarrier.pdf'),
      isTrue,
      reason: '.pdf 必须归到独立的 pdf 载体，而不是落进文本兜底分支',
    );

    final String src = read('lib/src/media/audiobook/book_import_dialog.dart');
    expect(
      src.contains('ImportCarrier.pdf'),
      isTrue,
      reason: '_importEpubOnly 必须按 pdf 载体分派，缺这条 → PDF 落文本兜底',
    );
    expect(
      src.contains('PdfImporter.importFromPath'),
      isTrue,
      reason: '.pdf 走 PdfImporter，而非把 PDF 二进制喂 TextToEpub 转成乱码 EPUB',
    );
    // .pdf 必须在文件选择白名单里，否则用户根本选不到。
    expect(src.contains("'pdf'"), isTrue, reason: '_bookExtensions 白名单应含 pdf');
  });

  // ── Phase 2：点选查词 ────────────────────────────────────────────────

  test('PDF 页接在共享查词链路上（BaseSourcePage + buildDictionary + 弹窗入口）', () {
    final String src = read(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    );
    // 必须是 BaseSourcePage 子类，否则拿不到 searchDictionaryResult / 弹窗栈 / 制卡。
    expect(
      src.contains('class ReaderPdfPage extends BaseSourcePage'),
      isTrue,
      reason: 'PDF 页必须是 BaseSourcePage 才能复用查词弹窗链路',
    );
    expect(src.contains('BaseSourcePageState<ReaderPdfPage>'), isTrue);
    // buildDictionary() 不在树里 → 查到结果也不显示（静默失败，最难查）。
    expect(
      src.contains('buildDictionary()'),
      isTrue,
      reason: '弹窗层必须在 widget 树里，否则查词结果不渲染',
    );
    expect(src.contains('searchDictionaryResult('), isTrue);
    // 句子走 setCurrentSentence 通道喂制卡/收藏（不是 searchDictionaryResult 的参数）。
    expect(
      src.contains('setCurrentSentence('),
      isTrue,
      reason: '整句必须经 setCurrentSentence 送出，制卡才拿得到句子',
    );
  });

  test('点选查词用 pdfrx 文档坐标命中字符，且不自行分词', () {
    final String src = read(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    );
    expect(src.contains('onGeneralTap'), isTrue, reason: '单击查词入口');
    expect(
      src.contains('documentPosition'),
      isTrue,
      reason: '命中测试必须基于 pdfrx 文档坐标',
    );
    expect(
      src.contains('toPdfPoint('),
      isTrue,
      reason: '文档坐标要换算成页内 PDF 坐标（原点左下）才能与 charRects 比对',
    );
    // charRects 来自结构化文本：阅读页统一走 pdfLoadPageText（BUG-5226：逐步加载下先等页
    // 真正加载），由它调 loadStructuredText。
    expect(
      src.contains('pdfLoadPageText('),
      isTrue,
      reason: '文本层统一经 pdfLoadPageText 读取',
    );
    expect(
      read('lib/src/pdf/pdf_page_ready.dart').contains('loadStructuredText()'),
      isTrue,
      reason: 'charRects 来自结构化文本',
    );
    // 不分词：整串交引擎最长匹配（与视频字幕同构）。出现分词器即是走偏了。
    expect(
      src.contains('_kLookupWindow'),
      isTrue,
      reason: '取固定窗口子串交引擎最长匹配，而非自行切词',
    );
  });

  // ── Phase 3：页码进度 ────────────────────────────────────────────────

  test('页码进度落 ReaderPositions.sectionIndex，且显式传 charOffset', () {
    final String src = read(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    );
    expect(src.contains('ReaderProgressStore('), isTrue);
    // 落库经进度仓会话的 commit（BUG-5655 起位置只经 ReaderProgressStore 一处写）。
    final String persist = methodBody(
      src,
      'Future<void> _persistPosition(int pageIndex) async',
    );
    expect(
      persist,
      contains('sectionIndex: pageIndex'),
      reason: 'PDF 用 sectionIndex 存 0-based 页码',
    );
    // 锚不显式给会掉进 EPUB 专用的「跨 section 精确锚失效」启发式。页面里只有一个锚
    // 常量，落库与外部落地裁决共用它；它必须是精确锚 0，而不是 unmeasured。
    expect(
      src,
      contains(
        'static const ReaderCharAnchor _pageAnchor = ReaderCharAnchor.exact(0);',
      ),
      reason: 'PDF 必须显式传精确锚，不能传 unmeasured',
    );
    expect(
      persist,
      contains('charAnchor: _pageAnchor'),
      reason: '落库必须显式带上 PDF 的精确锚',
    );
    expect(
      methodBody(src, 'void _onExternalLanding(ReaderPosition landed)'),
      contains('charAnchor: _pageAnchor'),
      reason: '外部落地的裁决与落库用同一个锚',
    );
    expect(
      src.contains('ReaderCharAnchor.unmeasured'),
      isFalse,
      reason: 'PDF 没有「未测量」的章内偏移',
    );
    expect(src.contains('onPageChanged'), isTrue, reason: '翻页触发保存');
    expect(src.contains('goToPage('), isTrue, reason: '打开时恢复到已保存页');
    expect(
      src.contains('markEpubBookCompletedIfUnset'),
      isTrue,
      reason: '翻到末页写已读完',
    );
  });

  test('书架 PDF 进度按页计，且用 1-based 页序（第 1 页也算在读）', () {
    final String src = read('lib/src/media/sources/reader_fushi_source.dart');
    // 0-based 会让停在第 1 页的书 position==0 → 不进「继续阅读」。
    expect(
      src.contains('(pos.sectionIndex + 1)'),
      isTrue,
      reason: 'PDF 进度用 1-based 页序，停在第 1 页也要计入在读',
    );
    // 钉去空白后的文本：`dart format` tall style 会把 `position:` 与条件拆成两行
    // （`position:\n pos == null || isPageBasedResetPosition(...) ? 0 : ...`）。
    expect(
      compactCode(src).contains('position:pos==null||'),
      isTrue,
      reason: '没打开过的 PDF position 必须是 0（未读），不能算停在第 1 页',
    );
    expect(
      src.contains('book.chapterCount'),
      isTrue,
      reason: 'PDF 总页数存在 chapterCount',
    );
  });

  test('PDF 阅读统计不把页数当字数（时钟只记时长，永不 addChars）', () {
    final String src = read(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    );
    // v92：字数只有一个入口 StudyClock.addChars。PDF 无字数，页面里不得出现该
    // 调用——把页数塞进 chars 会污染统计页的「字数」口径（旧形态是 `charsRead: 0`）。
    expect(
      src.contains('addChars('),
      isFalse,
      reason: 'PDF 无字数；把页数塞进 chars 会污染统计页的「字数」口径',
    );
    expect(src.contains('StudyClock'), isTrue, reason: '复用时长统计');
  });

  // ── Phase 4：制卡 ────────────────────────────────────────────────────

  test('制卡走 onMineFromPopup + AnkiMiningContext，卡图是当前页栅格化 PNG', () {
    final String src = read(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    );
    expect(src.contains('onMineFromPopup'), isTrue, reason: '制卡入口');
    expect(src.contains('AnkiMiningContext('), isTrue);
    expect(
      src.contains('coverPath'),
      isTrue,
      reason: '卡图经 coverPath 传**文件路径**（不是字节）',
    );
    expect(src.contains('AnkiMiningSource.book'), isTrue);
    expect(src.contains('mineEntry('), isTrue);
  });

  // ── Phase 5：目录 ────────────────────────────────────────────────────

  test('目录导航用 PDF 自带 outline + goToDest', () {
    final String src = read(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    );
    expect(src.contains('loadOutline()'), isTrue);
    expect(src.contains('goToDest('), isTrue, reason: '点目录项跳转到该 dest');
  });

  test('书签复用 EPUB 的 Bookmarks 表，sectionIndex 存页码', () {
    final String src = read(
      'lib/src/pages/implementations/reader_pdf_page.dart',
    );
    expect(
      src.contains('BookmarkRepository('),
      isTrue,
      reason: '复用同一张 Bookmarks 表（外键指 EpubBooks，删书自动级联清书签）',
    );
    expect(
      src.contains('sectionIndex: _currentPageIndex'),
      isTrue,
      reason: '书签的 sectionIndex 存 0-based 页码，与 ReaderPositions 同口径',
    );
    expect(src.contains('removeBookmarkById('), isTrue, reason: '可删书签');
  });
}
