import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart'
    show FushiTooltip;
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/focus/fushi_focus_target.dart';
import 'package:fushi/src/media/video/cover_ui/cover_orientation_builder.dart';
import 'package:fushi/src/media/video/cover_ui/portrait_cover_image.dart';
import 'package:fushi/src/media/video/media_server/media_server_browser.dart';
import 'package:fushi/src/media/video/media_server/media_server_images.dart';
import 'package:fushi/src/media/video/video_home_layout.dart'
    show VideoCardOrientation;
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show ShellContentLayout, shellContentLayoutOf, shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_masthead_scaffold.dart'
    show FushiMastheadBadgeBuilder, FushiMastheadFrame, FushiMastheadScaffold;
import 'package:fushi/src/utils/components/fushi_continue_blocks.dart'
    show FushiBlockSectionTitle;
import 'package:fushi/src/utils/components/fushi_cover_block.dart';
import 'package:fushi/src/utils/components/fushi_cover_block_layout.dart'
    show fushiCoverBlockFirstRowHeight, kFushiCoverBlockSpacing;
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show
        FushiFloatingChromeController,
        FushiFloatingChromeInset,
        FushiFloatingChromeInsetPadding,
        FushiFloatingChromeOverlay,
        FushiFloatingChromeScope;
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/shelf_cover_material.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/browse_rail.dart'
    show kBrowseRailBreakpoint;
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/shelf_card_widgets.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/adaptive/fushi_page_backdrop.dart';

import 'package:fushi/src/utils/components/fushi_skin.dart';

/// 横滚行里一张竖卡的宽度（2:3 海报）。与视频首页横滚行同量级。
const double kMediaServerRowCardWidth = 150;

/// `1:32:05` / `24:10` 形态的时长；null / 0 返回空串。
String formatMediaServerDuration(int? durationMs) {
  if (durationMs == null || durationMs <= 0) return '';
  final Duration d = Duration(milliseconds: durationMs);
  final int hours = d.inHours;
  final int minutes = d.inMinutes.remainder(60);
  final int seconds = d.inSeconds.remainder(60);
  final String mm = minutes.toString().padLeft(2, '0');
  final String ss = seconds.toString().padLeft(2, '0');
  return hours > 0 ? '$hours:$mm:$ss' : '$minutes:$ss';
}

/// 服务器端观看进度（0..1）；无断点 / 无时长返回 null。
double? mediaServerProgress(MediaServerItem item) {
  final int? duration = item.durationMs;
  if (item.positionMs <= 0 || duration == null || duration <= 0) return null;
  return (item.positionMs / duration).clamp(0.0, 1.0);
}

/// 卡片 / 列表行的第二行元数据：年份 · 类型 / 季集号 · 时长。
String mediaServerItemMetadata(MediaServerItem item) {
  final List<String> parts = <String>[];
  switch (item.type) {
    case MediaServerItemType.movie:
      if (item.productionYear != null) parts.add('${item.productionYear}');
      parts.add(t.shelf_block_video_kind_movie);
    case MediaServerItemType.series:
      if (item.productionYear != null) parts.add('${item.productionYear}');
      parts.add(t.series);
    case MediaServerItemType.season:
      if (item.seasonNumber != null) {
        parts.add(t.collection_group_season(n: item.seasonNumber!));
      }
    case MediaServerItemType.episode:
      final String code = item.episodeCode;
      if (code.isNotEmpty) parts.add(code);
      final String duration = formatMediaServerDuration(item.durationMs);
      if (duration.isNotEmpty) parts.add(duration);
    case MediaServerItemType.folder:
      parts.add(t.media_server_item_folder);
      if (item.childCount != null) parts.add('${item.childCount}');
  }
  return parts.join(' · ');
}

/// 卡片文字块高度：材质库页统一的 [ShelfCardMeta]（标题 + 副行 + 进度条）。
/// 行高 = 封面高 + 它。与视频库同一口径（`ShelfCardMeta.heightFor`）。
double mediaServerCardTextBlock(BuildContext context) =>
    ShelfCardMeta.heightFor(context);

/// 横滚行竖卡的整卡高度。
double mediaServerRowCardHeight(BuildContext context) =>
    kMediaServerRowCardWidth * 3 / 2 + mediaServerCardTextBlock(context);

/// 悬停抬升（[FushiHoverLift]）放大后上下各多出的高度：横滚行的列表视口按它
/// 上下留白，抬升的卡与加深的投影不被行的裁切边吃掉。
double mediaServerLiftHeadroom(double cardHeight) =>
    shelfHoverLiftHeadroom(cardHeight);

/// 服务器的类型（只为图标 / 类型名区分；契约本身不分类型）。Plex 的 serverId
/// 以 `plex:` 起头；Jellyfin 实现一套双吃 Jellyfin / Emby / 飞牛，统归一类。
enum MediaServerFamily { jellyfin, plex }

MediaServerFamily mediaServerFamilyOf(String serverId) =>
    serverId.startsWith('plex:')
    ? MediaServerFamily.plex
    : MediaServerFamily.jellyfin;

/// 类型图标：Jellyfin 系是「服务器机柜」，Plex 是「播放圆钮」（品牌中性的单色
/// 图标，不画品牌色块）。
IconData mediaServerFamilyIcon(MediaServerFamily family) => switch (family) {
  MediaServerFamily.jellyfin => FushiIcons.server,
  MediaServerFamily.plex => FushiIcons.playCircle,
};

/// 类型名（产品名不翻译）。
String mediaServerFamilyLabel(MediaServerFamily family) => switch (family) {
  MediaServerFamily.jellyfin => 'Jellyfin · Emby',
  MediaServerFamily.plex => 'Plex',
};

/// 服务器首页页头上的连接状态。
enum MediaServerConnectionStatus { connecting, online, offline }

/// 服务器名前的连接状态点：连接中灰、在线绿、失败红（MD3 harmonize 的状态色 /
/// Apple 系统绿红；墨水屏退成前景色实心 / 空心圈，靠形状区分）。悬停 / 长按
/// 给文字说明。
class MediaServerStatusDot extends StatelessWidget {
  const MediaServerStatusDot({required this.status, super.key});

  final MediaServerConnectionStatus status;

  @override
  Widget build(BuildContext context) {
    final bool eink = isEinkTheme(context);
    final Color color = switch (status) {
      MediaServerConnectionStatus.online => fushiStatusColor(
        context,
        FushiStatusTone.success,
      ),
      MediaServerConnectionStatus.offline => fushiStatusColor(
        context,
        FushiStatusTone.error,
      ),
      MediaServerConnectionStatus.connecting => FushiRoleColors.of(
        context,
      ).tertiaryLabel,
    };
    final String label = switch (status) {
      MediaServerConnectionStatus.online => t.sync_client_connected,
      MediaServerConnectionStatus.offline => t.media_server_items_load_failed,
      MediaServerConnectionStatus.connecting =>
        t.game_endpoint_phase_connecting,
    };
    final bool hollow = eink && status != MediaServerConnectionStatus.online;
    // 颜色过渡走 effects 弹簧（不过冲）；在线时点略放大，连接中 → 在线有一下
    // 「亮起」的落位感（尺寸走 spatial 弹簧）。墨水屏 / 减弱动态效果下瞬切。
    final FushiMotionScheme motion = context.fushiMotion;
    final double size = status == MediaServerConnectionStatus.online ? 10 : 8;
    return FushiTooltip(
      message: label,
      child: Semantics(
        label: label,
        child: SizedBox.square(
          dimension: 10,
          child: Center(
            child: AnimatedContainer(
              key: const ValueKey<String>('media-server-status-dot'),
              duration: motion.spatialFast.duration,
              curve: motion.spatialFast.curve,
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: hollow ? null : color,
                border: hollow ? Border.all(color: color, width: 1.5) : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 条目卡封面下副行的内容：副行文字、进度条（0–1，null 不画）、是否已看完。
typedef MediaServerCardStatus = ({
  String? subtitle,
  double? progress,
  bool completed,
});

/// 剧 / 季的总集数：剧只认 `episodeCount`（它的 `childCount` 是季数），季的
/// `childCount` 就是集数。
int? _mediaServerEpisodeTotal(MediaServerItem item) => switch (item.type) {
  MediaServerItemType.series => item.episodeCount,
  MediaServerItemType.season => item.episodeCount ?? item.childCount,
  _ => null,
};

/// 海报卡的副行（2026-10-25 材质定版：封面上不压任何角标，原「未看集数」
/// 角标 / 已看勾 / 封面底边进度条全部挪到这里）：
/// - 剧 / 季：`未看 3 集 · 12 集`（进度条 = 已看比例）/ `已完成 · 12 集`
///   （完成色满条）/ 其余 `年份 · 剧集 · 12 集`；
/// - 电影：`已完成 · 年份 · 电影` / `已看至 m:ss · 年份 · 电影`（进度条 =
///   服务器断点）/ `年份 · 电影`；
/// - 集：同电影，基底是 `S01E02 集名`；
/// - 文件夹：`文件夹 · N`。
MediaServerCardStatus mediaServerItemCardStatus(MediaServerItem item) {
  switch (item.type) {
    case MediaServerItemType.series:
    case MediaServerItemType.season:
      final int? total = _mediaServerEpisodeTotal(item);
      final String? totalLabel = total != null && total > 0
          ? t.video_playlist_episodes(count: total)
          : null;
      final int? unplayed = item.unplayedChildCount;
      if (unplayed != null && unplayed > 0) {
        final int done = total == null ? 0 : (total - unplayed).clamp(0, total);
        return (
          subtitle: <String>[
            t.media_server_item_unplayed_episodes(n: unplayed),
            ?totalLabel,
          ].join(' · '),
          progress: total != null && total > 0 && done > 0
              ? done / total
              : null,
          completed: false,
        );
      }
      if (item.played || (unplayed == 0 && total != null && total > 0)) {
        return (
          subtitle: <String>[t.video_stat_completed, ?totalLabel].join(' · '),
          progress: 1,
          completed: true,
        );
      }
      final String meta = mediaServerItemMetadata(item);
      return (
        subtitle: <String>[if (meta.isNotEmpty) meta, ?totalLabel].join(' · '),
        progress: null,
        completed: false,
      );
    case MediaServerItemType.movie:
    case MediaServerItemType.episode:
      final String base = item.type == MediaServerItemType.episode
          ? '${item.episodeCode} ${item.name}'.trim()
          : mediaServerItemMetadata(item);
      final String? status = item.played
          ? t.video_stat_completed
          : item.positionMs > 0
          ? t.video_watched_up_to(
              time: formatMediaServerDuration(item.positionMs),
            )
          : null;
      return (
        subtitle: <String>[?status, if (base.isNotEmpty) base].join(' · '),
        progress: item.played ? 1 : mediaServerProgress(item),
        completed: item.played,
      );
    case MediaServerItemType.folder:
      return (
        subtitle: mediaServerItemMetadata(item),
        progress: null,
        completed: false,
      );
  }
}

/// 一张服务器条目卡：光面海报（与视频库同一套材质，[ShelfCoverMaterialScope]
/// 由页面外壳 [MediaServerPageFrame] 给；墨水屏下退回描边封面框）+ 封面下的
/// [ShelfCardMeta]。封面上不压任何角标（用户 2026-10-25：「全部都不用角标
/// 设计」）：未看集数 / 已看 / 断点进度都在副行（[mediaServerItemCardStatus]）。
/// 悬停抬升与扫光来自 [FushiHoverLift] 与材质，按压缩放来自卡壳。
class MediaServerItemCard extends StatelessWidget {
  const MediaServerItemCard({
    required this.browser,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.focusId,
    super.key,
  });

  final MediaServerBrowser browser;
  final MediaServerItem item;

  /// 电影 / 剧短按就进详情（BUG-3329），不再需要封面角上单独的「详情」入口。
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final FushiFocusId? focusId;

  @override
  Widget build(BuildContext context) {
    final ImageProvider? image = mediaServerCoverImage(browser, item.coverItem);
    final Widget cover = image == null
        ? ShelfCoverPlaceholder(icon: _placeholderIcon(item.type))
        : PortraitCoverImage(
            image: image,
            errorBuilder: (_) =>
                const ShelfCoverPlaceholder(icon: FushiIcons.brokenImage),
          );
    final String title =
        item.type == MediaServerItemType.episode &&
            (item.seriesName?.isNotEmpty ?? false)
        ? item.seriesName!
        : item.name;
    final MediaServerCardStatus status = mediaServerItemCardStatus(item);
    return FushiHoverLift(
      builder: (BuildContext context, bool _) => shelfCoverCard(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: onLongPress,
        focusId: focusId,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 2 / 3,
              child: ShelfCoverFrame(child: cover),
            ),
            ShelfCardMeta(
              key: ValueKey<String>('media-server-item-meta-${item.id}'),
              title: title,
              subtitle: status.subtitle,
              progress: status.progress,
              completed: status.completed,
            ),
          ],
        ),
      ),
    );
  }

  static IconData _placeholderIcon(MediaServerItemType type) => switch (type) {
    MediaServerItemType.movie => FushiIcons.video,
    MediaServerItemType.series ||
    MediaServerItemType.season ||
    MediaServerItemType.episode => FushiIcons.tv,
    MediaServerItemType.folder => FushiIcons.folder,
  };
}

/// 「继续观看」横卡的宽度（16:9）。比媒体库横卡再宽一点：这一行是首页最常点
/// 的一行，缩略图要看得清是哪一集的画面。
const double kMediaServerContinueCardWidth = 260;

/// 宽屏（首页画左栏的那一档）的「继续观看」横卡宽。
const double kMediaServerContinueCardWideWidth = 318;

double mediaServerContinueCardWidth(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= kBrowseRailBreakpoint
    ? kMediaServerContinueCardWideWidth
    : kMediaServerContinueCardWidth;

/// 「继续观看」横卡整卡高度：16:9 缩略图 + 两行文字。
double mediaServerContinueCardHeight(BuildContext context) =>
    mediaServerContinueCardWidth(context) * 9 / 16 +
    mediaServerCardTextBlock(context);

/// 「继续观看」横卡的候选图，按优先级排好；前一张取不回来（兼容层会报 tag 却
/// 404，BUG-2602）就换下一张，见 [MediaServerFallbackImage]。
///
/// 选图跟槽位朝向走（拍板台 IBfIfzXdp2「做成自适应」）：这是 16:9 横槽，横图优先，
/// 竖版剧海报只在横图全落空时兜底；竖槽（服务器条目卡、首页「继续」色块的海报位）
/// 仍用 [MediaServerItem.coverItem] 的剧海报。
///
/// - 集：自身 Thumb → 自身 Primary（Jellyfin / Emby 的集主图就是一帧 16:9 截图，
///   一眼认出停在哪一集）→ 剧的 Thumb → 剧的 Backdrop → 剧海报（服务器报了才有，
///   横槽里由 [PortraitCoverImage] 模糊垫底后完整显示）。
/// - 电影：Thumb → Backdrop → Primary（2:3 海报，横槽里由
///   [PortraitCoverImage] 模糊垫底后完整显示）。
///
/// 上级图借 [MediaServerItem.parentThumbItemId] / `parentBackdropItemId`：把那个
/// id 包成一个只带对应图片旗子的条目（[mediaServerParentImageItem]）交给
/// [MediaServerBrowser.coverUrl]，缓存键也自然按剧共享。
List<ImageProvider> mediaServerContinueImages(
  MediaServerBrowser browser,
  MediaServerItem item,
) {
  final List<ImageProvider> images = <ImageProvider>[];
  void add(MediaServerItem source, MediaServerImageKind kind) {
    final ImageProvider? image = mediaServerCoverImage(
      browser,
      source,
      kind: kind,
    );
    if (image != null) images.add(image);
  }

  if (item.type == MediaServerItemType.episode) {
    add(item, MediaServerImageKind.thumb);
    add(item, MediaServerImageKind.primary);
    final String? parentThumb = item.parentThumbItemId;
    if (parentThumb != null && parentThumb.isNotEmpty) {
      add(
        mediaServerParentImageItem(parentThumb, MediaServerImageKind.thumb),
        MediaServerImageKind.thumb,
      );
    }
    final String? parentBackdrop = item.parentBackdropItemId;
    if (parentBackdrop != null && parentBackdrop.isNotEmpty) {
      add(
        mediaServerParentImageItem(
          parentBackdrop,
          MediaServerImageKind.backdrop,
        ),
        MediaServerImageKind.backdrop,
      );
    }
    // 竖版剧海报垫底：集与剧都没有横图（或全 404）时，至少认得出是哪部剧。
    if (item.seriesCoverItemId != null) {
      add(item.coverItem, MediaServerImageKind.primary);
    }
  } else {
    add(item, MediaServerImageKind.thumb);
    add(item, MediaServerImageKind.backdrop);
    add(item, MediaServerImageKind.primary);
  }
  return images;
}

/// 「继续观看」横卡的角标：有断点且知道时长 →「剩余 N 分钟」（不足一分钟退回
/// 「已看至 mm:ss」）；有断点不知时长 →「已看至 mm:ss」；没断点的集（NextUp
/// 补进来的下一集）→「下一集」；其余 null（不画角标）。
String? mediaServerContinueBadge(MediaServerItem item) {
  final int position = item.positionMs;
  final int? duration = item.durationMs;
  if (position > 0) {
    if (duration != null && duration - position >= 60000) {
      return t.video_home_remaining_minutes(
        minutes: ((duration - position) / 60000).ceil(),
      );
    }
    return t.video_watched_up_to(time: formatMediaServerDuration(position));
  }
  if (item.type == MediaServerItemType.episode) return t.video_next_episode;
  return null;
}

/// 「继续观看」横卡的第二行：集 =「S01E02 集名」；电影 =「12:34 / 1:32:05」
/// （断点 / 总长，缺一个就只写另一个，都缺用常规元数据）。
String mediaServerContinueSubtitle(MediaServerItem item) {
  if (item.type == MediaServerItemType.episode) {
    return '${item.episodeCode} ${item.name}'.trim();
  }
  final String position = formatMediaServerDuration(item.positionMs);
  final String duration = formatMediaServerDuration(item.durationMs);
  if (position.isNotEmpty && duration.isNotEmpty) {
    return '$position / $duration';
  }
  if (position.isNotEmpty) return position;
  if (duration.isNotEmpty) return duration;
  return mediaServerItemMetadata(item);
}

/// 「继续观看」横卡的副行：`剩余 N 分钟 · S01E02 集名`（集）/ `剩余 N 分钟`
/// （电影；没有断点时退回 [mediaServerContinueSubtitle]）。原先压在缩略图右下
/// 的角标（[mediaServerContinueBadge]）并进副行最前。
String mediaServerContinueMetaLine(MediaServerItem item) {
  final String? badge = mediaServerContinueBadge(item);
  final bool isEpisode = item.type == MediaServerItemType.episode;
  final String episode = isEpisode
      ? '${item.episodeCode} ${item.name}'.trim()
      : '';
  return <String>[
    ?badge,
    if (episode.isNotEmpty) episode,
    if (!isEpisode && badge == null) mediaServerContinueSubtitle(item),
  ].join(' · ');
}

/// 「继续观看」横卡：16:9 缩略图（候选图逐张回落，光面海报材质）+ 封面下的
/// [ShelfCardMeta]：剧名 / 片名、副行（[mediaServerContinueMetaLine]：还剩多少 /
/// 看到哪 + 集号集名）、服务器端进度条。缩略图上不压任何角标。
///
/// 视频本身是横屏的；继续观看要让人一眼认出「停在哪一集、看到哪」，所以这一行
/// 不用 2:3 海报竖卡——竖卡只认得出是哪部剧。
class MediaServerContinueCard extends StatelessWidget {
  const MediaServerContinueCard({
    required this.browser,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.focusId,
    super.key,
  });

  final MediaServerBrowser browser;
  final MediaServerItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final FushiFocusId? focusId;

  @override
  Widget build(BuildContext context) {
    final bool isEpisode = item.type == MediaServerItemType.episode;
    final String title = isEpisode && (item.seriesName?.isNotEmpty ?? false)
        ? item.seriesName!
        : item.name;
    return FushiHoverLift(
      builder: (BuildContext context, bool _) => shelfCoverCard(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: onLongPress,
        focusId: focusId,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 16 / 9,
              child: ShelfCoverFrame(
                child: MediaServerFallbackImage(
                  images: mediaServerContinueImages(browser, item),
                  placeholderIcon: isEpisode ? FushiIcons.tv : FushiIcons.video,
                ),
              ),
            ),
            ShelfCardMeta(
              key: const ValueKey<String>('media-server-continue-meta'),
              title: title,
              subtitle: mediaServerContinueMetaLine(item),
              progress: mediaServerProgress(item),
            ),
          ],
        ),
      ),
    );
  }
}

/// 横槽里按顺序尝试 [images]：当前一张加载失败就换下一张，全失败（或本来就
/// 没有）画 [placeholderIcon] 占位。每张都走 [PortraitCoverImage] 横槽，竖图
/// 自动模糊垫底。
class MediaServerFallbackImage extends StatelessWidget {
  const MediaServerFallbackImage({
    required this.images,
    required this.placeholderIcon,
    super.key,
  });

  final List<ImageProvider> images;
  final IconData placeholderIcon;

  @override
  Widget build(BuildContext context) => _candidate(context, 0);

  Widget _candidate(BuildContext context, int index) {
    if (index >= images.length) {
      return ShelfCoverPlaceholder(icon: placeholderIcon);
    }
    return PortraitCoverImage(
      key: ValueKey<int>(index),
      image: images[index],
      landscapeSlot: true,
      errorBuilder: (BuildContext context) => _candidate(context, index + 1),
    );
  }
}

/// 媒体库的类型图标（左栏条目没有封面可画时）。
IconData mediaServerLibraryIcon(MediaServerLibraryKind kind) => switch (kind) {
  MediaServerLibraryKind.movies => FushiIcons.video,
  MediaServerLibraryKind.tvShows => FushiIcons.tv,
  MediaServerLibraryKind.mixed => FushiIcons.collection,
};

/// 左栏里一个媒体库的封面缩略图（方形裁切，形状由左栏给）：库自身封面 →
/// [fallbackItems] 里第一张取得回来的海报 → 类型图标。
///
/// **图取不回来也要往下退**（BUG-2602）：UHD Media Server 这类 Emby 兼容层会给
/// 每个库都报 `ImageTags.Primary`，其中一部分库的图片端点却任何变体都 404——
/// 按 `hasCover` 判完仍然可能拿到一张必失败的图。
///
/// 与设计系统无关：纯内容图。
class MediaServerLibraryThumb extends StatelessWidget {
  const MediaServerLibraryThumb({
    required this.browser,
    required this.library,
    this.fallbackItems = const <MediaServerItem>[],
    super.key,
  });

  final MediaServerBrowser browser;
  final MediaServerLibrary library;

  /// 首页已经为每库拉了最新一行，直接复用，不多发请求。
  final List<MediaServerItem> fallbackItems;

  @override
  Widget build(BuildContext context) => _candidate(<ImageProvider>[
    ?mediaServerLibraryCoverImage(browser, library),
    for (final MediaServerItem item in fallbackItems)
      ?mediaServerCoverImage(browser, item.coverItem),
  ], 0);

  Widget _candidate(List<ImageProvider> images, int index) {
    if (index >= images.length) {
      return ShelfCoverPlaceholder(icon: mediaServerLibraryIcon(library.kind));
    }
    return Image(
      key: ValueKey<int>(index),
      image: images[index],
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => _candidate(images, index + 1),
    );
  }
}

/// 区块标题行尾的「查看全部 ›」文字按钮（Apple「See All」/ MD3 Expressive 文字
/// 按钮）。[focusId] 非空时把按钮自己的焦点节点登记进焦点控制器，焦点恢复 /
/// 方向键导航仍按这个 id 找回它。
class MediaServerViewAllButton extends StatefulWidget {
  const MediaServerViewAllButton({
    required this.onPressed,
    this.focusId,
    super.key,
  });

  final VoidCallback onPressed;
  final FushiFocusId? focusId;

  @override
  State<MediaServerViewAllButton> createState() =>
      _MediaServerViewAllButtonState();
}

class _MediaServerViewAllButtonState extends State<MediaServerViewAllButton> {
  late final FocusNode _focusNode = FocusNode(debugLabel: 'media-server-all');

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget button = FushiTextButton.icon(
      focusNode: _focusNode,
      onPressed: widget.onPressed,
      iconAlignment: IconAlignment.end,
      icon: const FushiIcon(FushiIcons.chevronRight, size: 18),
      label: Text(t.media_server_row_view_all),
    );
    final FushiFocusId? id = widget.focusId;
    if (id == null) return button;
    return FushiFocusRegistration(id: id, focusNode: _focusNode, child: button);
  }
}

/// 服务器首页的一条横滚行：区块标题（[FushiSectionTitle]，可带「查看全部」）+
/// 定高横向懒构建列表。卡片在页面的进场窗口（[FushiEntranceScope]）里错峰淡入；
/// 列表上下按悬停抬升留白，放大的卡不被裁。与合集横滚行同一套鼠标拖拽 /
/// 桌面物理。
class MediaServerRow extends StatelessWidget {
  const MediaServerRow({
    required this.title,
    required this.itemCount,
    required this.itemWidth,
    required this.rowHeight,
    required this.itemBuilder,
    required this.storageKey,
    this.onViewAll,
    this.viewAllFocusId,
    super.key,
  });

  final String title;
  final int itemCount;
  final double itemWidth;
  final double rowHeight;
  final IndexedWidgetBuilder itemBuilder;

  /// 行内 ListView 的 PageStorage 键（带服务器前缀，切服务器不串滚动位置）。
  final String storageKey;
  final VoidCallback? onViewAll;
  final FushiFocusId? viewAllFocusId;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double headroom = mediaServerLiftHeadroom(rowHeight);
    final VoidCallback? viewAll = onViewAll;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiStaggeredEntrance(
          index: 0,
          child: FushiSectionTitle(
            title,
            padding: EdgeInsets.fromLTRB(
              tokens.spacing.page,
              // 上一行底部已有悬停留白：两者合起来正好一个 section 节奏。
              tokens.spacing.section - headroom,
              tokens.spacing.page,
              tokens.spacing.gap / 2,
            ),
            trailing: viewAll == null
                ? null
                : MediaServerViewAllButton(
                    onPressed: viewAll,
                    focusId: viewAllFocusId,
                  ),
          ),
        ),
        SizedBox(
          height: rowHeight + headroom * 2,
          child: HorizontalDragScrollable(
            child: ListView.separated(
              key: PageStorageKey<String>(storageKey),
              padding: EdgeInsets.symmetric(
                horizontal: tokens.spacing.page,
                vertical: headroom,
              ),
              scrollDirection: Axis.horizontal,
              physics: desktopAwareScrollPhysics(),
              itemCount: itemCount,
              separatorBuilder: (_, __) => SizedBox(width: tokens.spacing.card),
              itemBuilder: (BuildContext context, int index) =>
                  FushiStaggeredEntrance(
                    index: index + 1,
                    child: SizedBox(
                      width: itemWidth,
                      child: itemBuilder(context, index),
                    ),
                  ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 分区内每层视图（服务器列表 / 首页 / 网格）的页面外壳：M3E 悬浮页头（返回圆胶囊
/// + 标题胶囊 + 动作组胶囊 + 可选的搜索 / 排序行，由 [FushiPageHeader] 画）**叠在
/// 正文上**——页头只是几颗自带底色的胶囊，背后内容可见。Material 下页头随正文
/// 「往下滚收起、往回滚出现」，收起只做位移 + 淡出（[FushiFloatingChromeOverlay]，
/// M3E default spatial 弹簧），不改正文视口；顶部可读性只靠共享的
/// `FushiTopFadeScrim` 一段短的无硬边渐隐（由 overlay 画），不再有整宽实色底带。
///
/// 正文的让位：正文经 [MediaServerBodyInset]（即 [FushiFloatingChromeInset]）拿到
/// 「外层库页工具区 + 本页头」的高度，主滚动视图把它加成顶部内边距（内容滚到
/// 胶囊底下），空态 / 错误整体让开。**视图 State 的 context 在本框架外面**，必须
/// 在正文子树里读（[MediaServerBodyInset]），否则读到的是外层的值。
///
/// 显隐 controller：挂在库页浮动外壳里（视频页「媒体服务器」分区）时与外壳的分区
/// 页签共用同一份（[FushiFloatingChromeScope]，外壳自己听滚动通知），页头排在页签
/// 下方、一起收；独立使用（无外壳 / 测试宿主）时自备一份、自己喂滚动通知。每层
/// 路由成为栈顶（push 进来 / 从上一层 pop 回来）时页头弹回。
///
/// Apple 设计系统的页头不是悬浮胶囊：保持「页头 + 正文」竖排、页头恒在，整体让开
/// 外层工具区（[FushiFloatingChromeInsetPadding]）。
///
/// 为什么不直接用 [FushiPageScaffold]：这些视图是分区嵌套 Navigator 里的路由，
/// 分区被壳 Offstage 保活时页面仍挂在树上；[FushiPageScaffold] 会把自己的滚动
/// 控制器登记进全局 `PageScrollRegistry`，切到别的分区后手柄 LB/RB 翻页会落到这
/// 张看不见的页上。仍要一个 [Scaffold] 作 Material 祖先（嵌套路由上方没有）。
class MediaServerPageFrame extends StatefulWidget {
  const MediaServerPageFrame({
    required this.header,
    required this.body,
    super.key,
  });

  /// 页头（通常是 [FushiPageHeader]）。
  final Widget header;

  /// 正文。顶部让位在正文子树里用 [MediaServerBodyInset] 读。
  final Widget body;

  @override
  State<MediaServerPageFrame> createState() => _MediaServerPageFrameState();
}

class _MediaServerPageFrameState extends State<MediaServerPageFrame>
    with StateResourceScope<MediaServerPageFrame> {
  /// 不在库页浮动外壳里时自备的显隐 controller（外壳在时不用）。
  final FushiFloatingChromeController _ownChrome =
      FushiFloatingChromeController();

  /// 上一次依赖变化时本路由是否是栈顶：变成栈顶时让页头弹回。
  bool _wasCurrent = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool current = ModalRoute.isCurrentOf(context) ?? true;
    if (current && !_wasCurrent) {
      // 依赖变化发生在 build 阶段，controller 通知会标脏祖先：等这一帧画完。
      schedulePostFrame((_) {
        if (!mounted) return;
        (FushiFloatingChromeScope.peek(context) ?? _ownChrome).resetToTop();
      });
    }
    _wasCurrent = current;
  }

  @override
  void dispose() {
    _ownChrome.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 页头自己让开状态栏 / 刘海：进服务器后的首页、网格、搜索是根 Navigator 上的
    // 二级页（`media_server_server_list_view.dart` 的 `_openServer`），上面没有
    // 库页外壳替它吃掉顶部安全区，页头曾直接叠在状态栏上（BUG-3993）。在外壳里
    // 时首页 [SafeArea] 已把 padding 清零，这层是 no-op。页头实测高度含这段，
    // 正文让位（[FushiFloatingChromeInset]）随之加上，收起时整段一起滑出。
    final Widget header = SafeArea(bottom: false, child: widget.header);
    return FushiSkinSwitch(
      apple: (BuildContext context) => Scaffold(
        backgroundColor: tokens.surfaces.page,
        body: _libraryMaterial(
          FushiFloatingChromeInsetPadding(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                header,
                Expanded(child: widget.body),
              ],
            ),
          ),
        ),
      ),
      material: (BuildContext context) {
        final FushiFloatingChromeController? outer =
            FushiFloatingChromeScope.maybeOf(context);
        return Scaffold(
          backgroundColor: fushiPageBackgroundColor(context),
          body: _libraryMaterial(
            FushiFloatingChromeScope(
              controller: outer ?? _ownChrome,
              // 外壳在时由外壳听滚动通知（通知照常冒泡上去），这里只喂自备的那份。
              child: NotificationListener<ScrollNotification>(
                onNotification: (ScrollNotification notification) =>
                    outer == null &&
                    _ownChrome.handleScrollNotification(notification),
                child: FushiFloatingChromeOverlay(
                  chrome: header,
                  child: widget.body,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// 库页材质（2026-10-25 用户定版，与视频库同一套）：条目一律光面海报
  /// （[ShelfCoverMaterial.glossyPoster]，墨水屏自动退回描边封面框）。
  static Widget _libraryMaterial(Widget child) => ShelfCoverMaterialScope(
    material: ShelfCoverMaterial.glossyPoster,
    child: child,
  );
}

/// [MediaServerPageFrame] 正文的顶部让位（外层库页工具区 + 本页头的高度，恒定、
/// 不随收起变）：主滚动视图把 [builder] 拿到的 `top` 加成顶部内边距，空态 /
/// 错误整体下移 `top`。必须挂在框架的正文子树里（视图 State 的 context 在框架
/// 外面，读不到本页头的高度）。
class MediaServerBodyInset extends StatelessWidget {
  const MediaServerBodyInset({required this.builder, super.key});

  final Widget Function(BuildContext context, double top) builder;

  @override
  Widget build(BuildContext context) =>
      builder(context, FushiFloatingChromeInset.of(context));
}

/// 加载骨架：一张 2:3 海报卡（封面块 + 两行文字条），与 [MediaServerItemCard]
/// 同几何，数据回来时版面不跳。
class MediaServerPosterSkeleton extends StatelessWidget {
  const MediaServerPosterSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        const AspectRatio(aspectRatio: 2 / 3, child: FushiSkeleton()),
        const SizedBox(height: 10),
        FushiSkeleton.line(widthFactor: 0.8),
        const SizedBox(height: 6),
        FushiSkeleton.line(widthFactor: 0.5, height: 10),
      ],
    );
  }
}

/// 加载骨架：分段列表里的一行（行首 [leadingWidth]×[leadingHeight] 块 + 两行
/// 文字条），外壳是不可点的分段卡格，首尾大圆角与真实列表一致。
class MediaServerListRowSkeleton extends StatelessWidget {
  const MediaServerListRowSkeleton({
    required this.index,
    required this.count,
    this.leadingWidth = 40,
    this.leadingHeight = 40,
    this.leadingCircle = false,
    super.key,
  });

  final int index;
  final int count;
  final double leadingWidth;
  final double leadingHeight;
  final bool leadingCircle;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double rowPad = tokens.spacing.rowHorizontal;
    return FushiGroupedListItem(
      index: index,
      count: count,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: rowPad,
          vertical: tokens.spacing.rowVertical,
        ),
        child: Row(
          children: <Widget>[
            FushiSkeleton(
              width: leadingWidth,
              height: leadingHeight,
              circle: leadingCircle,
            ),
            SizedBox(width: rowPad),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  FushiSkeleton.line(widthFactor: 0.55, height: 14),
                  const SizedBox(height: 8),
                  FushiSkeleton.line(widthFactor: 0.35, height: 10),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// =============================================================================
// 重设计外壳（「海报大字」，[shellRedesignActive]）。墨水屏不走这里，保持上面
// 的原版式原样。
// =============================================================================

/// 服务器首页 / 库网格 / 聚合搜索的条目用封面色块（库页布局为拼贴 / 规整色块），
/// 还是原海报卡（墨水屏，或用户在外壳设置里选了封面网格）。与本地视频库同一判据
/// （[shellContentLayoutOf]）。只在 build 期间读。
bool mediaServerBlocksActive(BuildContext context) =>
    shellContentLayoutOf(context) != ShellContentLayout.grid;

/// 服务器二级页（服务器首页 / 库网格 / 聚合搜索）的页面外壳：重设计外壳下是页头
/// 大字（[FushiMastheadScaffold]：返回键 + 页名大字 + 右侧连体动作组，滚动后页名
/// 收缩、页头垫一层高斯模糊底板——与音乐服务器 / 设置二级页同一套），墨水屏照旧
/// [MediaServerPageFrame]（悬浮胶囊页头 [legacyHeader]）。
///
/// [body] 拿到的 `top` 是正文的顶部让位（页头大字的展开高度 / 原悬浮页头高度），
/// 两套外壳同一个口：主滚动视图加成顶部内边距，空态 / 错误整体下移。
class MediaServerPageShell extends StatelessWidget {
  const MediaServerPageShell({
    required this.title,
    required this.legacyHeader,
    required this.body,
    this.actions = const <Widget>[],
    this.badge,
    this.onTitleTap,
    this.trailingField,
    this.subtitle,
    super.key,
  });

  /// 页名（大字）。
  final String title;

  /// 墨水屏的悬浮胶囊页头（通常是 [FushiPageHeader]）。
  final Widget legacyHeader;

  /// 页头大字右侧的动作（图标按钮原样，key / tooltip / 焦点 id 由调用页给）。
  final List<Widget> actions;

  /// 页名后的徽标 / 点页名 / 页头常驻搜索框：只在 M3E 页头大字下画（见
  /// [FushiMastheadFrame.onTitleTap]）。
  final FushiMastheadBadgeBuilder? badge;
  final VoidCallback? onTitleTap;
  final Widget? trailingField;

  /// 页名下一行（重设计外壳）。
  final Widget? subtitle;

  final Widget Function(BuildContext context, double top) body;

  @override
  Widget build(BuildContext context) {
    if (!shellRedesignActive(context)) {
      return MediaServerPageFrame(
        header: legacyHeader,
        body: MediaServerBodyInset(builder: body),
      );
    }
    // 页头大字外壳把正文的 MediaQuery 顶部 padding 改成「状态栏 + 页头展开高」，
    // 正文据此让位；海报卡（封面网格布局）仍是光面海报材质。
    return ShelfCoverMaterialScope(
      material: ShelfCoverMaterial.glossyPoster,
      child: FushiMastheadScaffold(
        title: title,
        actions: actions,
        badge: badge,
        onTitleTap: onTitleTap,
        trailingField: trailingField,
        subtitle: subtitle,
        body: Builder(
          builder: (BuildContext context) =>
              body(context, MediaQuery.paddingOf(context).top),
        ),
      ),
    );
  }
}

/// 色块版式的分区标题（与库页 / 首页仪表盘色块分区同一款 [FushiBlockSectionTitle]），
/// 可带行尾「查看全部」。上下只留卡片级间距：分区之间不再隔一大段空白。
class MediaServerBlockSectionTitle extends StatelessWidget {
  const MediaServerBlockSectionTitle(
    this.title, {
    this.onViewAll,
    this.viewAllFocusId,
    super.key,
  });

  final String title;
  final VoidCallback? onViewAll;
  final FushiFocusId? viewAllFocusId;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final VoidCallback? viewAll = onViewAll;
    return FushiStaggeredEntrance(
      index: 0,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          tokens.spacing.card,
          tokens.spacing.page,
          tokens.spacing.gap,
        ),
        child: Row(
          children: <Widget>[
            Expanded(child: FushiBlockSectionTitle(title)),
            if (viewAll != null)
              MediaServerViewAllButton(
                onPressed: viewAll,
                focusId: viewAllFocusId,
              ),
          ],
        ),
      ),
    );
  }
}

/// 色块加载骨架：[rows] 条整行圆角块，高度与真色块首行一致
/// （[fushiCoverBlockFirstRowHeight]），数据回来时版面不跳。
class MediaServerBlockSkeleton extends StatelessWidget {
  const MediaServerBlockSkeleton({this.rows = 1, super.key});

  final int rows;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) {
        final double height = fushiCoverBlockFirstRowHeight(
          width: box.maxWidth,
          layout: shellContentLayoutOf(context),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (int i = 0; i < rows; i++) ...<Widget>[
              if (i > 0) const SizedBox(height: kFushiCoverBlockSpacing),
              FushiSkeleton(
                width: box.maxWidth,
                height: height,
                borderRadius: BorderRadius.circular(
                  fushiCoverBlockRadius(FushiCoverBlockSize.hero, height),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// 色块的卡壳：[shelfCoverCard]（焦点站点、点按 / 长按 / 右键）+ 悬停抬升，圆角
/// 随色块尺寸档（[fushiCoverBlockRadius]）。与视频库 / 「继续」色块同一套。
Widget _mediaServerBlockShell({
  required FushiCoverBlockSize size,
  required Widget block,
  required VoidCallback onTap,
  VoidCallback? onLongPress,
  FushiFocusId? focusId,
}) {
  return LayoutBuilder(
    builder: (BuildContext context, BoxConstraints box) {
      final BorderRadius radius = BorderRadius.circular(
        fushiCoverBlockRadius(size, box.maxHeight),
      );
      return FushiHoverLift(
        builder: (BuildContext _, bool _) => shelfCoverCard(
          focusId: focusId,
          borderRadius: radius,
          onTap: onTap,
          onLongPress: onLongPress,
          onSecondaryTap: onLongPress,
          child: block,
        ),
      );
    },
  );
}

/// 一个服务器条目的封面色块（重设计外壳，库页布局为拼贴 / 规整色块时代替
/// [MediaServerItemCard] / [MediaServerContinueCard]）：封面取色底 + 作品名大字
/// 水印，信息与原卡同一份（[mediaServerItemCardStatus] /
/// [mediaServerContinueMetaLine]），封面上不压角标。
///
/// 竖版位只放海报（仓库所有者「竖版的应该是海报而不是横版剧照」）：主图按固有
/// 朝向判定（[CoverOrientationBuilder]，与视频库色块同一个探针）——竖图斜放在
/// 左、背景图铺右侧；横图（集截帧、没有海报的条目）改走横版摆法整张铺右侧，不裁
/// 进竖版位。没有主图时按候选图逐张回落（[MediaServerFallbackImage]）。
///
/// [resume]（「继续观看」）：副行是「剩余 N 分钟 · S01E02 集名」，拼贴首块带
/// 「继续」主按钮外观（纯视觉，点卡就是续播）。
class MediaServerItemBlock extends StatelessWidget {
  const MediaServerItemBlock({
    required this.browser,
    required this.item,
    required this.size,
    required this.onTap,
    this.onLongPress,
    this.focusId,
    this.resume = false,
    super.key,
  });

  final MediaServerBrowser browser;
  final MediaServerItem item;
  final FushiCoverBlockSize size;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final FushiFocusId? focusId;
  final bool resume;

  @override
  Widget build(BuildContext context) {
    final bool hero = size == FushiCoverBlockSize.hero;
    final String title =
        item.type == MediaServerItemType.episode &&
            (item.seriesName?.isNotEmpty ?? false)
        ? item.seriesName!
        : item.name;
    final MediaServerCardStatus status = resume
        ? (
            subtitle: mediaServerContinueMetaLine(item),
            progress: mediaServerProgress(item),
            completed: false,
          )
        : mediaServerItemCardStatus(item);
    final String? rawSubtitle = status.subtitle;
    final String? subtitle = rawSubtitle == null || rawSubtitle.isEmpty
        ? null
        : rawSubtitle;
    // 拼贴首块：观看状态升格成顶上的状态 chip（与视频库色块同口径）。
    final bool statusAsEyebrow = hero && subtitle != null;
    final double? rating = item.communityRating;
    final String overview = <String>[
      ...item.genres.take(3),
      if (rating != null && rating > 0) '★ ${rating.toStringAsFixed(1)}',
    ].join(' · ');
    // 集画所属剧的艺术字（与标题取剧名同口径）。
    final ImageProvider? logo = mediaServerLogoImage(browser, item);
    final IconData placeholderIcon = MediaServerItemCard._placeholderIcon(
      item.type,
    );
    final ImageProvider? poster = mediaServerCoverImage(
      browser,
      item.coverItem,
    );
    final ImageProvider? backdropImage = mediaServerBackdropImage(
      browser,
      item,
    );
    final Widget? backdrop = backdropImage == null
        ? null
        : Image(
            image: backdropImage,
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            gaplessPlayback: true,
            errorBuilder: (BuildContext _, Object __, StackTrace? ___) =>
                const SizedBox.shrink(),
          );
    // 主图取不回来（兼容层报了 tag 却 404，BUG-2602）时逐张回落的候选：继续观看
    // 沿用横卡那条候选链，其余只剩背景图。
    final List<ImageProvider> candidates = resume
        ? mediaServerContinueImages(browser, item)
        : <ImageProvider>[?backdropImage];
    final List<ImageProvider> fallbacks = <ImageProvider>[
      for (final ImageProvider image in candidates)
        if (image != poster) image,
    ];

    Widget block({
      required FushiCoverBlockArt art,
      required List<Widget> covers,
      required ImageProvider? tint,
      Widget? backdrop,
    }) => FushiCoverBlock(
      size: size,
      art: art,
      title: title,
      covers: covers,
      backdrop: backdrop,
      logo: logo,
      tintImage: tint,
      eyebrow: statusAsEyebrow ? subtitle : null,
      subtitle: statusAsEyebrow ? null : subtitle,
      overview: overview.isEmpty ? null : overview,
      progress: status.progress,
      completed: status.completed,
      action: resume && hero
          ? FushiCoverBlockAction(icon: FushiIcons.play, label: t.home_continue)
          : null,
      metaKey: resume
          ? const ValueKey<String>('media-server-continue-meta')
          : ValueKey<String>('media-server-item-meta-${item.id}'),
    );

    Widget fallbackCover() => MediaServerFallbackImage(
      images: fallbacks,
      placeholderIcon: placeholderIcon,
    );

    final Widget content;
    if (poster == null) {
      content = block(
        art: FushiCoverBlockArt.landscape,
        covers: <Widget>[fallbackCover()],
        tint: fallbacks.isEmpty ? null : fallbacks.first,
      );
    } else {
      content = CoverOrientationBuilder(
        image: poster,
        builder: (BuildContext context, VideoCardOrientation orientation) {
          if (orientation == VideoCardOrientation.portrait) {
            return block(
              art: FushiCoverBlockArt.portrait,
              covers: <Widget>[
                PortraitCoverImage(
                  image: poster,
                  errorBuilder: (BuildContext _) => fallbacks.isEmpty
                      ? ShelfCoverPlaceholder(icon: placeholderIcon)
                      : fallbackCover(),
                ),
              ],
              backdrop: backdrop,
              tint: poster,
            );
          }
          // 横图不裁进竖版位：整张铺右侧（有无字背景图时用背景图，构图更完整）。
          return block(
            art: FushiCoverBlockArt.landscape,
            covers: <Widget>[
              backdrop ??
                  PortraitCoverImage(
                    image: poster,
                    landscapeSlot: true,
                    errorBuilder: (BuildContext _) => fallbackCover(),
                  ),
            ],
            tint: poster,
          );
        },
      );
    }
    return _mediaServerBlockShell(
      size: size,
      block: content,
      onTap: onTap,
      onLongPress: onLongPress,
      focusId: focusId,
    );
  }
}
