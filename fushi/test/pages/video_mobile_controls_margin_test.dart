import 'dart:io';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';

import 'video_fushi_page_source_corpus.dart';

/// 源码守卫：移动端视频控制条的进度条 / 按钮条几何不变量，覆盖三个修复：
///
/// 【BUG-184】进度条 / 底部按钮条必须留出底部空间，不落回 media_kit 构造器默认的
/// `bottom: 0`（贴屏幕物理最底）。底部留白 = 基线 + 系统导航栏/手势栏 inset
/// （[_videoBottomSystemInset] 读 viewPadding.bottom）。
///
/// 【BUG-217 / TODO-156】进度条要抬到底部按钮条**上方**，而不是与按钮条同一底部基线
/// 重叠。media_kit 把进度条与按钮条放同一个 bottomCenter Stack、都按 `bottom` 对齐，
/// 进度条 `bottom` 必须 = 按钮条基线 + 按钮条高 + 间距，否则两者落同一基线、按钮压在
/// 进度条上（手机上「按钮没在进度条下面」）。
///
/// 【BUG-218 / TODO-157】进度条触摸热区 / 滑块 / 轨道必须抬高于 media_kit 默认
/// （seekBarContainerHeight=36 / seekBarThumbSize=12.8 / seekBarHeight=2.4），否则手机上
/// 太细难命中、滑不到 / 拖不动。三者随界面缩放（[_videoUiScale]）。
///
/// 用静态扫描守卫，因为真实 [MaterialVideoControls] 渲染依赖 host 平台分流 +
/// VideoController，widget 测试里难稳定复现移动控制条几何。声明、初值、命名实参一律
/// 按语法树取（`test/helpers/dart_decl_ast.dart`）：注释掉的诱饵声明 / 实参不是 AST
/// 节点，不会被当成真值；不再在原文上 `indexOf` 截方法体再 `contains`。
void main() {
  final File page = File('lib/src/pages/implementations/video_fushi_page.dart');

  late DartSource dart;
  late FunctionBody mobileTheme;
  setUpAll(() {
    expect(page.existsSync(), isTrue, reason: '视频页源文件应存在');
    // TODO-590 batch11：_mobileControlsTheme 在 controls_theme.part.dart，主壳 + 全部 part
    // 各自解析、声明查找跨全部文件。
    dart = DartSource.files(videoFushiPageFiles());
    mobileTheme = dart.body('_mobileControlsTheme');
  });

  /// [scope] 里命名实参 `label:` 的值是 `EdgeInsets.only(...)`，返回它的 `bottom:`。
  Expression edgeInsetsBottomOf(AstNode scope, String label) {
    final Expression margin = namedArgumentIn(scope, label);
    expect(
      margin,
      isA<MethodInvocation>().having(
        (MethodInvocation m) => m.toSource(),
        'source',
        startsWith('EdgeInsets.only('),
      ),
      reason:
          '$label 必须显式传 EdgeInsets.only(...)，不落回 media_kit 默认 EdgeInsets.zero',
    );
    final Expression? bottom = namedArgumentsOf(margin)['bottom'];
    expect(bottom, isNotNull, reason: '$label 必须显式给 bottom');
    return bottom!;
  }

  test('移动 controls 主题显式设置 seekBarMargin（不落回贴底默认）', () {
    edgeInsetsBottomOf(mobileTheme, 'seekBarMargin');
  });

  test('按钮条底部留白叠加系统导航栏 inset（BUG-184）', () {
    // bottomButtonBarMargin 的 bottom 来自 _videoBottomChromeBaseline +
    // _videoBottomSystemInset()，保证既有最小基线（隐栏时不贴底），又能避开唤回的
    // 手势/导航条。
    expect(
      edgeInsetsBottomOf(mobileTheme, 'bottomButtonBarMargin').toSource(),
      'bottomChromeInset',
      reason: 'bottomButtonBar 的 bottom 应取统一的 bottomChromeInset',
    );
    final Expression inset = variableInitializerIn(
      mobileTheme,
      'bottomChromeInset',
    );
    expect(
      inset,
      isA<BinaryExpression>().having(
        (BinaryExpression b) => b.operator.lexeme,
        'operator',
        '+',
      ),
      reason: 'bottomChromeInset 应是基线与 inset 的加和',
    );
    expect(
      identifiersIn(inset),
      contains('_videoBottomChromeBaseline'),
      reason: 'bottomChromeInset 应以底部留白基线打底',
    );
    expect(
      countExpressions(inset, '_videoBottomSystemInset()'),
      1,
      reason: 'bottomChromeInset 应叠加系统导航栏/手势栏 inset',
    );
  });

  test('_videoBottomSystemInset 由系统栏真实可见性门控（TODO-658/BUG-383）', () {
    // TODO-658/BUG-383：targetSdk 35 强制 edge-to-edge + 手势导航下，viewPadding.bottom
    // （与 padding.bottom 同源，仅差键盘）即便 immersiveSticky 隐栏仍恒上报手势条高度
    // （引擎 getInsets(systemBars()) 照单全收，Flutter #170640）→ 单读 inset 会把进度条
    // 永久顶高（BUG-370）。故 helper 必须先判 _systemBarsVisible：隐栏归零、可见才取
    // viewPadding.bottom 避让（保 BUG-184「导航栏可见时上移」本意）。
    final Expression helper = dart.arrowExpression('_videoBottomSystemInset');
    expect(
      helper,
      isA<ConditionalExpression>(),
      reason: 'helper 应是「可见 ? viewPadding.bottom : 0」的三元门控',
    );
    final ConditionalExpression gate = helper as ConditionalExpression;
    expect(
      gate.condition.toSource(),
      '_systemBarsVisible',
      reason: '底部系统 inset 必须先判系统栏真实可见性（隐栏归零，根治手势导航顶高）',
    );
    expect(
      gate.thenExpression,
      isA<PropertyAccess>()
          .having(
            (PropertyAccess p) => p.propertyName.name,
            'property',
            'bottom',
          )
          .having(
            (PropertyAccess p) => identifiersIn(p.realTarget),
            'target identifiers',
            contains('viewPadding'),
          ),
      reason: '系统栏可见时仍取 MediaQuery.viewPadding.bottom 避让',
    );
    expect(numericValue(gate.elseExpression), 0, reason: '隐栏时 inset 归零');
  });

  test('系统栏可见性回调注册 + 退页摘除（TODO-658/BUG-383）', () {
    // 真实可见性由 SystemChrome.setSystemUIChangeCallback 喂入：immersiveSticky 隐栏 →
    // false（inset 归零）、上划临时唤回 / 三键导航显示 → true（计入避让）。回调是全局
    // 单例，退页（释放显示认领）必须置 null 避免回调已释放 State。
    final FunctionBody register = dart.body(
      '_registerSystemBarsVisibilityCallback',
    );
    expect(
      nodesOf<MethodInvocation>(register).where(
        (MethodInvocation m) =>
            receiverOf(m)?.toSource() == 'SystemChrome' &&
            m.methodName.name == 'setSystemUIChangeCallback',
      ),
      hasLength(1),
      reason: '应经 setSystemUIChangeCallback 监听系统栏真实可见性',
    );
    expect(
      hasStatement(
        dart.body('initState', owner: '_VideoFushiPageState'),
        '_registerSystemBarsVisibilityCallback();',
      ),
      isTrue,
      reason: 'initState 应注册回调',
    );
    expect(
      countExpressions(
        dart.body('_releaseVideoDisplayClaim'),
        'SystemChrome.setSystemUIChangeCallback(null)',
      ),
      1,
      reason: '退页应摘除全局回调（避免回调已释放 State）',
    );
    // _systemBarsVisible 默认 false：视频页进入即沉浸隐栏，inset 起步归零。
    expect(
      dart.initializer('_systemBarsVisible').toSource(),
      'false',
      reason: '_systemBarsVisible 应默认 false（进入即隐栏）',
    );
  });

  test('底部留白基线常量非零（BUG-184）', () {
    expect(
      numericValue(dart.initializer('_videoBottomChromeBaseline')),
      greaterThan(0),
      reason: '底部留白基线必须非零，否则隐栏时进度条仍贴屏幕最底',
    );
  });

  // ── BUG-217 / TODO-156：进度条抬到按钮条上方 ────────────────────────────

  test('进度条 bottom 偏移含按钮条高（抬到按钮条上方，不与按钮重叠）', () {
    expect(
      edgeInsetsBottomOf(mobileTheme, 'seekBarMargin').toSource(),
      'seekBarBottom',
      reason:
          'seekBarMargin.bottom 应用单独抬高后的 seekBarBottom，'
          '而非与按钮条同基线的 bottomChromeInset',
    );
    // BUG-3062：由与章节刻度 / 暗角 / 胶囊共用的纯函数 videoSeekBarContainerBottom
    // 算（移动端 = 离底基线 + 系统 inset + 浮动抬升 + 按钮行 + 间距），入参仍须带齐
    // 按钮条基线的三项（BUG-184 抬离系统栏）。
    final Expression seekBarBottom = variableInitializerIn(
      mobileTheme,
      'seekBarBottom',
    );
    expect(
      seekBarBottom,
      isA<MethodInvocation>().having(
        (MethodInvocation m) => m.methodName.name,
        'name',
        'videoSeekBarContainerBottom',
      ),
      reason: 'seekBarBottom 与刻度层共用 videoSeekBarContainerBottom',
    );
    final Map<String, Expression> args = namedArgumentsOf(seekBarBottom);
    expect(args['isDesktop']?.toSource(), 'false');
    expect(
      identifiersIn(args['bottomChromeBaseline']!),
      contains('_videoBottomChromeBaseline'),
      reason: 'seekBarBottom 必须以离底基线打底（保留 BUG-184 抬离系统栏）',
    );
    expect(args['bottomSystemInset']?.toSource(), '_videoBottomSystemInset()');
    expect(args['floatingLift']?.toSource(), '_floatingChromeBottomLift');
    expect(
      identifiersIn(args['buttonBarHeight']!),
      contains('_videoButtonBarHeight'),
      reason: 'seekBarBottom 必须叠加按钮条高，进度条才落在按钮条上方（BUG-217 核心）',
    );
    expect(
      identifiersIn(args['seekBarButtonGap']!),
      contains('_videoSeekBarButtonGap'),
      reason: 'seekBarBottom 还应叠加进度条与按钮条间距',
    );
  });

  // ── BUG-218 / TODO-157：触摸热区 / 滑块 / 轨道抬高 ─────────────────────

  test('进度条触摸热区 / 滑块 / 轨道字段接进主题（不是死代码）', () {
    for (final (String field, String getter, String fallback)
        in <(String, String, String)>[
          ('seekBarContainerHeight', '_videoSeekBarContainerHeight', '36'),
          ('seekBarThumbSize', '_videoSeekBarThumbSize', '12.8'),
          ('seekBarHeight', '_videoSeekBarTrackHeight', '2.4'),
        ]) {
      expect(
        identifiersIn(namedArgumentIn(mobileTheme, field)),
        contains(getter),
        reason: '$field 必须接 $getter，否则仍是 media_kit 默认 $fallback',
      );
    }
  });

  test('触摸热区 / 滑块 / 轨道基线抬高于 media_kit 默认（36 / 12.8 / 2.4）', () {
    expect(
      numericValue(dart.initializer('_videoSeekBarContainerHeightBase')),
      greaterThan(36.0),
      reason: '触摸热区基线必须高于 media_kit 默认 36（否则更难命中）',
    );
    expect(
      numericValue(dart.initializer('_videoSeekBarThumbSizeBase')),
      greaterThan(12.8),
      reason: '滑块基线必须高于 media_kit 默认 12.8',
    );
    expect(
      numericValue(dart.initializer('_videoSeekBarTrackHeightBase')),
      greaterThan(2.4),
      reason: '轨道基线必须高于 media_kit 默认 2.4',
    );
  });

  test('触摸热区基线收窄（TODO-971：透明命中带不过大 ≤ 40）', () {
    // fork 把整条 container height 做成可拖 seek 命中区，轨道上方一大片透明命中带
    // 吞掉底部点击。原 52×缩放 过大；收窄到 ≤ 40（仍高于 media_kit 默认 36 保留易
    // 命中），缩短透明命中带。
    expect(
      numericValue(dart.initializer('_videoSeekBarContainerHeightBase')),
      lessThanOrEqualTo(40.0),
      reason: 'TODO-971：触摸热区透明命中带过大会吞掉底部点击，基线须 ≤ 40',
    );
  });

  test('三个 seekBar 尺寸 getter 随界面大小缩放（_videoUiScale）', () {
    for (final String getter in <String>[
      '_videoSeekBarContainerHeight',
      '_videoSeekBarThumbSize',
      '_videoSeekBarTrackHeight',
      '_videoSeekBarButtonGap',
    ]) {
      // arrowExpression 找不到 / 不是箭头体都直接 fail（应定义 getter $getter）。
      expect(
        identifiersIn(dart.arrowExpression(getter)),
        contains('_videoUiScale'),
        reason: '$getter 必须乘 _videoUiScale，随界面大小缩放',
      );
    }
  });
}
