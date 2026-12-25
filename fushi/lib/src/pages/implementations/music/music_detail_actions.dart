/// 曲目集合详情页（本地歌单 / 本地专辑）头部的动作按钮：宽屏全部平铺成带字按钮；手机宽度下
/// 只留「播放」「随机播放」，其余收进「⋯」（拍板台 E6JyQQf6Qy-playlist）——六七颗大按钮
/// 会把曲目列表整屏顶下去。
///
/// 按钮与菜单都是公共组件（[FushiFilledButton] / [musicMoreButton] / [showMusicActionMenu]），
/// 三种外观由它们给。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/pages/implementations/music/music_track_actions.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart'
    show FushiButtonSize;
import 'package:fushi/src/utils/components/fushi_page_masthead.dart'
    show fushiMastheadCompact;
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 手机宽度下仍平铺的动作（[MusicMenuAction.id]）。
const Set<String> kMusicDetailPrimaryActions = <String>{'play', 'shuffle'};

/// [actions] 排成头部按钮；按钮的 key 由 [keyOf] 给（收进「⋯」的是菜单自己的
/// `music-menu-action-<id>`），「⋯」是 [moreKey]。动作抛错时按 [errorText] 提示。[enabled] 为 false 时全部置灰（有动作在跑）。
List<Widget> musicDetailActions(
  BuildContext context, {
  required Key Function(MusicMenuAction action) keyOf,
  required Key moreKey,
  required List<MusicMenuAction> actions,
  required String Function(Object error) errorText,
  bool enabled = true,
}) {
  final bool compact = fushiMastheadCompact(context);
  bool flat(MusicMenuAction a) =>
      !compact || kMusicDetailPrimaryActions.contains(a.id);
  final List<MusicMenuAction> more = <MusicMenuAction>[
    for (final MusicMenuAction a in actions)
      if (!flat(a)) a,
  ];
  Future<void> run(MusicMenuAction a) async {
    try {
      await a.run(context);
    } on Object catch (e) {
      FushiToast.show(msg: errorText(e), severity: ToastSeverity.error);
    }
  }

  Widget button(MusicMenuAction a) {
    final Key key = keyOf(a);
    final VoidCallback? onPressed = enabled ? () => unawaited(run(a)) : null;
    final Widget icon = FushiIcon(a.icon);
    final Widget label = Text(a.label);
    return FushiPressScale(
      child: a.id == 'play'
          ? FushiFilledButton.icon(
              size: FushiButtonSize.m,
              key: key,
              onPressed: onPressed,
              icon: icon,
              label: label,
            )
          : FushiFilledButton.tonalIcon(
              size: FushiButtonSize.m,
              key: key,
              onPressed: onPressed,
              icon: icon,
              label: label,
            ),
    );
  }

  return <Widget>[
    for (final MusicMenuAction a in actions)
      if (flat(a)) button(a),
    if (more.isNotEmpty)
      IgnorePointer(
        ignoring: !enabled,
        child: musicMoreButton(
          key: moreKey,
          onTap: (MusicMenuAnchor? anchor) => unawaited(
            showMusicActionMenu(
              context,
              actions: more,
              errorText: errorText,
              anchor: anchor,
            ),
          ),
        ),
      ),
  ];
}
