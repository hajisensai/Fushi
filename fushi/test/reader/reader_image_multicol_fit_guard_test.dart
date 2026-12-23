import 'package:test/test.dart';
import '../helpers/reader_engine_sources.dart';

/// BUG-679 (TODO-1285) 源码守卫：分页多列(pageColumns>=2)时整页插图必须收进**子列**，
/// 不得按整 content-box 撑开越界盖住相邻列正文。根因是图片 max 约束过去恒用整
/// content-box（`cs.w`/`cs.h`）；修复引入共享 helper `fushiReader._imageMaxBox()`，turn 轴
/// 图片 max 改读浏览器 used 子列宽 `getComputedStyle(document.body).columnWidth`（与
/// getScrollContext 同一真值），并仅在真多列时夹取。真实渲染由本机 headless 守卫
/// `tool/reader_pitch_headless/image_multicol_fit_probe.mjs` 验（CI 跑不到真 WebView），
/// 这里锁 JS 布线不回退。
void main() {
  late String source;

  setUpAll(() {
    source = readReaderSources(
      dart: const <String>['lib/src/reader/reader_pagination_scripts.dart'],
      engine: const <String>['core', 'mode_paginated', 'mode_continuous'],
    );
  });

  test(
    '_imageMaxBox helper exists (shared, single source of image max sizing)',
    () {
      expect(
        source.contains('_imageMaxBox: function()'),
        isTrue,
        reason: '图片 max 尺寸必须集中在共享 _imageMaxBox helper，避免多处漂移',
      );
    },
  );

  test(
    '_imageMaxBox derives the turn axis from used sub-column columnWidth',
    () {
      expect(
        source.contains('getComputedStyle(document.body).columnWidth'),
        isTrue,
        reason:
            'turn 轴图片 max 必须读浏览器 used 子列宽（与 getScrollContext 同一真值），'
            '否则多列时插图按整 content-box 撑开越界',
      );
    },
  );

  test(
    'sub-column clamp is gated on genuine multi-column (usedColW < turnFull - 1)',
    () {
      expect(
        source.contains('usedColW < turnFull - 1'),
        isTrue,
        reason:
            '仅当 used 子列明显窄于整 turn 轴（真 pageColumns>=2）才夹取；'
            '单列/连续/VN 必须回退整 content-box，保零回归',
      );
    },
  );

  test('图片上限只有一个写入口，值一律取自 _imageMaxBox', () {
    // 写入口是 core 的 R.imageBox（mode 文件里不得直接写变量）；
    // 分页 / 连续各处只经 _resetImageMaxVars 走 _imageMaxBox()，不得自己算整 content-box。
    expect(
      "setProperty('--fushi-image-max-width'".allMatches(source).length,
      lessThanOrEqualTo(1),
      reason: '除 R.imageBox 之外还有别处直接写图片 max-width',
    );
    expect(source, contains('R.imageBox.set(this._imageMaxBox());'));
    expect(
      'R.imageBox.set('.allMatches(source).length,
      1,
      reason: '分页 / 连续 shell 只有 _resetImageMaxVars 一处写入',
    );
    expect(
      'this._resetImageMaxVars();'.allMatches(source).length,
      greaterThanOrEqualTo(4),
      reason: '分页/连续 initialize+updatePageSize 至少 4 处重算图片上限',
    );
  });

  test(
    'legacy full-content-box image sizing is gone (no bare cs.w*ratio at var sites)',
    () {
      expect(
        source.contains(
          "setProperty('--fushi-image-max-width', Math.max(1, Math.floor(cs.w",
        ),
        isFalse,
        reason: '旧的整 content-box `cs.w * ratio` 直接喂图片 max-width 会在多列越界，必须移除',
      );
    },
  );
}
