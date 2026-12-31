// 沉浸制卡（`mineImmersionPayload`：浏览器扩展 /api/mine、手机遥控、网页视频页经主机制卡，
// app 内浏览器扩展查词弹窗经本机制卡）必须按本次覆盖项（「高级制卡」/ 制卡按钮方案）出卡。
// BUG-6186 附带：此前这里从不读覆盖项，「不要图片 / 不要音频」在这些入口上一律不生效。
//
// 守的是「这一类」：管线里**每一处**造落卡请求的地方（YouTube / bilibili 的
// `ImmersionMiningRequest(`、Netflix / 通用兜底的 `buildImmersionRequest(`）都要带上
// 覆盖项解析口的结果；以后再加一条分支漏了，这里数目对不上就红。
import 'package:analyzer/dart/ast/ast.dart' show Expression, FunctionBody;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart'
    show DartSource, callsNamed, namedArgumentOf;

void main() {
  test('沉浸制卡管线的每一处落卡请求都带不要音频 / 不要图片 / 打码', () {
    final DartSource source = DartSource.library(
      'lib/src/mining/immersion_payload_mining.dart',
    );
    // 注释已掩成空白：解释这条断链的散文不能把守卫喂绿。
    final String body = source.declarationCode('mineImmersionPayload');

    expect(
      body,
      contains('MiningRequestOverrides.readFrom(payload.fields)'),
      reason: '覆盖项随制卡字段来，必须在入口读一次。',
    );
    expect(body, contains('resolveVideoMiningMediaChoice('));

    final FunctionBody pipeline = source.body('mineImmersionPayload');
    final List<Expression> requests = <Expression>[
      ...callsNamed(pipeline, 'ImmersionMiningRequest'),
      ...callsNamed(pipeline, 'buildImmersionRequest'),
    ];
    expect(
      requests.length,
      greaterThanOrEqualTo(3),
      reason: 'YouTube / bilibili / 兜底',
    );
    // 转码前判「哪份媒体不必编码」的那一次也要收到这两项选择（BUG-6981）。
    final List<Expression> omissions = callsNamed(
      pipeline,
      'resolveOmittedMiningMedia',
    );
    expect(omissions, isNotEmpty);
    void passes(Expression call, String name) => expect(
      namedArgumentOf(call, name)?.toSource(),
      'media.$name',
      reason: '每一处落卡请求都要带 `$name`（漏一处 = 那条分支不认覆盖项）：$call',
    );
    for (final Expression call in <Expression>[...requests, ...omissions]) {
      passes(call, 'omitAudio');
      passes(call, 'omitCover');
    }
    for (final Expression call in requests) {
      passes(call, 'coverMosaic');
    }
  });
}
