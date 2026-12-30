import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart'
    show FushiM3eShape;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart';
import 'package:fushi/src/media/video/discovery/video_work_acquisition_controller.dart';
import 'package:fushi/src/pages/implementations/discovery/discovery_poster_card.dart'
    show discoveryRowPadding, kDiscoveryTrailingActionStyle;
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 作品详情的「获取途径」（浏览页定稿 d9 / p5）：媒体库 / 在线源 / 媒体服务器 / BT
/// 四个渠道直接列出，渠道之间一条细线；每条命中一行，行尾写明点下去做什么（打开 /
/// 在线看 / 下载）。每组各自的加载中 / 未配置 / 无结果 / 失败（可重试）全来自
/// [VideoWorkAcquisitionController]，本 widget 只渲染。
///
/// @design 三种外观同一份排版：线与字色取主题，动作是公共文字钮。
///
/// 多来源渠道按来源逐个出结果：已到的命中先列出，组标题旁的转圈与「还有 N 个来源在
/// 搜索」一直保留到最后一个来源返回；之后到达的命中追加在末尾并各自进场，已显示的行
/// 不换位、不重播。
class VideoWorkAcquisitionSection extends StatelessWidget {
  const VideoWorkAcquisitionSection({required this.controller, super.key});

  final VideoWorkAcquisitionController controller;

  /// 渠道的显示顺序：先自己已经有的，再到要去外面找的。
  static const List<VideoAcquisitionChannel> _order = <VideoAcquisitionChannel>[
    VideoAcquisitionChannel.library,
    VideoAcquisitionChannel.onlineSource,
    VideoAcquisitionChannel.mediaServer,
    VideoAcquisitionChannel.torrent,
  ];

  /// 渠道名与命中左右分列所需的最小宽度；再窄渠道名落到命中上方。
  static const double _splitMinWidth = 520;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (BuildContext context, Widget? _) {
      final List<VideoAcquisitionChannel> channels = <VideoAcquisitionChannel>[
        for (final VideoAcquisitionChannel channel in _order)
          if (controller.channels.contains(channel)) channel,
      ];
      if (channels.isEmpty) return const SizedBox.shrink();
      return LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) => Column(
          key: const ValueKey<String>('video-acquisition-section'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Semantics(
                header: true,
                child: Text(
                  t.video_acquisition_section_title,
                  style: context.fushiType.titleLargeEmphasized,
                ),
              ),
            ),
            for (final (int i, VideoAcquisitionChannel channel)
                in channels.indexed)
              FushiStaggeredEntrance(
                index: i,
                child: _ChannelGroup(
                  key: ValueKey<String>(
                    'video-acquisition-group-${channel.name}',
                  ),
                  channel: channel,
                  state: controller.stateOf(channel),
                  split: constraints.maxWidth >= _splitMinWidth,
                  onRetry: () => unawaited(controller.load(channel)),
                ),
              ),
          ],
        ),
      );
    },
  );
}

class _ChannelGroup extends StatelessWidget {
  const _ChannelGroup({
    required this.channel,
    required this.state,
    required this.split,
    required this.onRetry,
    super.key,
  });

  final VideoAcquisitionChannel channel;
  final VideoAcquisitionChannelState state;

  /// true = 渠道名在左列、命中在右列。
  final bool split;
  final VoidCallback onRetry;

  String get _keyPrefix => 'video-acquisition-${channel.name}';

  String get _title => switch (channel) {
    VideoAcquisitionChannel.library => t.video_acquisition_channel_library,
    VideoAcquisitionChannel.onlineSource =>
      t.video_acquisition_channel_online_source,
    VideoAcquisitionChannel.torrent => t.video_acquisition_channel_torrent,
    VideoAcquisitionChannel.mediaServer =>
      t.video_acquisition_channel_media_server,
  };

  IconData get _icon => switch (channel) {
    VideoAcquisitionChannel.library => FushiIcons.video,
    VideoAcquisitionChannel.onlineSource => FushiIcons.browserExtension,
    VideoAcquisitionChannel.torrent => FushiIcons.link,
    VideoAcquisitionChannel.mediaServer => FushiIcons.server,
  };

  /// 命中行尾的动作名：点这一行会发生什么。
  String get _action => switch (channel) {
    VideoAcquisitionChannel.library ||
    VideoAcquisitionChannel.mediaServer => t.video_acquisition_action_open,
    VideoAcquisitionChannel.onlineSource => t.video_acquisition_action_watch,
    VideoAcquisitionChannel.torrent => t.video_acquisition_action_download,
  };

  String get _unconfiguredMessage => switch (channel) {
    // 媒体库永远「配置好了」：本地库不需要配置。
    VideoAcquisitionChannel.library => t.video_acquisition_library_empty,
    VideoAcquisitionChannel.onlineSource =>
      t.video_acquisition_online_source_unconfigured,
    VideoAcquisitionChannel.torrent => t.video_acquisition_torrent_unconfigured,
    VideoAcquisitionChannel.mediaServer =>
      t.video_acquisition_media_server_unconfigured,
  };

  String get _configureLabel => switch (channel) {
    VideoAcquisitionChannel.library => t.retry,
    VideoAcquisitionChannel.onlineSource =>
      t.video_acquisition_online_source_configure,
    VideoAcquisitionChannel.torrent => t.video_acquisition_torrent_add_site,
    VideoAcquisitionChannel.mediaServer =>
      t.video_acquisition_media_server_configure,
  };

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Widget icon = FushiIcon(_icon, size: 20, color: cs.primary);
    final Widget? searching = state.isSearching
        ? SizedBox.square(
            key: ValueKey<String>('$_keyPrefix-searching'),
            dimension: 14,
            child: const FushiCircularProgressIndicator(strokeWidth: 2),
          )
        : null;
    final Widget body = AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
        alignment: AlignmentDirectional.topStart,
        children: <Widget>[...previous, ?current],
      ),
      child: KeyedSubtree(
        key: ValueKey<String>('$_keyPrefix-switch-${state.status.name}'),
        child: _buildBody(context),
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: cs.outlineVariant)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (split)
              SizedBox(
                width: 150,
                child: _line(
                  Row(
                    children: <Widget>[
                      icon,
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(
                          _title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.fushiType.titleSmallEmphasized,
                        ),
                      ),
                      if (searching != null) ...<Widget>[
                        const SizedBox(width: 8),
                        searching,
                      ],
                    ],
                  ),
                ),
              )
            else ...<Widget>[
              Padding(padding: const EdgeInsets.only(top: 14), child: icon),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: split
                  ? body
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Flexible(
                              child: Text(
                                _title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: _noteStyle(context),
                              ),
                            ),
                            if (searching != null) ...<Widget>[
                              const SizedBox(width: 8),
                              searching,
                            ],
                          ],
                        ),
                        body,
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// 分列时每条内容至少一行 40 高、垂直居中，左列渠道名与右列第一行对齐。
  Widget _line(Widget child) => ConstrainedBox(
    constraints: BoxConstraints(minHeight: split ? 44 : 0),
    child: Align(alignment: AlignmentDirectional.centerStart, child: child),
  );

  Widget _buildBody(BuildContext context) {
    switch (state.status) {
      case VideoAcquisitionChannelStatus.loading:
        return FushiSkeletonShimmer(
          child: SizedBox(
            key: ValueKey<String>('$_keyPrefix-loading'),
            height: 40,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: <Widget>[
                FushiSkeleton.line(widthFactor: 0.7),
                FushiSkeleton.line(widthFactor: 0.4, height: 10),
              ],
            ),
          ),
        );
      case VideoAcquisitionChannelStatus.unconfigured:
        return _message(
          context,
          key: ValueKey<String>('$_keyPrefix-unconfigured'),
          text: _unconfiguredMessage,
          action: switch (state.configure) {
            final VideoAcquisitionOpen configure => FushiTextButton(
              key: ValueKey<String>('$_keyPrefix-configure'),
              style: kDiscoveryTrailingActionStyle,
              onPressed: () => unawaited(configure(context)),
              child: Text(_configureLabel),
            ),
            null => null,
          },
        );
      case VideoAcquisitionChannelStatus.failed:
        return _message(
          context,
          key: ValueKey<String>('$_keyPrefix-failed'),
          text: t.video_acquisition_load_failed,
          error: true,
          action: FushiTextButton(
            key: ValueKey<String>('$_keyPrefix-retry'),
            style: kDiscoveryTrailingActionStyle,
            onPressed: onRetry,
            child: Text(t.retry),
          ),
        );
      case VideoAcquisitionChannelStatus.empty:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _message(
              context,
              key: ValueKey<String>('$_keyPrefix-empty'),
              text: channel == VideoAcquisitionChannel.library
                  ? t.video_acquisition_library_empty
                  : t.video_acquisition_results_empty,
            ),
            ?_footer(context),
          ],
        );
      case VideoAcquisitionChannelStatus.ready:
        return Column(
          key: ValueKey<String>('$_keyPrefix-ready'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _HitList(
              keyPrefix: _keyPrefix,
              hits: state.hits,
              action: _action,
              inlineMeta: split,
            ),
            ?_footer(context),
          ],
        );
    }
  }

  /// 末行：仍在搜索的来源数 / 部分来源失败 + 渠道入口（BT = 进完整资源搜索页）。
  Widget? _footer(BuildContext context) {
    final VideoAcquisitionOpen? entry = state.entry;
    final List<Widget> notes = <Widget>[
      if (state.pendingSourceCount > 0)
        Text(
          t.video_acquisition_sources_pending(count: state.pendingSourceCount),
          key: ValueKey<String>('$_keyPrefix-pending'),
          style: _noteStyle(context),
        ),
      if (state.failedSourceCount > 0)
        Text(
          t.video_acquisition_sources_partial_failed(
            count: state.failedSourceCount,
          ),
          key: ValueKey<String>('$_keyPrefix-partial-failure'),
          style: _noteStyle(context),
        ),
    ];
    if (notes.isEmpty && entry == null) return null;
    return _line(
      Row(
        children: <Widget>[
          Expanded(child: Wrap(spacing: 16, runSpacing: 2, children: notes)),
          if (entry != null)
            FushiTextButton(
              key: ValueKey<String>('$_keyPrefix-entry'),
              style: kDiscoveryTrailingActionStyle,
              onPressed: () => unawaited(entry(context)),
              child: Text(
                state.totalCount > 0
                    ? t.video_acquisition_torrent_all(count: state.totalCount)
                    : t.video_discovery_resource_search,
              ),
            ),
        ],
      ),
    );
  }

  Widget _message(
    BuildContext context, {
    required Key key,
    required String text,
    bool error = false,
    Widget? action,
  }) => _line(
    Row(
      key: key,
      children: <Widget>[
        Expanded(
          child: Text(
            text,
            style: _noteStyle(context).copyWith(
              color: error ? Theme.of(context).colorScheme.error : null,
            ),
          ),
        ),
        ?action,
      ],
    ),
  );
}

TextStyle _noteStyle(BuildContext context) => context.fushiType.bodySmall
    .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);

/// 渠道的命中列表。命中可能分几批到达：每行按命中 id 定 key，后到的行只追加在末尾；
/// 新到的一批从第 0 档起错峰（而不是排在已有行之后干等），已显示的行不重播。
class _HitList extends StatefulWidget {
  const _HitList({
    required this.keyPrefix,
    required this.hits,
    required this.action,
    required this.inlineMeta,
  });

  final String keyPrefix;
  final List<VideoAcquisitionHit> hits;
  final String action;

  /// true = 元信息跟在标题后同一行；false = 落到标题下一行。
  final bool inlineMeta;

  @override
  State<_HitList> createState() => _HitListState();
}

class _HitListState extends State<_HitList> {
  /// 本批新到的命中从第几行开始（错峰档位从这里归零）。
  int _batchStart = 0;

  @override
  void didUpdateWidget(covariant _HitList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hits.length > oldWidget.hits.length) {
      _batchStart = oldWidget.hits.length;
    }
  }

  @override
  Widget build(BuildContext context) => FushiEntranceScope(
    // 进场窗口在列表存续期间一直开着：行只会在结果到达时挂载（不是滚动懒加载），
    // 每行进场只播一次，晚到的来源也照样有进场。
    window: const Duration(days: 1),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (final (int i, VideoAcquisitionHit hit) in widget.hits.indexed)
          _row(context, hit, i),
      ],
    ),
  );

  Widget _row(BuildContext context, VideoAcquisitionHit hit, int index) {
    final VideoAcquisitionOpen? open = hit.open;
    final String id = '${widget.keyPrefix}-hit-${hit.id}';
    final String meta = <String>[
      ?hit.subtitle,
      ...hit.meta,
    ].where((String part) => part.trim().isNotEmpty).join(' · ');
    final Widget title = Text(
      hit.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.fushiType.titleSmall,
    );
    final Widget? note = meta.isEmpty
        ? null
        : Text(
            meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _noteStyle(context),
          );
    return FushiStaggeredEntrance(
      key: ValueKey<String>('$id-entrance'),
      index: index >= _batchStart ? index - _batchStart : 0,
      child: FushiCard(
        key: ValueKey<String>(id),
        focusId: open == null ? null : FushiFocusId(id),
        color: Colors.transparent,
        borderColor: Colors.transparent,
        borderRadius: FushiM3eShape.smallRadius,
        padding: discoveryRowPadding(context),
        onTap: open == null ? null : () => unawaited(open(context)),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: widget.inlineMeta ? 40 : 48),
          child: Row(
            children: <Widget>[
              Expanded(
                child: widget.inlineMeta
                    ? Row(
                        children: <Widget>[
                          Flexible(flex: 3, child: title),
                          if (note != null) ...<Widget>[
                            const SizedBox(width: 14),
                            Flexible(flex: 2, child: note),
                          ],
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[title, ?note],
                      ),
              ),
              if (open != null) ...<Widget>[
                const SizedBox(width: 16),
                Text(
                  widget.action,
                  style: context.fushiType.labelLargeEmphasized.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
