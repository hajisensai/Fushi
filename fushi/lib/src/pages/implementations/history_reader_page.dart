import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:transparent_image/transparent_image.dart';
import 'package:fushi/src/media/media_item.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/media/media_type.dart';
import 'package:fushi/src/media/types/reader_media_type.dart';
import 'package:fushi/src/pages/base_history_page.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_scrollbar.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';

/// A default page for a [ReaderMediaSource]'s tab body content when selected
/// as a source in the main menu.
class HistoryReaderPage extends BaseHistoryPage {
  /// Create an instance of this tab page.
  const HistoryReaderPage({super.key});

  @override
  BaseHistoryPageState<BaseHistoryPage> createState() =>
      HistoryReaderPageState();
}

/// A base class for providing all tabs in the main menu. In large part, this
/// was implemented to define shortcuts for common lengthy methods across UI
/// code.
class HistoryReaderPageState<T extends BaseHistoryPage>
    extends BaseHistoryPageState {
  /// 通用回退页：画的是媒体历史与当前来源，都经 AppModel 广播；书架覆盖了这一条。
  @override
  AppModelScope get appModelScope => AppModelScope.everything;

  /// This variable is true when the [buildPlaceholder] should be shown.
  /// For example, if a certain media type does not have any media items to
  /// show in its history.

  /// Each tab in the home page represents a media type.
  @override
  MediaType get mediaType => ReaderMediaType.instance;

  /// Get the active media source for the current media type.
  @override
  MediaSource get mediaSource =>
      appModel.getCurrentSourceForMediaType(mediaType: mediaType);

  @override
  bool get shouldPlaceholderBeShown => appModel.mediaHistoryRepo
      .getMediaTypeHistory(mediaTypeKey: mediaType.uniqueKey)
      .isEmpty;

  @override
  Widget build(BuildContext context) {
    List<MediaItem> items = appModel.mediaHistoryRepo.getMediaTypeHistory(
      mediaTypeKey: mediaType.uniqueKey,
    );

    if (shouldPlaceholderBeShown) {
      return buildPlaceholder();
    } else {
      return buildHistory(items);
    }
  }

  static double _gridExtent(BuildContext context, BoxConstraints constraints) {
    return readerShelfGridExtentForLayout(
      mediaWidth: MediaQuery.sizeOf(context).width,
      contentWidth: constraints.maxWidth,
    );
  }

  /// This is shown as the body when [shouldPlaceholderBeShown] is false.
  @override
  Widget buildHistory(List<MediaItem> items) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 2026-10 动效重做：首屏卡片错峰淡入，滚动带出的卡瞬间出现。
    return FushiEntranceScope(
      child: FushiScrollbar(
        controller: mediaType.scrollController,
        child: LayoutBuilder(
          builder: (context, constraints) => GridView.builder(
            padding: EdgeInsets.fromLTRB(
              tokens.spacing.page,
              tokens.spacing.page * 3,
              tokens.spacing.page,
              tokens.spacing.page,
            ),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: _gridExtent(context, constraints),
              childAspectRatio: mediaSource.aspectRatio,
              mainAxisSpacing: tokens.spacing.gap + tokens.spacing.gap / 2,
              crossAxisSpacing: tokens.spacing.gap + tokens.spacing.gap / 2,
            ),
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            controller: mediaType.scrollController,
            itemCount: items.length,
            itemBuilder: (context, index) => FushiStaggeredEntrance(
              index: index,
              child: buildMediaItem(items[index]),
            ),
          ),
        ),
      ),
    );
  }

  /// Build the widget visually representing the [MediaItem]'s history tile.
  @override
  Widget buildMediaItemContent(MediaItem item) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Stack(
      alignment: Alignment.bottomLeft,
      fit: StackFit.expand,
      children: [
        AspectRatio(
          aspectRatio: mediaSource.aspectRatio,
          child: FadeInImage(
            imageErrorBuilder: (_, __, ___) => const SizedBox.shrink(),
            placeholder: MemoryImage(kTransparentImage),
            image: mediaSource.getDisplayThumbnailFromMediaItem(
              appModel: appModel,
              item: item,
            ),
            alignment: Alignment.topCenter,
            fit: BoxFit.fitHeight,
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            // BUG-1184：标题条高度原先是 `maxHeight * 0.25` 的纯比例值，与里面那两行
            // metadata 字号文字毫无关系。窄屏 cell（320dp 屏上约 134×218）只剩约 48px，
            // textScale 稍大两行就装不下、下半截被 Container 裁掉。改为「比例值与两行
            // 文字实际所需高度取大者」：宽松时维持原来的 25% 观感，紧时按需长高。
            final double titleLine = textLineHeight(
              context,
              tokens.type.metadata,
            );
            final double needed =
                titleLine * 2 +
                tokens.spacing.gap / 4 +
                tokens.spacing.gap / 2 +
                kTextBlockSlack;
            final double bandHeight = constraints.maxHeight.isFinite
                ? math.max(constraints.maxHeight * 0.25, needed)
                : needed;
            return Container(
              alignment: Alignment.center,
              padding: EdgeInsets.fromLTRB(
                tokens.spacing.gap / 4,
                tokens.spacing.gap / 4,
                tokens.spacing.gap / 4,
                tokens.spacing.gap / 2,
              ),
              height: bandHeight,
              width: double.maxFinite,
              color: theme.colorScheme.scrim.withValues(alpha: 0.6),
              child: Text(
                mediaSource.getDisplayTitleFromMediaItem(item),
                overflow: TextOverflow.ellipsis,
                maxLines: 2,
                textAlign: TextAlign.center,
                softWrap: true,
                style: tokens.type.metadata.copyWith(
                  color: theme.colorScheme.onInverseSurface,
                ),
              ),
            );
          },
        ),
        FushiLinearProgressIndicator(
          value:
              (item.position / item.duration).isNaN ||
                  (item.position / item.duration) == double.infinity ||
                  (item.position == 0 && item.duration == 0)
              ? 0
              : ((item.position / item.duration) > 0.97)
              ? 1
              : (item.position / item.duration),
          backgroundColor: theme.colorScheme.surfaceContainerHighest.withValues(
            alpha: 0.6,
          ),
          color: theme.colorScheme.primary,
          minHeight: 2,
        ),
      ],
    );
  }
}
