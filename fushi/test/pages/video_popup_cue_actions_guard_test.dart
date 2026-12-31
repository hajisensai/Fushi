import 'package:flutter_test/flutter_test.dart';

import '../helpers/dart_decl_ast.dart';

/// 守卫：视频查词弹窗里归视频页执行的动作（重播本句 / 跳到此句 / 收藏 / 复制原句）。
///
/// 用户诉求：在视频查词浮窗里就能重播/跳转/复制当前那句，不必关掉浮窗再去右侧字幕
/// 列表把那一行找回来。
///
/// 这是**接线守卫**：动作声明了哪些、各自接到哪个 handler、handler 又落到播放器的哪个
/// API。画在哪由 popup.js 按用户排布定（`popup_entry_head_harness.mjs`）；时序逻辑（播到
/// 句尾一次性暂停）由 `test/media/video/video_player_replay_cue_test.dart` 覆盖。
/// 源码扫描的归一化：压掉全部空白，并把 tall-style 拆行补出来的尾随逗号
/// （`,)`）收回 `)`。钉调用形态本身，不钉它当天被 dart format 排成什么样。
String _flat(String v) =>
    v.replaceAll(RegExp(r'\s+'), '').replaceAll(',)', ')');

void main() {
  final DartSource page = DartSource.library(
    'lib/src/pages/implementations/video_fushi_page.dart',
  );
  final String actions = page.bodyCode('_videoPopupHostActions');
  group('查词弹窗：当前字幕句的宿主动作', () {
    test('三个动作都声明，各自接到自己的 handler', () {
      const Map<String, String> wiring = <String, String>{
        'replaySentence': '_replayLookupCue',
        'playFromSentence': '_jumpToLookupCue',
        'favoriteSentence': '_toggleFavoriteSentenceForVideo',
      };
      wiring.forEach((String slot, String handler) {
        expect(
          actions,
          matches(
            RegExp(
              'slot: PopupHeaderButton\\.$slot,'
              r'(?:(?!slot:)[\s\S])*?'
              'onTap: $handler\\b',
            ),
          ),
          reason: '动作 $slot 要声明并接到 $handler',
        );
      });
    });

    test('无锚定 cue 时重播/跳转置灰，而不是留着点了没反应', () {
      expect(actions, contains('final bool hasCue ='));
      expect(
        'enabled: hasCue'.allMatches(actions).length,
        2,
        reason: '重播与跳转都必须按 hasCue 置灰',
      );
    });
  });

  group('动作 handler 落到播放器 API', () {
    test('_replayLookupCue 走 replayCue（一次性句尾暂停），不是裸 seek', () {
      final String body = page.bodyCode('_replayLookupCue');
      expect(
        body.contains('_replayCueOnce(controller, cue)'),
        isTrue,
        reason: '重播走与字幕工作台共用的入口',
      );
      expect(
        page.bodyCode('_replayCueOnce'),
        contains('controller.replayCue(cue)'),
        reason: '重播必须走 replayCue —— 句尾暂停的时序在播放器层',
      );
    });

    test('_jumpToLookupCue 走 skipToCue（与字幕列表行同一入口）', () {
      final String body = page.bodyCode('_jumpToLookupCue');
      expect(
        body.contains('controller.skipToCue('),
        isTrue,
        reason: '跳转必须复用 skipToCue，保持前导余量与 cue-snap 一致',
      );
    });

    test('「复制原句」顶层取整句字幕：优先锚定 cue，无 cue 时回落整句', () {
      final String body = page.bodyCode('_lookupSentenceText');
      expect(body, contains('simultaneousCueText('));
      expect(
        body,
        contains('_lastLookupSentence'),
        reason: '无 cue（无字幕轨 / gap 查词）时必须回落，否则没有原句可复制',
      );
      expect(
        sameCode(
          page.arrowExpression('copySentenceHandlerForLayer').toSource(),
          'index == 0 ? PopupSentenceBridge.copyHandlerOf(_lookupSentenceText)'
          ' : super.copySentenceHandlerForLayer(index, controller)',
        ),
        isTrue,
      );
    });

    test('重播不碰 _playbackHolds（关浮层恢复播放的依据，BUG-072）', () {
      final String body = page.bodyCode('_replayLookupCue');
      expect(
        body.contains('_playbackHolds'),
        isFalse,
        reason: '浮层内试听不得篡改「查词前是否在播」的记录',
      );
    });
  });
}
