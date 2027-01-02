import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/video/disc/disc_session_controls.dart';
import 'package:fushi/src/media/video/video_disc_menu.dart';

import '../../helpers/source_guard.dart';

/// #6299（Feedback: hUfXQMwprH）：蓝光菜单按钮动画播放时，`libbluray` 的
/// `bd_user_input(BD_VK_MOUSE_ACTIVATE / BD_VK_ENTER)` 返回 0 表示激活被忽略，
/// 原补丁只把 `< 0` 当失败导致 mpv 与 Dart 误报「已接收」并错误推进 discontinuity。
void main() {
  const String patchPath =
      '../third_party/media_kit_libs_windows_video/patches/'
      'bluray-menu-activation-ignored.patch';

  String snapshotJson({String? lastInputResult, int? lastInputSeq}) {
    final List<String> extra = <String>[
      if (lastInputResult != null) '"last-input-result":"$lastInputResult"',
      if (lastInputSeq != null) '"last-input-seq":$lastInputSeq',
    ];
    final String suffix = extra.isEmpty ? '' : ',${extra.join(',')}';
    return '{"version":2,"disc-type":"bluray","nav-active":true,'
        '"menu-active":true,"menu-domain":true,"menu-call-allowed":true,'
        '"title":0,"playlist":-1,"generation":1,"angle":-1,"position":0.0,'
        '"stable":false,"bdj-detected":false,"bdj-handled":false$suffix}';
  }

  test('libmpv 补丁区分 bd_user_input > 0（已激活）、== 0（被忽略）与 < 0（未接收）', () {
    final File patch = File(patchPath);
    expect(
      patch.existsSync(),
      isTrue,
      reason: '必须提供区分蓝光按钮动画期间激活被忽略的 libmpv 补丁',
    );
    final String text = patch.readAsStringSync();
    expect(text, contains('STREAM_NAV_INPUT_ACTIVATED'));
    expect(text, contains('STREAM_NAV_INPUT_IGNORED'));
    expect(text, contains('STREAM_NAV_INPUT_UNCONSUMED'));
    expect(text, contains('last-input-result'));
    expect(text, contains('last-input-seq'));
    // HDMV 激活返回 0（button_effect_running / !ig_drawn）必须标记为 IGNORED 并提前
    // 返回 STREAM_ERROR，不得执行后续 discontinuity_id++；BD-J 的 0 仍按接收处理。
    expect(text, contains('activates && !b->bdj_detected && input_res == 0'));
    final int ignoredReturn = text.indexOf(
      'b->last_input_result = STREAM_NAV_INPUT_IGNORED;',
    );
    final int discBump = text.indexOf('if (stream_nav_action_activates');
    expect(ignoredReturn, greaterThanOrEqualTo(0));
    expect(discBump, greaterThan(ignoredReturn));

    final String buildScript = File(
      '../tool/bluray/build_libmpv.ps1',
    ).readAsStringSync();
    final int baseNav = buildScript.indexOf(
      r'patches\disc-navigation-state.patch',
    );
    final int animFix = buildScript.indexOf(
      r'patches\bluray-menu-activation-ignored.patch',
    );
    expect(baseNav, greaterThanOrEqualTo(0));
    expect(animFix, greaterThan(baseNav));

    final String forkApply = File(
      '../tool/bluray/forks/apply.sh',
    ).readAsStringSync();
    expect(forkApply, contains('bluray-menu-activation-ignored.patch'));
  });

  test('Dart 导航状态解析与上层点击链路区分 activated / ignored / unconsumed', () {
    final String discMenuDart = compactCode(
      maskComments(
        File('lib/src/media/video/video_disc_menu.dart').readAsStringSync(),
      ),
    );
    expect(discMenuDart, contains('enumVideoDiscInputOutcome'));
    expect(discMenuDart, contains("decoded['last-input-result']"));
    expect(discMenuDart, contains("decoded['last-input-seq']"));
    expect(discMenuDart, contains('resolveVideoDiscInputOutcome('));

    final String sendBody = compactCode(
      maskComments(
        methodBody(
          File(
            'lib/src/media/video/video_disc_menu.part.dart',
          ).readAsStringSync(),
          'Future<VideoDiscInputOutcome> _sendDiscCommand(',
        ),
      ),
    );
    expect(sendBody, contains('resolveVideoDiscInputOutcome('));
    expect(sendBody, contains('VideoDiscInputOutcome.activated'));
    expect(sendBody, contains('VideoDiscInputOutcome.ignored'));
    expect(sendBody, contains('VideoDiscInputOutcome.unconsumed'));

    final String tapBody = compactCode(
      maskComments(
        methodBody(
          File(
            'lib/src/pages/implementations/video_fushi/disc_menu.part.dart',
          ).readAsStringSync(),
          'Future<void> _onDiscSurfaceTap(',
        ),
      ),
    );
    expect(tapBody, contains('VideoDiscInputOutcome.ignored'));
    expect(tapBody, contains('VideoDiscInputOutcome.unconsumed'));
  });

  test(
    'VideoDiscNavigationState.parse 解析 last-input-result 与 last-input-seq',
    () {
      final VideoDiscNavigationState? activated =
          VideoDiscNavigationState.parse(
            snapshotJson(lastInputResult: 'activated', lastInputSeq: 1),
          );
      expect(activated?.lastInputResult, VideoDiscInputOutcome.activated);
      expect(activated?.lastInputSeq, 1);

      final VideoDiscNavigationState? ignored = VideoDiscNavigationState.parse(
        snapshotJson(lastInputResult: 'ignored', lastInputSeq: 2),
      );
      expect(ignored?.lastInputResult, VideoDiscInputOutcome.ignored);
      expect(ignored?.lastInputSeq, 2);

      final VideoDiscNavigationState? unconsumed =
          VideoDiscNavigationState.parse(
            snapshotJson(lastInputResult: 'unconsumed', lastInputSeq: 3),
          );
      expect(unconsumed?.lastInputResult, VideoDiscInputOutcome.unconsumed);
      expect(unconsumed?.lastInputSeq, 3);

      final VideoDiscNavigationState? none = VideoDiscNavigationState.parse(
        snapshotJson(lastInputResult: 'none', lastInputSeq: 0),
      );
      expect(none?.lastInputResult, isNull);
      expect(none?.lastInputSeq, 0);
    },
  );

  test('resolveVideoDiscInputOutcome 按命令结果与递增序号精确区分三种结局', () {
    final VideoDiscNavigationState ignoredState =
        VideoDiscNavigationState.parse(
          snapshotJson(lastInputResult: 'ignored', lastInputSeq: 4),
        )!;
    final VideoDiscNavigationState unconsumedState =
        VideoDiscNavigationState.parse(
          snapshotJson(lastInputResult: 'unconsumed', lastInputSeq: 5),
        )!;
    final VideoDiscNavigationState legacyState = VideoDiscNavigationState.parse(
      snapshotJson(),
    )!;

    expect(
      resolveVideoDiscInputOutcome(
        commandSucceeded: true,
        previousInputSeq: 3,
        postState: ignoredState,
      ),
      VideoDiscInputOutcome.activated,
    );
    expect(
      resolveVideoDiscInputOutcome(
        commandSucceeded: false,
        previousInputSeq: 3,
        postState: ignoredState,
      ),
      VideoDiscInputOutcome.ignored,
      reason: '序号推进且原生上报 ignored，不得误判为空白',
    );
    expect(
      resolveVideoDiscInputOutcome(
        commandSucceeded: false,
        previousInputSeq: 4,
        postState: ignoredState,
      ),
      VideoDiscInputOutcome.unconsumed,
      reason: '序号未推进（过期快照）不得复读上一次的 ignored',
    );
    expect(
      resolveVideoDiscInputOutcome(
        commandSucceeded: false,
        previousInputSeq: 4,
        postState: unconsumedState,
      ),
      VideoDiscInputOutcome.unconsumed,
    );
    expect(
      resolveVideoDiscInputOutcome(
        commandSucceeded: false,
        previousInputSeq: 0,
        postState: legacyState,
      ),
      VideoDiscInputOutcome.unconsumed,
      reason: '旧版 libmpv 不带 last-input-result 时兼容退回 unconsumed',
    );
  });

  test('resolveDiscClickOutcomeRoute：被动画忽略的点击不呼出控制栏也不误关弹出菜单', () {
    expect(
      resolveDiscClickOutcomeRoute(
        outcome: VideoDiscInputOutcome.activated,
        bdj: false,
        discTitle: 0,
      ),
      isNull,
    );
    expect(
      resolveDiscClickOutcomeRoute(
        outcome: VideoDiscInputOutcome.ignored,
        bdj: false,
        discTitle: 0,
      ),
      isNull,
      reason: '动画期间被忽略的点击不该弹控制栏挡住下一次重试点击',
    );
    expect(
      resolveDiscClickOutcomeRoute(
        outcome: VideoDiscInputOutcome.ignored,
        bdj: false,
        discTitle: 1,
      ),
      isNull,
    );
    expect(
      resolveDiscClickOutcomeRoute(
        outcome: VideoDiscInputOutcome.unconsumed,
        bdj: false,
        discTitle: 0,
      ),
      DiscUnconsumedClickRoute.showBar,
    );
    expect(
      resolveDiscClickOutcomeRoute(
        outcome: VideoDiscInputOutcome.unconsumed,
        bdj: false,
        discTitle: 1,
      ),
      DiscUnconsumedClickRoute.closeDiscPopup,
    );
    expect(
      resolveDiscClickOutcomeRoute(
        outcome: VideoDiscInputOutcome.unconsumed,
        bdj: true,
        discTitle: 0,
      ),
      isNull,
    );
  });

  test('向后兼容：旧版 libmpv 不带 last-input-result 字段时快照照常解析', () {
    final VideoDiscNavigationState? parsed = VideoDiscNavigationState.parse(
      snapshotJson(),
    );
    expect(parsed, isNotNull);
    expect(parsed!.menuActive, isTrue);
    expect(parsed.lastInputResult, isNull);
    expect(parsed.lastInputSeq, 0);
  });
}
