/// 视频的导航面板：上面色块说在看哪一集、看到哪，下面是内封章节。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/video_player_controller.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart';
import 'package:fushi/src/reader/reader_navigation_hero.dart';
import 'package:fushi/src/reader/reader_panel_chrome_kit.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

/// 从播放器此刻的状态算出一个值，只在**值变了**时重建 [builder]。播放位置一秒发布
/// 很多次，而色块只按秒变、当前章几分钟才换一次。
class VideoPlaybackSelector<T> extends StatefulWidget {
  const VideoPlaybackSelector({
    required this.controller,
    required this.select,
    required this.builder,
    super.key,
  });

  final VideoPlayerController controller;
  final T Function(VideoPlayerController controller) select;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<VideoPlaybackSelector<T>> createState() =>
      _VideoPlaybackSelectorState<T>();
}

class _VideoPlaybackSelectorState<T> extends State<VideoPlaybackSelector<T>>
    with StateResourceScope<VideoPlaybackSelector<T>> {
  late T _value = widget.select(widget.controller);

  @override
  void initState() {
    super.initState();
    _listen();
  }

  void _listen() => listenTo(
    Listenable.merge(<Listenable>[
      widget.controller,
      widget.controller.positionMsListenable,
    ]),
    _sync,
    slot: #playback,
  );

  void _sync() {
    if (!mounted) return;
    final T next = widget.select(widget.controller);
    if (next != _value) setState(() => _value = next);
  }

  @override
  void didUpdateWidget(VideoPlaybackSelector<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) _listen();
    _value = widget.select(widget.controller);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}

/// 页头 + 色块 + 「章节」+ 章节列表（[chapters]）。
class VideoNavigationPanel extends StatelessWidget {
  const VideoNavigationPanel({
    required this.controller,
    required this.title,
    required this.chapters,
    required this.onClose,
    this.episode,
    this.episodeCount,
    this.cover,
    super.key,
  });

  final VideoPlayerController controller;
  final String title;

  /// 第几集 / 共几集；单个视频与频道列表为 null，不显示。
  final int? episode;
  final int? episodeCount;
  final ImageProvider? cover;
  final Widget chapters;

  /// 面板是页内浮层，没有自己的路由可退，关闭由页面执行。
  final VoidCallback onClose;

  Widget _hero(
    BuildContext context,
    ({int? position, int? duration}) at, {
    required bool compact,
  }) {
    final int? position = at.position;
    final int? duration = at.duration;
    // 直播等没有总时长的，只报已播时间，不画进度。
    final bool known = position != null && duration != null && duration > 0;
    final int? number = episode;
    final int? count = episodeCount;
    final ImageProvider? image = cover;
    String clock(int seconds) =>
        FushiTimeFormat.clock(Duration(seconds: seconds));
    return ReaderNavigationHero(
      title: title,
      subtitle: number == null || count == null
          ? null
          : t.video_nav_episode(current: number, total: count),
      cover: image == null
          ? null
          : Image(
              image: image,
              fit: BoxFit.cover,
              errorBuilder: (BuildContext context, _, __) => ColoredBox(
                color: Theme.of(context).colorScheme.secondaryContainer,
              ),
            ),
      fraction: known ? position / duration : null,
      compact: compact,
      footer: <Widget>[
        if (known) ...<Widget>[
          Text('${clock(position)} / ${clock(duration)}'),
          Text(
            t.video_nav_time_left(
              time: clock((duration - position).clamp(0, duration)),
            ),
          ),
        ] else if (position != null)
          Text(clock(position)),
      ],
    );
  }

  static int? _seconds(int? ms) => ms == null ? null : ms ~/ 1000;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final bool compact =
          constraints.maxHeight.isFinite &&
          constraints.maxHeight < kReaderNavCompactHeroBelow;
      return ReaderSideSheet(
        title: t.section_navigation,
        onClose: onClose,
        scrollable: false,
        bottom: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                kReaderPanelInset,
                4,
                kReaderPanelInset,
                0,
              ),
              child: FushiAnimatedSize(
                duration: fushiMotionDuration(context, FushiMotion.medium),
                curve: FushiMotion.release,
                alignment: Alignment.topCenter,
                child: VideoPlaybackSelector<({int? position, int? duration})>(
                  controller: controller,
                  select: (VideoPlayerController c) => (
                    position: _seconds(c.positionMs),
                    duration: _seconds(c.durationMs),
                  ),
                  builder:
                      (
                        BuildContext context,
                        ({int? position, int? duration}) at,
                      ) => _hero(context, at, compact: compact),
                ),
              ),
            ),
            ReaderPanelSectionLabel(
              t.video_chapters,
              padding: const EdgeInsets.fromLTRB(
                kReaderPanelInset + 4,
                12,
                kReaderPanelInset + 4,
                4,
              ),
            ),
          ],
        ),
        child: chapters,
      );
    },
  );
}
