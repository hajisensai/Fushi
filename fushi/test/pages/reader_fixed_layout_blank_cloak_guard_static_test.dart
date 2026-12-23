import 'dart:io';

import 'package:test/test.dart';
import '../helpers/reader_engine_sources.dart';

/// BUG-1017 源码守卫：固定版式 SVG 竖排 EPUB 打开一片空白。
///
/// 根因 = 每章 HTML 注入的 `#fushi-cloak`（`body{visibility:hidden}` 防 FOUC）唯一的摘除点
/// 在 reader-setup IIFE（webview.part.dart）尾部。分页/连续外壳的 boot（reader_pagination_scripts
/// 的 `_sharedInitBoot`）在 `readyState==='complete'`（onLoadStop 恒真）下**同步**跑
/// `initialize()`，且**无 try/catch**。固定版式 SVG 竖排零文本封面页上 `initialize()` 抛同步异常
/// → 冲出 IIFE、到不了尾部 → cloak 永留 → 整本书 `visibility:hidden` = 永久白屏。
/// （VN 外壳早已用 try/catch 包 boot 修好同类，见 reader_visual_novel_scripts.dart；分页/连续漏了。）
///
/// 修复两层：
/// ① `_sharedInitBoot` 经 `_fushiBootInitialize` 用 try/catch 包 `initialize()` 并 console.error
///    暴露真错——异常被就地含住，IIFE 继续跑到尾部摘 cloak。分页/连续外壳共享此 boot，一改两覆盖。
/// ② webview.part.dart 的 setup IIFE 顶部排一个幂等 microtask 无条件摘 `fushi-cloak`，兜底任意抛点
///    （caret/furigana 等），彻底消除「cloak 依赖整段 IIFE 不抛」这个脆弱契约。
///
/// 守卫落在最强可靠可落地的源码语料层（ReaderFushiPage 过重无法在 widget test 拉起跑该 boot，
/// 与 reader_* 一系列 *_static_test / BUG-868 守卫同纪律）。删掉任一保护即红。
void main() {
  String read(String rel, {List<String> engine = const <String>[]}) {
    final File f = File(rel);
    expect(f.existsSync(), isTrue, reason: '文件不存在：$rel');
    return readReaderSources(
      dart: <String>[rel],
      engine: engine,
    ).replaceAll('\r\n', '\n');
  }

  test('三种 mode 共享的 boot 必须 try/catch 包 initialize()（BUG-1017 ①）', () {
    final String src = readerEngineFile('core');

    // 定位 core 的 `R.bootInitializeOnLoad`（分页 / 连续 / VN 三个 mode 都经它 boot）。
    final int start = src.indexOf(
      'R.bootInitializeOnLoad = function(C, afterInitialize) {',
    );
    expect(start, greaterThan(-1), reason: '找不到 R.bootInitializeOnLoad');
    final int end = src.indexOf('\n};', start);
    expect(end, greaterThan(start), reason: 'boot 函数未闭合');
    final String boot = src.substring(start, end);

    // boot 内部的 `boot()`：try 里调 initialize()，catch 里 console.error 并发失败回执。
    expect(boot.contains('function boot() {'), isTrue);
    expect(
      boot.contains('try {'),
      isTrue,
      reason: 'boot 必须 try 包 initialize()',
    );
    expect(
      boot.contains('window.fushiReader.initialize();'),
      isTrue,
      reason: 'boot 仍要调 initialize()',
    );
    expect(
      boot.contains('} catch (e) {'),
      isTrue,
      reason: 'boot 必须 catch 住 initialize() 的同步抛（否则冲出 install 卡 cloak）',
    );
    expect(
      boot.contains('console.error'),
      isTrue,
      reason: 'boot catch 必须 console.error 暴露真错供定位',
    );
    // load 事件与 readyState==="complete" 两处触发都必须走受保护的 boot。
    expect(boot.contains("window.addEventListener('load', boot);"), isTrue);
    expect(
      boot.contains("if (document.readyState === 'complete') boot();"),
      isTrue,
    );
    expect(
      RegExp(r'window\.fushiReader\.initialize\(\);').allMatches(boot).length,
      1,
      reason: 'initialize() 只在受保护的 boot() 里调一次，不得另有裸调用',
    );
  });

  test('reader-setup IIFE 必须无条件兜底摘 fushi-cloak（BUG-1017 ②）', () {
    final String src = read(
      'lib/src/pages/implementations/reader_fushi/webview.part.dart',
      engine: const <String>['install'],
    );

    // 顶部幂等 microtask 兜底摘 cloak：Promise.resolve().then 里 getElementById('fushi-cloak').remove()。
    // BUG-1140 第二阶段①：整段 setup 由 IIFE 变成 `window.__fushiEngine.install(C)`
    // 的函数体（外链静态引擎，执行时刻不变）。按 install 签名定位，不绑定外层写法
    // ——本守卫钉的是函数体内容，与是否包了压缩器 / 是不是 IIFE 无关。
    final int iifeStart = src.indexOf('install: function(C) {');
    expect(iifeStart, greaterThan(-1), reason: '找不到 reader-setup install 函数体');
    final String iife = src.substring(iifeStart);
    expect(
      iife.contains('Promise.resolve().then(function() {'),
      isTrue,
      reason: 'IIFE 顶部必须排 microtask 兜底（任意抛点后仍摘 cloak）',
    );
    expect(
      RegExp(r"getElementById\('fushi-cloak'\)").allMatches(iife).length >= 2,
      isTrue,
      reason: '兜底 microtask 与尾部快路径两处都要摘 fushi-cloak',
    );
  });

  test('引擎没装上的失败路径由宿主摘文档遮罩（引擎不在就没有别人会摘）', () {
    const String pages = 'lib/src/pages/implementations/reader_fushi';
    expect(
      read('$pages/webview.part.dart'),
      contains('revealDocument: () => _revealBodyDocument(controller),'),
      reason: '装章流水线失败',
    );
    final String navigation = read('$pages/navigation.part.dart');
    final int start = navigation.indexOf('void _onRestoreFailed(');
    final String failed = navigation.substring(
      start,
      navigation.indexOf('\n  }\n', start),
    );
    expect(
      failed.indexOf('_revealBodyDocument(controller)'),
      allOf(isNonNegative, lessThan(failed.indexOf('if (!failure.revealed'))),
      reason: '看门狗到点 / 文档装载失败',
    );
  });
}
