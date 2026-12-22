import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_guard.dart';

/// 漫画阅读统计的接线守卫（源码语料层，同 `manga_routing_guard_test.dart` 纪律——
/// MangaFushiPage 过重无法在纯 widget test 拉起完整链路）。
///
/// 2026-09-06 裁定（`docs/plans/2026-09-06-read-unit-ledger.md`）：三域「读过」判据
/// 统一为 `ReadUnitLedger`——**翻走即计 + 会话覆盖并集**。漫画因此**推翻** BUG-1761
/// 的到达停留裁定：没有 1.5s 停留门、没有会话 `Set` 去重、没有存档预置。守卫钉：
///
/// 账本与时钟归 `MangaStudySession`（第 4 批拆漫画页 State，`page/manga_study_session.dart`），
/// 页面只在位置变化入口把当前可见页交给它。
///
/// 1. **唯一账本**：位置落定只经 `MangaReaderNavigator.noteVisiblePages()` → `MangaStudySession.arrive`
///    （`touch()` + 开始方式门 + `arrive`），`_ledger.arrive(` 不直接出现；四个位置变化入口（本地开书 / 在线开章 /
///    `recordProgress` / spread↔webtoon 切换）都走它。
/// 2. **离开结算只在翻走**：换章 `leave()` + `reset()`。关书三条路（`onSourcePagePop` /
///    dispose 的 `StudyClock.detach()` / 进程退出 `_flushForExit`）**不碰账本**
///    （BUG-2264：关书不是翻走，站着的那页下次翻走时才计；dispose 全程零 DB IO——
///    dispose 是同步的，在那里起的事务没人 await，与随后的 `db.close()` 互等）。
/// 3. **停留门 / Set / 预置形态不得回潮**：`_sessionCountedPages` / `_pageDwellTimer` /
///    `_kPageDwellThreshold` / `kArrivalDwellMs` / `_seedCountedPagesFromRestore` 一律
///    不许出现（`kArrivalDwellMs` 的唯一消费者是视频 cue 停留门）。
/// 4. **单一时钟**（BUG-1052 同款，v92 形态）：字数 / 页数在 `_creditPages` 里经
///    `_clock?.addChars(added.chars)` / `addPages(added.pages)` 记进当前段；页面
///    不持会话累计器、不整段过 `isContinuousReadingGap`。
void main() {
  final String raw = File(
    'lib/src/media/manga/reader/manga_fushi_page.dart',
  ).readAsStringSync().replaceAll('\r\n', '\n');
  // 负向断言先掩掉注释：源码注释里刻意保留旧字段名作历史说明，不能让它把
  // 「字段已删除」的断言判假（等长掩码，下标与原文对齐）。
  final String src = maskComments(raw);
  // 位置变化入口（翻页 / 换模式 / 设置重应用）归 MangaReaderNavigator（L4 第三轮 2/2）。
  final String nav = maskComments(
    File(
      'lib/src/media/manga/reader/page/manga_reader_navigator.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );
  // 来源回看转正常阅读归 MangaSourceReviewController（第 6 批）。
  final String review = maskComments(
    File(
      'lib/src/media/manga/reader/page/manga_source_review_controller.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );
  final String study = maskComments(
    File(
      'lib/src/media/manga/reader/page/manga_study_session.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n'),
  );

  test('唯一账本：arrive 只经 noteVisiblePages，位置变化入口都走它', () {
    expect(
      study.contains('late final ReadUnitLedger _ledger = ReadUnitLedger('),
      isTrue,
      reason: '账本必须是学习统计会话字段（会话并集只活在一次打开里）',
    );
    expect(
      study.contains('onCredit: _creditPages'),
      isTrue,
      reason: '结算回调必须接到 _creditPages',
    );
    expect(
      study.contains('onRetract: _retractPages'),
      isTrue,
      reason: '回翻撤回必须接到 _retractPages（同一换算，扣出时钟）',
    );
    expect(study, contains('_clock?.retractChars(removed.chars);'));
    expect(study, contains('_clock?.retractPages(removed.pages);'));
    for (final String source in <String>[src, nav, study]) {
      expect(
        RegExp(r'_l\w*edger\.arrive\(').allMatches(source),
        isEmpty,
        reason:
            'arrive 只许经 MangaStudySession.arrive 里的开始方式门（touch + 门 + '
            'arrive 一体），其它任何直接 arrive 都会绕过空闲门 / 「翻页后开始」判据',
      );
    }
    expect(src.contains('ReadUnitLedger'), isFalse, reason: '页面不再持账本');
    expect(nav.contains('ReadUnitLedger'), isFalse, reason: '导航不持账本');
    expect(
      'ledger: _ledger,'.allMatches(study).length,
      1,
      reason: '账本只许交给一处 arriveReadUnitThroughStartGate',
    );
    final String arrive = _functionSource(
      study,
      '  bool arrive(int start, int end) {',
      '\n  }\n',
    );
    expect(arrive, contains('_clock?.touch();'));
    expect(arrive, contains('arriveReadUnitThroughStartGate('));
    expect(arrive, contains('ledger: _ledger,'));
    final String note = _functionSource(
      nav,
      '  void noteVisiblePages() {',
      '\n  }\n',
    );
    expect(note, contains('_study.arrive(start, end)'));
    expect(
      '_study.arrive('.allMatches(nav).length,
      1,
      reason: '只在 noteVisiblePages 一处把可见页交给账本',
    );
    expect('_study.arrive('.allMatches(src).length, 0);
    // 装载（本地卷 / 已下载的在线章 / 在线直读章共用 _presentPayload，阅读器
    // 只有这一条装载路径）/ recordProgress / spread↔webtoon 切换 / 卡片来源
    // 回看转正常阅读（MangaSourceReviewController：回看态不计统计，用户点「继续阅读」
    // 那一刻才建时钟并把当前页交给账本）。
    // 第五个入口（2026-09-22）：阅读器设置面板改完阅读模式后的重新应用
    // （`MangaReaderSettingsController.reapply`）——与顶栏切换同一语义，同样是位置落定。
    // 页面：装载（loaderHostAdoptChapter）+ 回看转正常阅读（reviewHostStartReading）；导航：recordProgress /
    // spread↔webtoon 切换 / 设置重应用后的重排（reloadAfterPreferences）。
    expect(
      '_nav.noteVisiblePages();'.allMatches(src).length +
          RegExp(r'(?<![.\w])noteVisiblePages\(\);').allMatches(nav).length,
      5,
      reason: '每个位置变化入口都必须把当前单元交给账本，少一处就是那条路上的页永远不计',
    );
    for (final String entry in <String>[
      '  Future<void> reloadAfterPreferences({required bool relayout}) async {',
      '  void recordProgress() {',
      '  Future<void> toggleReadingMode() async {',
    ]) {
      expect(
        _functionSource(nav, entry, '\n  }\n'),
        contains('noteVisiblePages();'),
        reason: entry,
      );
    }
    expect(
      _functionSource(review, '  void _onSessionChanged() {', '\n  }\n'),
      contains('_host.reviewHostStartReading();'),
    );
    expect(
      _functionSource(src, '  void reviewHostStartReading() {', '\n  }\n'),
      contains('_nav.noteVisiblePages();'),
    );
  });

  test('离开结算只在换章 / 换章失败（单点 leave + reset）；关书三条路不碰账本（BUG-2264）', () {
    final String dispose = _functionSource(
      src,
      '  void dispose() {',
      '\n  }\n',
    );
    expect(
      dispose,
      contains('_study.dispose();'),
      reason:
          'dispose 是同步的：停表必须走 detach（零 IO，攒下的写交给 '
          'ExitFlushRegistry.defer）。在 dispose 里直接落库 = 一笔无人 await 的事务，'
          '与随后的 db.close() 互等',
    );
    final String studyDispose = _functionSource(
      study,
      '  void dispose() {',
      '\n  }\n',
    );
    expect(studyDispose, contains('_clock?.detach();'));
    for (final String body in <String>[dispose, studyDispose]) {
      expect(
        body.contains('_ledger') || body.contains('settleLeavingChapter'),
        isFalse,
        reason: 'BUG-2264：关书不是翻走，dispose 不许把 leave 交给 detach 结算落地页',
      );
    }
    // dispose 里一笔 DB 写都不许发起（FakeAsync 下必挂死，生产退出是同一形状竞态）。
    for (final String forbidden in <String>[
      'unawaited(_flushPosition());',
      '_clock?.dispose();',
      'unawaited(_clock?.stop());',
      'unawaited(_study.stop());',
      'unawaited(_study.flush());',
    ]) {
      expect(
        dispose.contains(forbidden) || studyDispose.contains(forbidden),
        isFalse,
        reason: 'dispose 不得发起无人 await 的 DB 写：$forbidden',
      );
    }
    expect(
      dispose,
      contains('ExitFlushRegistry.instance.defer(_flushPosition);'),
      reason: '最后一次位置落盘改为登记到退出汇合点，由退出路径统一 await',
    );
    // 进程退出登记的是 _flushForExit（只落盘）：桌面点 X 不触发 dispose。
    expect(
      src,
      contains('ExitFlushRegistry.instance.register(_flushForExit);'),
    );
    final String forExit = _functionSource(
      src,
      '  Future<void> _flushForExit() async {',
      '\n  }\n',
    );
    expect(forExit, contains('await _flushPosition();'));
    expect(
      forExit.contains('settleLeavingChapter'),
      isFalse,
      reason: '退出 / 退后台不是翻走（BUG-2264）；旧 settle 已删',
    );

    final String pop = _functionSource(
      src,
      '  Future<void> onSourcePagePop() async {',
      '\n  }\n',
    );
    expect(pop, contains('await _flushPosition();'));
    expect(
      pop.contains('settleLeavingChapter'),
      isFalse,
      reason: '关书那页此刻不结算（开关一次涨一次的根因就是这里的 leave）',
    );
    expect(
      '_ledger.leave();'.allMatches(study),
      isEmpty,
      reason:
          '单行 leave 已无：关书三条路零账本动作；生命周期 paused 也不 leave——'
          '停表期间 addPages 会被丢弃，且恢复后当前页要继续算',
    );
    // 换章：同一 State 内页号坐标系重用，先结算旧章末页再清并集。装载路径收在
    // _presentPayload 一条（本地卷 / 已下载章 / 2026-09-26 起的在线直读章共用），
    // 首次打开两步都是 no-op。
    // 唯一结算点：「换掉 / 清空屏上这一章」的三条路径（换章装载 / 本章未下载回落 /
    // 装载失败）都先经 MangaStudySession.settleLeavingChapter，再动 `_payload` / 页状态。
    final String settleBody = _functionSource(
      study,
      '  void settleLeavingChapter() {',
      '\n  }\n',
    );
    expect(settleBody, contains('_ledger\n      ..leave()\n      ..reset();'));
    expect(
      '..leave()'.allMatches(study).length + '..leave()'.allMatches(src).length,
      1,
      reason: '离开结算只许在 settleLeavingChapter 一处，关书路径零账本动作',
    );
    // 装载链在 page/manga_chapter_loader.dart，换上新章的唯一入口是页面的
    // loaderHostAdoptChapter（同一 setState 换 _payload）。
    final String load = _functionSource(
      src,
      '  Future<void> loaderHostAdoptChapter(MangaLoadedChapter chapter) async {',
      '\n  }\n',
    );
    final int loadSettle = load.indexOf('_study.settleLeavingChapter();');
    expect(loadSettle, isNonNegative, reason: '换章装载缺旧章末页结算');
    expect(
      loadSettle,
      lessThan(load.indexOf('_payload = payload;')),
      reason: '先结算旧章末页（按旧 payload 换算），再换上新章',
    );
    // 换去的在线章没下载、直读也没成（「本章未下载」态）同样是换章：旧章末页必须在
    // `_payload = null` 之前结算——置空后页数无从换算，之后 `_presentPayload` 的
    // leave 只能结算出 0，这页永久漏记。此刻时钟还在走（页内遮挡在 setState 后才停表）。
    final String shelf = _functionSource(
      src,
      '  void loaderHostPresentNotDownloaded(EpubBookRow row) {',
      '\n  }\n',
    );
    final int settle = shelf.indexOf('_study.settleLeavingChapter();');
    final int drop = shelf.indexOf('_payload = null;');
    expect(settle, isNonNegative, reason: '未下载回落态缺旧章末页结算');
    expect(drop, isNonNegative);
    expect(settle, lessThan(drop), reason: '必须先结算旧章末页、再清掉旧章正文');
    // 换章后加载失败（下一章 manga.json 缺失 / 开章抛错 / 定位页越界）：屏上那一章被
    // 错误页替换，同一根因——失败态只许经 _presentLoadFailure 一处落，它先结算再置失败。
    final String failure = _functionSource(
      src,
      '  void _presentLoadFailure({EpubBookRow? row}) {',
      '\n  }\n',
    );
    final int failSettle = failure.indexOf('_study.settleLeavingChapter();');
    expect(failSettle, isNonNegative, reason: '加载失败态缺旧章末页结算');
    expect(failSettle, lessThan(failure.indexOf('_loadFailed = true;')));
    expect(
      '_loadFailed = true'.allMatches(src).length,
      1,
      reason: '加载失败态只许经 _presentLoadFailure 落（散落各处必有漏结算）',
    );
    expect(
      '_presentLoadFailure('.allMatches(src).length,
      2,
      reason: '页面里只有定义 + 装载链宿主出口（loaderHostPresentLoadFailure）一处转发',
    );
    const String loaderPath =
        'lib/src/media/manga/reader/page/manga_chapter_loader.dart';
    final DartSource loader = DartSource.file(loaderPath);
    const String failureCall = '_host.loaderHostPresentLoadFailure(';
    const Map<String, int> exits = <String, int>{
      'loadBook': 2, // 缺书架行、按卷取回失败。
      '_loadLocalPayload': 1, // 缺本地漫画清单。
      '_presentPayload': 1, // 定位页越界。
      '_loadOnlineBookFromShelf': 1, // 在线开章失败。
    };
    for (final MapEntry<String, int> exit in exits.entries) {
      final String method = loader.bodyCode(
        exit.key,
        owner: 'MangaChapterLoader',
      );
      expect(
        failureCall.allMatches(method).length,
        exit.value,
        reason: exit.key,
      );
    }
    expect(
      failureCall
          .allMatches(maskComments(File(loaderPath).readAsStringSync()))
          .length,
      exits.values.reduce((int a, int b) => a + b),
      reason: '每个失败出口都应经宿主结算原章节',
    );
  });

  test('停留门 / 会话 Set / 存档预置形态不得回潮', () {
    for (final String gone in <String>[
      '_sessionCountedPages',
      '_pageDwellTimer',
      '_pageDwellKey',
      '_kPageDwellThreshold',
      'kArrivalDwellMs',
      '_armPageDwellCount',
      '_countVisiblePages',
      '_seedCountedPagesFromRestore',
      'mangaAccumulateReadingStats',
    ]) {
      expect(
        src.contains(gone) || study.contains(gone),
        isFalse,
        reason: '$gone：2026-09-06 裁定翻走即计 + 并集去重，停留门 / Set / 预置已废',
      );
    }
  });

  test('单一时钟：字数/页数在 _creditPages 记进 StudyClock 的段，页面不持会话累计器', () {
    expect(
      src.contains('_ensureStudyClock('),
      isTrue,
      reason: '页面必须经 _ensureStudyClock 建并启动唯一时钟',
    );
    final String credit = _functionSource(
      study,
      '  void _creditPages(List<(int, int)> fresh) {',
      '\n  }\n',
    );
    expect(
      credit.contains('mangaStatsForPages('),
      isTrue,
      reason: '字数必须来自 OCR 文本换算，不能凭页数现编',
    );
    expect(
      credit.contains('_clock?.addChars(added.chars)'),
      isTrue,
      reason: 'OCR 字数必须记进时钟当前段（与时长同一 uid 同一行）',
    );
    expect(
      credit.contains('_clock?.addPages(added.pages)'),
      isTrue,
      reason: '翻走入账的页数必须记进时钟当前段',
    );
    expect(
      study.contains('await _clock?.flushNow()'),
      isTrue,
      reason: 'flush 只能是结算时钟当前窗口并落库，没有第二本账可结',
    );
    // 会话累计器 / 整段墙钟基准的回潮形态。
    expect(
      src.contains('_sessionReadingMs'),
      isFalse,
      reason: '会话时长累计器已废：与小时桶分账正是 BUG-1052 的形状',
    );
    expect(
      src.contains('_sessionCharsRead'),
      isFalse,
      reason: '会话字数累计器已废：字数直接进段',
    );
    expect(
      src.contains('_sessionPagesRead'),
      isFalse,
      reason: '会话页数累计器已废：页数直接进段',
    );
    expect(
      src.contains('DateTime _sessionStartTime'),
      isFalse,
      reason: '整段墙钟基准已废：>120s 的正常会话会被整段判非连续丢弃时长',
    );
    expect(
      src.contains('isContinuousReadingGap('),
      isFalse,
      reason: 'gap 守卫只在时钟内逐 tick 生效，页面侧不得整段调用',
    );
  });

  test('最后一段 flush 不许把已入账的页数/字数丢掉', () {
    // v92 前这里是 `if (elapsedMs < 1000 && _sessionCharsRead <= 0 &&
    // _sessionPagesRead <= 0)`——时长阈值与内容账分门。现在没有任何早退路径：
    // MangaStudySession.flush 只结算时钟（时长 / 字数 / 页数同一段、绝对值写回），
    // dispose 前最后一段哪怕 <1s，刚 leave() 入账的页也随段落库。
    final String body = _functionSource(
      study,
      'Future<void> flush() async {',
      '\n  }\n',
    );
    expect(body.contains('await _clock?.flushNow();'), isTrue);
    expect(
      _functionSource(
        src,
        '  Future<void> _flushPosition() async {',
        '\n  }\n',
      ),
      contains('await _study.flush();'),
    );
    expect(
      body.contains('return'),
      isFalse,
      reason:
          '任何早退都会让 dispose 前最后一段的页数/字数蒸发'
          '（之后没有下一次 flush 了）',
    );
  });
}

/// 从 [start] 标记切到其后的第一个 [end] 标记。
String _functionSource(String source, String start, String end) {
  final int startIndex = source.indexOf(start);
  expect(startIndex, isNonNegative, reason: 'Missing start marker: $start');
  final int endIndex = source.indexOf(end, startIndex + start.length);
  expect(endIndex, isNonNegative, reason: 'Missing end marker: $end');
  return source.substring(startIndex, endIndex);
}
