// 主机侧沉浸制卡（`_mineImmersion`：浏览器扩展 /api/mine、手机遥控、网页视频页、app 内浏览器）
// 必须按本次覆盖项（「高级制卡」/ 制卡按钮方案）出卡。BUG-6160 附带：此前这里从不读覆盖项，
// 「不要图片 / 不要音频」在这些入口上一律不生效。
//
// 守的是「这一类」：`_mineImmersion` 里**每一处**造落卡请求的地方（YouTube / bilibili 的
// `ImmersionMiningRequest(`、Netflix / 通用兜底的 `buildImmersionRequest(`）都要带上
// 覆盖项解析口的结果；以后再加一条分支漏了，这里数目对不上就红。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

void main() {
  test('_mineImmersion 的每一处落卡请求都带不要音频 / 不要图片 / 打码', () {
    final String src = maskComments(
      File(
        'lib/src/sync/sync_host_assembly/host_remote_lookup_service.part.dart',
      ).readAsStringSync(),
    );
    final int start = src.indexOf('Future<RemoteMineResult> _mineImmersion(');
    expect(start, greaterThan(0), reason: '_mineImmersion 改名了？守卫锚点失效。');
    final int end = src.indexOf('void recordHistory(', start);
    expect(end, greaterThan(start));
    final String body = src.substring(start, end);

    expect(
      body,
      contains('MiningRequestOverrides.readFrom(payload.fields)'),
      reason: '覆盖项随制卡字段来，必须在入口读一次。',
    );
    expect(body, contains('resolveVideoMiningMediaChoice('));

    final int requests =
        'ImmersionMiningRequest('.allMatches(body).length +
        'buildImmersionRequest('.allMatches(body).length;
    expect(
      requests,
      greaterThanOrEqualTo(3),
      reason: 'YouTube / bilibili / 兜底',
    );
    for (final String field in <String>[
      'omitAudio: media.omitAudio',
      'omitCover: media.omitCover',
      'coverMosaic: media.coverMosaic',
    ]) {
      expect(
        field.allMatches(body).length,
        requests,
        reason: '每一处落卡请求都要带 `$field`（漏一处 = 那条分支不认覆盖项）。',
      );
    }
  });
}
