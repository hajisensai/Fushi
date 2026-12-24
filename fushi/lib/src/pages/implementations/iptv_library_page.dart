import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/focus/fushi_focus_controller.dart' show FushiFocusId;
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/iptv_unavailable_channels.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart';
import 'package:fushi/src/utils/components/fushi_header_search.dart';
import 'package:fushi/src/utils/components/fushi_hover_lift.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_chips.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/section_visibility.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/iptv/iptv_channel_lineup.dart';
import 'package:fushi_engine/media/video/library/video_library_projection.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:material_ui/material_ui.dart';

/// 打开一个频道（播放页）；[playlistCollectionId] = 从哪个分组打开，播放中就在那个分组里
/// 换上一台 / 下一台。由视频库壳传 `openLocalVideoBook`（本页不 import 播放页那一簇）。
typedef IptvChannelOpener =
    Future<void> Function({
      required BuildContext context,
      required VideoBookRepository repo,
      required String bookUid,
      int? playlistCollectionId,
    });

/// 视频库「IPTV」分区：已导入频道的入口（最近观看 + 按分组选台）。
///
/// 不建第二份库：频道、分组、台标都是频道列表导入写进视频库的那些行与合集，本页只经
/// [loadIptvChannelLineup] 读。库里变了（导入、删频道、看过一个台）自己重读；藏着或被
/// 播放页盖住时只记一笔，露出来再读。
class IptvLibraryPage extends StatefulWidget {
  const IptvLibraryPage({
    required this.repository,
    required this.prefs,
    required this.openChannel,
    required this.channelLogo,
    required this.onImport,
    required this.navigation,
    super.key,
  });

  final VideoBookRepository repository;

  /// 失效频道的记号存在偏好里（[IptvUnavailableChannels]）；由壳传入。
  final PreferencesRepository prefs;
  final IptvChannelOpener openChannel;

  /// 台标图（库里存的封面路径 → 图；没有为 null）。由壳传入：封面解析器连着整个
  /// AppModel，本页不直接依赖它。
  final ImageProvider? Function(StoredPath? coverPath) channelLogo;

  /// 导入频道列表（对话框与导入后的整库刷新由壳接线）。
  final Future<void> Function() onImport;
  final Widget navigation;

  @override
  State<IptvLibraryPage> createState() => _IptvLibraryPageState();
}

/// 列表里的一格：频道 + 从哪个分组打开。
typedef _ChannelEntry = ({VideoBookRow row, int? collectionId});

/// 分组在本页的身份；没有归组的那组 `collectionId` 为 null。
typedef _GroupKey = ({int? collectionId});

class _IptvLibraryPageState extends State<IptvLibraryPage>
    with StateResourceScope<IptvLibraryPage> {
  /// null = 还没读完第一次。
  IptvChannelLineup? _lineup;

  /// 选中的分组在 [IptvChannelLineup.groups] 里的身份；null = 全部。没有归组的那组
  /// 也是一组，身份里的 `collectionId` 为 null。
  _GroupKey? _group;

  String _query = '';
  bool _importing = false;
  bool _opening = false;

  bool _visible = false;
  bool _stale = true;
  MediaVisibility? _visibility;
  int _loadToken = 0;

  Timer? _reload;

  final TextEditingController _searchText = TextEditingController();
  late final FushiHeaderSearchController _search = FushiHeaderSearchController(
    textController: _searchText,
    buttonFocusId: const FushiFocusId('video-iptv-search'),
    hintText: t.video_iptv_channel_search,
    onQueryChanged: (String value) => setState(() => _query = value.trim()),
  );

  late IptvUnavailableChannels _unavailable;

  @override
  void initState() {
    super.initState();
    _bindPrefs();
    final FushiDatabase db = widget.repository.database;
    // 频道行（书库行读缓存，只认频道自己的行）与归组两路变化。
    ownSubscription(
      VideoLibraryProjection.of(
        db,
      ).changes(differs: iptvChannelRowDiffers).listen((_) => _markStale()),
    );
    ownSubscription(
      db
          .tableUpdates(
            TableUpdateQuery.allOf(<TableUpdateQuery>[
              TableUpdateQuery.onTable(db.mediaCollections),
              TableUpdateQuery.onTable(db.mediaCollectionItems),
            ]),
          )
          .listen((_) => _markStale()),
    );
  }

  void _bindPrefs() {
    _unavailable = IptvUnavailableChannels(widget.prefs);
    listenTo(_unavailable.changes, _onUnavailableChanged, slot: 'unavailable');
  }

  void _onUnavailableChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(IptvLibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.prefs, widget.prefs)) return;
    _bindPrefs();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final MediaVisibility visibility = MediaVisibility.of(context);
    if (!identical(visibility, _visibility)) {
      _visibility = visibility;
      _stale = true;
    }
    _visible =
        SectionVisibility.of(context) &&
        (ModalRoute.isCurrentOf(context) ?? true);
    if (_visible && _stale) unawaited(_load());
  }

  @override
  void dispose() {
    _reload?.cancel();
    _search.dispose();
    _searchText.dispose();
    super.dispose();
  }

  /// 库变了：看得见就合并连发的写入后重读，看不见只记一笔（[didChangeDependencies]
  /// 露出来时读）。
  void _markStale() {
    _stale = true;
    if (!mounted || !_visible) return;
    _reload ??= Timer(const Duration(milliseconds: 300), () {
      _reload = null;
      if (mounted && _visible && _stale) unawaited(_load());
    });
  }

  Future<void> _load() async {
    _stale = false;
    final int token = ++_loadToken;
    final MediaVisibility visibility = _visibility ?? MediaVisibility.pending;
    IptvChannelLineup lineup;
    try {
      lineup = await loadIptvChannelLineup(
        widget.repository.database,
        hidesVideo: visibility.hidesVideo,
        hidesCollection: visibility.hidesCollection,
      );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('IptvLibraryPage.load', error, stack);
      return;
    }
    if (!mounted || token != _loadToken) return;
    setState(() {
      _lineup = lineup;
      if (!lineup.groups.any(
        (IptvChannelLineupGroup g) => _keyOf(g) == _group,
      )) {
        _group = null;
      }
    });
  }

  static _GroupKey _keyOf(IptvChannelLineupGroup group) =>
      (collectionId: group.collectionId);

  static String _nameOf(IptvChannelLineupGroup group) =>
      group.collection?.name ?? t.video_iptv_group_other;

  Future<void> _import() async {
    if (_importing) return;
    setState(() => _importing = true);
    try {
      await widget.onImport();
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _open(_ChannelEntry entry) async {
    if (_opening) return;
    _opening = true;
    try {
      await widget.openChannel(
        context: context,
        repo: widget.repository,
        bookUid: entry.row.bookUid,
        playlistCollectionId: entry.collectionId,
      );
    } finally {
      _opening = false;
    }
  }

  /// 当前分组与搜索词下的频道。「全部」里同一频道只列一次，归它第一个分组。
  List<_ChannelEntry> _entriesOf(IptvChannelLineup lineup) {
    final String needle = _query.toLowerCase();
    final Set<String> seen = <String>{};
    return <_ChannelEntry>[
      for (final IptvChannelLineupGroup group in lineup.groups)
        if (_group == null || _keyOf(group) == _group)
          for (final VideoBookRow row in group.channels)
            if ((needle.isEmpty || row.title.toLowerCase().contains(needle)) &&
                seen.add(row.bookUid))
              (row: row, collectionId: group.collectionId),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final IptvChannelLineup? lineup = _lineup;
    final List<_ChannelEntry> entries = lineup == null
        ? const <_ChannelEntry>[]
        : _entriesOf(lineup);
    final Set<String> unavailable = _unavailable.read();
    final List<VideoBookRow> recent = lineup == null || _query.isNotEmpty
        ? const <VideoBookRow>[]
        : lineup.recent();
    return FushiEntranceScope(
      replayKey: _group,
      child: CustomScrollView(
        key: const PageStorageKey<String>('video-iptv-channels'),
        slivers: <Widget>[
          SliverPadding(
            padding: EdgeInsets.only(top: FushiFloatingChromeInset.of(context)),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  FushiPageHeader.customTitle(
                    title: widget.navigation,
                    search: lineup == null || lineup.isEmpty ? null : _search,
                    actions: <Widget>[
                      FushiIconButton(
                        key: const ValueKey<String>('video-iptv-import'),
                        icon: FushiIcons.libraryAdd,
                        tooltip: t.video_iptv_import_action,
                        busy: _importing,
                        onTap: () => unawaited(_import()),
                      ),
                    ],
                  ),
                  if (lineup != null && recent.isNotEmpty)
                    _buildRecent(lineup, recent, unavailable),
                  if (lineup != null && lineup.groups.length > 1)
                    _buildGroups(lineup),
                ],
              ),
            ),
          ),
          if (lineup == null)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: FushiCircularProgressIndicator()),
            )
          else if (entries.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: lineup.isEmpty
                      ? FushiPlaceholderMessage(
                          icon: FushiIcons.tv,
                          message: t.video_iptv_channel_empty,
                          action: FushiFilledButton(
                            onPressed: _importing
                                ? null
                                : () => unawaited(_import()),
                            child: Text(t.video_iptv_import_action),
                          ),
                        )
                      : FushiPlaceholderMessage(
                          icon: FushiIcons.searchOff,
                          message: t.video_iptv_channel_no_match,
                        ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 72),
              sliver: SliverGrid.builder(
                gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 420,
                  // 两行文字随系统字号长高。
                  mainAxisExtent:
                      32 + MediaQuery.textScalerOf(context).scale(44),
                ),
                itemCount: entries.length,
                itemBuilder: fushiStaggeredItemBuilder(
                  (BuildContext context, int index) => _buildChannel(
                    entries[index],
                    unavailable: unavailable.contains(
                      entries[index].row.bookUid,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildRecent(
    IptvChannelLineup lineup,
    List<VideoBookRow> recent,
    Set<String> unavailable,
  ) => Column(
    key: const ValueKey<String>('video-iptv-recent'),
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Text(
          t.video_iptv_recent_title,
          style: Theme.of(context).textTheme.titleMedium,
        ),
      ),
      HorizontalDragScrollable(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: <Widget>[
              for (int i = 0; i < recent.length; i++)
                FushiStaggeredEntrance(
                  key: ValueKey<String>('recent-${recent[i].bookUid}'),
                  index: i,
                  child: SizedBox(
                    width: 240,
                    child: _buildChannel((
                      row: recent[i],
                      collectionId: switch (lineup.positionOf(
                        recent[i].bookUid,
                      )) {
                        final IptvLineupPosition at =>
                          lineup.groups[at.group].collectionId,
                        null => null,
                      },
                    ), unavailable: unavailable.contains(recent[i].bookUid)),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );

  Widget _buildGroups(IptvChannelLineup lineup) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: HorizontalDragScrollable(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          spacing: 8,
          children: <Widget>[
            FushiChoiceChip(
              label: Text(t.online_sources_filter_all),
              selected: _group == null,
              onSelected: (_) => setState(() => _group = null),
            ),
            for (final IptvChannelLineupGroup group in lineup.groups)
              FushiChoiceChip(
                key: ValueKey<String>(
                  'video-iptv-group-${group.collectionId ?? 'other'}',
                ),
                label: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    _nameOf(group),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                selected: _group == _keyOf(group),
                onSelected: (_) => setState(() => _group = _keyOf(group)),
              ),
          ],
        ),
      ),
    ),
  );

  Widget _buildChannel(_ChannelEntry entry, {required bool unavailable}) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return FushiHoverLift(
      builder: (BuildContext context, bool hovering) => FushiPressScale(
        child: FushiListTileControl(
          onTap: () => unawaited(_open(entry)),
          leading: _ChannelLogo(image: widget.channelLogo(entry.row.coverPath)),
          title: Text(
            entry.row.title,
            maxLines: unavailable ? 1 : 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: unavailable
              ? Text(
                  t.video_iptv_channel_unavailable,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: cs.error),
                )
              : null,
        ),
      ),
    );
  }
}

/// 台标：导入时下载的那张图，整张缩进框里（台标多是带透明边的横图，不裁）；没有 / 坏图
/// 画电视图标。
class _ChannelLogo extends StatelessWidget {
  const _ChannelLogo({required this.image});

  final ImageProvider? image;

  @override
  Widget build(BuildContext context) {
    const Widget placeholder = Center(child: FushiIcon(FushiIcons.tv));
    final ImageProvider? image = this.image;
    return ClipRRect(
      borderRadius: FushiM3eShape.smallRadius,
      child: ColoredBox(
        color: FushiDesignTokens.of(context).surfaces.overlay,
        child: SizedBox(
          width: 64,
          height: 40,
          child: image == null
              ? placeholder
              : Padding(
                  padding: const EdgeInsets.all(4),
                  child: Image(
                    image: image,
                    fit: BoxFit.contain,
                    excludeFromSemantics: true,
                    errorBuilder: (_, __, ___) => placeholder,
                  ),
                ),
        ),
      ),
    );
  }
}
