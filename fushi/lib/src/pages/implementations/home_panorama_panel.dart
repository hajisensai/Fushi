/// 首页「媒体库全景」小组件（[HomeWidgetKind.panorama]，2×2…6×4）：只是入口，不默认
/// 渲染 3D 预览（不建图集、不跑帧循环）。点块 / 「全屏」进可操作的 [PanoramaPage]；
/// 「分享动画」先选最后锁定的作品，再播 16 秒开场动画（只用于分享）。
///
/// 恒可用（不属于任何可关的模块）；旧可选面板「自动」档默认不显示（2026-10-30 用户
/// 「默认关闭媒体库全景」），所以迁移首个布局时只有钉成「显示」的用户才放上它。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart' show MediaKind;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/video/cover_ui/portrait_cover_image.dart';
import 'package:fushi/src/media/media_cover_source.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart'
    show FushiBorderRadius;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';

import 'package:fushi/src/media/panorama/panorama_library.dart';
import 'package:fushi/src/media/panorama/panorama_page.dart';
import 'package:fushi/src/models/home_widget_layout.dart';
import 'package:fushi/src/pages/implementations/home_widget_frame.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';

class HomePanoramaPanel extends ConsumerWidget {
  const HomePanoramaPanel({super.key, required this.onOpen});

  final PanoramaOpenWork onOpen;

  void _openFullscreen(BuildContext context) {
    unawaited(
      Navigator.of(context).push<void>(
        PageRouteBuilder<void>(
          transitionDuration: fushiMotionDuration(context, FushiMotion.medium),
          reverseTransitionDuration: fushiMotionDuration(
            context,
            FushiMotion.longReverse,
          ),
          pageBuilder: (_, _, _) => PanoramaPage(onOpen: onOpen),
          transitionsBuilder: (_, Animation<double> a, _, Widget child) =>
              FadeTransition(
                opacity: CurvedAnimation(parent: a, curve: FushiMotion.enter),
                child: child,
              ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<PanoramaLibrary> library = ref.watch(
      panoramaLibraryProvider,
    );
    final PanoramaLibrary? ready = library.valueOrNull;
    final bool hasWorks = ready != null && !ready.isEmpty;
    final String status = library.hasError
        ? t.panorama_load_failed
        : library.isLoading
        ? t.panorama_loading
        : hasWorks
        ? t.home_panel_panorama_hint
        : t.panorama_empty;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints cell) => HomeWidgetFrame(
        key: const ValueKey<String>('home-panorama-panel'),
        tapKey: const ValueKey<String>('home-panorama-banner'),
        title: t.home_panel_panorama_title,
        icon: FushiIcons.blur,
        dense: homeWidgetIsDense(cell.maxHeight),
        onTap: hasWorks ? () => _openFullscreen(context) : null,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            final HomeWidgetStyle style = HomeWidgetStyle.of(context);
            final FushiTypography type = context.fushiType;
            final TextStyle statusStyle = type.bodyLarge.copyWith(
              fontWeight: FontWeight.w700,
              height: 1.25,
              color: style.accent,
            );
            final double statusLine = homeWidgetLineHeight(
              context,
              statusStyle,
            );
            // 按钮行按剩余高度收内边距（最多默认 8）：半栏 1×1 的窄网格一行高格子
            // 只剩按钮行那么高，也不溢出。
            final double buttonPad = ((box.maxHeight - 20) / 2).clamp(2, 8);
            final double buttonRow = 20 + buttonPad * 2;
            final bool showStatus = box.maxHeight >= buttonRow + statusLine;
            // 够高时说明收成一行，中间铺作品封面。
            final double shelf =
                box.maxHeight - buttonRow - statusLine - _kShelfGap * 2;
            final List<PanoramaWork> covers = shelf < _kShelfMinHeight
                ? const <PanoramaWork>[]
                : _shelfWorks(ready?.works ?? const <PanoramaWork>[]);
            // 半栏（1 列宽）只放两枚按钮，摘要那一行留给更宽的格子。
            final bool showSummary = homeWidgetIsWide(box.maxWidth);
            Widget action({
              required String id,
              required IconData icon,
              required String label,
              required VoidCallback? onPressed,
            }) => FushiIconButton(
              key: ValueKey<String>(id),
              icon: icon,
              tooltip: label,
              size: 20,
              padding: EdgeInsets.all(buttonPad),
              enabled: onPressed != null,
              enabledColor: style.foreground,
              onTap: onPressed,
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                if (covers.isNotEmpty) ...<Widget>[
                  // 半栏里这句放不全，让给封面。
                  if (showSummary) ...<Widget>[
                    Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: statusStyle,
                    ),
                    const SizedBox(height: _kShelfGap),
                  ],
                  Expanded(child: _CoverShelf(works: covers)),
                  const SizedBox(height: _kShelfGap),
                ] else if (showStatus)
                  Expanded(
                    child: Text(
                      status,
                      // 格子越高放越多行（按行高算，不溢出）。
                      maxLines: homeWidgetLinesFor(
                        box.maxHeight - buttonRow,
                        statusLine,
                        max: 6,
                      ),
                      overflow: TextOverflow.ellipsis,
                      style: statusStyle,
                    ),
                  ),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: ready == null || !showSummary
                          ? const SizedBox.shrink()
                          : Text(
                              panoramaSummary(ready),
                              key: const ValueKey<String>(
                                'home-panorama-summary',
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: type.bodySmall.copyWith(
                                color: style.muted,
                              ),
                            ),
                    ),
                    action(
                      id: 'home-panorama-share',
                      icon: FushiIcons.play,
                      label: t.panorama_share_animation,
                      onPressed: hasWorks
                          ? () => unawaited(
                              playPanoramaCinematic(context, ready, onOpen),
                            )
                          : null,
                    ),
                    action(
                      id: 'home-panorama-fullscreen',
                      icon: FushiIcons.fullscreen,
                      label: t.panorama_open_fullscreen,
                      onPressed: hasWorks
                          ? () => _openFullscreen(context)
                          : null,
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

const double _kShelfGap = 8;

/// 封面墙上放哪些作品：有封面的优先；一张封面都没有时全放，画书名占位。
List<PanoramaWork> _shelfWorks(List<PanoramaWork> works) {
  final List<PanoramaWork> covered = <PanoramaWork>[
    for (final PanoramaWork w in works)
      if (w.coverPath?.isNotEmpty ?? false) w,
  ];
  return covered.isEmpty ? works : covered;
}

/// 没有封面（或图片打不开）的作品：淡底 + 书名。
class _CoverPlaceholder extends StatelessWidget {
  const _CoverPlaceholder(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    final HomeWidgetStyle style = HomeWidgetStyle.of(context);
    return ColoredBox(
      color: style.foreground.withValues(alpha: 0.07),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Text(
            title,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: context.fushiType.labelSmall.copyWith(color: style.muted),
          ),
        ),
      ),
    );
  }
}

const double _kShelfMinHeight = 60;

/// 一行封面超过这么高就再分一行。
const double _kShelfRowMax = 150;

/// 作品封面铺满整块：2:3 竖封面，行数按高度、每行张数按宽度算（纯内容层，与设计系统
/// 无关）。
class _CoverShelf extends StatelessWidget {
  const _CoverShelf({required this.works});

  final List<PanoramaWork> works;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    key: const ValueKey<String>('home-panorama-covers'),
    builder: (BuildContext context, BoxConstraints box) {
      const double gap = 8;
      final int rows = (box.maxHeight / _kShelfRowMax).ceil().clamp(1, 4);
      final double height = (box.maxHeight - gap * (rows - 1)) / rows;
      final int columns = math.max(
        1,
        ((box.maxWidth + gap) / (height * 2 / 3 + gap)).round(),
      );
      // 每行张数取整后把剩下的宽摊给各张，左右都顶到边。
      final double width = (box.maxWidth - gap * (columns - 1)) / columns;
      final int decode = (width * MediaQuery.devicePixelRatioOf(context))
          .ceil();
      Widget cover(PanoramaWork w) {
        final ImageProvider? image = resolveMediaCoverImage(
          kind: MediaKind.video,
          localPath: w.coverPath,
          decodeWidth: math.max(decode, 64),
        );
        return ClipRRect(
          borderRadius: FushiBorderRadius.chip,
          child: image == null
              ? _CoverPlaceholder(w.title)
              : PortraitCoverImage(
                  image: image,
                  landscapeSlot: false,
                  cropMismatch: true,
                  errorBuilder: (_) => _CoverPlaceholder(w.title),
                ),
        );
      }

      return ExcludeSemantics(
        child: Column(
          spacing: gap,
          children: <Widget>[
            for (int row = 0; row < rows && row * columns < works.length; row++)
              SizedBox(
                height: height,
                child: Row(
                  spacing: gap,
                  children: <Widget>[
                    for (
                      int i = row * columns;
                      i < math.min((row + 1) * columns, works.length);
                      i++
                    )
                      SizedBox(
                        width: math.min(width, height),
                        height: height,
                        child: FushiStaggeredEntrance(
                          index: i,
                          child: cover(works[i]),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      );
    },
  );
}
