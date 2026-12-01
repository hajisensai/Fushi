// 覆盖边界（勿误读）：本文件只验 reader 侧 JS 载荷的**语义**——生成函数返回的那个字符串
// 里有什么、行为契约对不对。它证明不了这个载荷真的被拼进最终注入 WebView 的 setup 脚本。
// 「装配完整性」（每个子载荷都被拼进去、压缩后还在）由
// test/reader/reader_script_compactor_test.dart 的「setup 装配完整性」一组集中守——
// 那里删掉模板中的 $caretJs / $selectionJs / $longPressDragJs 会立刻转红，本文件不会。
// 改这里前先分清你要锁的是语义还是注入，别在本文件里重造装配断言。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/reader/reader_content_styles.dart';
import 'package:fushi/src/reader/reader_pagination_scripts.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/reader/reader_view_mode.dart';
import 'package:fushi_core/fushi_core.dart';

import '../helpers/reader_engine_sources.dart';
import '../pages/reader_fushi_page_source_corpus.dart';

// BUG-025 · 固定布局 EPUB 封面（<svg><image>，非 <img>）在阅读器里被当作内联内容：
// 竖排 reflow 下漂到页面右缘（不居中）、且不像本文 <img> 插图那样能点击放大。
// 根因：_sharedInitImages 只把 <img> 升级为 block-img(+居中包裹+可点)，<svg><image>
// 被漏过；点击路径只认 tagName==='IMG'。修复后大尺寸 <svg><image> 与 <img> 同等
// 待遇。以下三层守卫：CSS 生成器 / JS 分类逻辑 / 点击 URL 解析源码扫描。

Future<ReaderSettings> _defaultSettings() async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final ReaderSettings settings = ReaderSettings(db);
  await settings.refreshFromDb();
  return settings;
}

String _functionSource(String source, String start, String end) {
  final int startIndex = source.indexOf(start);
  expect(startIndex, isNonNegative, reason: 'Missing start marker: $start');
  final int endIndex = source.indexOf(end, startIndex + start.length);
  expect(endIndex, isNonNegative, reason: 'Missing end marker: $end');
  return source.substring(startIndex, endIndex);
}

void main() {
  group('BUG-025 svg.block-img CSS', () {
    late String css;

    setUp(() async {
      final ReaderSettings settings = await _defaultSettings();
      css = ReaderContentStyles.css(settings: settings);
    });

    test('emits a dedicated svg.block-img rule', () {
      expect(
        css,
        contains('svg.block-img {'),
        reason:
            'promoted SVG covers need a block-image sizing rule, '
            'otherwise the generic svg{width/height:100%} cannot resolve in '
            'an indefinite reflow column and the cover sticks to the edge',
      );
    });

    test('svg.block-img gets a definite page-sized box and pointer cursor', () {
      final String rule = _functionSource(css, 'svg.block-img {', '}');
      // Definite box from the per-page image vars so the inner <image> meet-fits
      // and centres, rather than collapsing to the SVG default 300x150.
      expect(rule, contains('width: var(--fushi-image-max-width'));
      expect(rule, contains('height: var(--fushi-image-max-height'));
      expect(rule, contains('margin: auto'));
      // Tap-to-zoom affordance, matching img.block-img.
      expect(rule, contains('cursor: pointer'));
    });
  });

  group('BUG-025 _sharedInitImages SVG promotion', () {
    test('paginated shell promotes large <svg><image> to block-img', () {
      final String js = readerEngineModeJs(ReaderViewMode.paginated);
      _expectSvgPromotion(js);
    });

    test('continuous shell promotes large <svg><image> to block-img', () {
      final String js = readerEngineModeJs(ReaderViewMode.continuous);
      _expectSvgPromotion(js);
    });
  });

  test('BUG-025 tap handler resolves <svg><image> covers to a zoomable URL', () {
    // TODO-589 batch8: _fushiBlockImageUrl/onImageTap 在 setup 脚本/handler，
    // 已搬到 reader_fushi/webview.part.dart，改读「主壳 + 全部 part」合并语料。
    final String source = readReaderPageSource();

    expect(
      source,
      contains('function _fushiBlockImageUrl(target)'),
      reason:
          'tap resolution must be centralised so svg covers are handled '
          'alongside <img>',
    );

    final String helper = _functionSource(
      source,
      'function _fushiBlockImageUrl(target)',
      'function _gestureEnd',
    );
    // Raster <img> path preserved.
    expect(helper, contains("target.tagName === 'IMG'"));
    // SVG cover path: find the wrapped block svg and resolve its <image> href
    // (xlink:href / href) against document.baseURI to an absolute fushi.local
    // URL that _openImageViewer accepts.
    expect(helper, contains("querySelector('svg.block-img')"));
    expect(helper, contains("getAttribute('xlink:href')"));
    expect(helper, contains('document.baseURI'));

    // The tap branch must route through the helper, not the old IMG-only check.
    // TODO-861④ refactor: the resolved element is bound to `tapEl` (so the blur
    // reveal can run before zoom), then passed to the shared resolver — same
    // invariant, still elementFromPoint(x, y) -> _fushiBlockImageUrl.
    expect(
      source,
      contains('var tapEl = document.elementFromPoint(x, y);'),
      reason: 'the single-tap branch must resolve via elementFromPoint(x, y)',
    );
    expect(
      source,
      contains('_fushiBlockImageUrl(tapEl)'),
      reason: 'the single-tap branch must use the shared resolver',
    );
  });
}

void _expectSvgPromotion(String js) {
  // The SVG branch must classify large covers as block-img and wrap them in the
  // same centring wrapper used for <img>, gated to skip small gaiji glyphs.
  expect(
    js,
    contains("svg.classList.add('block-img')"),
    reason: 'large <svg><image> covers must become block illustrations',
  );
  expect(js, contains("className = 'block-img-wrapper'"));
  // Size gate reuses the >256px threshold (image attrs or viewBox dims).
  expect(js, contains("getAttribute('viewBox')"));
  expect(
    js,
    contains('gaiji'),
    reason: 'gaiji svgs must be excluded like gaiji <img>',
  );
}
