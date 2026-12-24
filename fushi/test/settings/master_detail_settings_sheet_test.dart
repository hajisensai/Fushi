import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 守卫：阅读器与视频两张「快速设置」sheet 的外壳骨架已抽到共享
/// `FushiMasterDetailSettingsSheet`（TODO-583，零行为变化）。锁住下沉的骨架字符串
/// （PopScope + FushiModalSheetFrame + 几何判据 + 窄窗 SingleChildScrollView +
/// AnimatedSize）以及返回页头 `FushiSettingsSubPageHeader` 仍在共享文件里，防回潮。
void main() {
  final DartSource ast = DartSource.library(
    'lib/src/settings/master_detail_settings_sheet.dart',
  );

  test('shared sheet exposes both extracted widgets', () {
    expect(ast.typeDeclaration('FushiSettingsSubPageHeader'), isNotNull);
    expect(ast.typeDeclaration('FushiMasterDetailSettingsSheet'), isNotNull);
  });

  test('master-detail shell owns the modal sheet chrome skeleton', () {
    final String shell = ast.typeCode('FushiMasterDetailSettingsSheet');

    // 外壳骨架（从两张 sheet 下沉，BUG-096 同源）。
    expect(shell, contains('PopScope('));
    expect(shell, contains('canPop: !subPageActive || isWide'));
    expect(shell, contains('FushiModalSheetFrame('));
    expect(shell, contains('maxHeightFactor: maxHeightFactor'));
    expect(shell, contains('scrollable: false'));
    expect(shell, contains('LayoutBuilder('));
    // 确定性几何判据：宽且高都 >= 共享阈值常量才进宽窗（与书籍/视频原判据等价）。
    expect(
      shell,
      contains('constraints.maxWidth >= kFushiSettingsWideThreshold'),
    );
    expect(
      shell,
      contains('constraints.maxHeight >= kFushiSettingsWideMinHeight'),
    );
    // 宽/窄分发：宽窗交给调用方 wideBuilder（两边发散），窄窗在外壳包
    // SingleChildScrollView + FushiAnimatedSize（FushiMotion.short / topCenter）。
    expect(shell, contains('return wideBuilder(context, constraints);'));
    expect(shell, contains('SingleChildScrollView('));
    expect(shell, contains('key: narrowKey()'));
    expect(shell, contains('padding: narrowPadding(context, constraints)'));
    expect(shell, contains('FushiAnimatedSize('));
    expect(
      shell,
      contains('duration: fushiMotionDuration(context, FushiMotion.short)'),
    );
    expect(shell, contains('alignment: Alignment.topCenter'));
    expect(shell, contains('child: narrowChild(context, constraints)'));
    // 几何判定结果回写给调用方，供 PopScope.canPop 下一帧读取。
    expect(shell, contains('onWideChanged(wide)'));

    // 默认 maxHeightFactor 0.80（两张 sheet 原值）。
    expect(shell, contains('this.maxHeightFactor = 0.80'));
  });

  test('extracted sub-page back header uses the shared chrome', () {
    final String header = ast.typeCode('FushiSettingsSubPageHeader');
    // 标题用主题 titleMedium（不写死字号）。
    expect(header, contains('Theme.of(context).textTheme.titleMedium'));
    expect(header, isNot(contains('fontSize: 17')));
    // 返回按钮只有共享 FushiIconButton 一种：原来按隐藏 Cupertino 设计系统分出的
    // CupertinoButton + navTitleTextStyle 分支已随该设计系统整删。
    expect(header, contains('FushiIconButton('));
    expect(header, isNot(contains('CupertinoButton(')));
    expect(header, isNot(contains('navTitleTextStyle')));
    expect(header, isNot(contains('return IconButton(')));
    expect(header, contains('overflow: TextOverflow.ellipsis'));
  });
}
