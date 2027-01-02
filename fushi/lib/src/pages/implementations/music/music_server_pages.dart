/// 服务器曲库页（音乐方案 §13 P5）：专辑 / 艺人 / 搜索 → 专辑曲目 → 播放。入口是曲库页
/// 「推荐」的来源 chip（内嵌 [MusicServerBrowsePage]）与「来源」页。
/// 只读浏览；每一层都按服务器分页原样取（不把整库拍平成本地行），播放交给音乐引擎一条流。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:fushi/src/utils/components/fushi_load_more_footer.dart';
import 'package:fushi/src/media/music/server/interconnect_music_client.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiAlertDialog;
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:material_ui/material_ui.dart';
import 'package:fushi_engine/media/music/apple_music/apple_music_token_source.dart'
    show AppleMusicUnavailableException;
import 'package:fushi_engine/media/music/apple_music/apple_music_catalog_client.dart';
import 'package:fushi_engine/media/music/apple_music/apple_music_items.dart'
    show AppleMusicStation;
import 'package:fushi_engine/media/music/apple_music/apple_music_library_client.dart';
import 'package:fushi_engine/media/music/server/music_server.dart';

import 'package:fushi/src/media/music/apple_music/apple_music_account.dart'
    show AppleMusicNotSignedInException;
import 'package:fushi/src/media/music/music_output_backend.dart';
import 'package:fushi/src/media/music/music_remote_tracks.dart'
    show musicServerKindStorable;
import 'package:fushi/src/media/music/music_player_engine.dart';
import 'package:fushi/src/media/music/music_preferences.dart';
import 'package:fushi/src/media/music/server/music_server_shared.dart';
import 'package:fushi/src/media/music/server/music_server_play_item.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/music/apple/apple_music_browse_widgets.dart';
import 'package:fushi/src/pages/implementations/music/apple/apple_music_recommend_widgets.dart';
import 'package:fushi/src/pages/implementations/music/music_apple_music_pages.dart';
import 'package:fushi/src/media/music/server/music_server_downloads.dart'
    show MusicServerDownloadService;
import 'package:fushi/src/media/music/server/music_server_favorites.dart';
import 'package:fushi/src/media/music/server/music_server_offline_queue.dart'
    show MusicServerOfflineQueue;
import 'package:fushi/src/pages/implementations/music/music_local_playlist_actions.dart';
import 'package:fushi/src/pages/implementations/music/music_server_collection_actions.dart';
import 'package:fushi/src/pages/implementations/music/music_subtitle_actions.dart'
    show
        musicServerSubtitleMenuActions,
        musicSubtitleGenerationSupported,
        openMusicServerSubtitleGenerateSheet;
import 'package:fushi/src/pages/implementations/music/music_track_actions.dart';
import 'package:fushi/src/media/music/server/music_device_library.dart';
import 'package:fushi/src/pages/implementations/music/music_device_badge.dart';
import 'package:fushi/src/pages/implementations/music/music_now_playing_bar.dart'
    show MusicFloatingBarHost, openMusicPlayerIfPreferred;
import 'package:fushi/src/pages/implementations/music/music_cover.dart';
import 'package:fushi/src/pages/implementations/music/music_detail_chrome.dart';
import 'package:fushi/src/utils/components/fushi_masthead_scaffold.dart'
    show FushiMastheadScaffold;
import 'package:fushi/src/pages/implementations/music/music_preview_badge.dart';
import 'package:fushi/src/pages/implementations/music/music_playlist_track_column.dart'
    show MusicPlaylistTrackColumn, MusicPlaylistTrackRowData;
import 'package:fushi/src/pages/implementations/music/music_playlist_actions.dart';
import 'package:fushi/src/media/music/music_local_playlists.dart'
    show MusicPlaylistExportItem;
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/pages/implementations/music/music_track_list.dart';
import 'package:fushi/src/pages/implementations/music/music_track_row_surface.dart';
import 'package:fushi/src/pages/implementations/music/music_collection_view.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/utils/components/fushi_page_masthead.dart'
    show FushiMastheadRole, FushiMastheadScope;
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi/src/utils/components/fushi_cover_block.dart'
    show FushiCoverBlockSize;
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart'
    show SliverFushiCoverBlocks;
import 'package:fushi/src/utils/state_resource_scope.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';
// 详情页头部色块 / 页头大字外壳与 [musicBrowseScaffold] 同属「音乐二级页外壳」：
// 一并导出，插件详情页（`music_plugin_pages.dart` 的 part）经本文件拿到。
export 'package:fushi/src/pages/implementations/music/music_detail_chrome.dart'
    show
        MusicCoverPalette,
        MusicDetailHero,
        MusicDetailHeroLineBuilder,
        musicDetailHeroGap;

part 'music_server_discovery_pages.dart';
part 'music_server_item_actions.dart';

/// 专辑网格的列宽上限（本地曲库与服务器曲库同一套几何）。
const double kMusicAlbumGridMaxExtent = 200;

/// 专辑网格的列数与行高：唱片封面（[kShelfAlbumAspectRatio]，方形）+ 封面下文字块
/// （[ShelfCardMeta.heightFor]，随文字缩放变高），按 `MaxCrossAxisExtent` 同一列数
/// 公式复算卡宽（与游戏库 / 媒体服务器同一做法，不用死比例）。[width] 是网格视口宽，
/// 左右各让一个页边（[FushiSpacingTokens.page]）。
SliverGridDelegate musicAlbumGridDelegate(BuildContext context, double width) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final double spacing = tokens.spacing.gap * 1.5;
  final int columns = musicAlbumGridColumns(context, width);
  final double available = math.max(1, width - tokens.spacing.page * 2);
  final double cardWidth = (available - (columns - 1) * spacing) / columns;
  return SliverGridDelegateWithMaxCrossAxisExtent(
    maxCrossAxisExtent: kMusicAlbumGridMaxExtent,
    mainAxisSpacing: spacing,
    crossAxisSpacing: spacing,
    mainAxisExtent:
        cardWidth / kShelfAlbumAspectRatio + ShelfCardMeta.heightFor(context),
  );
}

/// 专辑网格在 [width] 下按 `MaxCrossAxisExtent` 公式算出的自动列数。
int musicAlbumGridColumns(BuildContext context, double width) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final double spacing = tokens.spacing.gap * 1.5;
  final double available = math.max(1, width - tokens.spacing.page * 2);
  return (available / (kMusicAlbumGridMaxExtent + spacing)).ceil().clamp(
    1,
    1 << 10,
  );
}

/// 曲库专辑网格的几何：[fixedColumns] 为 null 时就是 [musicAlbumGridDelegate]
/// （自动列数，像素不变）；用户定了「每行数量」（Apple 外壳的捏合 / ⌘± / 滑杆，
/// 写回 `library_grid_columns` 的 music 格）时按固定列数排、行高同一公式。
MusicGridDelegateBuilder musicAlbumGridDelegateFor({int? fixedColumns}) {
  if (fixedColumns == null || fixedColumns <= 0) return musicAlbumGridDelegate;
  return (BuildContext context, double width) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double spacing = tokens.spacing.gap * 1.5;
    final double available = math.max(1, width - tokens.spacing.page * 2);
    final double cardWidth =
        (available - (fixedColumns - 1) * spacing) / fixedColumns;
    return SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: fixedColumns,
      mainAxisSpacing: spacing,
      crossAxisSpacing: spacing,
      mainAxisExtent:
          cardWidth / kShelfAlbumAspectRatio + ShelfCardMeta.heightFor(context),
    );
  };
}

/// 专辑详情页大封面的边长。
const double kMusicAlbumDetailCoverSize = 200;

/// 专辑详情页大封面：与网格同一份「唱片」材质（regular 密度：投影 + 接触阴影 +
/// 光泽），墨水屏退回描边封面框。本地专辑页与服务器专辑页共用。
Widget musicAlbumDetailCover(Widget cover) =>
    musicMaterialCover(cover, size: kMusicAlbumDetailCoverSize, tilt: true);

/// 当前用户库（还没打开时为 null）：服务器页上的入库 / 下载动作用。
FushiDatabase? musicServerDatabaseOf(BuildContext context) {
  final AppModel app = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appProvider);
  return app.isDatabaseReady ? app.database : null;
}

/// 服务器曲目 → 播放项（按设置的码率上限）。
List<MusicPlayItem> musicServerPlayItems(
  WidgetRef ref,
  MusicServerBrowser browser,
  List<MusicServerTrack> tracks, {
  MusicServerAlbum? album,
}) {
  final AppModel app = ref.read(appProvider);
  final int? limit = musicServerBitrateLimit(
    MusicPreferences(app.prefsRepo).musicServerMaxBitrate,
  );
  final String? cover = album == null
      ? null
      : browser.coverUri(album.coverRef)?.toString();
  return <MusicPlayItem>[
    for (final MusicServerTrack t in tracks)
      musicServerPlayItem(
        browser,
        t,
        maxBitrateKbps: limit,
        albumTitle: album?.title,
        coverPath: cover,
      ),
  ];
}

/// 统一的页面外壳：重设计外壳（[shellRedesignActive]，两套设计系统同一形态）下是
/// 页头大字（[FushiMastheadScaffold]：返回键 + 大标题 + 悬浮动作组，滚动后高斯模糊
/// 底板）；墨水屏照旧——MD3 用悬浮顶栏（动作默认平铺、放不下才收），Apple 用系统
/// 页头。服务器曲库、插件音源（`music_plugin_pages.dart`）与本地专辑 / 歌单 / 艺人 /
/// 曲目详情共用。
///
/// [titleInBody]：正文顶部已有同名大标题（[MusicDetailHero]），页头大字不再重复，
/// 滚过色块后才以收缩字号淡入。墨水屏形态不受影响。
///
/// [body] 是构建器：它拿到的 `context` 在页头脚手架之下，页头经 `MediaQuery`
/// 注入的顶部让位只在那里读得到。正文留白一律用这个 `context` 量
/// （[musicBrowsePagePadding]）；拿脚手架之上的 context 量会少掉页头高度，
/// 正文顶端被页头盖住（BUG-4919）。
///
/// [mastheadBottom]：页头大字形态下页名下一行（[FushiMastheadScaffold.bottom]，
/// 页签放这里即画成库页二级页签同款连体按钮组）；墨水屏形态不画，调用方自己
/// 在正文里摆原来的控件。
Widget musicBrowseScaffold(
  BuildContext context, {
  required String title,
  required WidgetBuilder body,
  List<FushiToolbarItem> actions = const <FushiToolbarItem>[],
  bool titleInBody = false,
  Widget? mastheadBottom,
}) {
  if (shellRedesignActive(context)) {
    return MusicFloatingBarHost(
      child: FushiMastheadScaffold(
        title: title,
        titleInBody: titleInBody,
        bottom: mastheadBottom,
        actions: <Widget>[
          // 页头动作用 [FushiIconButton]：放不下时才收得进「⋯」（Cupertino 窄屏
          // 不再横滑藏按钮）。音乐页的顶栏动作没有长按次要动作。
          for (final FushiToolbarItem item in actions)
            FushiIconButton(
              key: item.key,
              icon: item.icon,
              tooltip: item.tooltip ?? item.label,
              enabled: item.onPressed != null,
              busy: item.busy,
              selected: item.selected ? true : null,
              onTap: item.onPressed,
            ),
        ],
        body: Builder(builder: body),
      ),
    );
  }
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  // 走到这里是墨水屏（重设计外壳已在上面返回），墨水屏恒为 M3E。
  return MusicFloatingBarHost(
    child: FushiPageScaffold(
      title: title,
      header: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          tokens.spacing.gap,
          tokens.spacing.page,
          tokens.spacing.gap,
        ),
        child: FushiFloatingTopBar(
          title: title,
          leading: fushiRouteBackLeading(context),
          actions: <List<FushiToolbarItem>>[if (actions.isNotEmpty) actions],
        ),
      ),
      body: Builder(builder: body),
    ),
  );
}

Widget musicBrowseErrorView(
  BuildContext context,
  Object error,
  VoidCallback retry,
) => Center(
  child: FushiPlaceholderMessage(
    icon: FushiIcons.cloudOff,
    message: switch (error) {
      AppleMusicUnavailableException() => t.music_apple_music_unavailable,
      AppleMusicNotSignedInException() => t.music_apple_music_signed_out,
      _ => t.music_server_load_failed,
    },
    detail: '$error',
    action: FushiFilledButton.icon(
      onPressed: retry,
      icon: const FushiIcon(FushiIcons.refresh),
      label: Text(t.music_server_retry),
    ),
  ),
);

EdgeInsets musicBrowsePagePadding(BuildContext context) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  return withBottomSafeInset(
    context,
    EdgeInsets.fromLTRB(
      tokens.spacing.page,
      MediaQuery.paddingOf(context).top + tokens.spacing.gap,
      tokens.spacing.page,
      tokens.spacing.section,
    ),
  );
}

enum _BrowseSection {
  home,
  albums,
  artists,
  playlists,
  songs,
  genres,
  favorites,
}

/// 各分区记样式的视图种类与原有画法（[MusicViewStyleStore]）；主页没有。
(MusicViewKind, MusicViewStyle)? _sectionViewKind(_BrowseSection s) =>
    switch (s) {
      _BrowseSection.albums => (MusicViewKind.albums, MusicViewStyle.blocks),
      _BrowseSection.artists => (MusicViewKind.artists, MusicViewStyle.list),
      _BrowseSection.playlists => (
        MusicViewKind.playlists,
        MusicViewStyle.blocks,
      ),
      _BrowseSection.songs => (MusicViewKind.tracks, MusicViewStyle.list),
      _BrowseSection.home ||
      _BrowseSection.genres ||
      _BrowseSection.favorites => null,
    };

/// 专辑与服务器歌单有封面网格卡；艺人与歌曲没有。
bool _sectionHasGridCards(MusicViewKind kind) =>
    kind == MusicViewKind.albums || kind == MusicViewKind.playlists;

/// 歌曲之外的分区在 Apple 外观下是固定的封面网格，不看样式。
bool _sectionHasAppleLayout(MusicViewKind kind) => kind != MusicViewKind.tracks;

/// [s] 分区在本页生效的样式（主页恒为色块，不用）。
MusicViewStyle _sectionStyle(BuildContext context, _BrowseSection s) {
  final (MusicViewKind, MusicViewStyle)? view = _sectionViewKind(s);
  return view == null
      ? MusicViewStyle.blocks
      : musicViewStyleOf(context, view.$1, view.$2);
}

/// 一个来源有哪些分区（第一个是缺省）：Apple Music catalog 多一个「主页」（推荐 / 榜单 /
/// 电台 / 流派），Apple Music 资料库多一个「歌曲」（资料库全部歌曲）。能按统计浏览的服务器
/// （[MusicServerDiscovery]：Jellyfin / OpenSubsonic）多「主页」（最近添加 / 最常 / 最近
/// 播放）与「流派」，能收藏的（[MusicServerFavoriteEditing]）多「收藏」。
List<_BrowseSection> _sectionsOf(MusicServerBrowser b) => switch (b) {
  AppleMusicCatalogClient() => const <_BrowseSection>[
    _BrowseSection.home,
    _BrowseSection.albums,
    _BrowseSection.playlists,
    _BrowseSection.artists,
  ],
  AppleMusicLibraryClient() => const <_BrowseSection>[
    _BrowseSection.albums,
    _BrowseSection.playlists,
    _BrowseSection.songs,
    _BrowseSection.artists,
  ],
  _ => <_BrowseSection>[
    if (b is MusicServerDiscovery) _BrowseSection.home,
    _BrowseSection.albums,
    _BrowseSection.artists,
    _BrowseSection.playlists,
    if (b is MusicServerDiscovery) _BrowseSection.genres,
    if (b is MusicServerFavoriteEditing) _BrowseSection.favorites,
  ],
};

String _sectionLabel(_BrowseSection s) => switch (s) {
  _BrowseSection.home => t.music_apple_music_section_home,
  _BrowseSection.albums => t.music_section_albums,
  _BrowseSection.artists => t.music_section_artists,
  _BrowseSection.playlists => t.music_section_playlists,
  _BrowseSection.songs => t.music_section_songs,
  _BrowseSection.genres => t.music_server_section_genres,
  _BrowseSection.favorites => t.music_server_section_favorites,
};

/// 一台服务器：专辑 / 艺人两个分区 + 搜索。
///
/// [embedded] 时不带页面外壳（曲库页「推荐」里选中单个服务器来源时就地显示），搜索钮与
/// [trailing]（如 Apple Music 的地区选择）跟在分区切换后面。
class MusicServerBrowsePage extends StatelessWidget {
  const MusicServerBrowsePage({
    super.key,
    required this.browser,
    this.embedded = false,
    this.trailing,
  });

  final MusicServerBrowser browser;
  final bool embedded;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    Widget content(bool unlocked) => _MusicServerBrowseContent(
      key: ValueKey<(MusicServerBrowser, bool)>((browser, unlocked)),
      browser: browser,
      embedded: embedded,
      trailing: trailing,
    );
    if (browser case final InterconnectMusicBrowser host when host.canUnlock) {
      // 授权变化直接销毁旧树，分页、艺人、歌单和迟到的异步结果不能跨会话。
      return ValueListenableBuilder<bool>(
        valueListenable: host.unlocked,
        builder: (BuildContext context, bool value, Widget? child) =>
            content(value),
      );
    }
    return content(false);
  }
}

class _MusicServerBrowseContent extends ConsumerStatefulWidget {
  const _MusicServerBrowseContent({
    required super.key,
    required this.browser,
    required this.embedded,
    this.trailing,
  });
  final MusicServerBrowser browser;
  final bool embedded;
  final Widget? trailing;
  @override
  ConsumerState<_MusicServerBrowseContent> createState() =>
      _MusicServerBrowsePageState();
}

class _HostPasscodeDialog extends StatefulWidget {
  const _HostPasscodeDialog(this.name);
  final String name;
  @override
  State<_HostPasscodeDialog> createState() => _HostPasscodeDialogState();
}

class _HostPasscodeDialogState extends State<_HostPasscodeDialog> {
  final TextEditingController _input = TextEditingController();
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _accept() {
    if (_input.text.isNotEmpty && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(_input.text);
    }
  }

  @override
  Widget build(BuildContext context) => FushiAlertDialog(
    title: Text(t.media_lock_unlock_title),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(widget.name),
          FushiTextField(
            key: const ValueKey<String>('music-host-passcode'),
            controller: _input,
            autofocus: true,
            obscureText: true,
            autocorrect: false,
            labelText: t.media_lock_passcode_label,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _accept(),
          ),
        ],
      ),
    ),
    actions: <Widget>[
      adaptiveDialogAction(
        context: context,
        onPressed: () => Navigator.of(context).pop(),
        child: Text(t.dialog_cancel),
      ),
      adaptiveDialogAction(
        context: context,
        onPressed: _accept,
        isDefaultAction: true,
        child: Text(t.media_lock_unlock_action),
      ),
    ],
  );
}

class _MusicServerBrowsePageState
    extends ConsumerState<_MusicServerBrowseContent> {
  bool _authBusy = false;
  Future<void> _toggleLock(InterconnectMusicBrowser host) async {
    if (_authBusy) return;
    _authBusy = true;
    try {
      if (host.unlocked.value) {
        await host.relock();
        return;
      }
      final String? passcode = await showAppDialog<String>(
        context: context,
        builder: (_) => _HostPasscodeDialog(host.displayName),
      );
      if (!mounted || passcode == null || host.unlocked.value) return;
      if (!await host.unlock(passcode) && mounted) {
        FushiToast.show(msg: t.media_lock_verify_blocked_title);
      }
    } on Object {
      if (mounted) FushiToast.show(msg: t.media_lock_verify_blocked_title);
    } finally {
      _authBusy = false;
    }
  }

  FushiToolbarItem? get _hostLock {
    if (widget.browser case final InterconnectMusicBrowser host
        when host.canUnlock) {
      return FushiToolbarItem(
        key: const ValueKey<String>('music-host-lock'),
        icon: host.unlocked.value ? FushiIcons.visibilityOff : FushiIcons.lock,
        label: host.unlocked.value
            ? t.media_privacy_level_locked
            : t.media_lock_unlock_action,
        onPressed: () => unawaited(_toggleLock(host)),
      );
    }
    return null;
  }

  Widget? get _hostLockButton {
    final FushiToolbarItem? action = _hostLock;
    return action == null
        ? null
        : FushiIconButton(
            key: action.key,
            icon: action.icon,
            tooltip: action.label,
            padTouchTarget: true,
            onTap: action.onPressed,
          );
  }

  late _BrowseSection _section = _sectionsOf(widget.browser).first;
  final List<MusicServerAlbum> _albums = <MusicServerAlbum>[];
  int? _next = 0;
  bool _loading = false;
  Object? _error;
  Future<List<MusicServerArtist>>? _artists;

  @override
  void initState() {
    super.initState();
    if (_section == _BrowseSection.albums) unawaited(_loadMore());
    // 打开服务器页：把这台服务器上次离线时没送达的播放 / 收藏补发出去（连不上就留着）。
    unawaited(MusicServerOfflineQueue.instance.flushServer(widget.browser));
  }

  Future<void> _loadMore() async {
    final int? offset = _next;
    if (_loading || offset == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final MusicServerPage<MusicServerAlbum> page = await widget.browser
          .listAlbums(offset: offset);
      if (!mounted) return;
      setState(() {
        _albums.addAll(page.items);
        _next = page.nextOffset;
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _selectSection(_BrowseSection section) => setState(() {
    _section = section;
    if (_section == _BrowseSection.artists) {
      _artists ??= widget.browser.listArtists();
    }
    if (_section == _BrowseSection.albums && _albums.isEmpty) {
      unawaited(_loadMore());
    }
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: MusicViewStyleStore.instance,
    builder: (BuildContext context, Widget? _) => _buildPage(context),
  );

  Widget _buildPage(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 当前分区的样式切换键（色块 / 列表）；主页与墨水屏不给。
    final (MusicViewKind, MusicViewStyle)? view = _sectionViewKind(_section);
    final Widget segmented = adaptiveSegmentedButton<_BrowseSection>(
      context: context,
      segments: <ButtonSegment<_BrowseSection>>[
        for (final _BrowseSection s in _sectionsOf(widget.browser))
          ButtonSegment<_BrowseSection>(
            value: s,
            label: Text(_sectionLabel(s)),
          ),
      ],
      selected: <_BrowseSection>{_section},
      onSelectionChanged: (Set<_BrowseSection> v) => _selectSection(v.first),
    );
    final Widget content = switch (_section) {
      _BrowseSection.home => switch (widget.browser) {
        final AppleMusicCatalogClient c => AppleMusicHomeView(catalog: c),
        MusicServerDiscovery() => MusicServerHomeView(browser: widget.browser),
        _ => const SizedBox.shrink(),
      },
      _BrowseSection.genres => MusicServerGenresView(browser: widget.browser),
      _BrowseSection.favorites => MusicServerFavoritesView(
        browser: widget.browser,
      ),
      _BrowseSection.playlists => MusicServerPlaylistsView(
        browser: widget.browser,
        style: _sectionStyle(context, _BrowseSection.playlists),
      ),
      _BrowseSection.songs => switch (widget.browser) {
        final AppleMusicLibraryClient l => AppleMusicLibrarySongsView(
          library: l,
        ),
        _ => const SizedBox.shrink(),
      },
      _BrowseSection.albums =>
        _error != null && _albums.isEmpty
            ? _albumsErrorView(context)
            : NotificationListener<ScrollNotification>(
                onNotification: (ScrollNotification n) {
                  if (_error == null && n.metrics.extentAfter < 600) {
                    unawaited(_loadMore());
                  }
                  return false;
                },
                child: _AlbumGrid(
                  browser: widget.browser,
                  albums: _albums,
                  loading: _loading,
                  footer: _next == null && !_loading
                      ? null
                      : FushiLoadMoreFooter(
                          status: FushiLoadMoreStatus.of(
                            hasMore: _next != null,
                            loading: _loading,
                            failed: _error != null,
                          ),
                          onLoadMore: () => unawaited(_loadMore()),
                        ),
                  style: _sectionStyle(context, _BrowseSection.albums),
                ),
              ),
      _BrowseSection.artists => FutureBuilder<List<MusicServerArtist>>(
        future: _artists,
        builder:
            (
              BuildContext context,
              AsyncSnapshot<List<MusicServerArtist>> snap,
            ) {
              if (snap.hasError) {
                return musicBrowseErrorView(
                  context,
                  snap.error!,
                  () => setState(() {
                    _artists = widget.browser.listArtists();
                  }),
                );
              }
              final List<MusicServerArtist>? artists = snap.data;
              if (artists == null) return const FushiLoadingView();
              return _ArtistList(
                browser: widget.browser,
                artists: artists,
                style: _sectionStyle(context, _BrowseSection.artists),
              );
            },
      ),
    };
    void openSearch() => unawaited(
      Navigator.of(context).push<void>(
        adaptivePageRoute<void>(
          context: context,
          builder: (_) => MusicServerSearchPage(browser: widget.browser),
        ),
      ),
    );
    final Widget animated = AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      child: KeyedSubtree(
        key: ValueKey<_BrowseSection>(_section),
        child: content,
      ),
    );
    return FushiSkinSwitch(
      apple: (BuildContext context) =>
          _buildApple(context, animated, openSearch),
      material: (BuildContext context) {
        final bool masthead = shellRedesignActive(context);
        final List<_BrowseSection> sections = _sectionsOf(widget.browser);
        // 重设计外壳：分区页签与库页二级页签同一组件（[LibrarySectionTabs] 在
        // secondary 页头作用域里画成连体按钮组）；墨水屏照旧分段条。
        final Widget? sectionTabs = masthead && sections.length > 1
            ? LibrarySectionTabs<_BrowseSection>(
                tabs: <LibrarySectionTab<_BrowseSection>>[
                  for (final _BrowseSection s in sections)
                    LibrarySectionTab<_BrowseSection>(
                      value: s,
                      label: _sectionLabel(s),
                    ),
                ],
                selected: _section,
                onChanged: _selectSection,
                focusIdPrefix: 'music-server-section',
              )
            : null;
        if (widget.embedded) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: tokens.spacing.page,
                  vertical: tokens.spacing.gap / 2,
                ),
                child: Row(
                  spacing: tokens.spacing.gap,
                  children: <Widget>[
                    Expanded(
                      // 嵌在音乐库内容区、没有自己的页头：就地挂 secondary 页头
                      // 作用域画成同款连体按钮组（按钮组自带横滑）。
                      child: masthead
                          ? FushiMastheadScope(
                              role: FushiMastheadRole.secondary,
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: sectionTabs ?? const SizedBox.shrink(),
                              ),
                            )
                          : Align(
                              alignment: Alignment.centerLeft,
                              child: HorizontalDragScrollable(
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: segmented,
                                ),
                              ),
                            ),
                    ),
                    ?widget.trailing,
                    ?_hostLockButton,
                    if (view != null)
                      ?musicViewStyleToggleButton(
                        context,
                        view.$1,
                        _sectionStyle(context, _section),
                        gridCards: _sectionHasGridCards(view.$1),
                        appleFixed: _sectionHasAppleLayout(view.$1),
                        padTouchTarget: true,
                      ),
                    FushiIconButton(
                      key: const ValueKey<String>('music_server_search'),
                      icon: FushiIcons.search,
                      tooltip: t.music_server_search,
                      padTouchTarget: true,
                      onTap: openSearch,
                    ),
                  ],
                ),
              ),
              Expanded(child: animated),
            ],
          );
        }
        final List<FushiToolbarItem> actions = <FushiToolbarItem>[
          ?_hostLock,
          FushiToolbarItem(
            key: const ValueKey<String>('music_server_search'),
            icon: FushiIcons.search,
            label: t.music_server_search,
            onPressed: openSearch,
          ),
          if (view != null)
            ?musicViewStyleToggle(
              context,
              view.$1,
              _sectionStyle(context, _section),
              gridCards: _sectionHasGridCards(view.$1),
              appleFixed: _sectionHasAppleLayout(view.$1),
            ),
        ];
        // 重设计外壳（页头大字）：分区页签进页名下一行，与库页二级页签同一组件
        // （[LibrarySectionTabs] 在页头下方一行里画成连体按钮组）；正文只剩内容。
        if (masthead) {
          return musicBrowseScaffold(
            context,
            title: widget.browser.displayName,
            actions: actions,
            mastheadBottom: sectionTabs,
            body: (BuildContext context) => Padding(
              padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: animated,
              ),
            ),
          );
        }
        return musicBrowseScaffold(
          context,
          title: widget.browser.displayName,
          actions: actions,
          body: (BuildContext context) => Padding(
            padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: tokens.spacing.page,
                      vertical: tokens.spacing.gap,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: HorizontalDragScrollable(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: segmented,
                        ),
                      ),
                    ),
                  ),
                  Expanded(child: animated),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// Cupertino 版（设计稿方案 A ③）：分区是 Apple 胶囊行（与推荐页来源胶囊同一
  /// 组件，选中反白、整排一个焦点停靠点），尾部跟 [MusicServerBrowsePage.trailing]
  /// （Apple Music 地区 pull-down）与搜索；各分区内容经 [FushiSkinSwitch] 画 Apple
  /// 版（艺人圆形头像、平封面网格、Apple 曲目行、彩色流派块）。Apple 版只有平封面
  /// 网格一种排法，不出「色块 / 列表」样式切换。
  Widget _buildApple(
    BuildContext context,
    Widget animated,
    VoidCallback openSearch,
  ) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<_BrowseSection> sections = _sectionsOf(widget.browser);
    final double pad = appleMusicPagePadding(context);
    final Widget? pills = sections.length > 1
        ? AppleMusicSourcePills(
            pills: <AppleMusicSourcePill>[
              for (final _BrowseSection s in sections)
                (
                  value: s.name,
                  label: _sectionLabel(s),
                  labelKey: ValueKey<String>('music-server-section-${s.name}'),
                  relayed: false,
                ),
            ],
            selected: _section.name,
            onSelect: (String v) =>
                _selectSection(_BrowseSection.values.byName(v)),
            focusIdPrefix: 'music-server-section',
          )
        : null;
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.fromLTRB(pad, tokens.spacing.gap / 2, pad, 0),
            child: Row(
              spacing: tokens.spacing.gap,
              children: <Widget>[
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: pills ?? const SizedBox.shrink(),
                  ),
                ),
                ?widget.trailing,
                ?_hostLockButton,
                FushiIconButton(
                  key: const ValueKey<String>('music_server_search'),
                  icon: FushiIcons.search,
                  tooltip: t.music_server_search,
                  padTouchTarget: true,
                  onTap: openSearch,
                ),
              ],
            ),
          ),
          Expanded(
            child: MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: animated,
            ),
          ),
        ],
      );
    }
    return musicBrowseScaffold(
      context,
      title: widget.browser.displayName,
      actions: <FushiToolbarItem>[
        ?_hostLock,
        FushiToolbarItem(
          key: const ValueKey<String>('music_server_search'),
          icon: FushiIcons.search,
          label: t.music_server_search,
          onPressed: openSearch,
        ),
      ],
      body: (BuildContext context) => Padding(
        padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
        child: MediaQuery.removePadding(
          context: context,
          removeTop: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (pills != null)
                Padding(
                  padding: EdgeInsets.fromLTRB(pad, tokens.spacing.gap, pad, 0),
                  child: Row(
                    spacing: tokens.spacing.gap,
                    children: <Widget>[
                      Expanded(
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: pills,
                        ),
                      ),
                      ?widget.trailing,
                    ],
                  ),
                ),
              Expanded(child: animated),
            ],
          ),
        ),
      ),
    );
  }

  Widget _albumsErrorView(BuildContext context) =>
      musicBrowseErrorView(context, _error!, () {
        setState(() => _next = 0);
        unawaited(_loadMore());
      });
}

class _AlbumGrid extends StatelessWidget {
  const _AlbumGrid({
    required this.browser,
    required this.albums,
    required this.style,
    this.loading = false,
    this.header,
    this.footer,
  });

  final MusicServerBrowser browser;
  final List<MusicServerAlbum> albums;

  /// 分页续载的页尾。
  final Widget? footer;

  /// 网格上方的一行（艺人页的入库 / 下载按钮）。
  final Widget? header;

  /// 色块（封面网格布局下是原有的唱片网格卡）/ 单列行。
  final MusicViewStyle style;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    if (albums.isEmpty && loading) return const FushiLoadingView();
    if (albums.isEmpty) {
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.music,
          message: t.music_server_no_albums,
        ),
      );
    }
    ValueKey<String> keyOf(int i) =>
        ValueKey<String>('music-server-album-${albums[i].id}');
    return FushiSkinSwitch(
      // Cupertino：平封面网格（卡片自己画 Apple 版，见 [MusicServerAlbumCard]）。
      apple: (BuildContext context) => AppleMusicCollectionView(
        itemCount: albums.length,
        header: header,
        footer: footer,
        tileBuilder: (BuildContext context, int i) => MusicServerAlbumCard(
          key: keyOf(i),
          browser: browser,
          album: albums[i],
        ),
        rowBuilder: (BuildContext context, int i) => MusicServerAlbumListRow(
          key: keyOf(i),
          browser: browser,
          album: albums[i],
        ),
      ),
      material: (BuildContext context) {
        // 专辑一律是方形「唱片」材质（用户 2026-10-26 拍板）。
        return MusicStyledCollection(
          style: style,
          itemCount: albums.length,
          padding: withBottomSafeInset(
            context,
            EdgeInsets.fromLTRB(
              tokens.spacing.page,
              MediaQuery.paddingOf(context).top + tokens.spacing.gap,
              tokens.spacing.page,
              tokens.spacing.section,
            ),
          ),
          header: header,
          footer: footer,
          headerGap: header == null ? 0 : tokens.spacing.gap,
          gridMaterial: ShelfCoverMaterial.glossyAlbum,
          gridDelegate: musicAlbumGridDelegate,
          gridCardBuilder: (BuildContext context, int i) =>
              MusicServerAlbumCard(
                key: keyOf(i),
                browser: browser,
                album: albums[i],
              ),
          blockBuilder:
              (BuildContext context, int i, FushiCoverBlockSize size) =>
                  MusicServerAlbumBlockCard(
                    key: keyOf(i),
                    browser: browser,
                    album: albums[i],
                    size: size,
                  ),
          rowBuilder: (BuildContext context, int i) => MusicServerAlbumListRow(
            key: keyOf(i),
            browser: browser,
            album: albums[i],
          ),
        );
      },
    );
  }
}

/// 打开一张服务器专辑。
void _openServerAlbum(
  BuildContext context,
  MusicServerBrowser browser,
  MusicServerAlbum album, {
  MusicDeviceSource? device,
}) {
  // 离线设备上的专辑打不开：说明原因并重新探测，不推一张只会报错的页面。
  if (device != null && !device.online) {
    musicDeviceOfflineTapped(device);
    return;
  }
  unawaited(
    Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => MusicServerAlbumPage(browser: browser, album: album),
      ),
    ),
  );
}

/// 打开并进曲库的一张远端专辑（离线设备的只提示）。
void openMusicServerAlbumRef(BuildContext context, MusicServerAlbumRef ref) =>
    _openServerAlbum(context, ref.browser, ref.album, device: ref.device);

/// 服务器专辑卡（服务器页的网格与混排进曲库的专辑都用它）：方形「唱片」材质
/// （[ShelfCoverMaterial.glossyAlbum]，由网格外的 [ShelfCoverMaterialScope] 给；
/// 墨水屏 / 无 Scope 时退回描边封面框）+ 封面下的 [ShelfCardMeta]。封面上不压角标
/// （用户 2026-10-25）：「在服务器上」的云朵进副行开头。悬停抬升与扫光来自
/// [FushiHoverLift] 与材质，按压下沉来自卡壳。
class MusicServerAlbumCard extends StatelessWidget {
  const MusicServerAlbumCard({
    super.key,
    required this.browser,
    required this.album,
    this.device,
  });

  final MusicServerBrowser browser;
  final MusicServerAlbum album;

  /// 来自已配对设备（并进曲库的）：云朵换成设备图标，离线时减淡、点了提示。
  final MusicDeviceSource? device;

  @override
  Widget build(BuildContext context) {
    return musicWithContextMenu(
      musicServerAlbumMenu(
        context,
        musicServerDatabaseOf(context),
        browser,
        album,
      ),
      MusicDeviceDim(
        online: device?.online ?? true,
        child: FushiSkinSwitch(
          apple: (BuildContext context) => _buildApple(context),
          material: (BuildContext context) => _buildCard(context),
        ),
      ),
    );
  }

  /// Cupertino：平封面卡（宽度跟格子 / 货架走），副行尾一枚云朵（在服务器上）与
  /// 试听角标；服务器名照旧经语义标签读出。
  Widget _buildApple(BuildContext context) => Semantics(
    label: _serverAlbumSourceLabel(browser, device),
    child: AppleMusicAutoCoverTile(
      key: ValueKey<String>('music-server-album-meta-${album.id}'),
      title: album.title,
      subtitle: <String>[
        album.artist ?? t.music_artist_unknown,
        if (album.year != null) '${album.year}',
      ].join(' · '),
      cover: browser.coverUri(album.coverRef)?.toString(),
      subtitleTrailing: _appleServerBadges(context, browser, device: device),
      onTap: () => _openServerAlbum(context, browser, album, device: device),
    ),
  );

  Widget _buildCard(BuildContext context) {
    return FushiHoverLift(
      scale: kMusicHoverLiftScale,
      builder: (BuildContext context, bool _) => shelfCoverCard(
        onTap: () => _openServerAlbum(context, browser, album, device: device),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AspectRatio(
              aspectRatio: kShelfAlbumAspectRatio,
              child: ShelfCoverFrame(
                child: MusicCover(
                  coverPath: browser.coverUri(album.coverRef)?.toString(),
                ),
              ),
            ),
            // 云朵只是图标，服务器名经语义标签读出（原封面角标的 Semantics 原样保留）。
            Semantics(
              label: _serverAlbumSourceLabel(browser, device),
              child: ShelfCardMeta(
                key: ValueKey<String>('music-server-album-meta-${album.id}'),
                title: album.title,
                leadingIcon: device == null ? FushiIcons.cloud : null,
                subtitle: <String>[
                  album.artist ?? t.music_artist_unknown,
                  if (album.year != null) '${album.year}',
                ].join(' · '),
                // 试听来源的专辑：与原盘规格角标同位（副行尾部），封面上不压角标。
                // 设备专辑在同一处放设备图标（悬停念出是哪台设备）。
                trailing: switch (device) {
                  final MusicDeviceSource d => MusicDeviceBadge(
                    devices: <MusicDeviceSource>[d],
                  ),
                  null =>
                    musicServerPreviewOnly(browser)
                        ? const MusicPreviewBadge()
                        : null,
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 服务器专辑的封面色块卡（色块样式下代替 [MusicServerAlbumCard]；混排进曲库的
/// 专辑、推荐页「全部」里各服务器来源那一排也用它）：同一个点开去处、同一份副行
/// （☁ + 歌手 · 年份）、试听来源角标、服务器名语义标签。
class MusicServerAlbumBlockCard extends StatelessWidget {
  const MusicServerAlbumBlockCard({
    required this.browser,
    required this.album,
    required this.size,
    this.device,
    this.discArtPath,
    super.key,
  });

  final MusicServerBrowser browser;
  final MusicServerAlbum album;

  /// 见 [MusicServerAlbumCard.device]。
  final MusicDeviceSource? device;

  /// 设备专辑的盘面扫描图（[MusicDiscArtIndex]）：给了就画「封面 + 唱片」，与本机专辑一样。
  final String? discArtPath;
  final FushiCoverBlockSize size;

  @override
  Widget build(BuildContext context) => musicWithContextMenu(
    musicServerAlbumMenu(
      context,
      musicServerDatabaseOf(context),
      browser,
      album,
    ),
    MusicDeviceDim(online: device?.online ?? true, child: _buildBlock(context)),
  );

  Widget _buildBlock(BuildContext context) => Semantics(
    label: _serverAlbumSourceLabel(browser, device),
    child: MusicCollectionBlock(
      size: size,
      metaKey: ValueKey<String>('music-server-album-meta-${album.id}'),
      title: album.title,
      coverPath: browser.coverUri(album.coverRef)?.toString(),
      leadingIcon: switch (device) {
        final MusicDeviceSource d => musicDeviceIcon(online: d.online),
        null => FushiIcons.cloud,
      },
      subtitle: <String>[
        album.artist ?? t.music_artist_unknown,
        if (album.year != null) '${album.year}',
        if (device case final MusicDeviceSource d) musicDeviceLabel(d),
      ].join(' · '),
      trailing: musicServerPreviewOnly(browser)
          ? const MusicPreviewBadge()
          : null,
      // 服务器（含 Apple Music）专辑只有封面图、没有盘面图来源：不画唱片。
      disc: switch (discArtPath) {
        final String path => musicDiscArtImage(
          path,
          coverPath: browser.coverUri(album.coverRef)?.toString(),
          embeddedFromPath: null,
        ),
        null => null,
      },
      chip: discArtPath == null ? null : 'CD',
      onTap: () => _openServerAlbum(context, browser, album, device: device),
    ),
  );
}

/// 服务器专辑的单列行（列表样式）：封面、专辑名、艺人 · 年份 · 曲目数；云朵与试听
/// 角标跟在标题后，服务器名经语义标签读出。
class MusicServerAlbumListRow extends StatelessWidget {
  const MusicServerAlbumListRow({
    required this.browser,
    required this.album,
    this.device,
    super.key,
  });

  final MusicServerBrowser browser;
  final MusicServerAlbum album;

  /// 见 [MusicServerAlbumCard.device]。
  final MusicDeviceSource? device;

  @override
  Widget build(BuildContext context) => musicWithContextMenu(
    musicServerAlbumMenu(
      context,
      musicServerDatabaseOf(context),
      browser,
      album,
    ),
    MusicDeviceDim(online: device?.online ?? true, child: _buildRow(context)),
  );

  Widget _buildRow(BuildContext context) => Semantics(
    label: _serverAlbumSourceLabel(browser, device),
    child: MusicCollectionRow(
      title: album.title,
      coverPath: browser.coverUri(album.coverRef)?.toString(),
      subtitle: <String>[
        album.artist ?? t.music_artist_unknown,
        if (album.year != null) '${album.year}',
        if (album.trackCount != null)
          t.music_tracks_count(count: album.trackCount!),
        if (device case final MusicDeviceSource d) musicDeviceLabel(d),
      ].join(' · '),
      badges: <Widget>[
        if (device case final MusicDeviceSource d)
          MusicDeviceBadge(devices: <MusicDeviceSource>[d], size: 16)
        else
          const FushiIcon(FushiIcons.cloud, size: 16),
        if (musicServerPreviewOnly(browser)) const MusicPreviewBadge(),
      ],
      onTap: () => _openServerAlbum(context, browser, album, device: device),
    ),
  );
}

class _ArtistList extends StatelessWidget {
  const _ArtistList({
    required this.browser,
    required this.artists,
    required this.style,
  });

  final MusicServerBrowser browser;
  final List<MusicServerArtist> artists;

  /// 色块 / 单列行（墨水屏恒为原有的分组列表）。
  final MusicViewStyle style;

  void _open(BuildContext context, MusicServerArtist a) => unawaited(
    Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => MusicServerArtistPage(browser: browser, artist: a),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    ValueKey<String> keyOf(MusicServerArtist a) =>
        ValueKey<String>('music-server-artist-${a.id}');
    String? countOf(MusicServerArtist a) => a.albumCount == null
        ? null
        : t.music_server_album_count(count: a.albumCount!);
    String? coverOf(MusicServerArtist a) =>
        browser.coverUri(a.coverRef)?.toString();
    return FushiSkinSwitch(
      // Cupertino：圆形头像网格（Apple Music「艺人」）。
      apple: (BuildContext context) => AppleMusicCollectionView(
        itemCount: artists.length,
        tileBuilder: (BuildContext context, int i) => AppleMusicAutoCoverTile(
          key: keyOf(artists[i]),
          title: artists[i].name,
          subtitle: countOf(artists[i]),
          cover: coverOf(artists[i]),
          circular: true,
          onTap: () => _open(context, artists[i]),
        ),
        rowBuilder: (BuildContext context, int i) => AppleMusicEntityRow(
          key: keyOf(artists[i]),
          title: artists[i].name,
          subtitle: countOf(artists[i]) ?? '',
          cover: coverOf(artists[i]),
          circular: true,
          onTap: () => _open(context, artists[i]),
        ),
      ),
      material: (BuildContext context) {
        if (musicTrackRowSurfaceActive(context)) {
          return MusicStyledCollection(
            style: style,
            itemCount: artists.length,
            padding: musicBrowsePagePadding(context),
            blockBuilder:
                (BuildContext context, int i, FushiCoverBlockSize size) =>
                    MusicCollectionBlock(
                      key: keyOf(artists[i]),
                      size: size,
                      title: artists[i].name,
                      subtitle: countOf(artists[i]),
                      coverPath: coverOf(artists[i]),
                      circular: true,
                      onTap: () => _open(context, artists[i]),
                    ),
            rowBuilder: (BuildContext context, int i) => MusicCollectionRow(
              key: keyOf(artists[i]),
              title: artists[i].name,
              subtitle: countOf(artists[i]),
              coverPath: coverOf(artists[i]),
              circular: true,
              onTap: () => _open(context, artists[i]),
            ),
          );
        }
        // 墨水屏：原有的分组列表。
        return FushiEntranceScope(
          child: ListView.builder(
            padding: musicBrowsePagePadding(context),
            itemCount: artists.length,
            itemBuilder: fushiStaggeredItemBuilder((
              BuildContext context,
              int i,
            ) {
              final MusicServerArtist a = artists[i];
              final String? count = countOf(a);
              return FushiPressScale(
                child: FushiGroupedListItem(
                  key: keyOf(a),
                  index: i,
                  count: artists.length,
                  onTap: () => _open(context, a),
                  child: FushiListItem(
                    leading: const FushiListLeadingIcon(FushiIcons.person),
                    title: Text(a.name),
                    subtitle: count == null ? null : Text(count),
                    trailing: const FushiIcon(FushiIcons.chevronRight),
                  ),
                ),
              );
            }),
          ),
        );
      },
    );
  }
}

/// 授权失效时立即撤下相关详情，不在返回动画里继续显示旧封面与标题。
mixin _HostDetailAccess<T extends StatefulWidget>
    on State<T>, StateResourceScope<T> {
  MusicServerBrowser get browserForAccess;
  InterconnectMusicBrowser? _host;
  bool _revoked = false;
  @override
  void initState() {
    super.initState();
    if (browserForAccess case final InterconnectMusicBrowser host
        when host.canUnlock) {
      _host = host;
      listenTo(host.unlocked, _checkAccess);
    }
  }

  void _checkAccess() {
    if (!mounted || _revoked || _host!.unlocked.value) return;
    setState(() => _revoked = true);
    schedulePostFrame((_) {
      if (!mounted) return;
      final ModalRoute<dynamic>? route = ModalRoute.of(context);
      if (route != null && route.isActive && !route.isFirst) {
        route.navigator?.removeRoute(route);
      }
    });
  }

  @override
  Widget build(BuildContext context) =>
      _revoked ? const SizedBox.shrink() : buildDetail(context);
  Widget buildDetail(BuildContext context);
}

/// 一位艺人的专辑。
class MusicServerArtistPage extends StatefulWidget {
  const MusicServerArtistPage({
    super.key,
    required this.browser,
    required this.artist,
  });

  final MusicServerBrowser browser;
  final MusicServerArtist artist;

  @override
  State<MusicServerArtistPage> createState() => _MusicServerArtistPageState();
}

class _MusicServerArtistPageState extends State<MusicServerArtistPage>
    with
        StateResourceScope<MusicServerArtistPage>,
        _HostDetailAccess<MusicServerArtistPage> {
  @override
  MusicServerBrowser get browserForAccess => widget.browser;
  late Future<List<MusicServerAlbum>> _albums = widget.browser.artistAlbums(
    widget.artist.id,
  );

  /// 艺人全部专辑的曲目（入库 / 下载按钮用；专辑列表到了才取，各专辑串行）。
  Future<_ArtistTracks>? _tracks;
  List<MusicServerAlbum>? _tracksFor;

  Future<_ArtistTracks> _loadTracks(List<MusicServerAlbum> albums) async {
    final List<MusicServerTrack> tracks = <MusicServerTrack>[];
    final Map<String, MusicServerAlbum> albumOf = <String, MusicServerAlbum>{};
    for (final MusicServerAlbum a in albums) {
      for (final MusicServerTrack t in await widget.browser.albumTracks(a.id)) {
        if (albumOf.containsKey(t.id)) continue;
        albumOf[t.id] = a;
        tracks.add(t);
      }
    }
    return (tracks: tracks, albumOf: albumOf);
  }

  Widget? _collectionHeader(List<MusicServerAlbum> albums) {
    if (!musicServerKindStorable(widget.browser.kind) || albums.isEmpty) {
      return null;
    }
    if (!identical(_tracksFor, albums)) {
      _tracksFor = albums;
      _tracks = _loadTracks(albums);
    }
    return FutureBuilder<_ArtistTracks>(
      future: _tracks,
      builder: (BuildContext context, AsyncSnapshot<_ArtistTracks> snap) {
        final _ArtistTracks? data = snap.data;
        if (data == null) return const SizedBox.shrink();
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: MusicServerCollectionButtons(
            key: const ValueKey<String>('music-server-artist-collection'),
            db: musicServerDatabaseOf(context),
            browser: widget.browser,
            tracks: data.tracks,
            title: widget.artist.name,
            scope: 'artist',
            scopeId: widget.artist.id,
            albumTitleOf: (MusicServerTrack t) => data.albumOf[t.id]?.title,
          ),
        );
      },
    );
  }

  @override
  Widget buildDetail(BuildContext context) => switch (widget.browser) {
    final AppleMusicCatalogClient c => AppleMusicArtistPage(
      catalog: c,
      artist: widget.artist,
    ),
    _ => _buildGeneric(context),
  };

  Widget _buildGeneric(BuildContext context) => MusicViewStyleBuilder(
    kind: MusicViewKind.albums,
    fallback: MusicViewStyle.blocks,
    builder: (BuildContext context, MusicViewStyle style) => ListenableBuilder(
      // 收藏钮的心形随收藏状态刷新。
      listenable: MusicServerFavoriteStore.instance,
      builder: (BuildContext context, Widget? _) => musicBrowseScaffold(
        context,
        title: widget.artist.name,
        actions: <FushiToolbarItem>[
          ..._artistActions(context),
          ?musicViewStyleToggle(
            context,
            MusicViewKind.albums,
            style,
            gridCards: true,
            appleFixed: true,
          ),
        ],
        body: (BuildContext context) => FutureBuilder<List<MusicServerAlbum>>(
          future: _albums,
          builder:
              (
                BuildContext context,
                AsyncSnapshot<List<MusicServerAlbum>> snap,
              ) {
                if (snap.hasError) {
                  return musicBrowseErrorView(
                    context,
                    snap.error!,
                    () => setState(
                      () => _albums = widget.browser.artistAlbums(
                        widget.artist.id,
                      ),
                    ),
                  );
                }
                final List<MusicServerAlbum>? albums = snap.data;
                if (albums == null) return const FushiLoadingView();
                return _AlbumGrid(
                  browser: widget.browser,
                  albums: albums,
                  style: style,
                  header: _collectionHeader(albums),
                );
              },
        ),
      ),
    ),
  );

  /// 收藏这位艺人、以他为种子的即时混音（服务器支持时）。
  List<FushiToolbarItem> _artistActions(BuildContext context) {
    final MusicServerBrowser b = widget.browser;
    final MusicServerArtist a = widget.artist;
    final bool fav = MusicServerFavoriteStore.instance.isFavorite(
      b,
      MusicServerItemKind.artist,
      a.id,
      reported: a.favorite,
    );
    return <FushiToolbarItem>[
      if (musicServerCanInstantMix(b))
        FushiToolbarItem(
          key: const ValueKey<String>('music_server_artist_instant_mix'),
          icon: FushiIcons.cast,
          label: t.music_server_instant_mix,
          onPressed: () => unawaited(
            playMusicServerInstantMix(
              context,
              b,
              MusicServerItemKind.artist,
              a.id,
            ),
          ),
        ),
      if (musicServerCanFavorite(b))
        FushiToolbarItem(
          key: const ValueKey<String>('music_server_artist_favorite'),
          icon: musicServerFavoriteIcon(fav),
          label: fav ? t.music_favorite_remove : t.music_favorite_add,
          onPressed: () => unawaited(
            toggleMusicServerFavorite(
              b,
              MusicServerItemKind.artist,
              a.id,
              reported: a.favorite,
            ),
          ),
        ),
    ];
  }
}

/// 艺人页按专辑串起来的全部曲目与每首所在的专辑。
typedef _ArtistTracks = ({
  List<MusicServerTrack> tracks,
  Map<String, MusicServerAlbum> albumOf,
});

/// 一张服务器专辑：封面、整碟播放 / 随机、曲目表。
class MusicServerAlbumPage extends ConsumerStatefulWidget {
  const MusicServerAlbumPage({
    super.key,
    required this.browser,
    required this.album,
  });

  final MusicServerBrowser browser;
  final MusicServerAlbum album;

  @override
  ConsumerState<MusicServerAlbumPage> createState() =>
      _MusicServerAlbumPageState();
}

class _MusicServerAlbumPageState extends ConsumerState<MusicServerAlbumPage>
    with
        StateResourceScope<MusicServerAlbumPage>,
        _HostDetailAccess<MusicServerAlbumPage> {
  @override
  MusicServerBrowser get browserForAccess => widget.browser;
  late Future<List<MusicServerTrack>> _tracks = widget.browser.albumTracks(
    widget.album.id,
  );

  void _play(
    List<MusicServerTrack> tracks, {
    int? start,
    bool shuffle = false,
  }) {
    final MusicPlayerEngine engine = ref
        .read(musicHostProvider)
        .musicSession
        .engine;
    unawaited(
      engine.playQueue(
        musicServerPlayItems(ref, widget.browser, tracks, album: widget.album),
        startIndex: start,
        context: MusicQueueContext.album,
        shuffle: shuffle,
        source: MusicPlaySource.serverAlbum(
          widget.browser.serverId,
          widget.album.id,
          title: widget.album.title,
          cover: widget.browser.coverUri(widget.album.coverRef)?.toString(),
        ),
      ),
    );
    openMusicPlayerIfPreferred(context);
  }

  @override
  Widget buildDetail(BuildContext context) => MusicViewStyleBuilder(
    kind: MusicViewKind.tracks,
    fallback: MusicViewStyle.list,
    builder: _buildPage,
  );

  /// [style]：曲目区排成单列曲目行（原有）或多列封面色块。
  Widget _buildPage(BuildContext context, MusicViewStyle style) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final MusicServerAlbum album = widget.album;
    return musicBrowseScaffold(
      context,
      title: album.title,
      titleInBody: true,
      actions: <FushiToolbarItem>[
        ?musicViewStyleToggle(
          context,
          MusicViewKind.tracks,
          style,
          gridCards: false,
        ),
      ],
      body: (BuildContext context) => FutureBuilder<List<MusicServerTrack>>(
        future: _tracks,
        builder:
            (BuildContext context, AsyncSnapshot<List<MusicServerTrack>> snap) {
              if (snap.hasError) {
                return musicBrowseErrorView(
                  context,
                  snap.error!,
                  () => setState(
                    () => _tracks = widget.browser.albumTracks(album.id),
                  ),
                );
              }
              final List<MusicServerTrack>? tracks = snap.data;
              if (tracks == null) return const FushiLoadingView();
              final String? cover = widget.browser
                  .coverUri(album.coverRef)
                  ?.toString();
              final String meta = <String>[
                album.artist ?? t.music_artist_unknown,
                if (album.year != null) '${album.year}',
                t.music_tracks_count(count: tracks.length),
                widget.browser.displayName,
              ].join(' · ');
              final List<Widget> actions = <Widget>[
                FushiPressScale(
                  child: FushiFilledButton.icon(
                    size: FushiButtonSize.m,
                    key: const ValueKey<String>('music_server_album_play'),
                    onPressed: tracks.isEmpty ? null : () => _play(tracks),
                    icon: const FushiIcon(FushiIcons.play),
                    label: Text(t.music_play_all),
                  ),
                ),
                FushiPressScale(
                  child: FushiFilledButton.tonalIcon(
                    size: FushiButtonSize.m,
                    onPressed: tracks.isEmpty
                        ? null
                        : () => _play(tracks, shuffle: true),
                    icon: const FushiIcon(FushiIcons.shuffle),
                    label: Text(t.music_shuffle_play),
                  ),
                ),
                ...appleMusicCollectionActions(
                  context,
                  ref,
                  widget.browser,
                  album: album,
                ),
                // Jellyfin / Subsonic：整张专辑加入 / 移出音乐库、离线下载（状态按钮）。
                if (musicServerKindStorable(widget.browser.kind))
                  MusicServerCollectionButtons(
                    key: const ValueKey<String>(
                      'music-server-album-collection',
                    ),
                    db: musicServerDatabaseOf(context),
                    browser: widget.browser,
                    tracks: tracks,
                    title: album.title,
                    scope: 'album',
                    scopeId: album.id,
                    album: album,
                    albumTitleOf: (_) => album.title,
                  ),
                if (musicServerCanInstantMix(widget.browser))
                  FushiPressScale(
                    child: FushiFilledButton.tonalIcon(
                      key: const ValueKey<String>(
                        'music_server_album_instant_mix',
                      ),
                      size: FushiButtonSize.m,
                      onPressed: () => unawaited(
                        playMusicServerInstantMix(
                          context,
                          widget.browser,
                          MusicServerItemKind.album,
                          album.id,
                        ),
                      ),
                      icon: const FushiIcon(FushiIcons.cast),
                      label: Text(t.music_server_instant_mix),
                    ),
                  ),
                MusicServerFavoriteButton(
                  browser: widget.browser,
                  kind: MusicServerItemKind.album,
                  id: album.id,
                  reported: album.favorite,
                ),
                // 整张专辑生成日语字幕（Jellyfin / Subsonic）：逐首从服务器取音频再开面板。
                if (musicSubtitleGenerationSupported() &&
                    musicServerKindStorable(widget.browser.kind))
                  FushiPressScale(
                    child: FushiFilledButton.tonalIcon(
                      size: FushiButtonSize.m,
                      key: const ValueKey<String>(
                        'music_server_album_generate_subtitles',
                      ),
                      onPressed: tracks.isEmpty
                          ? null
                          : () => unawaited(
                              openMusicServerSubtitleGenerateSheet(
                                context: context,
                                appModel: ref.read(appProvider),
                                items: musicServerPlayItems(
                                  ref,
                                  widget.browser,
                                  tracks,
                                  album: album,
                                ),
                                title: album.title,
                                key:
                                    'music:server-album:${widget.browser.serverId}:${album.id}',
                              ),
                            ),
                      icon: const FushiIcon(FushiIcons.subtitles),
                      label: Text(t.music_subtitle_generate_album),
                    ),
                  ),
              ];
              Widget tile(int i, {FushiCoverBlockSize? block}) =>
                  MusicServerTrackTile(
                    key: ValueKey<String>('music-server-track-${tracks[i].id}'),
                    browser: widget.browser,
                    tracks: tracks,
                    index: i,
                    onPlay: (int i) => _play(tracks, start: i),
                    leading: MusicServerTrackLeading.trackNo,
                    hideArtist: album.artist,
                    block: block,
                  );
              final List<Widget> children = <Widget>[
                MusicDetailHero(
                  title: album.title,
                  coverPath: cover,
                  eyebrow: t.music_section_albums,
                  meta: meta,
                  actions: actions,
                  legacy: Wrap(
                    spacing: tokens.spacing.section,
                    runSpacing: tokens.spacing.gap,
                    crossAxisAlignment: WrapCrossAlignment.end,
                    children: <Widget>[
                      musicAlbumDetailCover(
                        MusicCover(
                          coverPath: cover,
                          size: kMusicAlbumDetailCoverSize,
                        ),
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          spacing: tokens.spacing.gap * 0.5,
                          children: <Widget>[
                            Text(
                              album.title,
                              style: context.fushiType.headlineSmall,
                            ),
                            Text(meta, style: context.fushiType.bodyMedium),
                            Wrap(
                              spacing: tokens.spacing.gap,
                              runSpacing: tokens.spacing.gap,
                              children: actions,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                for (int i = 0; i < tracks.length; i++) tile(i),
              ];
              final double heroGap = musicDetailHeroGap(
                context,
                tokens.spacing.gap,
              );
              if (musicCoverBlocksActive(context, style)) {
                return MusicStyledCollection(
                  style: style,
                  itemCount: tracks.length,
                  padding: musicBrowsePagePadding(context),
                  header: children.first,
                  headerGap: heroGap,
                  rowBuilder: (BuildContext context, int i) => tile(i),
                  blockBuilder:
                      (BuildContext context, int i, FushiCoverBlockSize size) =>
                          tile(i, block: size),
                );
              }
              return FushiEntranceScope(
                child: ListView.separated(
                  padding: musicBrowsePagePadding(context),
                  itemCount: children.length,
                  separatorBuilder: (_, int i) =>
                      SizedBox(height: i == 0 ? heroGap : 0),
                  itemBuilder: fushiStaggeredItemBuilder(
                    (BuildContext context, int i) => children[i],
                  ),
                ),
              );
            },
      ),
    );
  }
}

/// 搜索一台服务器（专辑 / 艺人 / 曲目）。
class MusicServerSearchPage extends ConsumerStatefulWidget {
  const MusicServerSearchPage({super.key, required this.browser});

  final MusicServerBrowser browser;

  @override
  ConsumerState<MusicServerSearchPage> createState() =>
      _MusicServerSearchPageState();
}

class _MusicServerSearchPageState extends ConsumerState<MusicServerSearchPage>
    with
        StateResourceScope<MusicServerSearchPage>,
        _HostDetailAccess<MusicServerSearchPage> {
  @override
  MusicServerBrowser get browserForAccess => widget.browser;
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  Future<MusicServerSearchResult>? _result;

  /// Apple Music catalog 的电台搜索结果（其它来源为 null）。
  Future<List<AppleMusicStation>>? _stations;

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _submit(String q) {
    if (q.trim().isEmpty) return;
    setState(() {
      final MusicServerBrowser b = widget.browser;
      if (b is AppleMusicCatalogClient) {
        final Future<AppleMusicSearchResult> all = b.searchAll(q);
        _result = all.then((AppleMusicSearchResult r) => r.result);
        _stations = all.then((AppleMusicSearchResult r) => r.stations);
      } else {
        _result = b.search(q);
        _stations = null;
      }
    });
  }

  @override
  Widget buildDetail(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return musicBrowseScaffold(
      context,
      title: t.music_server_search,
      body: (BuildContext context) => ListView(
        padding: musicBrowsePagePadding(context),
        children: <Widget>[
          FushiSearchField(
            controller: _controller,
            focusNode: _focus,
            autofocus: true,
            hintText: t.music_server_search_hint,
            onChanged: (_) {},
            onSubmitted: _submit,
          ),
          SizedBox(height: tokens.spacing.gap),
          if (_result != null)
            FutureBuilder<MusicServerSearchResult>(
              future: _result,
              builder:
                  (
                    BuildContext context,
                    AsyncSnapshot<MusicServerSearchResult> snap,
                  ) {
                    if (snap.hasError) {
                      return musicBrowseErrorView(
                        context,
                        snap.error!,
                        () => _submit(_controller.text),
                      );
                    }
                    final MusicServerSearchResult? r = snap.data;
                    if (r == null) return const FushiLoadingView();
                    if (r.isEmpty) {
                      return FushiPlaceholderMessage(
                        icon: FushiIcons.searchOff,
                        message: t.music_server_search_empty,
                      );
                    }
                    return FushiEntranceScope(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: tokens.spacing.gap,
                        children: <Widget>[
                          if (r.albums.isNotEmpty) ...<Widget>[
                            FushiSectionTitle(t.music_section_albums),
                            SizedBox(
                              height: musicShelfRowHeight(context),
                              // 桌面端默认 dragDevices 不含鼠标：专辑横排要鼠标也拖得动。
                              child: HorizontalDragScrollable(
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: r.albums.length,
                                  separatorBuilder: (_, _) =>
                                      SizedBox(width: tokens.spacing.gap),
                                  itemBuilder: fushiStaggeredItemBuilder(
                                    (BuildContext context, int i) => SizedBox(
                                      width: kMusicShelfCardWidth,
                                      child: MusicServerAlbumCard(
                                        browser: widget.browser,
                                        album: r.albums[i],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                          if (r.playlists.isNotEmpty) ...<Widget>[
                            FushiSectionTitle(t.music_section_playlists),
                            SizedBox(
                              height: musicShelfRowHeight(context),
                              child: HorizontalDragScrollable(
                                child: ListView.separated(
                                  scrollDirection: Axis.horizontal,
                                  itemCount: r.playlists.length,
                                  separatorBuilder: (_, _) =>
                                      SizedBox(width: tokens.spacing.gap),
                                  itemBuilder: fushiStaggeredItemBuilder(
                                    (BuildContext context, int i) => SizedBox(
                                      width: kMusicShelfCardWidth,
                                      child: MusicServerPlaylistCard(
                                        browser: widget.browser,
                                        playlist: r.playlists[i],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                          if (_stations
                              case final Future<List<AppleMusicStation>>
                                  stations)
                            AppleMusicStationsFutureRow(
                              catalog:
                                  widget.browser as AppleMusicCatalogClient,
                              stations: stations,
                            ),
                          if (r.tracks.isNotEmpty) ...<Widget>[
                            FushiSectionTitle(t.music_section_songs),
                            for (int i = 0; i < r.tracks.length; i++)
                              MusicServerTrackTile(
                                browser: widget.browser,
                                tracks: r.tracks,
                                index: i,
                                showAlbum: true,
                                onPlay: (int i) {
                                  unawaited(
                                    ref
                                        .read(musicHostProvider)
                                        .musicSession
                                        .engine
                                        .playQueue(
                                          musicServerPlayItems(
                                            ref,
                                            widget.browser,
                                            r.tracks,
                                          ),
                                          startIndex: i,
                                        ),
                                  );
                                  openMusicPlayerIfPreferred(context);
                                },
                              ),
                          ],
                          if (r.artists.isNotEmpty) ...<Widget>[
                            FushiSectionTitle(t.music_section_artists),
                            _ArtistColumn(
                              browser: widget.browser,
                              artists: r.artists,
                            ),
                          ],
                        ],
                      ),
                    );
                  },
            ),
        ],
      ),
    );
  }
}

class _ArtistColumn extends StatelessWidget {
  const _ArtistColumn({required this.browser, required this.artists});

  final MusicServerBrowser browser;
  final List<MusicServerArtist> artists;

  @override
  Widget build(BuildContext context) => Column(
    children: <Widget>[
      for (int i = 0; i < artists.length; i++)
        if (musicTrackRowSurfaceActive(context))
          MusicTrackRowSurface(
            title: artists[i].name,
            leading: const FushiListLeadingIcon(FushiIcons.person),
            onTap: () => unawaited(
              Navigator.of(context).push<void>(
                adaptivePageRoute<void>(
                  context: context,
                  builder: (_) => MusicServerArtistPage(
                    browser: browser,
                    artist: artists[i],
                  ),
                ),
              ),
            ),
            trailing: const <Widget>[FushiIcon(FushiIcons.chevronRight)],
          )
        else
          FushiPressScale(
            child: FushiGroupedListItem(
              index: i,
              count: artists.length,
              onTap: () => unawaited(
                Navigator.of(context).push<void>(
                  adaptivePageRoute<void>(
                    context: context,
                    builder: (_) => MusicServerArtistPage(
                      browser: browser,
                      artist: artists[i],
                    ),
                  ),
                ),
              ),
              child: FushiListItem(
                leading: const FushiListLeadingIcon(FushiIcons.person),
                title: Text(artists[i].name),
                trailing: const FushiIcon(FushiIcons.chevronRight),
              ),
            ),
          ),
    ],
  );
}

/// 曲目行最前面显示什么。
enum MusicServerTrackLeading { trackNo, position, icon }

/// 一首服务器曲目的列表行（专辑 / 歌单 / 搜索 / Apple Music 榜单共用）：标题、艺人（与
/// [hideArtist] 相同时不重复显示）、时长；Apple Music 曲目尾部多一个「更多」按钮（喜欢 /
/// 加入资料库 / 加入歌单 / 电台 / 去艺人 …）。点整行交给 [onPlay]（传行号）。
class MusicServerTrackTile extends StatelessWidget {
  const MusicServerTrackTile({
    super.key,
    required this.browser,
    required this.tracks,
    required this.index,
    required this.onPlay,
    this.leading = MusicServerTrackLeading.icon,
    this.hideArtist,
    this.showAlbum = false,
    this.block,
    this.separator,
  });

  final MusicServerBrowser browser;
  final List<MusicServerTrack> tracks;
  final int index;

  /// Cupertino 行底细线；null = 不是 [tracks] 最后一首就画（分页列按列传）。
  final bool? separator;
  final void Function(int index) onPlay;
  final MusicServerTrackLeading leading;
  final String? hideArtist;
  final bool showAlbum;

  /// 非 null（且重设计外壳生效）时这首画成歌单详情网格里的一格封面色块
  /// （[MusicTrackBlock]），值是这一格的尺寸档；null = 曲目行。
  final FushiCoverBlockSize? block;

  @override
  Widget build(BuildContext context) {
    final MusicServerTrack track = tracks[index];
    final String subtitle = <String>[
      if (track.artist != null && track.artist != hideArtist) track.artist!,
      if (showAlbum && track.album != null) track.album!,
    ].join(' · ');
    final MusicItemMenu? menu =
        appleMusicTrackMenu(context, browser, track) ??
        musicServerTrackMenu(context, browser, track) ??
        musicServerTrackLibraryMenu(context, browser, track);
    final FushiCoverBlockSize? blockSize = block;
    Widget buildMaterial(BuildContext context) {
      if (blockSize != null && musicTrackRowSurfaceActive(context)) {
        return musicWithContextMenu(
          menu,
          MusicNowPlayingTrack(
            trackUid: musicServerTrackUid(browser.serverId, track.id),
            builder: (BuildContext context, bool playing) => MusicTrackBlock(
              size: blockSize,
              title: track.title,
              subtitle: subtitle,
              coverPath: browser.coverUri(track.coverRef)?.toString(),
              durationText: formatMusicDuration(track.durationMs),
              playing: playing,
              onTap: () => onPlay(index),
              menu: menu,
            ),
          ),
        );
      }
      if (musicTrackRowSurfaceActive(context)) {
        return musicWithContextMenu(
          menu,
          MusicNowPlayingTrack(
            trackUid: musicServerTrackUid(browser.serverId, track.id),
            builder: (BuildContext context, bool playing) =>
                MusicTrackRowSurface(
                  title: track.title,
                  subtitle: subtitle,
                  ordinal: switch (leading) {
                    MusicServerTrackLeading.icon => null,
                    MusicServerTrackLeading.position => '${index + 1}',
                    MusicServerTrackLeading.trackNo =>
                      track.trackNo?.toString() ?? '',
                  },
                  leading: leading == MusicServerTrackLeading.icon
                      ? const FushiListLeadingIcon(FushiIcons.music)
                      : null,
                  coverPath: browser.coverUri(track.coverRef)?.toString(),
                  badges: <Widget>[
                    if (musicServerPreviewOnly(browser))
                      const MusicPreviewBadge(),
                    MusicServerTrackDownloadBadge(
                      browser: browser,
                      track: track,
                    ),
                    MusicServerFavoriteBadge(browser: browser, track: track),
                  ],
                  durationText: formatMusicDuration(track.durationMs),
                  playing: playing,
                  onTap: () => onPlay(index),
                  trailing: <Widget>[?menu?.button()],
                ),
          ),
        );
      }
      return musicWithContextMenu(
        menu,
        FushiPressScale(
          child: FushiGroupedListItem(
            index: index,
            count: tracks.length,
            onTap: () => onPlay(index),
            child: FushiListItem(
              leading: switch (leading) {
                MusicServerTrackLeading.icon => const FushiListLeadingIcon(
                  FushiIcons.music,
                ),
                MusicServerTrackLeading.trackNo ||
                MusicServerTrackLeading.position => SizedBox(
                  width: 28,
                  child: Text(
                    leading == MusicServerTrackLeading.position
                        ? '${index + 1}'
                        : track.trackNo?.toString() ?? '',
                    textAlign: TextAlign.end,
                    style: context.fushiType.bodySmall,
                  ),
                ),
              },
              title: Text(
                track.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: subtitle.isEmpty
                  ? null
                  : Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (musicServerPreviewOnly(browser))
                    const Padding(
                      padding: EdgeInsetsDirectional.only(end: 8),
                      child: MusicPreviewBadge(),
                    ),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: MusicServerTrackDownloadBadge(
                      browser: browser,
                      track: track,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: MusicServerFavoriteBadge(
                      browser: browser,
                      track: track,
                    ),
                  ),
                  Text(
                    formatMusicDuration(track.durationMs),
                    style: context.fushiType.bodySmall,
                  ),
                  ?menu?.button(),
                ],
              ),
            ),
          ),
        ),
      );
    }

    if (blockSize != null) return buildMaterial(context);
    return FushiSkinSwitch(
      apple: (BuildContext context) {
        return musicWithContextMenu(
          menu,
          MusicNowPlayingTrack(
            trackUid: musicServerTrackUid(browser.serverId, track.id),
            builder: (BuildContext context, bool playing) => AppleMusicSongRow(
              key: ValueKey<String>('music-server-track-${track.id}'),
              title: track.title,
              subtitle: subtitle,
              cover: browser.coverUri(track.coverRef)?.toString(),
              playing: playing,
              separator: separator ?? index < tracks.length - 1,
              ordinal: switch (leading) {
                MusicServerTrackLeading.icon => null,
                MusicServerTrackLeading.position => '${index + 1}',
                MusicServerTrackLeading.trackNo =>
                  track.trackNo?.toString() ?? '',
              },
              badges: <Widget>[
                if (musicServerPreviewOnly(browser)) const MusicPreviewBadge(),
                MusicServerTrackDownloadBadge(browser: browser, track: track),
                MusicServerFavoriteBadge(browser: browser, track: track),
              ],
              durationText: formatMusicDuration(track.durationMs),
              onTap: () => onPlay(index),
              trailing: <Widget>[?menu?.button()],
            ),
          ),
        );
      },
      material: buildMaterial,
    );
  }
}

/// 服务器上收藏了的曲目行尾的小心形（随 [MusicServerFavoriteStore] 刷新；没收藏 / 服务器
/// 不能收藏时不占位）。
class MusicServerFavoriteBadge extends StatelessWidget {
  const MusicServerFavoriteBadge({
    super.key,
    required this.browser,
    required this.track,
  });

  final MusicServerBrowser browser;
  final MusicServerTrack track;

  @override
  Widget build(BuildContext context) {
    if (!musicServerCanFavorite(browser)) return const SizedBox.shrink();
    final MusicServerFavoriteStore store = MusicServerFavoriteStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (BuildContext context, Widget? _) =>
          store.isFavorite(
            browser,
            MusicServerItemKind.track,
            track.id,
            reported: track.favorite,
          )
          ? Semantics(
              label: t.music_server_section_favorites,
              child: FushiIcon(
                musicServerFavoriteIcon(true),
                key: ValueKey<String>('music-server-track-fav-${track.id}'),
                size: 16,
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}

/// 服务器歌单卡（与专辑卡同一套「唱片」几何，副行是作者 / 曲目数）。
///
/// 歌单的「色块 / 列表」样式：[block] 非 null 画成封面色块，[row] 画成单列行
/// （封面、歌单名、作者 · 曲目数）；都没给是原有的唱片网格卡。
class MusicServerPlaylistCard extends StatelessWidget {
  const MusicServerPlaylistCard({
    super.key,
    required this.browser,
    required this.playlist,
    this.onChanged,
    this.block,
    this.row = false,
  });

  final MusicServerBrowser browser;
  final MusicServerPlaylist playlist;

  /// 打开的歌单页里改了歌单（改名 / 删除 / 曲目）时调用。
  final VoidCallback? onChanged;

  /// 非 null = 封面色块（色块样式，色块布局下）。
  final FushiCoverBlockSize? block;

  /// 单列行（列表样式）。
  final bool row;

  void _open(BuildContext context) => unawaited(
    Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        zoomFromCard: true,
        builder: (_) => MusicServerPlaylistPage(
          browser: browser,
          playlist: playlist,
          onChanged: onChanged,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final String subtitle = <String>[
      ?playlist.curator,
      if (playlist.trackCount != null)
        t.music_tracks_count(count: playlist.trackCount!),
    ].join(' · ');
    final String? cover = browser.coverUri(playlist.coverRef)?.toString();
    final FushiCoverBlockSize? blockSize = block;
    Widget buildMaterial(BuildContext context) {
      if (row) {
        return Semantics(
          label: browser.displayName,
          child: MusicCollectionRow(
            title: playlist.title,
            subtitle: subtitle,
            coverPath: cover,
            badges: <Widget>[
              if (musicServerPreviewOnly(browser)) const MusicPreviewBadge(),
            ],
            onTap: () => _open(context),
          ),
        );
      }
      if (blockSize != null) {
        return Semantics(
          label: browser.displayName,
          child: MusicCollectionBlock(
            size: blockSize,
            metaKey: ValueKey<String>(
              'music-server-playlist-meta-${playlist.id}',
            ),
            title: playlist.title,
            subtitle: subtitle,
            coverPath: cover,
            leadingIcon: FushiIcons.playlist,
            trailing: musicServerPreviewOnly(browser)
                ? const MusicPreviewBadge()
                : null,
            onTap: () => _open(context),
          ),
        );
      }
      return FushiHoverLift(
        scale: kMusicHoverLiftScale,
        builder: (BuildContext context, bool _) => shelfCoverCard(
          onTap: () => _open(context),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              AspectRatio(
                aspectRatio: kShelfAlbumAspectRatio,
                child: ShelfCoverFrame(child: MusicCover(coverPath: cover)),
              ),
              Semantics(
                label: browser.displayName,
                child: ShelfCardMeta(
                  key: ValueKey<String>(
                    'music-server-playlist-meta-${playlist.id}',
                  ),
                  title: playlist.title,
                  leadingIcon: FushiIcons.playlist,
                  subtitle: subtitle,
                  trailing: musicServerPreviewOnly(browser)
                      ? const MusicPreviewBadge()
                      : null,
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (blockSize != null) return buildMaterial(context);
    return FushiSkinSwitch(
      apple: (BuildContext context) {
        return Semantics(
          label: browser.displayName,
          child: row
              ? AppleMusicEntityRow(
                  title: playlist.title,
                  subtitle: subtitle,
                  cover: cover,
                  badges: <Widget>[
                    if (musicServerPreviewOnly(browser))
                      const MusicPreviewBadge(),
                  ],
                  onTap: () => _open(context),
                )
              : AppleMusicAutoCoverTile(
                  key: ValueKey<String>(
                    'music-server-playlist-meta-${playlist.id}',
                  ),
                  title: playlist.title,
                  subtitle: subtitle,
                  cover: cover,
                  subtitleTrailing: musicServerPreviewOnly(browser)
                      ? const MusicPreviewBadge()
                      : null,
                  onTap: () => _open(context),
                ),
        );
      },
      material: buildMaterial,
    );
  }
}

/// 「歌单」分区：一台服务器的歌单网格（按服务器分页往下翻）。Apple Music 资料库在顶部多一个
/// 「新建歌单」。
class MusicServerPlaylistsView extends StatefulWidget {
  const MusicServerPlaylistsView({
    super.key,
    required this.browser,
    this.style = MusicViewStyle.blocks,
  });

  final MusicServerBrowser browser;

  /// 色块（封面网格布局下是原有的唱片网格卡）/ 单列行。
  final MusicViewStyle style;

  @override
  State<MusicServerPlaylistsView> createState() =>
      _MusicServerPlaylistsViewState();
}

class _MusicServerPlaylistsViewState extends State<MusicServerPlaylistsView> {
  final List<MusicServerPlaylist> _items = <MusicServerPlaylist>[];
  int? _next = 0;
  bool _loading = false;
  Object? _error;

  /// 重读代次：新建歌单后整表重读，晚回来的旧页丢掉。
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_loadMore());
  }

  Future<void> _loadMore() async {
    final int? offset = _next;
    if (_loading || offset == null) return;
    final int gen = _gen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final MusicServerPage<MusicServerPlaylist> page = await widget.browser
          .listPlaylists(offset: offset);
      if (!mounted || gen != _gen) return;
      setState(() {
        _items.addAll(page.items);
        _next = page.nextOffset;
      });
    } on Object catch (e) {
      if (mounted && gen == _gen) setState(() => _error = e);
    } finally {
      if (mounted && gen == _gen) setState(() => _loading = false);
    }
  }

  void _reload() {
    setState(() {
      _gen++;
      _items.clear();
      _next = 0;
      _loading = false;
      _error = null;
    });
    unawaited(_loadMore());
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    if (_error != null && _items.isEmpty) {
      return musicBrowseErrorView(context, _error!, _reload);
    }
    if (_items.isEmpty && (_loading || _next != null)) {
      return const FushiLoadingView();
    }
    final Widget? create =
        appleMusicCreatePlaylistButton(
          context,
          widget.browser,
          onCreated: _reload,
        ) ??
        _serverCreatePlaylistButton(
          context,
          widget.browser,
          onCreated: _reload,
        );
    if (_items.isEmpty) {
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.playlist,
          message: t.music_playlists_empty,
          action: create,
        ),
      );
    }
    MusicServerPlaylistCard card(
      int i, {
      FushiCoverBlockSize? block,
      bool row = false,
    }) => MusicServerPlaylistCard(
      key: ValueKey<String>('music-server-playlist-${_items[i].id}'),
      browser: widget.browser,
      playlist: _items[i],
      onChanged: _reload,
      block: block,
      row: row,
    );
    final Widget? footer = _next == null && !_loading
        ? null
        : FushiLoadMoreFooter(
            status: FushiLoadMoreStatus.of(
              hasMore: _next != null,
              loading: _loading,
              failed: _error != null,
            ),
            onLoadMore: () => unawaited(_loadMore()),
          );
    final Widget? header = create == null
        ? null
        : Align(alignment: AlignmentDirectional.centerStart, child: create);
    return NotificationListener<ScrollNotification>(
      onNotification: (ScrollNotification n) {
        if (_error == null && n.metrics.extentAfter < 600) {
          unawaited(_loadMore());
        }
        return false;
      },
      child: FushiSkinSwitch(
        // Cupertino：平封面网格（卡片自己画 Apple 版）。
        apple: (BuildContext context) => AppleMusicCollectionView(
          itemCount: _items.length,
          header: header,
          footer: footer,
          tileBuilder: (BuildContext context, int i) => card(i),
          rowBuilder: (BuildContext context, int i) => card(i, row: true),
        ),
        material: (BuildContext context) => MusicStyledCollection(
          style: widget.style,
          itemCount: _items.length,
          padding: musicBrowsePagePadding(context),
          header: header,
          footer: footer,
          headerGap: tokens.spacing.gap,
          gridMaterial: ShelfCoverMaterial.glossyAlbum,
          gridDelegate: musicAlbumGridDelegate,
          gridCardBuilder: (BuildContext context, int i) => card(i),
          blockBuilder:
              (BuildContext context, int i, FushiCoverBlockSize size) =>
                  card(i, block: size),
          rowBuilder: (BuildContext context, int i) => card(i, row: true),
        ),
      ),
    );
  }
}

/// 能改歌单的服务器（Jellyfin / Emby）曲目的菜单：加入服务器歌单（含新建），以及加入 /
/// 移出本机音乐库、加入本地歌单（v149，[musicServerTrackLibraryActions]）。Apple Music 走
/// 自己的菜单（[appleMusicTrackMenu]），不能改歌单的来源回 null（由
/// [musicServerTrackLibraryMenu] 出入库菜单）。
MusicItemMenu? musicServerTrackMenu(
  BuildContext context,
  MusicServerBrowser browser,
  MusicServerTrack track, {
  String? albumTitle,
}) {
  final MusicServerPlaylistEditor? editor = MusicServerPlaylistEditor.of(
    browser,
  );
  if (editor == null) return null;
  final AppModel app = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appProvider);
  return MusicItemMenu(
    buttonKey: ValueKey<String>('music-server-track-menu-${track.id}'),
    open: (MusicMenuAnchor? anchor) => unawaited(() async {
      // 右键坐标只在同步派发期间可读：第一个 await 之前取好。
      final MusicMenuAnchor? at = anchor ?? musicContextMenuAnchor();
      final List<MusicMenuAction> library = app.isDatabaseReady
          ? await musicServerTrackLibraryActions(
              app.database,
              browser,
              track,
              albumTitle: albumTitle,
              playlistLabel: t.music_action_add_to_local_playlist,
              downloads: musicServerDownloadServiceOf(
                context,
                app.database,
                browser,
              ),
            )
          : const <MusicMenuAction>[];
      if (!context.mounted) return;
      await showMusicActionMenu(
        context,
        anchor: at,
        errorText: musicPlaylistErrorText,
        actions: <MusicMenuAction>[
          MusicMenuAction(
            id: 'addToPlaylist',
            label: t.music_action_add_to_playlist,
            icon: FushiIcons.playlist,
            run: (BuildContext c) =>
                musicAddToPlaylist(c, editor, <String>[track.id]),
          ),
          ...musicServerItemActions(
            browser,
            MusicServerItemKind.track,
            track.id,
            reportedFavorite: track.favorite,
          ),
          ...library,
          ...musicServerSubtitleMenuActions(
            app,
            browser,
            track,
            albumTitle: albumTitle,
          ),
        ],
      );
    }()),
  );
}

/// 「歌单」分区顶部的「新建歌单」（能改歌单的服务器）；其它来源回 null。
Widget? _serverCreatePlaylistButton(
  BuildContext context,
  MusicServerBrowser browser, {
  required VoidCallback onCreated,
}) {
  final MusicServerPlaylistEditor? editor = MusicServerPlaylistEditor.of(
    browser,
  );
  if (editor == null) return null;
  return musicCreatePlaylistButton(
    context,
    editor,
    key: const ValueKey<String>('music-server-new-playlist'),
    onCreated: onCreated,
    errorText: musicPlaylistErrorText,
  );
}

/// 一个服务器歌单：封面、简介、整单播放 / 随机、曲目表（歌单顺序）。能改歌单的服务器
/// （Jellyfin / Emby）且歌单可改时，曲目可拖拽重排、可从歌单移除，并能改名 / 删除；
/// 这类服务器都能导出 `.m3u8`（只收服务器报了文件路径的曲目）。
class MusicServerPlaylistPage extends ConsumerStatefulWidget {
  const MusicServerPlaylistPage({
    super.key,
    required this.browser,
    required this.playlist,
    this.onChanged,
  });

  final MusicServerBrowser browser;
  final MusicServerPlaylist playlist;

  /// 改名 / 删除 / 改了曲目之后调用（歌单网格据此重读）。
  final VoidCallback? onChanged;

  @override
  ConsumerState<MusicServerPlaylistPage> createState() =>
      _MusicServerPlaylistPageState();
}

class _MusicServerPlaylistPageState
    extends ConsumerState<MusicServerPlaylistPage>
    with
        StateResourceScope<MusicServerPlaylistPage>,
        _HostDetailAccess<MusicServerPlaylistPage> {
  @override
  MusicServerBrowser get browserForAccess => widget.browser;
  List<MusicServerTrack>? _tracks;
  Object? _error;
  late String _title = widget.playlist.title;

  /// 重读代次：晚回来的旧请求丢掉。
  int _gen = 0;

  MusicServerPlaylistEditing? get _editing =>
      widget.browser is MusicServerPlaylistEditing
      ? widget.browser as MusicServerPlaylistEditing
      : null;

  /// 本页能不能改这个歌单。
  bool get _editable => _editing != null && widget.playlist.editable;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    final int gen = ++_gen;
    setState(() => _error = null);
    try {
      final List<MusicServerTrack> tracks = await widget.browser.playlistTracks(
        widget.playlist.id,
      );
      if (mounted && gen == _gen) setState(() => _tracks = tracks);
    } on Object catch (e) {
      if (mounted && gen == _gen) setState(() => _error = e);
    }
  }

  void _play(
    List<MusicServerTrack> tracks, {
    int? start,
    bool shuffle = false,
  }) {
    final MusicPlayerEngine engine = ref
        .read(musicHostProvider)
        .musicSession
        .engine;
    final MusicServerPlaylist p = widget.playlist;
    unawaited(
      engine.playQueue(
        musicServerPlayItems(ref, widget.browser, tracks),
        startIndex: start,
        shuffle: shuffle,
        source: MusicPlaySource.serverPlaylist(
          widget.browser.serverId,
          p.id,
          title: _title,
          cover: widget.browser.coverUri(p.coverRef)?.toString(),
        ),
      ),
    );
    openMusicPlayerIfPreferred(context);
  }

  /// 改动成功后：通知网格、按服务器结果重读（条目 id 以服务器为准）。
  void _changed() {
    widget.onChanged?.call();
    unawaited(_reload());
  }

  Future<void> _reorder(int from, int to) async {
    final List<MusicServerTrack>? tracks = _tracks;
    final MusicServerPlaylistEditing? editing = _editing;
    if (tracks == null || editing == null || from == to) return;
    final String? entryId = tracks[from].playlistEntryId;
    if (entryId == null) return;
    final List<MusicServerTrack> next = List<MusicServerTrack>.of(tracks);
    next.insert(to, next.removeAt(from));
    setState(() => _tracks = next);
    try {
      await editing.movePlaylistEntry(widget.playlist.id, entryId, to);
    } on Object catch (e) {
      FushiToast.show(
        msg: musicPlaylistErrorText(e),
        severity: ToastSeverity.error,
      );
    }
    _changed();
  }

  Future<void> _remove(MusicServerTrack track) async {
    final MusicServerPlaylistEditing? editing = _editing;
    final String? entryId = track.playlistEntryId;
    if (editing == null || entryId == null) return;
    await editing.removeFromPlaylist(widget.playlist.id, <String>[entryId]);
    FushiToast.show(
      msg: t.music_action_removed_from_playlist(name: _title),
      severity: ToastSeverity.success,
    );
    _changed();
  }

  MusicItemMenu? _rowMenu(BuildContext context, int i) {
    final MusicServerTrack track = _tracks![i];
    final MusicServerPlaylistEditor? editor = MusicServerPlaylistEditor.of(
      widget.browser,
    );
    if (editor == null) {
      return appleMusicTrackMenu(context, widget.browser, track);
    }
    return MusicItemMenu(
      buttonKey: ValueKey<String>(
        'music-server-playlist-row-menu-$i-${track.id}',
      ),
      open: (MusicMenuAnchor? anchor) => unawaited(
        showMusicActionMenu(
          context,
          anchor: anchor,
          errorText: musicPlaylistErrorText,
          actions: <MusicMenuAction>[
            if (_editable && track.playlistEntryId != null)
              MusicMenuAction(
                id: 'remove',
                label: t.music_action_remove_from_playlist,
                icon: FushiIcons.removeCircle,
                run: (_) => _remove(track),
              ),
            MusicMenuAction(
              id: 'addToPlaylist',
              label: t.music_action_add_to_playlist,
              icon: FushiIcons.playlist,
              run: (BuildContext c) async {
                if (await musicAddToPlaylist(c, editor, <String>[track.id])) {
                  widget.onChanged?.call();
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _editActions(
    BuildContext context,
    List<MusicServerTrack> tracks,
  ) {
    final MusicServerPlaylistEditing? editing = _editing;
    if (editing == null) return const <Widget>[];
    return <Widget>[
      if (_editable)
        FushiIconButton(
          key: const ValueKey<String>('music_server_playlist_rename'),
          icon: FushiIcons.edit,
          tooltip: t.music_action_rename_playlist,
          padTouchTarget: true,
          onTap: () async {
            final String? name = await musicRenamePlaylist(
              context,
              current: _title,
              rename: (String name) =>
                  editing.renamePlaylist(widget.playlist.id, name),
            );
            if (name == null || !mounted) return;
            setState(() => _title = name);
            widget.onChanged?.call();
          },
        ),
      FushiIconButton(
        key: const ValueKey<String>('music_server_playlist_export'),
        icon: FushiIcons.share,
        tooltip: t.music_action_export_playlist,
        padTouchTarget: true,
        onTap: tracks.isEmpty
            ? null
            : () {
                final ({List<MusicPlaylistExportItem> items, int skipped}) r =
                    musicServerExportItems(tracks);
                unawaited(
                  musicExportPlaylistM3u8(
                    name: _title,
                    items: r.items,
                    skipped: r.skipped,
                  ),
                );
              },
      ),
      if (_editable)
        FushiIconButton(
          key: const ValueKey<String>('music_server_playlist_delete'),
          icon: FushiIcons.delete,
          tooltip: t.music_action_delete_playlist,
          padTouchTarget: true,
          onTap: () async {
            final bool deleted = await musicDeletePlaylist(
              context,
              name: _title,
              delete: () => editing.deletePlaylist(widget.playlist.id),
            );
            if (!deleted || !context.mounted) return;
            widget.onChanged?.call();
            unawaited(Navigator.of(context).maybePop());
          },
        ),
    ];
  }

  @override
  Widget buildDetail(BuildContext context) => MusicViewStyleBuilder(
    kind: MusicViewKind.tracks,
    fallback: MusicViewStyle.blocks,
    builder: _buildPage,
  );

  Widget _buildPage(BuildContext context, MusicViewStyle layout) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final MusicServerPlaylist p = widget.playlist;
    final List<MusicServerTrack>? tracks = _tracks;
    final Object? error = _error;
    // 不可编辑的歌单曲目区可在色块 / 列表之间切换；可编辑的（要拖动排序）恒为
    // 单列曲目行，不给切换键。
    final bool switchable =
        tracks != null &&
        tracks.isNotEmpty &&
        _editing == null &&
        musicTrackRowSurfaceActive(context);
    // 正文是构建器：留白（[musicBrowsePagePadding]）要用脚手架之下的 context 量。
    final WidgetBuilder body;
    if (error != null && tracks == null) {
      body = (BuildContext context) =>
          musicBrowseErrorView(context, error, () => unawaited(_reload()));
    } else if (tracks == null) {
      body = (_) => const FushiLoadingView();
    } else {
      final bool reorderable =
          _editable &&
          tracks.every((MusicServerTrack tr) => tr.playlistEntryId != null);
      final String? cover = widget.browser.coverUri(p.coverRef)?.toString();
      final String meta = <String>[
        if (p.curator != null) t.music_plugin_playlist_by(name: p.curator!),
        t.music_tracks_count(count: tracks.length),
        widget.browser.displayName,
      ].join(' · ');
      final String? description = p.description;
      final List<Widget> actions = <Widget>[
        FushiPressScale(
          child: FushiFilledButton.icon(
            size: FushiButtonSize.m,
            key: const ValueKey<String>('music_server_playlist_play'),
            onPressed: tracks.isEmpty ? null : () => _play(tracks),
            icon: const FushiIcon(FushiIcons.play),
            label: Text(t.music_play_all),
          ),
        ),
        FushiPressScale(
          child: FushiFilledButton.tonalIcon(
            size: FushiButtonSize.m,
            onPressed: tracks.isEmpty
                ? null
                : () => _play(tracks, shuffle: true),
            icon: const FushiIcon(FushiIcons.shuffle),
            label: Text(t.music_shuffle_play),
          ),
        ),
        ...appleMusicCollectionActions(
          context,
          ref,
          widget.browser,
          playlist: p,
        ),
        ..._editActions(context, tracks),
      ];
      final List<Widget> children = <Widget>[
        MusicDetailHero(
          title: _title,
          coverPath: cover,
          eyebrow: t.music_section_playlists,
          meta: meta,
          note: description == null
              ? null
              : (BuildContext context, TextStyle style, Color _) => Text(
                  description,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: style,
                ),
          actions: actions,
          legacy: Wrap(
            spacing: tokens.spacing.section,
            runSpacing: tokens.spacing.gap,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: <Widget>[
              musicAlbumDetailCover(
                MusicCover(coverPath: cover, size: kMusicAlbumDetailCoverSize),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  spacing: tokens.spacing.gap * 0.5,
                  children: <Widget>[
                    Text(_title, style: context.fushiType.headlineSmall),
                    Text(meta, style: context.fushiType.bodyMedium),
                    if (description != null)
                      Text(
                        description,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: context.fushiType.bodySmall,
                      ),
                    Wrap(
                      spacing: tokens.spacing.gap,
                      runSpacing: tokens.spacing.gap,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: actions,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (tracks.isEmpty)
          FushiPlaceholderMessage(
            icon: FushiIcons.playlist,
            message: t.music_server_playlist_empty,
          )
        else if (_editing != null)
          MusicPlaylistTrackColumn(
            rows: <MusicPlaylistTrackRowData>[
              for (int i = 0; i < tracks.length; i++)
                MusicPlaylistTrackRowData(
                  key: tracks[i].playlistEntryId ?? '$i-${tracks[i].id}',
                  title: tracks[i].title,
                  subtitle: <String>[
                    ?tracks[i].artist,
                    ?tracks[i].album,
                  ].join(' · '),
                  durationMs: tracks[i].durationMs,
                  trackUid: musicServerTrackUid(
                    widget.browser.serverId,
                    tracks[i].id,
                  ),
                  coverPath: widget.browser
                      .coverUri(tracks[i].coverRef)
                      ?.toString(),
                ),
            ],
            onPlay: (int i) => _play(tracks, start: i),
            onReorder: reorderable
                ? (int from, int to) => unawaited(_reorder(from, to))
                : null,
            menuOf: _rowMenu,
          )
        else
          for (int i = 0; i < tracks.length; i++)
            MusicServerTrackTile(
              key: ValueKey<String>(
                'music-server-playlist-track-$i-${tracks[i].id}',
              ),
              browser: widget.browser,
              tracks: tracks,
              index: i,
              onPlay: (int i) => _play(tracks, start: i),
              leading: MusicServerTrackLeading.position,
              showAlbum: true,
            ),
      ];
      final double heroGap = musicDetailHeroGap(context, tokens.spacing.gap);
      // 重设计外壳、不可编辑的歌单：曲目排成多列封面色块，按行惰性构建。可编辑
      // 的（[MusicPlaylistTrackColumn]，要拖动排序）仍是单列曲目行。
      final bool blocks = switchable && musicCoverBlocksActive(context, layout);
      body = (BuildContext context) => blocks
          ? FushiEntranceScope(
              child: CustomScrollView(
                slivers: <Widget>[
                  SliverPadding(
                    padding: musicBrowsePagePadding(context),
                    sliver: SliverMainAxisGroup(
                      slivers: <Widget>[
                        SliverToBoxAdapter(
                          child: FushiStaggeredEntrance(
                            index: 0,
                            child: children.first,
                          ),
                        ),
                        SliverToBoxAdapter(child: SizedBox(height: heroGap)),
                        SliverFushiCoverBlocks(
                          itemCount: tracks.length,
                          itemBuilder:
                              (
                                BuildContext context,
                                int i,
                                FushiCoverBlockSize size,
                              ) => MusicServerTrackTile(
                                key: ValueKey<String>(
                                  'music-server-playlist-track-$i-${tracks[i].id}',
                                ),
                                browser: widget.browser,
                                tracks: tracks,
                                index: i,
                                onPlay: (int i) => _play(tracks, start: i),
                                leading: MusicServerTrackLeading.position,
                                showAlbum: true,
                                block: size,
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            )
          : FushiEntranceScope(
              child: ListView.separated(
                padding: musicBrowsePagePadding(context),
                itemCount: children.length,
                separatorBuilder: (_, int i) =>
                    SizedBox(height: i == 0 ? heroGap : 0),
                itemBuilder: fushiStaggeredItemBuilder(
                  (BuildContext context, int i) => children[i],
                ),
              ),
            );
    }
    return musicBrowseScaffold(
      context,
      title: _title,
      titleInBody: tracks != null,
      actions: <FushiToolbarItem>[
        if (switchable)
          ?musicViewStyleToggle(
            context,
            MusicViewKind.tracks,
            layout,
            gridCards: false,
          ),
      ],
      body: body,
    );
  }
}

/// Cupertino 平封面卡副行尾的服务器标记：一枚云朵（在服务器上），试听来源再加试听角标。
Widget _appleServerBadges(
  BuildContext context,
  MusicServerBrowser browser, {
  MusicDeviceSource? device,
}) {
  final FushiAppleColors c = appleColorsOf(context);
  return Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 4,
    children: <Widget>[
      if (device != null)
        MusicDeviceBadge(devices: <MusicDeviceSource>[device], size: 12)
      else
        FushiIcon(FushiIcons.cloud, size: 12, color: c.tertiaryLabel),
      if (musicServerPreviewOnly(browser)) const MusicPreviewBadge(),
    ],
  );
}

/// 专辑卡语义里念出的来源：已配对设备带上「离线」，其它服务器念服务器名。
String _serverAlbumSourceLabel(
  MusicServerBrowser browser,
  MusicDeviceSource? device,
) => device == null ? browser.displayName : musicDeviceLabel(device);
