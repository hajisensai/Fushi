import 'dart:math' as math;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/video/video_episode_number_grid.dart';
import 'package:fushi/src/media/video/video_episode_rail.dart';
import 'package:fushi/src/media/video/video_side_panel.dart';
import 'package:fushi/src/utils/components/fushi_horizontal_edge_fade.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi_engine/media/collections/collection_season_groups.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';

export 'package:fushi/src/media/video/video_episode_rail.dart'
    show VideoEpisodeEntry, VideoEpisodeRail;

/// 视频播放列表的底部选集面板（用户 2026-12-30 选定的 B 稿）。
///
/// 浮在播放条**上方**（位置由页面层给），播放条照常可见可点。头部只有一行：标题、
/// 季 chip、「剧照 / 集号」切换与关闭；下面是一条 [VideoEpisodeRail]，或按集号排的
/// 按钮网格（集数多时直接跳）。表面与播放器其它浮层同一套
/// （[VideoFloatingPanelSurface]，实底：下面的字幕不透上来）。
class VideoEpisodePanel extends StatefulWidget {
  const VideoEpisodePanel({
    super.key,
    required this.episodes,
    required this.currentIndex,
    required this.onTapEpisode,
    required this.onClose,
    required this.colorScheme,
    required this.title,
    required this.emptyHint,
    this.seasonLabelOf,
    this.fontSize = 14,
    this.width = double.infinity,
    this.visible = true,
    this.allowNumberGrid = true,
    this.maxHeight = double.infinity,
  });

  /// 播放列表各集（有序，标题 + 可选封面）。空列表（单视频）时显示 [emptyHint]
  /// （剧集入口仅在播放列表出现，故正常不会空；空态作防御兜底）。与内部集表示解耦：
  /// 页面层把本地行 / 互联远端行都解析成 [VideoEpisodeEntry] 再传进来。
  final List<VideoEpisodeEntry> episodes;

  /// 当前播放集下标（[episodes] 内）；负 / 越界视为「无当前集」。
  final int currentIndex;

  /// 点某集 → 切到该集（页面层 `_switchEpisode(index, ...)`）。回调入参为集下标。
  final void Function(int index) onTapEpisode;

  /// 头部 × 关闭按钮（页面层 `_closeEpisodeList`，与 Esc / 控制条剧集按钮三路等价）。
  final VoidCallback onClose;

  final ColorScheme colorScheme;
  final String title;

  /// 列表为空时的占位提示。
  final String emptyHint;

  /// 季 chip 文案（组键 → 「第 N 季」/「PV·特典」，页面层接 i18n）。null 时
  /// 直接显示组键（仅测试/兜底）。多季判据看 [VideoEpisodeEntry.groupKey]：
  /// 派生组数 ≥ 2 才出 chip 行，单季合集整个头部与从前一样。
  final String Function(String groupKey)? seasonLabelOf;
  final double fontSize;
  final double width;

  /// 面板当前是否显示（常驻挂载的播放器面板传真实显隐）。由隐到显时轨道把
  /// 当前集滚到正中并让当前集卡领焦点。
  final bool visible;

  /// 给不给「集号」网格切换。直播频道没有集号，不给。
  final bool allowNumberGrid;

  /// 面板最多能占的高度（播放条以上的画面高）；矮窗口 / 横屏手机据此缩小剧照。
  final double maxHeight;

  @override
  State<VideoEpisodePanel> createState() => _VideoEpisodePanelState();
}

class _VideoEpisodePanelState extends State<VideoEpisodePanel>
    with StateResourceScope<VideoEpisodePanel> {
  /// 按季切成的分节（元素是**全局下标**；季升序、PV/特典殿后，与合集详情页
  /// 季 tab 同序）。单季 → 1 节，不出 chip。
  List<CollectionSeasonSection<int>> _sections =
      const <CollectionSeasonSection<int>>[];
  int _selectedSection = 0;

  /// true = 集号网格，false = 剧照横排。只在本次播放内记住。
  bool _numberGrid = false;

  /// 重新打开后本帧新建的轨道要自己认领当前集焦点（HBK-AUDIT-025）：重开会把
  /// 季切回当前集所在季，那条轨道是新挂载的，接不到 active 的显隐边沿。帧末清掉，
  /// 之后用户点季 chip 换出的轨道不抢焦点。
  bool _claimFocusOnMount = false;

  @override
  void initState() {
    super.initState();
    _rebuildSections(followCurrent: true);
  }

  @override
  void didUpdateWidget(covariant VideoEpisodePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 换集（含跨季自动连播 / 上下集）→ chip 跟到当前集所在季；列表整体换掉也
    // 重算。用户手动切到别的季浏览、当前集没变时不打扰。重新打开面板时也回到
    // 当前集所在季（上次可能停在别的季浏览）。
    final bool episodesChanged = !identical(
      oldWidget.episodes,
      widget.episodes,
    );
    final bool currentChanged = oldWidget.currentIndex != widget.currentIndex;
    final bool reopened = widget.visible && !oldWidget.visible;
    if (episodesChanged || currentChanged || reopened) {
      _rebuildSections(followCurrent: true);
    }
    if (reopened) {
      _claimFocusOnMount = true;
      schedulePostFrame((_) {
        _claimFocusOnMount = false;
      });
    }
  }

  void _rebuildSections({required bool followCurrent}) {
    final List<int> all = List<int>.generate(
      widget.episodes.length,
      (int i) => i,
    );
    _sections = sortCollectionSeasonSections<int>(
      buildCollectionSeasonSections<int>(
        members: all,
        keyOf: (int i) => widget.episodes[i].groupKey,
      ),
    );
    if (followCurrent) {
      final int owner = _sections.indexWhere(
        (CollectionSeasonSection<int> s) =>
            s.items.contains(widget.currentIndex),
      );
      if (owner >= 0) _selectedSection = owner;
    }
    if (_sections.isEmpty) {
      _selectedSection = 0;
    } else {
      _selectedSection = _selectedSection.clamp(0, _sections.length - 1);
    }
  }

  bool get _hasSeasonChips => _sections.length >= 2;

  /// 当前 chip 下可见的全局下标；无 chip = 全表。
  List<int>? get _visibleIndices =>
      _hasSeasonChips ? _sections[_selectedSection].items : null;

  String _labelOf(String groupKey) =>
      widget.seasonLabelOf?.call(groupKey) ?? groupKey;

  /// 头部以外的固定占用：头部上下留白 + 内容下方留白。
  static const double _headerPadding = 18;
  static const double _bottomPadding = 8;

  double _headerHeightFor(TextScaler scaler) =>
      math.max(40, scaler.scale(widget.fontSize) * 1.4 + 16);

  /// 剧照宽：一档基准（窄屏 156 / 中等 176 / 宽屏 204）随字号与系统文字缩放放大，
  /// 再受两条上限约束——不超过一屏内宽的 80%，整块面板不超过 [maxHeight]。
  double _cardWidthFor(double innerWidth, TextScaler scaler) {
    final double base = innerWidth < 480
        ? 156
        : innerWidth < 760
        ? 176
        : 204;
    final double scale = (scaler.scale(widget.fontSize) / 14).clamp(0.9, 1.8);
    double width = math.min(base * scale, innerWidth * 0.8);
    if (widget.maxHeight.isFinite) {
      final double fixed =
          _headerHeightFor(scaler) +
          _headerPadding +
          _bottomPadding +
          VideoEpisodeRail.heightFor(
            0,
            fontSize: widget.fontSize,
            textScaler: scaler,
          );
      width = math.min(width, (widget.maxHeight - fixed) * 16 / 9);
    }
    return math.max(width, 96);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double available = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        final double margin = available < 600 ? 8 : 24;
        final TextScaler scaler = MediaQuery.textScalerOf(context);
        final double cardWidth = _cardWidthFor(
          (available - margin * 2 - 40).clamp(0.0, 1440.0),
          scaler,
        );
        return Material(
          type: MaterialType.transparency,
          child: SizedBox(
            width: widget.width,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: margin),
              child: Align(
                alignment: Alignment.bottomCenter,
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1440),
                  child: VideoFloatingPanelSurface(
                    opaque: true,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildHeader(context, scaler),
                        if (widget.episodes.isEmpty)
                          _buildEmpty()
                        else
                          _buildContent(context, cardWidth, scaler),
                        const SizedBox(height: _bottomPadding),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, TextScaler scaler) {
    final ColorScheme cs = widget.colorScheme;
    final double fs = widget.fontSize;
    return Padding(
      padding: const EdgeInsetsDirectional.only(
        start: 20,
        end: 12,
        top: 12,
        bottom: _headerPadding - 12,
      ),
      child: SizedBox(
        height: _headerHeightFor(scaler),
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints row) => Row(
            children: <Widget>[
              // 有季 chip 时标题按自然宽排，最多占三成（窄屏 + 大字号也给 chip 和
              // 两枚按钮留位），余下全给 chip。
              if (_hasSeasonChips) ...<Widget>[
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: row.maxWidth * 0.3),
                  child: _buildTitle(context),
                ),
                const SizedBox(width: 14),
                Expanded(child: _buildSeasonChips()),
                const SizedBox(width: 8),
              ] else
                Expanded(child: _buildTitle(context)),
              if (widget.allowNumberGrid && widget.episodes.length > 1)
                FushiIconButtonControl(
                  key: const ValueKey<String>('video-episode-view-toggle'),
                  tooltip: _numberGrid
                      ? t.collection_detail_view_list
                      : t.collection_detail_view_grid,
                  icon: FushiIcon(
                    _numberGrid ? FushiIcons.viewAgenda : FushiIcons.gridView,
                    size: fs + 6,
                  ),
                  color: cs.onSurface,
                  onPressed: () => setState(() => _numberGrid = !_numberGrid),
                ),
              FushiIconButtonControl(
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                icon: FushiIcon(FushiIcons.close, size: fs + 6),
                color: cs.onSurface,
                onPressed: widget.onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTitle(BuildContext context) => Text(
    widget.title,
    maxLines: 1,
    softWrap: false,
    overflow: TextOverflow.ellipsis,
    style: context.fushiType.titleMediumEmphasized.copyWith(
      color: widget.colorScheme.onSurface,
      fontSize: widget.fontSize + 3,
    ),
  );

  /// 季 chip（多季合集才渲染）：横向可滚，键盘 / 手柄经 Tab 落到 chip 上按 Enter
  /// 切季。切季只换下面的内容，不换当前集、不触发播放。
  Widget _buildSeasonChips() {
    return FushiHorizontalEdgeFade(
      child: HorizontalDragScrollable(
        child: ListView.separated(
          key: const ValueKey<String>('video-episode-season-chips'),
          scrollDirection: Axis.horizontal,
          itemCount: _sections.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (BuildContext context, int i) {
            final String key = _sections[i].groupKey;
            return Center(
              child: FushiChoiceChip(
                key: ValueKey<String>('video-episode-season-chip-$key'),
                label: Text(_labelOf(key)),
                labelStyle: TextStyle(fontSize: widget.fontSize - 1),
                selected: i == _selectedSection,
                onSelected: (bool _) {
                  if (i == _selectedSection) return;
                  setState(() => _selectedSection = i);
                },
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildEmpty() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      child: FushiPlaceholderMessage(
        icon: FushiIcons.video,
        message: widget.emptyHint,
      ),
    );
  }

  /// 剧照横排或集号网格。两者同高：切换时面板不跳动，字幕也不跟着上下移。
  Widget _buildContent(
    BuildContext context,
    double cardWidth,
    TextScaler scaler,
  ) {
    final List<int>? visible = _visibleIndices;
    final List<VideoEpisodeEntry> episodes = visible == null
        ? widget.episodes
        : <VideoEpisodeEntry>[for (final int i in visible) widget.episodes[i]];
    // 每季一份（换季 = 新的一条，滚动位置互不串）；重新打开时重放错峰进场。
    final ValueKey<String> contentKey = ValueKey<String>(
      '${_numberGrid ? 'numbers' : 'rail'}-$_selectedSection',
    );
    return FushiEntranceScope(
      replayKey: (contentKey.value, widget.visible),
      child: _numberGrid
          ? SizedBox(
              height: VideoEpisodeRail.heightFor(
                cardWidth,
                fontSize: widget.fontSize,
                textScaler: scaler,
              ),
              child: VideoEpisodeNumberGrid(
                key: contentKey,
                episodes: episodes,
                indices: visible,
                currentIndex: widget.currentIndex,
                onTapEpisode: widget.onTapEpisode,
                colorScheme: widget.colorScheme,
                fontSize: widget.fontSize,
                active: widget.visible,
                claimFocusOnMount: _claimFocusOnMount,
              ),
            )
          : VideoEpisodeRail(
              key: contentKey,
              episodes: episodes,
              indices: visible,
              currentIndex: widget.currentIndex,
              onTapEpisode: widget.onTapEpisode,
              colorScheme: widget.colorScheme,
              fontSize: widget.fontSize,
              cardWidth: cardWidth,
              active: widget.visible,
              claimFocusOnMount: _claimFocusOnMount,
            ),
    );
  }
}
