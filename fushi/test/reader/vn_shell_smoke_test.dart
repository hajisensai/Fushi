// 覆盖边界（勿误读）：本文件只验 reader 侧 JS 载荷的**语义**——生成函数返回的那个字符串
// 里有什么、行为契约对不对。它证明不了这个载荷真的被拼进最终注入 WebView 的 setup 脚本。
// 「装配完整性」（每个引擎文件都按 manifest.json 装进该 view mode 的注入脚本）由
// test/reader/reader_engine_bundle_test.dart 集中守——清单与磁盘不一致、某个 mode
// 少装 / 多装一个模块都会立刻转红，本文件不会。
// 改这里前先分清你要锁的是语义还是注入，别在本文件里重造装配断言。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_search_navigation.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';

import '../helpers/reader_engine_sources.dart';

void main() {
  test('VN shell builds and contains the object + restore + deps', () {
    final String shell = readerEngineModeJs(ReaderViewMode.vn);
    expect(shell.contains('window.fushiReader = Object.assign({'), isTrue);
    // 文本语义只在 core 写一次（R.textSemantics），VN 不再自带一份。
    expect(shell.contains('global.fushiReaderTextSemantics'), isFalse);
    expect(shell.contains('R.textSemantics'), isTrue);
    expect(shell.contains('global.fushiReaderVnContentStream'), isTrue);
    expect(shell.contains('global.fushiReaderVnRangeMap'), isTrue);
    expect(shell.contains('global.fushiReaderMediaSemantics'), isTrue);
    // BUG-1140 第二阶段①：恢复锚 / reveal 参数不再插进源码，改由运行时读 C。
    expect(shell.contains('restoreToCharOffset(C.initialCharOffset)'), isTrue);
    expect(shell.contains('revealSpeed: C.vnRevealSpeed,'), isTrue);
    expect(shell.contains('screenMode: C.vnScreenMode,'), isTrue);
    expect(
      _hasGenerationAwareRestoreCall(
        _extractBraceBlock(shell, 'notifyRestoreComplete: function()'),
      ),
      isTrue,
      reason:
          'VN restore notification (core R.restoreProtocol, shared by every '
          'mode) must send handler + perf snapshot + the immutable document '
          'generation',
    );
    // 整份 shell 被包成运行时可复用的安装函数（引擎静态化的前提）。
    expect(shell.contains('window.__fushiShells.vn = function(C) {'), isTrue);
  });

  test('VN reveal speed comes from runtime config', () {
    final String shell0 = readerEngineModeJs(ReaderViewMode.vn);
    expect(
      shell0.contains('revealSpeed: C.vnRevealSpeed,'),
      isTrue,
      reason: 'VN shell must read the reveal speed from the runtime config',
    );
    expect(
      shell0.contains('revealSpeed: 45'),
      isFalse,
      reason: 'the shell must not hardcode the settings default',
    );
    expect(
      shell0.contains('this.revealComplete = true;'),
      isTrue,
      reason: 'reveal-complete short-circuit must exist in the VN shell',
    );
    expect(
      shell0.contains('this.revealSpeed <= 0'),
      isTrue,
      reason: 'revealSpeed <= 0 must force revealComplete=true on render',
    );
    expect(
      shell0.contains('return "scrolled";'),
      isTrue,
      reason: 'paginate must return "scrolled" on a real screen advance',
    );
  });

  test('chrome consumes reveal completion without treating it as a scroll', () {
    final String chrome = File(
      'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
    ).readAsStringSync();
    expect(
      chrome.contains("== 'scrolled'"),
      isTrue,
      reason: '_didScroll must compare against "scrolled"',
    );
    expect(
      chrome.contains("== 'revealed'"),
      isTrue,
      reason: 'finishing the current reveal must not cross the chapter edge',
    );
    expect(
      chrome.contains('_didConsumePageTurn(result)'),
      isTrue,
      reason: 'chapter-edge decisions must use the consumed-input contract',
    );
    expect(
      chrome.contains(
        'if (_didScroll(result)) await _caretReanchor(direction);',
      ),
      isTrue,
      reason:
          'reveal-only input must not move the keyboard caret to another page',
    );
  });

  // TODO-1085 / BUG-513 症状①：VN 模式常驻遮罩。Dart 侧 loading 遮罩
  // (reader_fushi_page.dart `if (!_readerContentReady) Positioned.fill(ColoredBox)`)
  // 只由 JS 的 notifyRestoreComplete -> callHandler('onRestoreComplete') 清除。
  // notifyRestoreComplete 是 initialize() readyPromise 链的最后一步，且所有 restore
  // 方法都 await 这同一个 readyPromise —— 链上任何一步 reject 都会静默吞掉 notify，
  // 遮罩只能等 8s 兜底才消。根因修复：readyPromise 补 .catch 兜底仍 fire notify。
  test('BUG-513①: VN initialize readyPromise has a .catch that still fires '
      'notifyRestoreComplete (fail-open, never a permanent mask)', () {
    final String shell = readerEngineModeJs(ReaderViewMode.vn);
    final String notifyBody = _extractBraceBlock(
      shell,
      'notifyRestoreComplete: function()',
    );
    expect(
      _hasGenerationAwareRestoreCall(notifyBody),
      isTrue,
      reason: 'notifyRestoreComplete must forward the document generation',
    );
    final String initializeBody = _extractBraceBlock(
      shell,
      'initialize: function()',
    );
    // A .catch handler must exist on the initialize promise chain.
    const String catchMarker = '.catch((error) => {';
    final int catchIdx = initializeBody.indexOf(catchMarker);
    expect(
      catchIdx,
      greaterThanOrEqualTo(0),
      reason: 'initialize readyPromise must catch failures',
    );
    final String happyBody = initializeBody.substring(0, catchIdx);
    expect(
      happyBody.contains('this.notifyRestoreComplete();'),
      isTrue,
      reason: 'initialize happy path must fire notifyRestoreComplete',
    );
    // Inside the catch, notifyRestoreComplete must still be called so the Dart
    // loading mask is released even when a build step throws.
    final String catchBody = _extractBraceBlock(initializeBody, catchMarker);
    expect(
      catchBody.contains('this.notifyRestoreComplete();'),
      isTrue,
      reason: 'catch branch must still fire notifyRestoreComplete (fail-open)',
    );
  });

  test('restore handler validates and gates the reported document generation '
      'before settling Dart state', () {
    final String webview = readReaderSources(
      dart: const <String>[
        'lib/src/pages/implementations/reader_fushi/webview.part.dart',
      ],
      engine: const <String>['install', 'wheel_paged'],
    );
    final String callback = _extractRestoreHandlerCallback(webview);

    // The generation (args[1]) is parsed by the single shared validator that
    // spreadReady also uses (BUG-3796); a null result must return before the
    // restore gate is entered.
    final int parse = callback.indexOf(
      'final int? generation = readerReportedNavigationGeneration(args, 1);',
    );
    expect(
      parse,
      greaterThanOrEqualTo(0),
      reason: 'Dart handler must validate args[1] with the shared parser',
    );
    final int rejectNull = callback.indexOf('if (generation == null) {');
    final int accept = callback.indexOf('_acceptRestoreComplete(');
    expect(rejectNull, greaterThan(parse));
    expect(
      _extractBraceBlockAt(callback, rejectNull).contains('return;'),
      isTrue,
      reason: 'an invalid generation must not reach the restore gate',
    );
    expect(accept, greaterThan(rejectNull));
    expect(
      RegExp(
        r'_acceptRestoreComplete\(\s*'
        r'reportedGeneration:\s*generation,\s*'
        r'perfSnapshot:\s*args\.first,\s*\)',
      ).hasMatch(callback),
      isTrue,
      reason: 'only the validated generation may enter the restore gate',
    );
    // The validator itself rejects missing / non-numeric / non-finite /
    // fractional generations (what the old inline checks did).
    expect(readerReportedNavigationGeneration(<dynamic>['perf'], 1), isNull);
    expect(
      readerReportedNavigationGeneration(<dynamic>['perf', '7'], 1),
      isNull,
    );
    expect(
      readerReportedNavigationGeneration(<dynamic>['perf', double.infinity], 1),
      isNull,
    );
    expect(
      readerReportedNavigationGeneration(<dynamic>['perf', 7.5], 1),
      isNull,
    );
    expect(readerReportedNavigationGeneration(<dynamic>['perf', 7.0], 1), 7);

    final String navigation = File(
      'lib/src/pages/implementations/reader_fushi/navigation.part.dart',
    ).readAsStringSync();
    final int gateStart = navigation.indexOf('void _acceptRestoreComplete({');
    final int settleStart = navigation.indexOf(
      'void _onRestoreComplete()',
      gateStart,
    );
    expect(gateStart, greaterThanOrEqualTo(0));
    expect(settleStart, greaterThan(gateStart));
    final String gate = navigation.substring(gateStart, settleStart);
    expect(
      RegExp(
        r'isCurrentReaderRestoreCompletion\(\s*'
        r'reportedGeneration:\s*reportedGeneration,\s*'
        r'currentGeneration:\s*_navigateGeneration,\s*'
        r'expectedGeneration:\s*_restoreExpectedGeneration,\s*\)',
      ).hasMatch(gate),
      isTrue,
      reason: 'Dart must compare reported, current, and expected generations',
    );
    expect(
      gate.indexOf('isCurrentReaderRestoreCompletion('),
      lessThan(gate.indexOf('_onRestoreComplete();')),
      reason: 'generation gate must run before restore side effects settle',
    );
  });

  // TODO-1085 / BUG-513 症状②：VN 模式图片极小。共享 reader 图片 CSS
  // (reader_content_styles.dart) 用 --fushi-image-max-width/height 给 .block-img 一个
  // 页面尺寸的居中盒；分页 shell 在 initialize/updatePageSize 设这些变量并把大图
  // 提升为 .block-img，VN shell 原来两件都没做 —— 变量落回 CSS 回退、img 又没
  // .block-img，只能命中 img:not(.block-img){max-width:100%}，100% 对着 shrink-to-fit
  // 的 .fushi-vn-content flex item 解析 -> 坍成几像素。根因修复：VN initialize 里
  // applyImageMaxVars 设变量 + setupReaderImages 把大图提升为 .block-img。
  test('BUG-513②: VN shell sets --fushi-image-max vars and promotes large '
      'images to .block-img so they are not tiny', () {
    final String shell = readerEngineModeJs(ReaderViewMode.vn);
    // The image viewport vars are set (single source of truth ratio 0.95).
    expect(
      shell.contains("setProperty('--fushi-image-max-width'"),
      isTrue,
      reason: 'VN must set --fushi-image-max-width so images size to viewport',
    );
    expect(
      shell.contains("setProperty('--fushi-image-max-height'"),
      isTrue,
      reason: 'VN must set --fushi-image-max-height so images size to viewport',
    );
    expect(
      shell.contains('var ratio = K.imageWidthRatio;'),
      isTrue,
      reason:
          'image width ratio must come from the shared engine constant '
          '(imageWidthViewportRatio), same as paginated',
    );
    // applyImageMaxVars is invoked from initialize.
    expect(
      shell.contains('this.applyImageMaxVars();'),
      isTrue,
      reason: 'initialize must call applyImageMaxVars',
    );
    // Large standalone images/svgs are promoted to .block-img + wrapper, so the
    // shared CSS gives them a page-sized centred box (not the collapsed
    // max-width:100% fallback).
    expect(
      shell.contains("classList.add('block-img')"),
      isTrue,
      reason: 'VN must promote large images to .block-img',
    );
    expect(
      shell.contains('this.promoteBlockImages('),
      isTrue,
      reason: 'setupReaderImages must promote block images before rendering',
    );
    expect(
      shell.contains("wrapper.className = 'block-img-wrapper'"),
      isTrue,
      reason: 'promoted images must be centred via .block-img-wrapper',
    );
    // Gaiji glyph images must stay inline (never promoted / never blown up).
    expect(
      shell.contains("img.classList.contains('gaiji')"),
      isTrue,
      reason: 'gaiji glyph images must be excluded from block promotion',
    );
    expect(
      shell.contains('var __fushiKeys = C.revealedKeys;'),
      isTrue,
      reason: 'VN must consume the same session reveal keys as other modes',
    );
    expect(
      shell.contains("'img.block-img, svg.block-img'"),
      isTrue,
      reason: 'VN media semantics must classify the rendered block images',
    );
    expect(
      shell.contains('images.forEach(_fushiBlurImage);'),
      isTrue,
      reason: 'VN block images must receive the shared spoiler mask',
    );
    expect(
      shell.contains('function noop()'),
      isFalse,
      reason: 'the M0 media-semantics stub must be gone',
    );
  });

  // Never-break：非 VN 模式（分页/连续）不应被 VN 的图片 var/提升逻辑影响 ——
  // 那些逻辑只存在于 VN shell，分页 shell 的图片处理仍走自己的 _sharedInitImages。
  test(
    'BUG-513: paginated shell is unchanged (VN-only promoteBlockImages)',
    () {
      final String paginated = readerEngineModeJs(ReaderViewMode.paginated);
      expect(
        paginated.contains('this.promoteBlockImages('),
        isFalse,
        reason: 'promoteBlockImages is VN-only; paginated must not gain it',
      );
      expect(
        paginated.contains('this.applyImageMaxVars();'),
        isFalse,
        reason:
            'applyImageMaxVars is VN-only; paginated uses its own image vars',
      );
    },
  );

  // BUG-1244 → BUG-3395：纯图片屏不再并进相邻文字屏（插图按整屏铺满，同屏文字会被
  // 挤出可视区）；「逐句跟随不略过图片屏」改由两条跟随路径经 pauseAtCrossedMediaScreen
  // 停在图上。几何与跟随行为由真 Chrome 跑手 vn_illustration_screen_test 覆盖。
  test('BUG-3395 VN image screens stay standalone; follow pauses on them', () {
    final String shell = readerEngineModeJs(ReaderViewMode.vn);
    expect(
      shell,
      isNot(contains('attachMediaScreensToAdjacentText')),
      reason: '图片屏与文字屏合并会让插图把同屏文字挤出屏外（BUG-3395）',
    );
    expect(
      shell,
      contains(
        'if (reveal && this.pauseAtCrossedMediaScreen(targetIndex, pauseEnabled, fromChapterStart)) {',
      ),
      reason: 'sasayaki 逐句跟随跨过图片屏时必须先停在图上',
    );
    expect(
      shell,
      contains(
        'if (reveal && this.pauseAtCrossedMediaScreen(index, pauseEnabled, fromChapterStart)) {',
      ),
      reason: '选择器跟随（SRT/VTT/LRC 合成书）跨过图片屏时同样停在图上',
    );
  });

  // BUG-718：VN 模式按字符偏移恢复（restoreToCharOffset）时整页空白。根因——
  // restoreToCharOffset 只由 boot 块之后的 host-compat shim IIFE 挂上，而 boot 的
  // `if (document.readyState==='complete')` 分支在 setup 脚本注入时同步调用
  // `window.fushiReader.restoreToCharOffset(<offset>)`。shim 尚未定义 → TypeError →
  // 中断整个外层 setup IIFE → 尾部的 `#fushi-cloak` 移除永不执行 → body 保持
  // visibility:hidden → 空白。根因修复：boot 块必须排在 shim IIFE 之后（restore*
  // 方法先定义再被调用），且 boot restore 套 try/catch，任何 restore 错误都不再
  // 连累 cloak 移除。headless WebView 跑不到真实 cloak 时序，这里钉死源码顺序契约。
  test(
    'BUG-718: restoreToCharOffset is part of the composition the boot runs after',
    () {
      // 现在 VN 的全部方法（含宿主契约 restoreToCharOffset）都在同一个
      // `window.fushiReader = Object.assign(...)` 组合里，boot（core 的
      // R.bootInitializeOnLoad）排在组合之后，且 boot 前先按 R.INTERFACE 核对——
      // 「方法还没定义 boot 就调」这类时序在结构上写不出来。
      final String mode = readerEngineFile('mode_vn');
      const String opening = 'window.fushiReader = Object.assign({';
      final int open = mode.indexOf(opening);
      expect(open, greaterThanOrEqualTo(0));
      final int close = mode.indexOf('\n});', open);
      expect(close, greaterThan(open));
      final String composition = mode.substring(open, close);
      expect(
        composition.contains('restoreToCharOffset: async function(charOffset)'),
        isTrue,
        reason: 'restoreToCharOffset must be defined inside the VN composition',
      );
      final int boot = mode.indexOf('R.bootInitializeOnLoad(C, function() {');
      expect(
        boot,
        greaterThan(close),
        reason:
            'boot must run after the composition, otherwise a restore call can '
            'hit an undefined method and strand #fushi-cloak (BUG-718 blank screen)',
      );
      expect(
        mode.substring(boot).contains('R.restoreInitialPosition(C, false)'),
        isTrue,
        reason: 'VN boot restores through the shared three-way restore entry',
      );
      final String core = readerEngineFile('core');
      final String bootFn = core.substring(
        core.indexOf('R.bootInitializeOnLoad = function(C, afterInitialize) {'),
      );
      expect(
        bootFn.indexOf('R.assertInterface(C);'),
        lessThan(bootFn.indexOf('function boot() {')),
        reason: 'the host contract is checked before boot runs',
      );
      expect(
        bootFn.contains('} catch (e) {'),
        isTrue,
        reason: 'boot restore must be wrapped in try/catch',
      );
    },
  );

  // BUG-1742 / BUG-1743：VN 组合的最后一段是「VN 必须实现的宿主接口」的实现处。
  // 宿主里有一批共享路径假定 window.fushiReader 上有这些方法，VN 缺哪个就在哪个
  // 功能上静默失效（跟随不翻屏 / 搜索点了没反应），而且 JS 的 TypeError 在
  // evaluateJavascript 通道上抓不到，线上只表现为「没反应」。
  test('BUG-1742/1573: VN 实现全部宿主接口（跟随 + 章内文本定位）', () {
    final String shell = readerEngineFile('mode_vn');
    for (final String method in <String>[
      'contentRoot',
      'screenIndexForCharOffset',
      'highlightSelectorCue',
      'scrollToSearchMatch',
      'clearSearchHighlight',
    ]) {
      expect(
        RegExp(
          '^  $method: (async )?function',
          multiLine: true,
        ).hasMatch(shell),
        isTrue,
        reason: 'VN 缺宿主接口 $method —— 对应功能会在 VN 模式下静默失效',
      );
    }
    // 齐不齐在运行时也由 core 在 boot 前按 R.INTERFACE 核对（缺一个就失败回执）。
  });

  test('BUG-1742: VN 的正文根取 sourceRoot，绝不是 document', () {
    final String shell = readerEngineFile('mode_vn');
    final int start = shell.indexOf('  contentRoot: ');
    expect(start, greaterThanOrEqualTo(0));
    final String body = shell.substring(start, start + 200);
    // detachChapterSource 把整章正文搬进游离的 sourceRoot；从 document 取根
    // 就等于回到 BUG-1742 那条静默落空的老路。
    expect(
      body.contains('this.sourceRoot'),
      isTrue,
      reason: 'contentRoot 必须返回 sourceRoot（正文已被搬出 document）',
    );
  });

  test('BUG-1742: 选择器跟随走「字符偏移 → 屏」链路，而不是滚动', () {
    final String shell = readerEngineFile('mode_vn');
    final int start = shell.indexOf('  highlightSelectorCue: ');
    expect(start, greaterThanOrEqualTo(0));
    final int end = shell.indexOf('  scrollToSearchMatch: ', start);
    expect(end, greaterThan(start));
    final String body = shell.substring(start, end);
    expect(
      body.contains('this.contentRoot()'),
      isTrue,
      reason: '必须在 contentRoot 上找元素，document 里只有当前屏的克隆',
    );
    expect(
      body.contains('sourcePositionForNode'),
      isTrue,
      reason: '必须把源节点换算成字符偏移',
    );
    expect(body.contains('this.screenIndexForCharOffset'), isTrue);
    expect(
      body.contains('this.renderScreen('),
      isTrue,
      reason: 'VN 的跟随语义是翻屏；scrollIntoView 在定屏 stage 上无效果',
    );
    expect(
      body.contains('if (!reveal) return null;'),
      isTrue,
      reason: 'reveal=false 是「别打断当前阅读位置」的显式请求，不许翻屏',
    );
  });

  test('BUG-1743: VN 搜索在整章 contentStream 上匹配并做坐标换算', () {
    final String shell = readerEngineFile('mode_vn');
    final int start = shell.indexOf('  scrollToSearchMatch: ');
    expect(start, greaterThanOrEqualTo(0));
    final int end = shell.indexOf('  clearSearchHighlight: ', start);
    expect(end, greaterThan(start));
    final String body = shell.substring(start, end);
    // 分页版用 createWalker()（只走当前屏）+ scrollToRange（VN 无此方法）——
    // 照搬过来在 VN 下只会在当前屏内找，跨屏命中永远找不到。
    expect(
      body.contains('createWalker('),
      isFalse,
      reason: 'VN 必须在整章 contentStream 上匹配，不能只走当前屏',
    );
    expect(body.contains('stream.textEntries'), isTrue);
    // 命中下标是拼接后的原始文本坐标，屏索引吃的是可匹配字符坐标。
    expect(
      body.contains('countChars(prefix)'),
      isTrue,
      reason: '缺少 raw→matchable 换算会在任何含空白的章节上系统性偏移',
    );
    expect(body.contains('seg.entry.startChar'), isTrue);
    expect(body.contains('this.screenIndexForCharOffset'), isTrue);
    expect(
      body.contains('return this.calculateProgress();'),
      isTrue,
      reason: '返回契约与分页版一致（调用方靠它落库）',
    );
  });
}

String _extractRestoreHandlerCallback(String source) {
  const String handlerMarker = "handlerName: 'onRestoreComplete'";
  final int handlerStart = source.indexOf(handlerMarker);
  expect(
    handlerStart,
    greaterThanOrEqualTo(0),
    reason: 'Dart must register the onRestoreComplete handler',
  );
  final int callbackStart = source.indexOf('callback:', handlerStart);
  expect(
    callbackStart,
    greaterThan(handlerStart),
    reason: 'onRestoreComplete must have a callback',
  );
  return _extractBraceBlockAt(source, callbackStart);
}

String _extractBraceBlock(String source, String marker) {
  final int markerStart = source.indexOf(marker);
  expect(
    markerStart,
    greaterThanOrEqualTo(0),
    reason: 'missing source marker: $marker',
  );
  return _extractBraceBlockAt(source, markerStart);
}

String _extractBraceBlockAt(String source, int start) {
  final int bodyStart = source.indexOf('{', start);
  expect(bodyStart, greaterThanOrEqualTo(0), reason: 'missing block body');
  int depth = 0;
  for (int index = bodyStart; index < source.length; index++) {
    final String char = source[index];
    if (char == '{') {
      depth++;
    } else if (char == '}') {
      depth--;
      if (depth == 0) {
        return source.substring(bodyStart, index + 1);
      }
    }
  }
  fail('source block braces are unbalanced');
}

bool _hasGenerationAwareRestoreCall(String source) {
  return RegExp(
    r"callHandler\(\s*'onRestoreComplete'\s*,\s*this\.perfSnapshot\(\)\s*,\s*"
    r'C\.navigationGeneration\s*\)',
  ).hasMatch(source);
}
