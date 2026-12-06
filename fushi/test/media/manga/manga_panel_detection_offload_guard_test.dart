import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/media/manga/panel_detection.dart';

/// 分镜检测的两条资源不变式（PR #1591 审查）。
///
/// 1. **整页解码不得落在 UI isolate**：`img.decodeImage` + 640×640 letterbox 是
///    纯 Dart 的同步大循环，一张 2000×3000 的漫画页在移动端要数百毫秒，写在
///    `_detectPanels` 里就是每次翻页卡住整个界面。生产路径必须把这一步整个丢进
///    后台 isolate（`compute(preprocessPanelPageBytes, bytes)`），并且走
///    `detectPrepared`——它先查缓存再调预处理，翻回读过的页一次解码都不做。
/// 2. **ONNX session 必须随页面释放**：detector 是每本书建一个（模型 9 MB 级），
///    `dispose()` 不关就是每开一本书泄漏一份 native session。`close()` 因此挂在
///    `PanelDetector` 接口上，宿主只认接口也能关。
void main() {
  // 分镜导航整块归 [MangaPanelNavigator]（第 4 批拆漫画页 State）：检测链、预热、
  // 开关订阅与 detector 槽都在它里面；阅读页只转交输入与装配。
  final File navigatorFile = File(
    'lib/src/media/manga/reader/page/manga_panel_navigator.dart',
  );
  final File readerPage = File(
    'lib/src/media/manga/reader/manga_fushi_page.dart',
  );

  String bodyOf(String source, String signature) {
    final int at = source.indexOf(signature);
    expect(at, isNonNegative, reason: signature);
    return source.substring(at, source.indexOf('\n  }\n', at));
  }

  test('分镜检测的解码与预处理不在 UI isolate 上做', () {
    final String source = navigatorFile.readAsStringSync();
    expect(
      source.contains('decodeImage(') ||
          readerPage.readAsStringSync().contains('decodeImage('),
      isFalse,
      reason: '整页解码必须留在后台 isolate 的 preprocessPanelPageBytes 里',
    );
    final String flat = source.replaceAll(RegExp(r'\s+'), '');
    expect(
      flat.contains('runIsolateWithRoots(()=>preprocessPanelPageBytes('),
      isTrue,
      reason: '预处理必须经 runIsolateWithRoots 送进后台 isolate',
    );
    expect(
      flat.contains('detector.detectPrepared('),
      isTrue,
      reason: '走 detectPrepared 才能在缓存命中时跳过预处理',
    );
  });

  test('分镜导航的模式判据统一走枚举语义', () {
    // pagedVertical 与 spread 共用分页几何，分镜导航对它成立；webtoonGaps 是连续
    // 滚动，和 webtoon 一样没有「逐格翻页」。裸比 `== MangaReadingMode.webtoon` /
    // `== MangaReadingMode.spread` 会让四值枚举里的两个新模式各错一边——
    // 检测/翻页放行 webtoonGaps，状态 chip 又漏掉 pagedVertical。
    //
    // 制卡取分镜（_miningPanels）的判据不同：它按**制卡页的形状**判条漫长条
    // （_isStripPage → isMangaStripPage），不按阅读模式判。分镜导航是翻页交互，
    // 连续滚动模式下没有「下一格」可翻，所以看模式；制卡裁切看的是这一页有没有
    // 分镜格——普通分镜漫画用 webtoon / webtoonGaps 读时每页仍有分镜格，
    // 真正的长条页在分页模式下也没有（PR #3768，维护者已拍板接受）。
    final String nav = navigatorFile.readAsStringSync().replaceAll(
      RegExp(r'\s+'),
      '',
    );
    final String page = readerPage.readAsStringSync().replaceAll(
      RegExp(r'\s+'),
      '',
    );
    expect(
      nav,
      contains(
        'boolget_active=>_prefs.mangaPanelNavigation&&!_host.panelHostIsWebtoon;',
      ),
      reason: 'tryTurn 与翻页预热共用同一个「导航开关 + 非条漫」判据',
    );
    expect('if(!_active)returnfalse;'.allMatches(nav).length, 1);
    expect(nav, contains('!_active)returnnull;'));
    expect(page, contains('boolgetpanelHostIsWebtoon=>_nav.mode.isWebtoon;'));
    // 制卡取分镜归查词制卡 controller（它不读阅读模式）。
    final String mining = File(
      'lib/src/media/manga/reader/page/manga_lookup_mining_controller.dart',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), '');
    expect(
      mining.contains('if(_isStripPage(pageIndex))returnconst<Rect>[];'),
      isTrue,
      reason: '制卡取分镜（_miningPanels）按制卡页形状跳过条漫长条，不按阅读模式',
    );
    expect(
      mining.contains('isWebtoon'),
      isFalse,
      reason: '制卡取分镜不能再按阅读模式关掉：webtoon 模式下读普通漫画也有分镜格',
    );
    // 状态 chip 归控制层（MangaReaderChromeLayer）：开关 + 分页语义。
    final String chrome = File(
      'lib/src/media/manga/reader/page/manga_reader_chrome_layer.dart',
    ).readAsStringSync().replaceAll(RegExp(r'\s+'), '');
    expect(
      chrome.contains(
        'host.chromeHostPanelNavigationPref&&host.chromeHostMode.isPaged',
      ),
      isTrue,
    );
    expect(
      page,
      contains(
        'boolgetchromeHostPanelNavigationPref=>'
        'appModel.prefsRepo.mangaPanelNavigation;',
      ),
    );
    for (final String flat in <String>[nav, page, chrome]) {
      expect(
        flat.contains('mangaPanelNavigation||_mode==MangaReadingMode.webtoon'),
        isFalse,
      );
      expect(
        flat.contains('mangaPanelNavigation&&_mode==MangaReadingMode.spread'),
        isFalse,
      );
    }
  });

  test('制卡用分镜检测不跟「分镜导航」开关绑定', () {
    // 高级制卡 / 一键裁到分镜只看模型是否已下载：检测器本身不能再看导航开关，
    // 导航开关的门控只留在翻页调用方。
    final String source = navigatorFile.readAsStringSync();
    final int start = source.indexOf('Future<PanelDetector?> ensureDetector()');
    expect(start, isNonNegative);
    final int end = source.indexOf('Future<PanelDetectionResult> detect(');
    final String body = source.substring(start, end);
    expect(body.contains('mangaPanelNavigation'), isFalse);
    expect(body.contains('_active'), isFalse);
    // 「模型不可用」要缓存（工厂每次都对整份模型算 sha256），并随下载修订号失效。
    expect(
      body.contains('_modelUnavailableRevision == mangaPanelModelRevision'),
      isTrue,
    );
  });

  test('落到跨页就预热分镜检测，且只在导航开关开着、非条漫时（manga-21）', () {
    // 此前检测懒到按下翻页键才做，第一次按键要等整条「建检测器 + 读页 + 推理」。
    // 预热只能挂在导航开关后面：开关关着 / 条漫里预热就是白跑 ONNX 推理。
    final String nav = navigatorFile.readAsStringSync();
    final String navFlat = nav.replaceAll(RegExp(r'\s+'), '');
    expect(
      navFlat,
      contains('voidprewarm()=>_prewarmer.request();'),
      reason: '预热经单飞调度器，不每翻一页都往串行检测器里丢一个',
    );
    final String target = bodyOf(
      nav,
      '  ({int generation, int spread})? _prewarmTarget() {',
    ).replaceAll(RegExp(r'\s+'), '');
    expect(
      target,
      contains('if(_disposed||!_host.panelHostAlive||!_active)returnnull;'),
    );
    expect(
      target,
      contains(
        'return(generation:_generation,spread:_host.panelHostCurrentSpread);',
      ),
    );
    expect(
      navFlat,
      contains('entriesForSpread(target.spread)'),
      reason: '预热走与按键同一条检测链，结果进同一份会话缓存',
    );
    // 翻页 / 跳页 / 换模式 / 设置重应用都归 MangaReaderNavigator（L4 第三轮 2/2）。
    final String readerNav = File(
      'lib/src/media/manga/reader/page/manga_reader_navigator.dart',
    ).readAsStringSync();
    for (final String caller in <String>[
      'Future<void> commitSpread(int target) async {',
      'Future<void> jumpToPage(int oneBasedPage, {double fraction = 0}) async {',
      // 换阅读模式 / 设置重应用（方向、跨页偏移、模式）时当场预热，不等下一次翻页
      // 再懒检测。
      'Future<void> toggleReadingMode() async {',
      'Future<void> reloadAfterPreferences({required bool relayout}) async {',
    ]) {
      expect(
        bodyOf(readerNav, caller),
        contains('_panels.prewarm()'),
        reason: caller,
      );
    }
    // 打开分镜导航开关：从关到开当场预热。
    expect(bodyOf(nav, '  void _onPrefsChanged() {'), contains('prewarm()'));
    expect(
      navFlat,
      contains('prefs.addListener(_onPrefsChanged);'),
      reason: '分镜导航开关从关到开要能被阅读页听到',
    );
    expect(navFlat, contains('_prefs.removeListener(_onPrefsChanged);'));
  });

  test('页面销毁时释放 detector 的 ONNX session', () {
    final String nav = navigatorFile.readAsStringSync();
    expect(
      bodyOf(nav, '  void dispose() {').replaceAll(RegExp(r'\s+'), ''),
      contains('_detectorSlot.close()'),
      reason:
          'dispose() 必须关掉 detector 槽（含还在建的那份），'
          '否则每开一本书泄漏一份 ONNX session',
    );
    expect(
      bodyOf(readerPage.readAsStringSync(), '  void dispose() {'),
      contains('_panels.dispose();'),
    );
  });

  test('close() 挂在 PanelDetector 契约上而不是某个实现上', () {
    // 宿主只持有接口类型；`close()` 若只写在 OnnxPanelDetector 上，宿主就没法关。
    final PanelDetector detector = _ClosableDetector();
    expect(detector.close(), isA<Future<void>>());
  });
}

class _ClosableDetector implements PanelDetector {
  @override
  Future<PanelDetectionResult> detect(
    Object page, {
    required String pageKey,
    required PanelReadingDirection direction,
  }) async => const PanelDetectionResult.unavailable('stub');

  @override
  Future<PanelDetectionResult> detectPrepared({
    required String pageKey,
    required PanelReadingDirection direction,
    required Future<PreprocessedPanelPage?> Function() prepare,
  }) async => const PanelDetectionResult.unavailable('stub');

  @override
  Future<void> close() async {}
}
