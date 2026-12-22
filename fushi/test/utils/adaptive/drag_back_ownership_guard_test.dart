// tests-for-changes: fushi/lib/**
//
// 「任意处拖动返回」对每一页自动生效，所以要守住的是反面：页面里自己算横向位移的
// 控件必须让拖动返回看得见它。进手势竞技场的（横向列表、滑条、横拖识别器）天然
// 优先；WebView / 平台视图 / 视频纹理 / 文本框 / 单指平移缩放由 `probeDragBack` 按
// 渲染树自动认；剩下唯一看不见的是裸 `Listener(onPointerMove:)` 与手工
// `addPointer`——本守卫要求这类文件里有 `FushiOwnsHorizontalDrag`，或在下表写明
// 为什么不冲突。新增一个自绘手势控件忘了声明，这里就红。
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/scan_scale.dart';
import '../../helpers/source_corpus.dart';

/// 不需要声明的文件 → 理由。
const Map<String, String> _harmless = <String, String>{
  'lib/src/utils/adaptive/fushi_drag_back.dart': '拖动返回本体',
  'lib/src/utils/adaptive/vetoed_back_swipe.dart': '拖动返回的否决路径本体',
  'lib/src/second_screen/panel/companion/modules/companion_module_widgets.dart':
      '只记按下坐标、移出容差就作废，不消费拖动',
  'lib/src/utils/components/fushi_hover_lift.dart': '只旁观悬停，不消费拖动',
  'lib/src/utils/components/fushi_press_scale.dart': '只旁观按压，不消费拖动',
  'lib/src/utils/components/glass/fushi_glass_toggles.dart':
      '只旁观指针画高光，拖动本身走横拖识别器',
  'lib/src/utils/components/fushi_material_components.dart':
      '日志框选区跟踪，文本选择自己进竞技场',
  'lib/src/utils/components/fushi_sliver_reorderable_list.dart':
      '重排识别器进竞技场，长按 / 把手起拖',
  'lib/src/utils/adaptive/nav_overflow/nav_dial_bar.dart':
      '主导航底栏，在首页首路由里，首路由不响应拖动返回',
  'lib/src/pages/implementations/home_widget_grid.dart':
      '首页首路由里的组件网格，且编辑拖动用抢先识别器',
  'lib/src/pages/implementations/library_layout/library_grid_zoom.dart':
      '只看双指缩放，第二根手指落下时拖动返回已放弃',
  'lib/src/pages/implementations/srs/srs_card_face.dart':
      '只记落点，所在的 SrsReviewPage 已声明；卡面 WebView 另由渲染树判定',
  'lib/src/media/music/lyrics/visualizer/modes/monet/monet_visualizer.dart':
      '只在歌词页内，歌词页继承 BaseSourcePage 已声明',
};

final RegExp _rawDrag = RegExp(r'\bonPointerMove:|\baddPointer\(');

/// 整页自己处理横滑的页面：即使页面里没有裸手势代码也必须声明。
const Map<String, String> _pages = <String, String>{
  'lib/src/pages/base_source_page.dart': 'BaseSourcePage',
  'lib/src/pages/implementations/video_fushi_page.dart': 'VideoFushiPage',
  'lib/src/pages/implementations/web_video_fushi_page.dart':
      'WebVideoFushiPage',
  'lib/src/pages/implementations/fushi_web_browser_page.dart':
      'FushiWebBrowserPage',
  'lib/src/pages/implementations/game_stream_page.dart': 'GameStreamPage',
  'lib/src/pages/implementations/srs/srs_review_page.dart': 'SrsReviewPage',
};

void main() {
  test('自己算横向位移的控件都声明了 FushiOwnsHorizontalDrag', () {
    final List<SourceFile> files = dartSourcesUnder('lib');
    expectScanScale(
      files.length,
      what: 'lib Dart 源文件',
      atLeast: 1200,
      measured: 1547,
    );
    final Set<String> raw = <String>{
      for (final SourceFile f in files)
        if (_rawDrag.hasMatch(f.maskedCode)) f.path,
    };
    final List<String> undeclared = <String>[
      for (final SourceFile f in files)
        if (raw.contains(f.path) &&
            !_harmless.containsKey(f.path) &&
            !f.maskedCode.contains('implements FushiOwnsHorizontalDrag'))
          f.path,
    ];
    expect(
      undeclared,
      isEmpty,
      reason:
          '这些文件用裸指针事件自己处理拖动，「任意处拖动返回」看不见它们。给承载手势的 '
          'widget 加 `implements FushiOwnsHorizontalDrag`；确实不与横拖冲突才登记到 '
          '_harmless 并写理由。',
    );
    expect(
      _harmless.keys.where((String path) => !raw.contains(path)),
      isEmpty,
      reason: '登记表里的文件已不再处理裸指针事件，删掉对应行。',
    );
  });

  test('整页自己处理横滑的页面都声明了', () {
    final Map<String, SourceFile> files = <String, SourceFile>{
      for (final SourceFile f in dartSourcesUnder('lib')) f.path: f,
    };
    for (final MapEntry<String, String> page in _pages.entries) {
      expect(
        files[page.key]?.maskedCode,
        matches(
          RegExp(
            'class ${page.value} extends [\\w<>]+\\s+implements '
            'FushiOwnsHorizontalDrag',
          ),
        ),
        reason: page.value,
      );
    }
  });
}
