import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';
import 'video_fushi_page_source_corpus.dart';
import '../../tool/i18n_source.dart';

/// Source guard: the shared video bottom transport buttons keep tooltips and
/// i18n keys. media_kit controls are not stable in headless widget tests, so
/// this pins the page structure instead.
void main() {
  final DartSource video = DartSource.files(videoFushiPageFiles());
  final File generated = File('lib/i18n/strings.g.dart');

  late String i18nSrc;
  late String genSrc;
  setUpAll(() {
    expect(generated.existsSync(), isTrue, reason: 'strings.g.dart must exist');
    i18nSrc = appI18nText('en');
    genSrc = generated.readAsStringSync();
  });

  const List<String> tooltipKeys = <String>[
    'video_bottom_seek_back',
    'video_bottom_prev_cue',
    'video_bottom_play_pause',
    'video_bottom_next_cue',
    'video_bottom_seek_forward',
  ];

  test('shared bottom transport buttons have tooltips', () {
    final String bar = video.bodyCode('_centeredBottomControlBar');
    final String slotButtons = video.bodyCode('_buildBottomSlotButton');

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
    final String corpus = video.typeCode('_VideoControlsTheme');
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
      expect(i18nSrc.contains('"$key"'), isTrue, reason: 'en missing key $key');
      expect(
        genSrc.contains('String get $key'),
        isTrue,
        reason: 'strings.g.dart missing getter $key',
      );
    }
  });
}
