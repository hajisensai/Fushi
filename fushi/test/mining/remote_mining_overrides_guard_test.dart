// 沉浸制卡（`mineImmersionPayload`：浏览器扩展 /api/mine、手机遥控、网页视频页经主机制卡，
// app 内浏览器扩展查词弹窗经本机制卡）必须按本次覆盖项（「高级制卡」/ 制卡按钮方案）出卡。
// BUG-6186 附带：此前这里从不读覆盖项，「不要图片 / 不要音频」在这些入口上一律不生效。
//
// 守的是「这一类」：管线里**每一处**造落卡请求的地方（YouTube / bilibili 的
// `ImmersionMiningRequest(`、Netflix / 通用兜底的 `buildImmersionRequest(`）都要带上
// 覆盖项解析口的结果；以后再加一条分支漏了，这里逐个调用核对就红。
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

void main() {
  test('沉浸制卡管线的每一处落卡请求都带不要音频 / 不要图片 / 打码', () {
    // 按语法树查：注释不是节点，解释这条断链的散文不能把守卫喂绿。
    final FunctionBody body = DartSource.library(
      'lib/src/mining/immersion_payload_mining.dart',
    ).body('mineImmersionPayload');

    expect(
      countExpressions(body, 'MiningRequestOverrides.readFrom(payload.fields)'),
      greaterThan(0),
      reason: '覆盖项随制卡字段来，必须在入口读一次。',
    );
    expect(callsNamed(body, 'resolveVideoMiningMediaChoice'), isNotEmpty);

    final List<Expression> requests = <Expression>[
      ...callsNamed(body, 'ImmersionMiningRequest'),
      ...callsNamed(body, 'buildImmersionRequest'),
    ];
    expect(
      requests.length,
      greaterThanOrEqualTo(3),
      reason: 'YouTube / bilibili / 兜底',
    );
    // 转码前判「哪份媒体不必编码」的那一次也要收到这两项选择（BUG-6981）。
    final List<Expression> omissions = callsNamed(
      body,
      'resolveOmittedMiningMedia',
    );
    for (final (String label, List<Expression> calls)
        in <(String, List<Expression>)>[
          ('omitAudio', <Expression>[...requests, ...omissions]),
          ('omitCover', <Expression>[...requests, ...omissions]),
          ('coverMosaic', requests),
        ]) {
      for (final Expression call in calls) {
        expect(
          namedArgumentOf(call, label)?.toSource(),
          'media.$label',
          reason:
              '每一处落卡请求都要带 `$label: media.$label`'
              '（漏一处 = 那条分支不认覆盖项）：${call.toSource()}',
        );
      }
    }
  });
}
