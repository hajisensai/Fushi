/// 曲库「歌单」分区顶栏的排序键：名称 / 创建时间 / 最近修改 / 手动（反馈 E6JyQQf6Qy）。
///
/// 按钮是 [FushiIconButton]、菜单是 [showFushiMenu]，都是公共组件；最窄位置被页头收进
/// 「⋯」时，菜单锚在代派发的那颗按钮上（[FushiActionOrigin]）。
library;

import 'package:fushi_engine/media/music/library/music_playlist_sort.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show fushiMenuAnchorPosition, showFushiMenu;
import 'package:fushi/src/utils/fushi_icons.dart';

String musicPlaylistSortLabel(MusicPlaylistSort sort) => switch (sort) {
  MusicPlaylistSort.name => t.sort_title,
  MusicPlaylistSort.created => t.music_playlist_sort_created,
  MusicPlaylistSort.updated => t.music_playlist_sort_updated,
  MusicPlaylistSort.manual => t.sort_manual,
};

/// 排序键；返回的就是 [FushiIconButton]，页头的收纳判据按它的类型认。
FushiIconButton musicPlaylistSortButton({
  required MusicPlaylistSort current,
  required Future<void> Function(MusicPlaylistSort sort) onChanged,
}) {
  return FushiIconButton(
    key: const ValueKey<String>('music-playlist-sort'),
    icon: FushiIcons.sort,
    tooltip: '${t.sort_by}: ${musicPlaylistSortLabel(current)}',
    opensMenu: true,
    onTap: () async {
      final BuildContext? at = FushiActionOrigin.current;
      if (at == null) return;
      final MusicPlaylistSort? picked = await showFushiMenu<MusicPlaylistSort>(
        context: at,
        positionBuilder: fushiMenuAnchorPosition(at),
        items: <PopupMenuEntry<MusicPlaylistSort>>[
          for (final MusicPlaylistSort sort in MusicPlaylistSort.values)
            CheckedPopupMenuItem<MusicPlaylistSort>(
              key: ValueKey<String>('music-playlist-sort-${sort.wire}'),
              value: sort,
              checked: sort == current,
              child: Text(musicPlaylistSortLabel(sort)),
            ),
        ],
      );
      if (picked != null) await onChanged(picked);
    },
  );
}
