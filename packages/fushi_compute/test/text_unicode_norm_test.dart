// NFKC 正规化的原生绑定（ffc_text_nfkc_batch）。
//
// 原生库是硬依赖：找不到库这里直接失败，不 skip。正规化本身与 Unicode 版本钉在
// native/fushi_compute/src/unicode_norm.rs；这里只测绑定（打包、解包、顺序、空项）。
@TestOn('vm')
library;

import 'package:fushi_compute/fushi_compute.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(() {
    expect(
      () => FushiCompute.require(),
      returnsNormally,
      reason: 'set $kFushiComputeLibEnv to the built fushi_compute library',
    );
  });

  test('整批 NFKC，与输入同序，空项保留', () {
    expect(
      UnicodeNormalizer.nfkcBatch(<String>[
        'ＡＢＣ１２３',
        '',
        'ｶﾞｷﾞ',
        '①㍻',
        'é',
        '日本語',
        '😀',
      ]),
      <String>['ABC123', '', 'ガギ', '1平成', 'é', '日本語', '😀'],
    );
  });

  test('单条与空批', () {
    expect(UnicodeNormalizer.nfkc('　ﬁ'), ' fi');
    expect(UnicodeNormalizer.nfkcBatch(const <String>[]), isEmpty);
  });
}
