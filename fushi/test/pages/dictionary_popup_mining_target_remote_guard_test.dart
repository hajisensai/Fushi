// 「制卡目标」切换键（#fiwDIpFep7）只在卡片落在本机时出现：查词结果来自别的设备
// （手机遥控电脑制卡，`popupResourceSource` 非 null）时卡片用那台设备的 Anki 配置，
// 本机切配置 / 牌组对卡片不起作用，键不该出现。两条 PR 各自都对，合在一起才出这个
// 语义冲突（#2083 × #2109），这里把判据钉住。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  test('查词 mixin：结果来自别的设备时不显示制卡目标切换键', () {
    final DartSource mixin = DartSource.library(
      'lib/src/pages/implementations/dictionary_page_mixin.dart',
    );
    final Expression layer = callsNamed(
      mixin.body('_buildNestedPopupLayerFor'),
      'DictionaryPopupLayer',
    ).single;
    final Expression visible = namedArgumentOf(
      layer,
      'showMiningTargetSwitch',
    )!;
    expect(
      sameCode(
        visible.toSource(),
        'mixinAppModel.moduleVisibility.isEnabled(ModuleId.cardCreation) && popupResourceSource == null',
      ),
      isTrue,
      reason: '远端结果使用远端的 Anki 配置，本机切换对卡片不起作用',
    );
  });

  test('手机遥控页确实把结果标成来自别的设备（判据有真宿主）', () {
    final DartSource remote = DartSource.library(
      'lib/src/pages/implementations/video_remote_page.dart',
    );
    final MethodDeclaration getter =
        remote.declaration('popupResourceSource') as MethodDeclaration;
    expect(getter.isGetter, isTrue);
    expect(getter.returnType?.toSource(), 'DictionaryPopupResourceSource?');
    expect(
      remote.arrowExpression('popupResourceSource').toSource(),
      '_resources',
    );
  });
}
