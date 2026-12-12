import 'dart:io';
import 'dart:math' as math;

import 'package:test/test.dart';

import '../pages/reader_fushi_page_source_corpus.dart';

/// TODO-690 / BUG-399：桌面拖窗口边框 resize 后阅读器文字渲染错乱、不自动重排，翻页
/// 才恢复。根因——唯一 resize→重排入口是 didChangeMetrics→_syncPageSize，但 Windows
/// 拖边框时 didChangeMetrics / MediaQuery.size 更新滞后，JS 分页几何缓存（--page-width/
/// height / this.pageWidth / _contW / paginationMetrics）无人失效 → 错位。
///
/// 修复——在阅读器树内（FushiAppUiScaleNeutralizer 之下、WebView 子树外层）包一个
/// **透明** LayoutBuilder：builder 零几何变换，只读 constraints 交给尾沿防抖
/// （Timer 50ms）触发 _syncPageSize，timer 在 dispose 取消。constraints 与
/// _syncPageSize 读的 MediaQuery.size 同坐标空间，靠已分页基线（ReaderViewportController
/// .takeViewportResize）去重。防抖与判定由 ReaderViewportController 持有（G6）。
///
/// 真正的 WebView2 文字错乱是渲染产物，widget 测试照不到；本组用源码扫描锁定接线，
/// 防回归（运行时序列另由纯谓词 reader_viewport_repaginate_test 覆盖）。
void main() {
  group('TODO-690 reader window-resize repaginate 接线守卫', () {
    late String src;
    late String viewport;

    setUpAll(() {
      src = readReaderPageSource();
      viewport = File(
        '$kReaderFushiControllerDir/reader_viewport_controller.dart',
      ).readAsStringSync();
    });

    test(
      'build 在 reader 树外层包透明 LayoutBuilder 并调 _viewport.noteLayoutConstraints',
      () {
        // LayoutBuilder 必须在 build 里包住 reader 子树（return Actions 前），builder
        // 第一件事就是把 constraints 交给 resize 通道（零几何变换，原样返回子树）。
        //
        // 全屏收窄之后 build 的返回树根是零布局的 [WindowFullscreenHost]（小说页据此
        // 声明自己是窗口全屏的合法宿主，见 lib/src/shortcuts/window_fullscreen_hosts.dart），
        // LayoutBuilder 落在它的独生子上、改由局部变量承接。resize 通道的不变式一条没
        // 变，变的只是它不再是字面上的 `return`——所以锚点跟着挪，并**补一条**断言钉住
        // 「LayoutBuilder 就是那棵被包起来的 reader 子树」，免得日后有人在中间塞进一层
        // 真的会改几何的 widget。
        final int idxBuild = src.indexOf(
          'Widget build(BuildContext context) {',
        );
        expect(idxBuild, greaterThan(0), reason: 'build 方法必须存在');
        final int idxLayoutBuilder = src.indexOf(
          'final Widget page = LayoutBuilder(',
          idxBuild,
        );
        expect(
          idxLayoutBuilder,
          greaterThan(idxBuild),
          reason: 'build 必须用透明 LayoutBuilder 包裹 reader 子树（TODO-690 resize 通道）',
        );
        final int idxConstraintsCall = src.indexOf(
          '_viewport.noteLayoutConstraints(constraints)',
          idxLayoutBuilder,
        );
        final int idxReturnActions = src.indexOf(
          'return Actions(',
          idxLayoutBuilder,
        );
        expect(
          idxConstraintsCall,
          greaterThan(idxLayoutBuilder),
          reason:
              'LayoutBuilder.builder 必须把 constraints 交给 _viewport.noteLayoutConstraints',
        );
        expect(
          idxReturnActions,
          greaterThan(idxConstraintsCall),
          reason:
              'builder 必须先调 _viewport.noteLayoutConstraints 再返回原 reader 子树（零几何变换）',
        );
        expect(
          src.indexOf(
            'return WindowFullscreenHost(child: page);',
            idxReturnActions,
          ),
          greaterThan(idxReturnActions),
          reason:
              'build 的返回树根只允许是零布局的 WindowFullscreenHost，'
              '它的独生子必须就是上面那棵 LayoutBuilder（resize 通道不得被隔开）',
        );
      },
    );

    test('noteLayoutConstraints 用纯谓词判定 + 共享 50ms 尾沿防抖调 _syncPageSize', () {
      final int idx = viewport.indexOf(
        'void noteLayoutConstraints(BoxConstraints constraints) {',
      );
      expect(idx, greaterThan(0), reason: 'noteLayoutConstraints 必须存在');
      final String body = _window(viewport, idx, 1200);
      // 判定复用纯谓词，不另写阈值（保 BUG-210 的 1px 容差/lastWidth>0 门控）。
      expect(
        body.contains('readerLayoutResizeNeedsRepaginate('),
        isTrue,
        reason: '必须用纯谓词 readerLayoutResizeNeedsRepaginate 判定（复用 1px 容差，不另写阈值）',
      );
      // 尾沿防抖收敛到共享武装点（与 didChangeMetrics 逐字重复的两份 dedup）。
      expect(
        body.contains('armResizeDebounce()'),
        isTrue,
        reason: '超阈值必须经共享武装点 armResizeDebounce 去抖',
      );
    });

    test(
      'armResizeDebounce 先取消旧 timer 再起 50ms Timer，到点经 onResizeSettled 调 _syncPageSize',
      () {
        final int idx = viewport.indexOf('void armResizeDebounce() {');
        expect(
          idx,
          greaterThan(0),
          reason:
              '共享防抖武装点 armResizeDebounce 必须存在'
              '（didChangeMetrics 与 noteLayoutConstraints 共用）',
        );
        final String body = _window(viewport, idx, 400);
        // 尾沿防抖：先取消旧 timer 再起新的。
        final int idxCancel = body.indexOf('_resizeDebounce?.cancel()');
        final int idxNewTimer = body.indexOf('_resizeDebounce = Timer(');
        expect(
          idxCancel,
          greaterThanOrEqualTo(0),
          reason: '起新 timer 前必须取消旧 timer（尾沿防抖，拖拽期不堆积）',
        );
        expect(
          idxNewTimer,
          greaterThan(idxCancel),
          reason: '取消旧 timer 后才起新的 Timer',
        );
        expect(
          body.contains('Duration(milliseconds: 50)'),
          isTrue,
          reason: '尾沿防抖窗口为 ~50ms（拖拽停手后最终尺寸落一次重排）',
        );
        // timer 回调直接调 _syncPageSize（含 readerViewportNeedsRepaginate 判定与基线去重）。
        expect(body.contains('_onResizeSettled'), isTrue);
        final int idxWire = src.indexOf('ReaderViewportController(');
        expect(
          idxWire,
          greaterThan(0),
          reason: '页面必须构造 ReaderViewportController',
        );
        expect(
          src
              .substring(idxWire, idxWire + 300)
              .contains('if (mounted) unawaited(_syncPageSize())'),
          isTrue,
          reason:
              'timer 回调必须 mounted 守卫后调 _syncPageSize（不另起 updatePageSize 调用）',
        );
        // 绝不 Future.delayed（会泄漏/重入）——用可取消的 Timer 字段。
        expect(
          body.contains('Future.delayed'),
          isFalse,
          reason: '禁止 Future.delayed（会泄漏 timer/重入）；尾沿防抖必须用可取消的 Timer 字段',
        );
      },
    );

    test('防抖 timer 在 dispose 取消（不泄漏）', () {
      final int idxDispose = src.indexOf('void dispose() {');
      expect(idxDispose, greaterThan(0), reason: 'dispose 必须存在');
      final int idxSuperDispose = src.indexOf('super.dispose()', idxDispose);
      expect(idxSuperDispose, greaterThan(idxDispose));
      final String body = src.substring(idxDispose, idxSuperDispose);
      expect(
        body.contains('_viewport.dispose()'),
        isTrue,
        reason:
            'dispose 必须经 _viewport.dispose() 取消 resize 防抖，否则 timer 在页面销毁后回调泄漏',
      );
      final int idxVpDispose = viewport.indexOf('void dispose() {');
      expect(idxVpDispose, greaterThan(0));
      expect(
        viewport.substring(idxVpDispose).contains('_resizeDebounce?.cancel()'),
        isTrue,
      );
    });
  });
}

/// [source] 从 [from] 起至多 [length] 个字符（controller 文件短，窗口不越界）。
String _window(String source, int from, int length) =>
    source.substring(from, math.min(source.length, from + length));
