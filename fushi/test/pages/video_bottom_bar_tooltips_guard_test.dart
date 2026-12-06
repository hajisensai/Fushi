import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'video_fushi_page_source_corpus.dart';

/// Source guard: the shared video bottom transport buttons keep tooltips and
/// i18n keys. media_kit controls are not stable in headless widget tests, so
/// this pins the page structure instead.
void main() {
  final File page = File('lib/src/pages/implementations/video_fushi_page.dart');
  final File baseI18n = File('lib/i18n/strings.i18n.json');
  final File generated = File('lib/i18n/strings.g.dart');

  late String src;
  // TODO-590 batch11：两套 controls 主题（含底栏 _centeredBottomControlBar 委托调用）
  // 已搬到 controls_theme.part.dart，主壳单文件已无这两处委托串，需读合并语料断言。
  // _centeredBottomControlBar / _buildBottomSlotButton / _seekLabelButton /
  // _plainSlotButton 仍在主壳，下面基于它们的切片守卫继续读单文件 src。
  late String corpus;
  late String i18nSrc;
  late String genSrc;
  setUpAll(() {
    expect(page.existsSync(), isTrue, reason: 'video page source must exist');
    expect(baseI18n.existsSync(), isTrue, reason: 'base i18n file must exist');
    expect(generated.existsSync(), isTrue, reason: 'strings.g.dart must exist');
    src = page.readAsStringSync();
    corpus = readVideoFushiSource();
    i18nSrc = baseI18n.readAsStringSync();
    genSrc = generated.readAsStringSync();
  });

  String bottomBarHelper() {
    final int start = src.indexOf('Widget _centeredBottomControlBar(');
    expect(
      start,
      greaterThanOrEqualTo(0),
      reason: 'shared bottom bar helper must exist',
    );
    final int end = src.indexOf('Widget _seekLabelButton(', start);
    expect(
      end,
      greaterThan(start),
      reason: '_centeredBottomControlBar should close normally',
    );
    return src.substring(start, end);
  }

  String bottomSlotButtonBuilder() {
    final int start = src.indexOf('Widget _buildBottomSlotButton(');
    expect(
      start,
      greaterThanOrEqualTo(0),
      reason: 'bottom slot button builder must exist',
    );
    final int end = src.indexOf('Widget _plainSlotButton(', start);
    expect(
      end,
      greaterThan(start),
      reason: '_buildBottomSlotButton should close normally',
    );
    return src.substring(start, end);
  }

  const List<String> tooltipKeys = <String>[
    'video_bottom_seek_back',
    'video_bottom_prev_cue',
    'video_bottom_play_pause',
    'video_bottom_next_cue',
    'video_bottom_seek_forward',
  ];

  test('shared bottom transport buttons have tooltips', () {
    final String bar = bottomBarHelper();
    final String slotButtons = bottomSlotButtonBuilder();

    for (final String key in <String>[
      'video_bottom_prev_cue',
      'video_bottom_play_pause',
      'video_bottom_next_cue',
    ]) {
      expect(
        slotButtons.contains('Tooltip(') &&
            slotButtons.contains('message: t.$key'),
        isTrue,
        reason: 'bottom transport should include Tooltip(message: t.$key)',
      );
    }
    expect(
      'Tooltip('.allMatches(slotButtons).length,
      greaterThanOrEqualTo(3),
      reason: 'previous/play/next cue buttons each need a Tooltip',
    );
    // 短 / 长步进四颗 seek 键的 tooltip 都走 _videoControlItemTooltip（带当前配置的
    // 秒数：短步进 seekSeconds、长步进 longSeekSeconds），不再写死「10 秒」。
    expect(
      'tooltip: _videoControlItemTooltip(item)'.allMatches(slotButtons).length,
      1,
      reason:
          'each seek button should pass its dynamic tooltip to '
          '_seekLabelButton',
    );
    // 旧的写死「10 秒」文案键（video_bottom_seek_back / forward）不再出现在底栏。
    expect(
      RegExp(
        r't\.video_bottom_seek_(back|forward)(?!_seconds_label)',
      ).hasMatch(slotButtons),
      isFalse,
    );
    expect(
      bar.contains('VideoControlSlot.bottomCenter'),
      isTrue,
      reason: 'shared bar should render transport buttons from bottomCenter',
    );
  });

  test('desktop and mobile bottom bars both delegate to the shared helper', () {
    // TODO-590 batch11：两套 controls 主题的底栏委托串已搬到 controls_theme.part.dart，
    // 改读合并语料；CRLF 已在 readVideoFushiSource 内归一为 LF，行内字面量按 LF 写。
    // 去空白再比：PR #1596 给这两处包了 `if (_controlsDensity.showBottomButtonBar)`，
    // 缩进变了；守的是「委托给共享 helper」这条，不是缩进。2026-10-05 M3E 重做在
    // Expanded 与 helper 之间夹了一层显隐位移（VideoM3eChromeSlide），故只钉
    // 「helper 作为 child 出现且各一次」。
    // 两套主题的底栏都经 chrome 契约（[_VideoChromeSkin.bottomButtonBar]）取，M3E
    // 的按钮行（[_m3eBottomButtonBar]）把 desktop 原样传给共享 helper。
    final String flat = corpus.replaceAll(RegExp(r'\s+'), '');
    expect(
      '...skin.bottomButtonBar(this,controller,layout,desktop:true)'
          .allMatches(flat)
          .length,
      1,
      reason: 'desktop bottom bar should use the shared helper',
    );
    expect(
      '...skin.bottomButtonBar(this,controller,layout,desktop:false)'
          .allMatches(flat)
          .length,
      1,
      reason: 'mobile bottom bar should use the shared helper',
    );
    expect(
      'child:_centeredBottomControlBar(controller,desktop:desktop)'
          .allMatches(flat)
          .length,
      1,
    );
  });

  test('bottom tooltip i18n keys exist in base and generated files', () {
    for (final String key in tooltipKeys) {
      expect(
        i18nSrc.contains('"$key"'),
        isTrue,
        reason: 'strings.i18n.json missing key $key',
      );
      expect(
        genSrc.contains('String get $key'),
        isTrue,
        reason: 'strings.g.dart missing getter $key',
      );
    }
  });
}
