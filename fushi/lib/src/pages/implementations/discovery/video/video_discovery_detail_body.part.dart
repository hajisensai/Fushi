part of '../../video_discovery_detail_page.dart';

/// 作品详情的正文（浏览页定稿 d9 / p5）。
///
/// - 宽窗三栏：海报与动作 | 标题、简介、获取途径 | 资料与演职员；中等宽度把右栏并到
///   中栏下面；
/// - 窄窗一列：海报 + 标题、两颗主按钮、简介、获取途径、资料、演职员；其余动作在
///   页头的「⋯」里。
///
/// @design 版式三种外观同一份；取色主题由外层 [MediaPosterDetailTheme] 给（墨水屏恒
/// 中性色），按钮 / 卡片走公共组件。
class _DetailBody extends StatelessWidget {
  const _DetailBody({
    required this.details,
    required this.state,
    required this.actions,
    required this.loading,
    required this.failed,
    required this.onRetry,
    required this.acquisition,
    required this.acquisitionKey,
    required this.onRevealAcquisition,
    required this.onOpenDownloads,
  });

  final VideoDiscoveryDetailData details;
  final VideoDiscoveryAcquisitionState state;
  final VideoDiscoveryActions actions;

  /// 详情资料还在取（列表带来的标题 / 简介先显示着）。
  final bool loading;
  final bool failed;
  final VoidCallback onRetry;
  final VideoWorkAcquisitionController? acquisition;
  final GlobalKey acquisitionKey;
  final VoidCallback onRevealAcquisition;
  final VoidCallback? onOpenDownloads;

  /// 三栏 / 两栏所需的最小宽度。
  static const double _threeColumnMinWidth = 1080;
  static const double _twoColumnMinWidth = 720;

  /// 正文左右的边距（随栏数变）。
  static double sideInsetFor(BuildContext context, double width) =>
      width >= _threeColumnMinWidth
      ? 64
      : width >= _twoColumnMinWidth
      ? 36
      : discoveryPageInset(context);

  VideoDiscoveryItem get _item => details.item;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final double width = constraints.maxWidth;
      final double top = MediaPosterDetailLayout.metricsOf(context).topInset;
      if (width < _twoColumnMinWidth) return _buildNarrow(context, top);
      final bool three = width >= _threeColumnMinWidth;
      final double gap = three ? 52 : 36;
      final double side = sideInsetFor(context, width);
      return Padding(
        padding: EdgeInsets.fromLTRB(side, math.max(top, 56) + 16, side, 0),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: three ? 270 : 220,
              child: FushiStaggeredEntrance(
                index: 0,
                child: _buildPosterColumn(context),
              ),
            ),
            SizedBox(width: gap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _buildTitle(context, large: true),
                  ..._buildMain(context, collapsedLines: 6),
                  if (!three && !failed) ..._buildAside(context),
                ],
              ),
            ),
            if (three && !failed && _hasAside) ...<Widget>[
              SizedBox(width: gap),
              SizedBox(
                width: 290,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _buildAside(context, leading: true),
                ),
              ),
            ],
          ],
        ),
      );
    },
  );

  Widget _buildNarrow(BuildContext context, double top) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    return Padding(
      padding: EdgeInsets.fromLTRB(page, top + 8, page, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(width: 128, child: _buildPoster()),
              const SizedBox(width: 18),
              Expanded(child: _buildTitle(context, large: false)),
            ],
          ),
          const SizedBox(height: 20),
          _buildNarrowButtons(context),
          ..._buildStatus(context),
          const SizedBox(height: 4),
          ..._buildMain(context, collapsedLines: 3),
          if (!failed) ..._buildAside(context),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 海报与动作
  // ---------------------------------------------------------------------------

  Widget _buildPoster() => AspectRatio(
    aspectRatio: kDiscoveryPosterShape.aspectRatio,
    child: ShelfCoverFrame(
      child: DiscoveryImageCover(
        image: _networkImage(_item.posterUrl ?? _item.backdropUrl),
        title: _item.reference.title,
        placeholderIcon: FushiIcons.video,
      ),
    ),
  );

  /// 已在库能播 → 「播放」是主动作；否则「找资源」是。
  bool get _playIsPrimary => state.isInLibrary && actions.onPlay != null;

  /// 「下载中」不门控「找资源」：队列没有按作品的并发限制，下错源时用户要能立刻另找
  /// 一个。接了获取面板时跳到面板（BT 是其中一组），否则直进 BT 资源搜索。
  VoidCallback? _searchResource(BuildContext context) {
    if (acquisition != null) return onRevealAcquisition;
    final VideoDiscoveryAction? search = actions.onSearchResource;
    return search == null ? null : () => unawaited(search(context, _item));
  }

  Widget _buildPrimary(BuildContext context) {
    final Widget button = _playIsPrimary
        ? FushiFilledButton.icon(
            key: const ValueKey<String>('video-discovery-play'),
            size: FushiButtonSize.m,
            onPressed: state.isBusy
                ? null
                : () => unawaited(actions.onPlay!(context, _item)),
            icon: const FushiIcon(FushiIcons.play),
            label: Text(t.video_discovery_play, maxLines: 1),
          )
        : FushiFilledButton.icon(
            key: const ValueKey<String>('video-discovery-search-resource'),
            size: FushiButtonSize.m,
            onPressed: _searchResource(context),
            icon: const FushiIcon(FushiIcons.download),
            label: Text(t.video_discovery_find_resource, maxLines: 1),
          );
    return FushiPressScale(
      scale: 0.96,
      child: SizedBox(width: double.infinity, child: button),
    );
  }

  /// 订阅：已订阅 → 打开订阅管理；下载 / 订阅在飞时禁用。
  VoidCallback? _subscribe(BuildContext context) => state.isBusy
      ? null
      : state.isSubscribed && actions.onOpenSubscriptions != null
      ? actions.onOpenSubscriptions
      : actions.onSubscribe == null
      ? null
      : () => unawaited(actions.onSubscribe!(context, _item));

  String get _subscribeLabel => state.isSubscribed
      ? t.video_discovery_subscription_manage
      : t.video_discovery_subscribe;

  /// 下载进行中仍允许选字幕并附加到持久任务，所以不看 `isBusy`。
  VoidCallback? _searchSubtitle(BuildContext context) =>
      actions.onSearchSubtitle == null
      ? null
      : () => unawaited(actions.onSearchSubtitle!(context, _item));

  VoidCallback? get _askAi => actions.onAiAcquire == null
      ? null
      : () => actions.onAiAcquire!(_item.reference.title);

  Widget _buildPosterColumn(BuildContext context) => Column(
    key: const ValueKey<String>('video-discovery-actions'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      _buildPoster(),
      const SizedBox(height: 22),
      _buildPrimary(context),
      const SizedBox(height: 8),
      LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double tile = (constraints.maxWidth - 4) / 2;
          return Wrap(
            spacing: 4,
            children: <Widget>[
              for (final Widget action in <Widget>[
                if (_playIsPrimary)
                  _ActionTile(
                    key: const ValueKey<String>(
                      'video-discovery-search-resource',
                    ),
                    icon: FushiIcons.search,
                    label: t.video_discovery_find_resource,
                    onPressed: _searchResource(context),
                  ),
                _ActionTile(
                  key: const ValueKey<String>('video-discovery-subscribe'),
                  icon: FushiIcons.resolve(
                    FushiIcons.notifications,
                    filled: state.isSubscribed,
                  ),
                  label: _subscribeLabel,
                  onPressed: _subscribe(context),
                ),
                _ActionTile(
                  key: const ValueKey<String>(
                    'video-discovery-search-subtitle',
                  ),
                  icon: FushiIcons.subtitles,
                  label: t.video_discovery_subtitle_search,
                  onPressed: _searchSubtitle(context),
                ),
                if (_askAi case final VoidCallback onAi)
                  _ActionTile(
                    key: const ValueKey<String>(
                      'video-discovery-detail-ai-acquire',
                    ),
                    icon: FushiIcons.ai,
                    label: t.ai_video_acquire_title,
                    onPressed: onAi,
                  ),
                if (onOpenDownloads case final VoidCallback onDownloads)
                  _ActionTile(
                    key: const ValueKey<String>(
                      'video-discovery-detail-downloads-menu',
                    ),
                    icon: FushiIcons.downloading,
                    label: t.download_tasks_tab,
                    onPressed: onDownloads,
                  ),
              ])
                SizedBox(width: tile, child: action),
            ],
          );
        },
      ),
      ..._buildStatus(context),
    ],
  );

  Widget _buildNarrowButtons(BuildContext context) => Column(
    key: const ValueKey<String>('video-discovery-actions'),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 10,
    children: <Widget>[
      Row(
        spacing: 10,
        children: <Widget>[
          Expanded(child: _buildPrimary(context)),
          FushiPressScale(
            scale: 0.96,
            child: FushiFilledButton.tonalIcon(
              key: const ValueKey<String>('video-discovery-subscribe'),
              size: FushiButtonSize.m,
              onPressed: _subscribe(context),
              icon: FushiIcon(
                FushiIcons.resolve(
                  FushiIcons.notifications,
                  filled: state.isSubscribed,
                ),
              ),
              label: Text(_subscribeLabel, maxLines: 1),
            ),
          ),
        ],
      ),
      if (_playIsPrimary)
        FushiFilledButton.tonalIcon(
          key: const ValueKey<String>('video-discovery-search-resource'),
          onPressed: _searchResource(context),
          icon: const FushiIcon(FushiIcons.search),
          label: Text(t.video_discovery_find_resource),
        ),
    ],
  );

  /// 获取状态：在库 / 下载中 / 流水线阶段；什么都没发生时不占地方。
  List<Widget> _buildStatus(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final String? label =
        state.statusLabel ??
        (state.isInLibrary ? t.video_discovery_in_library : null);
    if (label == null && !state.isBusy) return const <Widget>[];
    return <Widget>[
      const SizedBox(height: 14),
      Row(
        children: <Widget>[
          if (state.isBusy)
            const SizedBox.square(
              dimension: 16,
              child: FushiCircularProgressIndicator(strokeWidth: 2),
            )
          else
            FushiIcon(
              state.isInLibrary
                  ? FushiIcons.filled(FushiIcons.success)
                  : FushiIcons.cloudDownload,
              size: 18,
              color: state.isInLibrary ? cs.primary : cs.onSurfaceVariant,
            ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              label ?? t.video_discovery_pipeline_idle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.fushiType.labelLarge.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
      if (state.isBusy && state.activeJobIds.isNotEmpty)
        Wrap(
          spacing: 8,
          children: <Widget>[
            if (actions.onCancelDownloads != null)
              FushiTextButton.icon(
                key: const ValueKey<String>('video-discovery-cancel-download'),
                onPressed: () =>
                    unawaited(actions.onCancelDownloads!(state.activeJobIds)),
                icon: const FushiIcon(FushiIcons.close, size: 16),
                label: Text(t.cancel),
              ),
            if (onOpenDownloads != null)
              FushiTextButton.icon(
                key: const ValueKey<String>('video-discovery-detail-downloads'),
                onPressed: onOpenDownloads,
                icon: const FushiIcon(FushiIcons.download, size: 16),
                label: Text(t.download_tasks_tab),
              ),
          ],
        ),
    ];
  }

  // ---------------------------------------------------------------------------
  // 标题、简介、获取途径
  // ---------------------------------------------------------------------------

  Widget _buildTitle(BuildContext context, {required bool large}) {
    final TextStyle meta = context.fushiType.bodyLarge.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final double? score = _item.score;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          _item.reference.title,
          key: const ValueKey<String>('video-discovery-detail-title'),
          style:
              (large
                      ? context.fushiType.displaySmallEmphasized
                      : context.fushiType.titleLargeEmphasized)
                  .copyWith(fontWeight: FontWeight.w800, height: 1.25),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 16,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            if (score != null) DiscoveryScore(score: score),
            if (_item.reference.year != null)
              Text('${_item.reference.year}', style: meta),
            Text(
              videoDiscoveryCategoryLabel(_item.reference.discoveryCategory),
              style: meta,
            ),
            if (_item.genres.isNotEmpty)
              Text(_item.genres.take(6).join(' · '), style: meta),
          ],
        ),
      ],
    );
  }

  /// 标题以下、资料以上：简介（或加载 / 失败态）与获取途径。
  List<Widget> _buildMain(BuildContext context, {required int collapsedLines}) {
    final String overview = _item.overview?.trim() ?? '';
    return <Widget>[
      const SizedBox(height: 16),
      if (failed)
        FushiPlaceholderMessage(
          icon: FushiIcons.cloudOff,
          tone: FushiPlaceholderTone.error,
          message: t.video_discovery_details_load_failed,
          action: FushiFilledButton.tonalIcon(
            key: const ValueKey<String>('video-discovery-detail-retry'),
            onPressed: onRetry,
            icon: const FushiIcon(FushiIcons.refresh),
            label: Text(t.retry),
          ),
        )
      else if (overview.isNotEmpty)
        // 页级选区已让所有文本可选：这里保持普通 Text，嵌套的 SelectableText 会
        // 自成独立选区，切断与标题的跨元素拖选（BUG-1901）。
        MediaDetailSynopsis(
          key: const ValueKey<String>('video-discovery-overview'),
          text: overview,
          collapsedLines: collapsedLines,
        )
      else if (loading)
        FushiSkeletonShimmer(
          child: Column(
            key: const ValueKey<String>('video-discovery-detail-loading'),
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: <Widget>[
              FushiSkeleton.line(height: 14),
              FushiSkeleton.line(widthFactor: 0.92, height: 14),
              FushiSkeleton.line(widthFactor: 0.7, height: 14),
            ],
          ),
        ),
      // 获取途径与详情资料无关：资料加载失败时照样给出。
      if (acquisition case final VideoWorkAcquisitionController controller)
        FushiStaggeredEntrance(
          index: 1,
          child: Padding(
            padding: const EdgeInsets.only(top: 28),
            child: VideoWorkAcquisitionSection(
              key: acquisitionKey,
              controller: controller,
            ),
          ),
        ),
    ];
  }

  // ---------------------------------------------------------------------------
  // 资料与演职员
  // ---------------------------------------------------------------------------

  bool get _hasAside => _facts.isNotEmpty || details.people.isNotEmpty;

  /// 资料表：作品自带的名字 / 日期 / 来源，中间夹详情端口给的几条。
  List<_FactRow> get _facts {
    final VideoMetadataWork? work = _item.metadataWork;
    final String original = _item.reference.originalTitle?.trim() ?? '';
    final List<String> latin = videoDiscoveryLatinTitles(_item);
    final String romaji = work?.romajiTitle?.trim() ?? '';
    final String released = _item.releaseDate?.toString().trim() ?? '';
    return <_FactRow>[
      if (original.isNotEmpty && original != _item.reference.title)
        (
          label: t.video_work_field_original_title,
          value: original,
          copyable: false,
        ),
      for (final String title in latin)
        (
          label: title == romaji
              ? t.video_work_field_romaji_title
              : t.video_work_field_english_title,
          value: title,
          copyable: true,
        ),
      if (released.isNotEmpty)
        (
          label: t.video_discovery_sort_release,
          value: released,
          copyable: false,
        ),
      for (final VideoDiscoveryFact fact in details.facts)
        (label: fact.label, value: fact.value, copyable: false),
      if (work != null)
        (
          label: t.book_detail_field_source,
          value: videoMetadataProviderLabel(work.provider),
          copyable: false,
        ),
    ];
  }

  /// [leading] = 自成右栏（第一段不留段前距）。
  List<Widget> _buildAside(BuildContext context, {bool leading = false}) {
    final List<_FactRow> facts = _facts;
    return <Widget>[
      if (facts.isNotEmpty)
        FushiStaggeredEntrance(
          index: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _DetailHeading(t.video_work_details, first: leading),
              for (final _FactRow fact in facts) _buildFact(context, fact),
            ],
          ),
        ),
      if (details.people.isNotEmpty)
        FushiStaggeredEntrance(
          index: 3,
          child: _PeopleList(
            people: details.people,
            first: leading && facts.isEmpty,
          ),
        ),
    ];
  }

  Widget _buildFact(BuildContext context, _FactRow fact) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: 76,
          child: Text(
            fact.label,
            style: context.fushiType.bodyMedium.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(child: Text(fact.value, style: context.fushiType.bodyMedium)),
        if (fact.copyable)
          // 资源站多按罗马音或英文名发布，搜不到时拿去别处搜。
          FushiIconButton(
            icon: FushiIcons.copy,
            size: 16,
            tooltip: t.copy,
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: fact.value));
              FushiToast.show(
                msg: t.copied_to_clipboard,
                severity: ToastSeverity.success,
              );
            },
          ),
      ],
    ),
  );
}

typedef _FactRow = ({String label, String value, bool copyable});

/// 详情页里一段的小标题。
class _DetailHeading extends StatelessWidget {
  const _DetailHeading(this.text, {this.first = false});

  final String text;
  final bool first;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: first ? 4 : 28, bottom: 8),
    child: Semantics(
      header: true,
      child: Text(text, style: context.fushiType.titleLargeEmphasized),
    ),
  );
}

/// 海报下平铺的次要动作：主题色图标 + 文字，没有底。
class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.onPressed,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final bool enabled = onPressed != null;
    return FushiCard(
      onTap: onPressed,
      color: Colors.transparent,
      borderColor: Colors.transparent,
      borderRadius: FushiM3eShape.smallRadius,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: SizedBox(
        height: 48,
        child: Row(
          children: <Widget>[
            FushiIcon(
              icon,
              size: 22,
              color: enabled ? cs.primary : Theme.of(context).disabledColor,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.bodyMedium.copyWith(
                  height: 1.2,
                  color: enabled ? null : Theme.of(context).disabledColor,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 演职员：人名 + 角色竖排，先列前几位，其余展开看。
class _PeopleList extends StatefulWidget {
  const _PeopleList({required this.people, required this.first});

  final List<VideoDiscoveryPerson> people;
  final bool first;

  @override
  State<_PeopleList> createState() => _PeopleListState();
}

class _PeopleListState extends State<_PeopleList> {
  static const int _collapsed = 6;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final List<VideoDiscoveryPerson> people = widget.people;
    final bool folds = people.length > _collapsed;
    return Column(
      key: const ValueKey<String>('video-discovery-people'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _DetailHeading(t.video_work_cast_crew, first: widget.first),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: AlignmentDirectional.topStart,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              for (final VideoDiscoveryPerson person
                  in folds && !_expanded ? people.take(_collapsed) : people)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(person.name, style: context.fushiType.bodyLarge),
                      if (person.role?.trim().isNotEmpty == true)
                        Text(
                          person.role!,
                          style: context.fushiType.bodySmall.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (folds)
          FushiTextButton(
            key: const ValueKey<String>('video-discovery-people-toggle'),
            onPressed: () => setState(() => _expanded = !_expanded),
            child: Text(
              _expanded ? t.collection_collapse : t.collection_expand,
            ),
          ),
      ],
    );
  }
}

/// 相关作品：一排平海报。
///
/// flutter#119355（BUG-694 / BUG-1582）：懒加载列表不得进入页级选区，否则「选中文字
/// → 滚走 → 再长按」在 release 下崩溃；卡片本身是点击目标，也不该变成拖选区。
class _RelatedWorks extends StatelessWidget {
  const _RelatedWorks({required this.related, required this.onOpen});

  final List<VideoDiscoveryItem> related;
  final ValueChanged<VideoDiscoveryItem> onOpen;

  @override
  Widget build(BuildContext context) => SelectionContainer.disabled(
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => Padding(
        // 海报排自带页边距，这里只补到与上面三栏对齐。
        padding: EdgeInsets.symmetric(
          horizontal: math.max(
            0,
            _DetailBody.sideInsetFor(context, constraints.maxWidth) -
                discoveryPageInset(context),
          ),
        ),
        child: _buildRow(context),
      ),
    ),
  );

  Widget _buildRow(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      DiscoverySectionHeader(title: t.collection_related_title),
      DiscoveryPosterRow(
        storageKey: 'video-discovery-related',
        itemCount: related.length,
        itemBuilder: (BuildContext context, int index) {
          final VideoDiscoveryItem item = related[index];
          final String id =
              'video-discovery-related-'
              '${item.reference.canonicalIdentityKey}';
          final double? score = item.score;
          return DiscoveryPosterCard(
            key: ValueKey<String>(id),
            focusId: FushiFocusId(id),
            title: item.reference.title,
            subtitle: <String>[
              if (score != null) score.toStringAsFixed(1),
              if (item.reference.year != null) '${item.reference.year}',
              videoDiscoveryCategoryLabel(item.reference.discoveryCategory),
            ].join(' · '),
            onTap: () => onOpen(item),
            cover: DiscoveryImageCover(
              image: _networkImage(item.posterUrl),
              placeholderIcon: FushiIcons.video,
            ),
          );
        },
      ),
    ],
  );
}
