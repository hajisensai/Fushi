import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_progress_state.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_guard.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

/// TODO-131 守卫：锁定「打开书籍白屏优化」的开书路径接线，防回归。
/// reader_fushi_page.dart 太重（WebView + DB + profile providers）不便在 host
/// widget 测试里整页 mount，纯函数等价性由 book_open_char_counts_test.dart 覆盖；
/// 这里用源码扫描守住 _initBook 的关键时序/数据流不变量。
///
/// TODO-2527：语料先过 [maskCommentsAndScriptLines]，方法体窗口改由 [methodBody]
/// 的花括号配对给出。旧写法两处都能假绿：
/// - 窗口是「本方法签名 → **下一个**方法签名」的文本切片，中间夹的方法体也算进窗口；
/// - 窗口不掩码，`_recomputeCharCountsInBackground` / `_chapterCumulativeChars`
///   这些符号本来就写在本页的说明注释里，实现删光只留注释照样绿。
void main() {
  late String src;

  setUpAll(() {
    src = maskCommentsAndScriptLines(readReaderPageSource());
  });

  test('_initBook 并行起跑 profile/settings 链与书本定位/解析链', () {
    final int profileIdx = src.indexOf('_resolveProfileAndSettings(db)');
    final int locateIdx = src.indexOf('_locateBookOnDisk(db)');
    final int firstAwaitIdx = src.indexOf('await profileSettingsFuture;');
    expect(profileIdx, greaterThan(0));
    expect(locateIdx, greaterThan(0));
    expect(firstAwaitIdx, greaterThan(0));
    // 两条链的 Future 必须都在第一个 await 之前就被创建（并行起跑），否则退化成
    // 串行，白屏优化失效。
    expect(
      profileIdx,
      lessThan(firstAwaitIdx),
      reason: 'profile/settings Future 必须在 await 之前起跑',
    );
    expect(
      locateIdx,
      lessThan(firstAwaitIdx),
      reason: 'book-locate Future 必须在 await 之前起跑（与 profile 链并行）',
    );
  });

  test('开书优先复用 DB 已存的 per-chapter 字符数（跳过整本 html_parser 计数）', () {
    expect(
      containsCodeLine(src, 'await OpenedEpubBook.open('),
      isTrue,
      reason: '冷开首屏走 OpenedEpubBook.open（只解析，不在 isolate 里整本计数）',
    );
    expect(
      containsCodeLine(src, 'opened.storedCharCounts'),
      isTrue,
      reason: '必须从书行 chaptersJson 复用 DB 计数',
    );
    // 整本重算只许出现在后台补算一处，否则等于没省下计数。
    expect(
      'recountChapters('.allMatches(src).length,
      1,
      reason: '整本重算只能由 _recomputeCharCountsInBackground 发起',
    );
    expect(
      containsCodeLine(
        methodBody(src, 'void _recomputeCharCountsInBackground()'),
        '.recountChapters(',
      ),
      isTrue,
    );
  });

  test('DB 计数缺失时后台补算并重置字数账本（坐标系整体变更）', () {
    expect(containsCodeLine(src, '_recomputeCharCountsInBackground'), isTrue);
    // 后台补算落定后必须 _readLedger.reset()：全书绝对偏移的坐标系换了口径，零计数
    // 期间记下的并集与当前单元不再有意义（旧标量水位时代这里是把水位校到当前位置，
    // 否则计数落定后首个进度回调会把整段前缀误当本次新读字数）。
    final String body = methodBody(
      src,
      'void _recomputeCharCountsInBackground()',
    );
    expect(
      containsCodeLine(body, '_readLedger.reset()'),
      isTrue,
      reason: '补算落定后必须清账本（并集 + 当前单元），杜绝统计 spike / 旧坐标残留',
    );
    expect(
      containsCodeLine(body, 'identical(_session.book, book)'),
      isTrue,
      reason: '只在仍是同一本书时采用补算结果（防换书竞态）',
    );
  });

  test('换字数表整页重建：跳转记录的全书百分比也按这张表折算', () {
    final String body = methodBody(
      src,
      'void _applyCharCounts(List<int> counts)',
    );
    expect(containsCodeLine(body, '_rebuild('), isTrue);
  });

  test('落定每章字数：重建累计前缀、刷新总字数、通知监听者一次', () {
    final ReaderProgressState progress = ReaderProgressState();
    int notified = 0;
    progress.addListener(() => notified++);
    progress.applyChapterCharCounts(<int>[10, 20, 30]);
    expect(progress.chapterCumulativeChars, <int>[0, 10, 30]);
    expect(progress.totalChars, 60);
    expect(notified, 1);
    // 占位零计数不把已知总数清掉。
    progress.applyChapterCharCounts(<int>[0, 0, 0]);
    expect(progress.totalChars, 60);
    progress.update(currentChars: 5, totalChars: 60);
    progress.update(currentChars: 5, totalChars: 60);
    expect(notified, 3, reason: '值没变不通知');
    progress.dispose();
    progress.applyChapterCharCounts(<int>[1]);
    expect(progress.totalChars, 1, reason: '销毁后晚到的重算不抛');
  });

  test('跨章收藏高亮复用书内缓存并按 section 过滤', () {
    // 书内收藏缓存归 ReaderMiningController（`src` 是页面合并语料，含 controllers/）。
    expect(
      containsCodeLine(src, 'List<FavoriteSentence>? _favoritesCache;'),
      isTrue,
      reason: 'reader 应缓存当前书收藏，跨章只做内存过滤，避免每章全量 getAll/decode/sort',
    );
    expect(
      containsCodeLine(src, 's.bookKey == widget.bookKey'),
      isTrue,
      reason: '读库时按本书过滤',
    );

    final String helperBody = methodBody(
      src,
      'Future<List<FavoriteSentence>> favoritesForSection(int section)',
    );
    expect(containsCodeLine(helperBody, 'favoritesForBook()'), isTrue);
    expect(
      containsCodeLine(helperBody, 's.sectionIndex == section'),
      isTrue,
      reason: '章节高亮必须只取当前 section，不能把整本收藏都交给高亮桥',
    );

    // 旧写法拿 `_applyLyricsFavorites` 当 `_applyChapterHighlights` 的右边界，
    // 顺带证明了它存在。换成花括号配对后不再需要它定边界，存在性单独锁住，
    // 避免这次迁移悄悄少守一个符号。
    expect(
      containsCodeLine(src, 'Future<void> _applyLyricsFavorites()'),
      isTrue,
      reason: '歌词模式收藏高亮入口必须还在',
    );
    final String applyBody = methodBody(
      src,
      'Future<void> _applyChapterHighlights()',
    );
    final String refreshBody = methodBody(
      src,
      'Future<void> _refreshSectionHighlights(int section, {String? freshId})',
    );
    expect(
      containsCodeLine(applyBody, 'final int section = _currentChapter;'),
      isTrue,
    );
    expect(
      containsCodeLine(applyBody, '.favoritesForSection(section)'),
      isTrue,
    );
    expect(
      containsCodeLine(refreshBody, '.favoritesForSection(section)'),
      isTrue,
    );
    expect(
      containsCodeLine(applyBody, 'getAll()'),
      isFalse,
      reason: '_applyChapterHighlights 跑在每章加载路径，不能每章全量解码收藏',
    );
    expect(
      containsCodeLine(refreshBody, 'getAll()'),
      isFalse,
      reason: '_refreshSectionHighlights 也应复用缓存并只按 section 筛',
    );
    for (final String body in <String>[applyBody, refreshBody]) {
      final int read = body.indexOf('.favoritesForSection(');
      final int check = body.indexOf('section != _currentChapter');
      expect(
        check,
        greaterThan(read),
        reason: '正文高亮只画给 WebView 装着的那一章，等读库期间换章也要拦住',
      );
      expect(
        check,
        lessThan(body.indexOf('_controller!')),
        reason: '章号要在下发给正文之前核对',
      );
      expect(
        containsIdentifier(body, '_lookupSectionIndex'),
        isFalse,
        reason: '歌词模式下查词 cue 的章可以不是正文装着的章',
      );
    }
  });

  test('收藏新增删除会失效缓存再刷新高亮', () {
    expect(containsCodeLine(src, 'void invalidateFavorites() {'), isTrue);

    // TODO-589 batch7: 这些方法搬进了 reader_fushi/chrome.part.dart（合并语料末尾）。
    // 旧写法用「下一个方法名」当右边界，方法一被搬走/改名窗口就整段错位；改成花括号
    // 配对后窗口与成员顺序、文件归属无关。旧右边界 `_buildTopProgressBar` 的存在性
    // 单独锁住，不因这次迁移丢覆盖。
    expect(
      containsCodeLine(src, 'Widget _buildTopProgressBar()'),
      isTrue,
      reason: '顶栏进度条构建入口必须还在',
    );
    // 面板构造已从 _showAppearanceSheet 抽成 _buildQuickSettingsSheet（三种呈现共用
    // 一份回调接线），删除收藏的闭包随之搬家；守卫跟着看新方法体。
    final DartSource chrome = DartSource.file(
      'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
    );
    final String settingsBody = chrome.bodyCode('_buildQuickSettingsSheet');
    final String toggleBody = chrome.bodyCode('_toggleFavoriteSentence');
    // 这两条锚点是**跨行**的相邻语句对（「删完紧接着失效缓存」），containsCodeLine 逐行
    // 匹配表达不了，故保留整段 contains——窗口已掩码，注释满足不了它。
    expect(
      settingsBody,
      contains(
        'await favRepo.removeById(fav.id);\n        _mining.invalidateFavorites();',
      ),
      reason: '设置面板删除收藏后，当前 reader 缓存必须失效',
    );
    // 每次操作按实际选区解析精确收藏 ID，不能采用另一句的查词缓存。
    expect(toggleBody, contains('await repo.matchedFavoriteId('));
    expect(toggleBody, contains('await repo.removeById(matchedId);'));
    expect(
      containsCodeLine(toggleBody, '_mining.invalidateFavorites();'),
      isTrue,
    );
    // 精确删除后必失效缓存。
    final int removeIdx = toggleBody.indexOf(
      'await repo.removeById(matchedId);',
    );
    final int removeInvalidateIdx = toggleBody.indexOf(
      '_mining.invalidateFavorites();',
      removeIdx,
    );
    expect(
      removeInvalidateIdx,
      greaterThan(removeIdx),
      reason: '删除本次选区对应收藏后当前 reader 缓存必须失效',
    );
    // 新增后先失效缓存再刷新高亮。后续删除重新按本次文本与章号解析 ID，
    // 不依赖可能属于其他查词选区的 _currentFavoriteId。
    final int addIdx = toggleBody.indexOf('await repo.add(fav);');
    expect(addIdx, greaterThan(0), reason: '新增收藏必须 repo.add(fav)');
    final int rebuildAfterAddIdx = toggleBody.indexOf(
      '_rebuild(() => _mining.currentSentenceFavorited = true)',
      addIdx,
    );
    expect(
      rebuildAfterAddIdx,
      greaterThan(addIdx),
      reason: '新增收藏后必须 rebuild 星标态',
    );
    final int invalidate = toggleBody.indexOf(
      '_mining.invalidateFavorites();',
      addIdx,
    );
    expect(invalidate, greaterThan(addIdx));
    final int matchIdx = toggleBody.indexOf('await repo.matchedFavoriteId(');
    expect(matchIdx, isNonNegative);
    expect(matchIdx, lessThan(removeIdx));
    for (final String requiredPart in [
      'text: sentence,',
      'sectionIndex: section,',
      'if (matchedId != null)',
    ]) {
      final int at = toggleBody.indexOf(requiredPart, matchIdx);
      expect(at, greaterThan(matchIdx));
      expect(at, lessThan(removeIdx));
    }
    expect(
      invalidate,
      lessThan(rebuildAfterAddIdx),
      reason: '新增收藏后必须失效缓存重新拉取/过滤，保证高亮和星标状态准确',
    );
  });
}
