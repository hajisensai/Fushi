import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/dictionary/effective_lookup_size.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_layer.dart';
import 'package:fushi/src/pages/implementations/dictionary_popup_webview.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';

import '../widgets/widget_test_helpers.dart';
import '../helpers/memory_prefs.dart';

/// BUG-826：查词弹窗顶栏（Flutter chrome）在窄宽时按钮重叠。
///
/// 旧实现把左端 A−/A+、**全宽居中**的 [headerWidget]（音频控制）、右端关闭三组用 [Stack]
/// 各自 [Align] 叠在同一水平带上——弹窗收窄到 [kLookupPopupMinWidth](250) 或 UI 缩放放大
/// 时，居中的音频行向两侧张开压到 A−/A+ 与关闭按钮上（重叠即设计）。修复分两处：
/// - [DictionaryPopupLayer] 顶栏改成一条 [Row]：左右按钮簇钉两端，header 夹在中段
///   [Expanded]/[Center] 的**有界宽度**里居中，Row 顺序排布天然不重叠；
/// - 音频行内部用 [FittedBox]`(scaleDown)` + `mainAxisSize.min`，窄宽下等比缩小不裁切。
void main() {
  // 页面 / 弹窗读来源偏好：每条用例接一份内存库（生产由库会话接上）。
  declareMemoryMediaSourceDb();
  // 模拟 reader 音频行：固定尺寸按钮 + 内部 FittedBox 收缩（与生产 header 同结构）。
  Widget shrinkableHeader() => const FittedBox(
    fit: BoxFit.scaleDown,
    child: SizedBox(
      key: Key('test-popup-header'),
      height: 40,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox(width: 48, child: Icon(Icons.star_border)),
          SizedBox(width: 48, child: Icon(Icons.replay)),
          SizedBox(width: 48, child: Icon(Icons.play_arrow)),
          SizedBox(width: 48, child: Icon(Icons.play_circle_outline)),
        ],
      ),
    ),
  );

  Future<void> pumpLayer(
    WidgetTester tester,
    double width, {
    Widget? header,
    double topBarScale = 1.0,
  }) async {
    await tester.pumpWidget(
      buildTestApp(
        Align(
          // 左上钉死，让 widget 屏幕坐标从 (0,0) 起，绝对边界断言可用。
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            height: 240,
            child: DictionaryPopupLayer(
              result: null,
              isSearching: false,
              webViewKey: GlobalKey<DictionaryPopupWebViewState>(),
              headerWidget: header ?? shrinkableHeader(),
              topBarScale: topBarScale,
              onClose: () {},
              onDismiss: () {},
              onTextSelected: (text, rect, _, __) {},
              onLinkClick: (query, rect) {},
              onMineEntry: (fields) async => const MinePopupResult(),
              onDuplicateCheck: (expression, reading, _) async => false,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('narrow popup top bar keeps font buttons, header and close from '
      'overlapping (BUG-826)', (WidgetTester tester) async {
    // 最窄合法宽度（弹窗尺寸下限）——旧 Stack 在此宽必重叠。
    await pumpLayer(tester, kLookupPopupMinWidth);

    // header 内部 FittedBox 收缩，绝不横向溢出/裁切（无 RenderFlex overflow）。
    expect(tester.takeException(), isNull);

    Rect rectOf(Finder finder) {
      expect(finder, findsOneWidget, reason: '守卫需要唯一命中：$finder');
      return tester.getRect(finder);
    }

    // 2026-10 体验优化：窄宽（< kDictionaryPopupTopBarCompactWidth）下 A−/A+/AI
    // 收进「⋯」溢出菜单，左簇只剩一颗溢出按钮；原断言「A−/A+ 在 header 左侧」
    // 改为断言溢出按钮在 header 左侧（不重叠判据不变）。
    expect(find.byIcon(Icons.text_decrease), findsNothing);
    expect(find.byIcon(Icons.text_increase), findsNothing);
    final Rect overflow = rectOf(
      find.byKey(const ValueKey<String>('popup_topbar_overflow')),
    );
    final Rect close = rectOf(find.byIcon(Icons.close));
    final Rect header = rectOf(find.byKey(const Key('test-popup-header')));

    // 左簇（溢出按钮）在 header 左侧、右端关闭在 header 右侧——三者不水平重叠。
    expect(
      overflow.right,
      lessThanOrEqualTo(header.left + 0.5),
      reason: '左簇不得压到居中 header（BUG-826 重叠）。',
    );
    expect(
      header.right,
      lessThanOrEqualTo(close.left + 0.5),
      reason: '居中 header 不得压到右端关闭按钮（BUG-826 重叠）。',
    );

    // header 收缩后仍在弹窗宽度内（未越界）。
    expect(header.left, greaterThanOrEqualTo(-0.5));
    expect(header.right, lessThanOrEqualTo(kLookupPopupMinWidth + 0.5));
  });

  testWidgets('wide popup keeps A-/A+ inline; narrow popup menu still zooms '
      '(2026-10 overflow)', (WidgetTester tester) async {
    await pumpLayer(tester, kDictionaryPopupTopBarCompactWidth + 40);
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.text_decrease), findsOneWidget);
    expect(find.byIcon(Icons.text_increase), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('popup_topbar_overflow')),
      findsNothing,
    );

    // 窄宽：菜单里能找到 A−/A+ 两项（WebView 未挂载时点了安全 no-op）。
    await pumpLayer(tester, kLookupPopupMinWidth);
    // result=null 的层现在画的是「加载中」（FushiDeferredLoading 的无限动画，
    // 不再是假空态「未找到」），pumpAndSettle 永远等不到静止；用有界 pump 走完
    // 菜单的开/关过渡即可。
    Future<void> pumpMenuTransition() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    await tester.tap(
      find.byKey(const ValueKey<String>('popup_topbar_overflow')),
    );
    await pumpMenuTransition();
    expect(find.byIcon(Icons.text_decrease), findsOneWidget);
    expect(find.byIcon(Icons.text_increase), findsOneWidget);
    await tester.tap(find.byIcon(Icons.text_increase));
    await pumpMenuTransition();
    // 选中后菜单关闭（不是点了没反应）。
    expect(find.byIcon(Icons.text_increase), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('top action extent: mobile >= 44, desktop 36 (BUG-3412)', () {
    // BUG-3412：三组按钮统一尺寸靠布局（header 拿两簇之间全部剩余宽）与统一图标
    // 尺寸解决，移动端命中区仍守 44 触控下限，不能为了「变小」收边长。
    expect(
      dictionaryPopupTopActionExtent(mobile: true),
      greaterThanOrEqualTo(44),
    );
    // 桌面保持压缩顶栏的 36（design-2026-08）。
    expect(dictionaryPopupTopActionExtent(mobile: false), 36);
  });

  test('reader audio header shrinks to fit instead of clipping/overlapping '
      '(BUG-826)', () {
    // 源码守卫：reader 音频行必须内部 FittedBox(scaleDown) + mainAxisSize.min，窄宽等比
    // 缩小而非裁切/溢出。弹窗跑真 WebView 无法 headless 全量挂，故锁源码契约。
    final String src = File(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    ).readAsStringSync();
    final int start = src.indexOf('Widget? buildPopupAudioControls()');
    expect(
      start,
      isNonNegative,
      reason: 'buildPopupAudioControls 必须存在（顶栏 header 构建入口）。',
    );
    final int end = src.indexOf('// ── Helpers', start);
    expect(end, greaterThan(start));
    final String fn = src.substring(start, end);

    expect(
      fn.contains('FittedBox('),
      isTrue,
      reason: '音频行须用 FittedBox 在窄宽下等比缩小（BUG-826）。',
    );
    expect(
      fn.contains('fit: BoxFit.scaleDown'),
      isTrue,
      reason: 'FittedBox 须 scaleDown：够宽不放大、太窄才缩（BUG-826）。',
    );
    // M3E（2026-10-06）：音频行落进 [DictionaryPopupToolGroup] 胶囊，其内部 Row 即
    // mainAxisSize.min（有限内在宽），FittedBox 照样量得到。
    expect(
      fn.contains('mainAxisSize: MainAxisSize.min') ||
          fn.contains('DictionaryPopupToolGroup('),
      isTrue,
      reason: '音频行须 mainAxisSize.min，FittedBox 才能量到有限内在宽（BUG-826）。',
    );
  });

  // ── BUG-826 视频端：查词浮层顶栏加到 4 颗动作按钮后的窄宽实测 ──────────────
  //
  // 上面那条锁的是 reader 的源码契约，用的 header 语料是 4×48 的 SizedBox。视频端
  // 用的是真 [FushiIconButton]（icon 20 + 默认 padding gap 8 ×2 = **36px/颗**），
  // 尺寸不同、算术也不同：中段可用宽 = 弹窗宽 − 108（左 A−/A+ 各 36 + 右关闭 36），
  // 4 颗 = 144，弹窗宽下限 [kLookupPopupMinWidth] = 250 ⇒ 142 < 144。
  //
  // 这里用**真按钮**跑正反两面：不包 FittedBox 必 overflow（负向对照证明本条判据真
  // 在工作，不是恒绿），包了必不 overflow。
  //
  // 2026-10 体验优化后窄宽左簇收成一颗「⋯」（36），中段可用宽 = 250 − 72 = 178，
  // 4 颗（144）已放得下、裸 Row 不再溢出——负向对照失去意义。改用 5 颗（180 > 178）
  // 保持「裸 Row 必溢出、FittedBox 必不溢出」这对判据；生产视频 header 的按钮数
  // 只会更少，正向断言覆盖面不变。生产侧真的走了 FittedBox 这条结构，由
  // `test/pages/video_popup_cue_actions_guard_test.dart` 的源码扫描钉住。
  Widget realIconButtons() => Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: <Widget>[
      for (final IconData icon in <IconData>[
        Icons.replay,
        Icons.play_arrow,
        Icons.content_copy_outlined,
        Icons.star_border,
        Icons.skip_next,
      ])
        FushiIconButton(icon: icon, tooltip: 'action', size: 20, onTap: () {}),
    ],
  );

  testWidgets(
    'video popup header with four real icon buttons does not overflow at '
    'min popup width (BUG-826)',
    (WidgetTester tester) async {
      // 负向对照：裸 Row（生产代码修复前的形态）在下限宽必 RenderFlex overflow。
      await pumpLayer(
        tester,
        kLookupPopupMinWidth,
        header: Container(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: realIconButtons(),
        ),
      );
      final Object? bare = tester.takeException();
      expect(
        bare,
        isNotNull,
        reason:
            '负向对照失效：裸 Row 在最窄弹窗竟没溢出，说明这条判据已量不到真实尺寸，'
            '正向断言随之变成恒绿。请复核 FushiIconButton 尺寸或顶栏左右簇宽度。',
      );
      expect('$bare', contains('overflowed'));

      // 正向：包 FittedBox(scaleDown) + mainAxisSize.min 后等比缩小，零溢出。
      await pumpLayer(
        tester,
        kLookupPopupMinWidth,
        header: Container(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: FittedBox(fit: BoxFit.scaleDown, child: realIconButtons()),
        ),
      );
      expect(
        tester.takeException(),
        isNull,
        reason: 'FittedBox(scaleDown) 必须把按钮行缩到有界宽内，绝不横向溢出/裁切。',
      );
    },
  );

  // ── 用户 10-09：顶栏中间的收藏按钮没居中 / 比两侧小 / 不随缩放 ─────────────────
  //
  // 旧实现把 header 放进「左簇与右簇之间的剩余宽度」里居中：左簇（A−/A+ 两颗）比右簇
  // （关闭一颗）宽，header 中心就整体偏右。现在 header 相对整条顶栏居中。
  testWidgets('header is centred on the whole top bar, not on the leftover gap '
      '(user 10-09)', (WidgetTester tester) async {
    const double width = 520;
    await pumpLayer(tester, width);
    expect(tester.takeException(), isNull);
    final Rect header = tester.getRect(
      find.byKey(const Key('test-popup-header')),
    );
    expect(
      header.center.dx,
      moreOrLessEquals(width / 2, epsilon: 0.5),
      reason: 'header 中心必须落在顶栏中线上（旧实现偏右半个按钮）',
    );
    // 不重叠不变式（BUG-826）仍成立。
    final Rect zoomIn = tester.getRect(find.byIcon(Icons.text_increase));
    final Rect close = tester.getRect(find.byIcon(Icons.close));
    expect(zoomIn.right, lessThanOrEqualTo(header.left + 0.5));
    expect(header.right, lessThanOrEqualTo(close.left + 0.5));
  });

  testWidgets('top bar scales with the dictionary zoom (user 10-09)', (
    WidgetTester tester,
  ) async {
    const double width = 520;
    await pumpLayer(tester, width);
    final Size closeAt1 = tester.getRect(find.byIcon(Icons.close)).size;
    final Rect headerAt1 = tester.getRect(
      find.byKey(const Key('test-popup-header')),
    );

    await pumpLayer(tester, width, topBarScale: 1.25);
    expect(tester.takeException(), isNull);
    final Size closeAt125 = tester.getRect(find.byIcon(Icons.close)).size;
    final Rect headerAt125 = tester.getRect(
      find.byKey(const Key('test-popup-header')),
    );
    expect(
      closeAt125.width,
      moreOrLessEquals(closeAt1.width * 1.25, epsilon: 0.5),
    );
    expect(
      headerAt125.height,
      moreOrLessEquals(headerAt1.height * 1.25, epsilon: 0.5),
    );
    // 缩放后仍居中、不越界。
    expect(headerAt125.center.dx, moreOrLessEquals(width / 2, epsilon: 0.5));
    final Rect closeRect = tester.getRect(find.byIcon(Icons.close));
    expect(closeRect.right, lessThanOrEqualTo(width + 0.5));
  });

  test('top bar scale follows UI scale × dictionary font size, clamped', () {
    expect(
      dictionaryPopupTopBarScale(appUiScale: 1, dictionaryFontSize: 16),
      1.0,
    );
    expect(
      dictionaryPopupTopBarScale(appUiScale: 1, dictionaryFontSize: 20),
      1.25,
    );
    expect(
      dictionaryPopupTopBarScale(appUiScale: 1, dictionaryFontSize: 8),
      0.8,
    );
    expect(
      dictionaryPopupTopBarScale(appUiScale: 2, dictionaryFontSize: 40),
      1.5,
    );
    expect(
      dictionaryPopupTopBarScale(appUiScale: 1, dictionaryFontSize: double.nan),
      1.0,
    );
  });

  test('reader / video popup header buttons share the top-bar hit box '
      '(user 10-09)', () {
    // 源码守卫：中段 header 的按钮必须用 dictionaryPopupTopActionConstraints()，
    // 与左右簇同一个命中盒；reader header 不再自己套 ReaderChromeScaler（只缩中段、
    // 不缩两侧 = 中间按钮与两侧大小不一）。
    final String reader = File(
      'lib/src/pages/implementations/reader_fushi_page.dart',
    ).readAsStringSync();
    final int start = reader.indexOf('Widget? buildPopupAudioControls()');
    final String fn = reader.substring(
      start,
      reader.indexOf('// ── Helpers', start),
    );
    expect(fn.contains('dictionaryPopupTopActionConstraints()'), isTrue);
    expect(fn.contains('ReaderChromeScaler('), isFalse);
    final String video = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    ).readAsStringSync();
    final int vs = video.indexOf('Widget? buildPopupHeaderFor(int index)');
    final String vfn = video.substring(vs, video.indexOf('/// 关闭查词浮层栈中第', vs));
    expect(vfn.contains('dictionaryPopupTopActionConstraints()'), isTrue);
  });
}
