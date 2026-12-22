import 'dart:io';

import 'package:test/test.dart';

/// BUG-553 源码守卫：字幕盒的 tap 命中必须**按字符矩形门控竞技场**，不得回退到无条件
/// 收下所有 tap 的整片 GestureDetector。
///
/// 根因：字幕 overlay（[Positioned.fill]）盖在 media_kit `AdaptiveVideoControls` 之上；
/// 旧实现用整片 translucent GestureDetector 包字幕盒，任何落在盒内的 tap 都无条件加入
/// 手势竞技场、赢下裁决，连字符间空白的 tap 也 reject 掉 media_kit 的 show-controls
/// onTap。移动端无 hover 兜底 → 有字幕在屏时点画面唤不出控制条。
///
/// 修复：tap 识别器只在按下点命中字符时才收指针、进竞技场，并保留整片 translucent 命中
/// 语义（media_kit 仍在命中路径 / hover 透传不回归，BUG-198）。识别器整层一份
/// （`SubtitleLookupGestureLayer`），不挂在随字幕增减的字幕盒上；手势行为由
/// `test/pages/video_subtitle_lookup_trigger_test.dart` 覆盖。
void main() {
  final File src = File('lib/src/media/video/video_subtitle_overlay.dart');

  late String code;
  setUpAll(() {
    expect(
      src.existsSync(),
      isTrue,
      reason: 'video_subtitle_overlay.dart 必须存在',
    );
    code = src.readAsStringSync().replaceAll('\r\n', '\n');
  });

  test('字符点击走整层一份的门控识别器：未命中字不收指针', () {
    final String layer = File(
      'lib/src/media/video/subtitle_touch_lookup.dart',
    ).readAsStringSync().replaceAll('\r\n', '\n');
    expect(
      layer,
      contains(
        'class _SubtitleLookupTapRecognizer extends TapGestureRecognizer',
      ),
    );
    expect(
      layer,
      contains('if (_candidate == null) return false;'),
      reason: 'BUG-553：按下点不在字上必须拒收指针（让 media_kit 竞技场胜出）',
    );
    expect(
      layer,
      contains('behavior: HitTestBehavior.translucent,'),
      reason: 'translucent 命中语义不得改变（否则 BUG-198 hover 回归）',
    );
    // 识别器在随字幕增减的内容之外；字幕盒上只留字的命中区。
    expect(code, contains('return SubtitleLookupGestureLayer('));
    expect(code, contains('content = SubtitleGlyphHitArea('));
    expect(code, isNot(contains('box = GestureDetector(')));
    expect(code, isNot(contains('RawGestureDetector(')));
  });
}
