import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/media/torrent/torrent_network_diagnosis.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/torrent/torrent_task_display.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';
import 'package:fushi/src/media/download_tasks/download_task_detail_view.dart';
import 'package:fushi/src/media/torrent/torrent_network_issue_banner.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiRoleColors;
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';

/// 取一条任务的详情：实时数据优先，后端不可达时是持久化数据（不抛）。
typedef VideoDownloadJobDetailLoader =
    Future<VideoDownloadJobDetails> Function();

/// 详情的四段。
enum TorrentDetailTab { overview, files, peers, trackers }

/// BT 任务详情的正文：分片条 + 总览 / 文件 / 节点 / Tracker。外框（封面、标题、
/// 百分比、动作按钮、滚动）由 [frame] 画（[DownloadTaskDetailView]），面板与整页共用。
///
/// 数据面看 [TorrentBackend.capabilities] 的 [TorrentEngineFeature.detail]
/// （内置引擎随包 DLL 过旧时缺席）；缺能力的段显示「当前后端不支持」而不是空白。
/// 文件列表是 [TorrentBackend] 基础能力，不受降级影响；文件优先级下拉只在详情能力
/// 可用时出现。
///
/// 能力位与会话读数（详情能力、DHT / 会话统计、本机会话诊断横幅）问的是**这颗
/// 种子所在的那台**后端（[loader] 按任务行持久化的后端身份解析），不是新任务落点
/// 那一台。
///
/// 轮询：每 2s 刷当前段需要的数据，切段立即补一轮，不给看不见的段白拉。**只在本
/// 组件真的可见时轮询**：切到别的页签 / 页面被盖住（TickerMode 关）就停表，回来补
/// 一轮；换任务由宿主换 key（整份状态重来），面板关掉 / 任务被删即随之卸载。
/// 后端由管线拥有，这里从不 close。
class TorrentTaskDetail extends StatefulWidget {
  const TorrentTaskDetail({
    required this.torrentId,
    required this.loader,
    required this.frame,
    this.identity,
    this.overviewRows = const <Widget>[],
    this.networkIssue,
    super.key,
  });

  /// 任务在后端里的 id（info hash）；还没交给下载器时为空。
  final String torrentId;
  final VideoDownloadJobDetailLoader loader;

  /// 任务行里会让后端归属改变的那些字段（后端 id、阶段、生命周期）。变了就重新
  /// 经 [loader] 解析后端——排队的任务刚交给下载器时正是这样从「没有实时数据」
  /// 变成有的。
  final Object? identity;
  final DownloadTaskDetailFrame frame;

  /// 总览里属于任务本身（不属于种子）的行：优先级等。
  final List<Widget> overviewRows;

  /// BUG-2950：内置引擎会话级网络诊断（通常是 `DownloadCenterHost.torrentNetworkIssue`）。
  /// 只在本任务走内置引擎时展示在「网络」区顶部；null = 不展示。
  final ValueListenable<TorrentNetworkIssue>? networkIssue;

  @override
  State<TorrentTaskDetail> createState() => _TorrentTaskDetailState();
}

class _TorrentTaskDetailState extends State<TorrentTaskDetail>
    with StateResourceScope<TorrentTaskDetail> {
  static const Duration _pollInterval = Duration(seconds: 2);

  /// 后端不可达时每这么多拍重新解析一次：下载器回来后详情自己接上。
  static const int _offlineReloadTicks = 5;

  TorrentDetailTab _tab = TorrentDetailTab.overview;

  /// 这颗种子所在那台后端的连接（由管线拥有）；数据、能力位、会话读数都问它。
  TorrentBackend? _backend;
  VideoDownloadLiveDataAbsence _absence = VideoDownloadLiveDataAbsence.none;

  /// [widget.loader] 已经给过结果：在那之前没有数据就是「还在读」。
  bool _loaded = false;
  int _loadEpoch = 0;
  int _ticks = 0;

  /// 详情能力：任务所在那台后端的运行时能力位（见类 doc）。
  bool _detailCapable = false;
  bool _visible = false;
  bool _snapshotRefreshing = false;
  bool _snapshotRefreshPending = false;
  final Set<TorrentDetailTab> _refreshingTabs = <TorrentDetailTab>{};
  final Set<TorrentDetailTab> _pendingTabRefreshes = <TorrentDetailTab>{};

  /// 四路会「转圈等结果」的数据统一走 [_LoadState]（BUG-1532 / BUG-1535）：
  /// 加载中 / 失败 / 后端答「没有」三态由同一个状态模型和同一条渲染路径
  /// （[_buildMissingData]）决定，不再是「只有 Trackers 记得写失败态，其余
  /// 三段在后端持续报错时永久转圈」。
  _LoadState<TorrentSnapshot> _snapshot =
      const _LoadState<TorrentSnapshot>.initial();
  _LoadState<List<TorrentPeerDetail>> _peers =
      const _LoadState<List<TorrentPeerDetail>>.initial();
  _LoadState<List<TorrentTrackerDetail>> _trackers =
      const _LoadState<List<TorrentTrackerDetail>>.initial();
  _LoadState<List<TorrentFileEntry>> _files =
      const _LoadState<List<TorrentFileEntry>>.initial();

  /// 总览的装饰行（会话状态 / piece 图）：没有也只是少几行，不参与
  /// loading 判定，故不进 [_LoadState]。
  TorrentSessionStatusInfo? _sessionStatus;
  TorrentPieceStates? _pieces;
  List<TorrentFilePriority>? _filePriorities;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool visible = TickerMode.valuesOf(context).enabled;
    if (visible == _visible) return;
    _visible = visible;
    if (visible) {
      ownTimer(Timer.periodic(_pollInterval, (_) => _onTick()), slot: #poll);
      if (_loaded) unawaited(_refresh());
    } else {
      releaseSlot(#poll);
    }
  }

  @override
  void didUpdateWidget(TorrentTaskDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.torrentId != widget.torrentId ||
        oldWidget.identity != widget.identity) {
      unawaited(_load());
    }
  }

  void _onTick() {
    _ticks++;
    if (_backend == null) {
      if (_absence == VideoDownloadLiveDataAbsence.backendOffline &&
          _ticks % _offlineReloadTicks == 0) {
        unawaited(_load());
      }
      return;
    }
    unawaited(_refresh());
  }

  /// 解析这条任务的后端与初始数据。任务身份一路在变时只认最后一次的结果。
  Future<void> _load() async {
    final int epoch = ++_loadEpoch;
    try {
      final VideoDownloadJobDetails details = await widget.loader();
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _loaded = true;
        _backend = details.backend;
        _absence = details.liveDataAbsence;
        _detailCapable =
            details.backend?.capabilities.has(TorrentEngineFeature.detail) ??
            false;
        _snapshot = _snapshot.withData(details.snapshot);
        // 后端在线却没给文件时不当成「没有文件」：等「文件」段自己问出结果。
        if (details.files.isNotEmpty || details.backend == null) {
          _files = _files.withData(details.files);
        }
      });
    } on Object catch (error, stack) {
      ErrorLogService.instance.log('TorrentTaskDetail.load', error, stack);
      if (!mounted || epoch != _loadEpoch) return;
      setState(() {
        _loaded = true;
        _snapshot = _snapshot.withFailure();
        _files = _files.withFailure();
      });
      return;
    }
    await _refresh();
  }

  void _selectTab(TorrentDetailTab tab) {
    if (tab == _tab) return;
    setState(() => _tab = tab);
    // 切段立即补一轮该段的数据（等下一个 2s tick 会显得迟钝）。
    unawaited(_refresh());
  }

  /// 刷一轮：任务快照与当前 tab 各走自己的请求通道。
  ///
  /// qBittorrent WebUI 的 Tracker 面板直接按 hash 请求
  /// `/api/v2/torrents/trackers`；它不会等待 peers 或 torrent 列表请求完成。
  /// 这里保持相同的独立性，避免任一慢请求把另一个 tab 永久挡在 loading。
  Future<void> _refresh() async {
    final TorrentBackend? backend = _backend;
    if (backend == null || !mounted || !_visible) return;
    final TorrentDetailTab tab = _tab;
    await Future.wait<void>(<Future<void>>[
      _refreshSnapshot(backend),
      _refreshTab(backend, tab),
    ]);
  }

  Future<void> _refreshSnapshot(TorrentBackend backend) async {
    if (!mounted) return;
    if (_snapshotRefreshing) {
      _snapshotRefreshPending = true;
      return;
    }
    _snapshotRefreshing = true;
    try {
      final TorrentSnapshot? snapshot = await findTorrentByHash(
        backend,
        widget.torrentId,
      );
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot == null
            ? _snapshot.withAbsent()
            : _snapshot.withData(snapshot);
      });
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'TorrentTaskDetail.refreshSnapshot',
        error,
        stack,
      );
      // 后端持续报错时总览必须给出失败态：只记日志会让「已尝试」永远为
      // false，总览退化成永久转圈（BUG-1532）。
      if (mounted) setState(() => _snapshot = _snapshot.withFailure());
    } finally {
      _snapshotRefreshing = false;
      final bool rerun = _snapshotRefreshPending;
      _snapshotRefreshPending = false;
      if (mounted && rerun) {
        unawaited(_refreshSnapshot(backend));
      }
    }
  }

  Future<void> _refreshTab(TorrentBackend backend, TorrentDetailTab tab) async {
    if (!mounted) return;
    if (_refreshingTabs.contains(tab)) {
      _pendingTabRefreshes.add(tab);
      return;
    }
    _refreshingTabs.add(tab);
    final TorrentBackend? detail = _detailCapable ? backend : null;
    try {
      switch (tab) {
        case TorrentDetailTab.overview:
          // 详情能力缺失时这两项本就没有来源，UI 走「当前后端不支持」，
          // 不能记成失败态。
          if (detail == null) return;
          final TorrentSessionStatusInfo? sessionStatus = await detail
              .sessionStatus();
          final TorrentPieceStates? pieces = await detail.pieceStates(
            widget.torrentId,
          );
          if (!mounted) return;
          setState(() {
            if (sessionStatus != null) _sessionStatus = sessionStatus;
            if (pieces != null) _pieces = pieces;
          });
        case TorrentDetailTab.files:
          final List<TorrentFileEntry> files = await backend.listFiles(
            widget.torrentId,
          );
          final List<TorrentFilePriority>? priorities = await detail
              ?.filePriorities(widget.torrentId);
          if (!mounted) return;
          setState(() {
            _files = _files.withData(files);
            if (priorities != null) _filePriorities = priorities;
          });
        case TorrentDetailTab.peers:
          if (detail == null) return;
          final List<TorrentPeerDetail>? peers = await detail.listPeers(
            widget.torrentId,
          );
          if (!mounted) return;
          // null = 后端明确答不上来（同 Trackers），是失败而不是「还在加载」。
          setState(() {
            _peers = peers == null
                ? _peers.withFailure()
                : _peers.withData(peers);
          });
        case TorrentDetailTab.trackers:
          if (detail == null) return;
          final List<TorrentTrackerDetail>? trackers = await detail
              .listTrackers(widget.torrentId);
          if (!mounted) return;
          setState(() {
            _trackers = trackers == null
                ? _trackers.withFailure()
                : _trackers.withData(trackers);
          });
      }
    } on Object catch (error, stack) {
      ErrorLogService.instance.log(
        'TorrentTaskDetail.refreshTab.${tab.name}',
        error,
        stack,
      );
      if (!mounted) return;
      setState(() => _markTabFailed(tab));
    } finally {
      _refreshingTabs.remove(tab);
      final bool rerun = _pendingTabRefreshes.remove(tab);
      // 用户可能在等待期间切走了：只给仍然可见的 tab 补跑，遵守类头
      // 「不给不可见的 tab 白拉数据」。切回来时 [_selectTab]和 2s
      // 轮询都会重新拉。
      if (mounted && rerun && _tab == tab) {
        unawaited(_refreshTab(backend, tab));
      }
    }
  }

  /// 请求抛异常时把该 tab 的数据标成失败：四个 tab 共用一条写入路径，
  /// 避免再出现「某个 tab 忘了写失败态 → 永久转圈」（BUG-1535）。
  /// 已有的旧数据由 [_LoadState.withFailure] 保留，2s 轮询偶发一次失败
  /// 不会把已渲染的列表闪成失败态再闪回来。
  void _markTabFailed(TorrentDetailTab tab) {
    switch (tab) {
      case TorrentDetailTab.files:
        _files = _files.withFailure();
      case TorrentDetailTab.peers:
        _peers = _peers.withFailure();
      case TorrentDetailTab.trackers:
        _trackers = _trackers.withFailure();
      case TorrentDetailTab.overview:
        // 总览的快照走独立的 [_refreshSnapshot] 通道（自带失败态）；本 tab
        // 这一路只拉会话状态 / piece 图这类装饰行，失败沿用上一次的值。
        break;
    }
  }

  Future<void> _changeFilePriority(
    int fileIndex,
    TorrentFilePriority priority,
  ) async {
    final TorrentBackend? backend = _backend;
    if (backend == null || !_detailCapable) return;
    await backend.setFilePriority(widget.torrentId, fileIndex, priority);
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final TorrentPieceStates? pieces = _pieces;
    return widget.frame(
      progressBar: pieces == null || pieces.numPieces <= 0
          ? null
          : _buildPieces(context, pieces),
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: FushiSegmentedStrip<TorrentDetailTab>(
              key: const ValueKey<String>('torrent-detail-tabs'),
              segments: <ButtonSegment<TorrentDetailTab>>[
                for (final TorrentDetailTab tab in TorrentDetailTab.values)
                  ButtonSegment<TorrentDetailTab>(
                    value: tab,
                    label: Text(_tabLabel(tab)),
                  ),
              ],
              selected: _tab,
              onChanged: _selectTab,
            ),
          ),
        ),
        switch (_tab) {
          TorrentDetailTab.overview => _buildOverview(context),
          TorrentDetailTab.files => _buildFiles(context),
          TorrentDetailTab.peers => _buildPeers(context),
          TorrentDetailTab.trackers => _buildTrackers(context),
        },
      ],
    );
  }

  static String _tabLabel(TorrentDetailTab tab) => switch (tab) {
    TorrentDetailTab.overview => t.download_detail_tab_overview,
    TorrentDetailTab.files => t.download_detail_tab_files,
    TorrentDetailTab.peers => t.download_detail_tab_peers,
    TorrentDetailTab.trackers => t.download_detail_tab_trackers,
  };

  Widget _buildPieces(BuildContext context, TorrentPieceStates pieces) {
    final FushiRoleColors roles = FushiRoleColors.of(context);
    return Semantics(
      label:
          '${t.download_detail_pieces_label}: '
          '${pieces.haveCount}/${pieces.numPieces}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          ClipRRect(
            borderRadius: const BorderRadius.all(Radius.circular(4)),
            child: SizedBox(
              height: 14,
              child: CustomPaint(
                painter: TorrentPieceBarPainter(
                  states: pieces.states,
                  haveColor: roles.accent,
                  downloadingColor: Theme.of(context).colorScheme.tertiary,
                  missingColor: FushiDesignTokens.of(context).surfaces.overlay,
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${t.download_detail_pieces_label}: '
            '${pieces.haveCount}/${pieces.numPieces}',
            style: context.fushiType.bodySmall.tabular.copyWith(
              color: roles.secondaryLabel,
            ),
          ),
        ],
      ),
    );
  }

  /// 没有实时数据时说什么。
  String get _backendUnavailableMessage => switch (_absence) {
    // 排队等槽位是正常状态，不能报成故障（用户报障：「明明只是因为其他
    // 东西在下载」）。
    VideoDownloadLiveDataAbsence.notHandedOff => t.download_detail_task_queued,
    VideoDownloadLiveDataAbsence.missingFromBackend =>
      t.download_detail_task_missing,
    VideoDownloadLiveDataAbsence.backendOffline =>
      t.download_detail_backend_offline,
    VideoDownloadLiveDataAbsence.none =>
      _backend == null
          ? t.download_detail_backend_offline
          : t.download_detail_backend_unsupported,
  };

  /// 四路数据共用的「没有数据时显示什么」——**唯一**会显示转圈的路径：
  /// 后端整体不可用 → 说明后端；还没有过任何结果 → 转圈；最近一次尝试
  /// 失败 → 明确失败态；后端答「没有」→ [absentMessage]（不给就按失败处理，
  /// 因为除快照外的三路成功时必定返回非 null 列表）。
  ///
  /// 只要 [_LoadState.attempted] 为真就不可能再回到转圈，这是「离线/持续
  /// 报错不再永久 loading」在四段上同时成立的结构保证。
  Widget _buildMissingData(_LoadState<Object> state, {String? absentMessage}) {
    if (_loaded && _backend == null && !state.failed) {
      return _buildEmptyNote(_backendUnavailableMessage);
    }
    if (!state.attempted) {
      return const SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Center(child: FushiCircularProgressIndicator()),
        ),
      );
    }
    if (state.failed || absentMessage == null) {
      return _buildEmptyNote(t.error_load_failed);
    }
    return _buildEmptyNote(absentMessage);
  }

  Widget _buildEmptyNote(String text) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Text(
        text,
        key: const Key('torrent-detail-empty-note'),
        textAlign: TextAlign.center,
        style: context.fushiType.bodyMedium.copyWith(
          color: FushiRoleColors.of(context).secondaryLabel,
        ),
      ),
    ),
  );

  Widget _statRow(String label, String value) =>
      DownloadTaskDetailRow(label: label, child: Text(value, softWrap: true));

  /// 「已连接 (swarm 总量)」合成：`5 (32)`；无数据的段各自省略。
  static String _peerCountText(int connected, int swarm) {
    if (connected < 0 && swarm < 0) return '—';
    final String head = connected >= 0 ? '$connected' : '—';
    return swarm >= 0 ? '$head ($swarm)' : head;
  }

  Widget _buildOverview(BuildContext context) {
    final TorrentSnapshot? snapshot = _snapshot.value;
    if (snapshot == null) {
      return _buildMissingData(
        _snapshot,
        absentMessage: t.download_detail_task_gone,
      );
    }
    final String? ratio = formatShareRatio(
      uploadedBytes: snapshot.uploadedBytes,
      downloadedBytes: snapshot.downloadedBytes,
    );
    final String savePath = snapshot.savePath.trim();
    final String contentPath = snapshot.contentPath.trim();
    final String raw = snapshot.rawState.trim();
    return SliverList.list(
      children: <Widget>[
        if (snapshot.totalSizeBytes >= 0)
          _statRow(
            t.download_detail_total_size_label,
            FushiByteFormat.bytes(snapshot.totalSizeBytes),
          ),
        if (snapshot.amountLeft > 0)
          _statRow(
            t.download_detail_remaining_label,
            FushiByteFormat.bytes(snapshot.amountLeft),
          ),
        _statRow(
          t.download_detail_section_transfer,
          '↓ ${FushiByteFormat.bytes(snapshot.downloadedBytes)}'
          ' · ↑ ${FushiByteFormat.bytes(snapshot.uploadedBytes)}',
        ),
        _statRow(
          t.download_detail_seeds_label,
          _peerCountText(snapshot.numSeeds, snapshot.swarmSeeds),
        ),
        _statRow(
          t.download_detail_leechers_label,
          _peerCountText(snapshot.numLeechs, snapshot.swarmLeechs),
        ),
        _statRow(
          t.download_detail_connections_label,
          snapshot.numConnections >= 0
              ? '${snapshot.numConnections}'
              : '${snapshot.numPeers}',
        ),
        if (ratio != null) _statRow(t.download_task_ratio, ratio),
        if (snapshot.activeDurationSeconds >= 0)
          _statRow(
            t.download_detail_time_active,
            formatCompactDuration(
              Duration(seconds: snapshot.activeDurationSeconds),
            ),
          ),
        if (snapshot.seedingDurationSeconds > 0)
          _statRow(
            t.download_detail_time_seeding,
            formatCompactDuration(
              Duration(seconds: snapshot.seedingDurationSeconds),
            ),
          ),
        ...widget.overviewRows,
        if (savePath.isNotEmpty)
          _statRow(t.download_detail_save_path_label, savePath),
        if (contentPath.isNotEmpty && contentPath != savePath)
          _statRow(t.download_detail_content_path_label, contentPath),
        if (raw.isNotEmpty) _statRow(t.download_detail_raw_state_label, raw),
        _statRow(
          t.download_detail_hash_label,
          snapshot.hash.trim().isEmpty ? '—' : snapshot.hash,
        ),
        const SizedBox(height: 16),
        Text(
          t.download_detail_section_network,
          style: context.fushiType.titleSmallEmphasized,
        ),
        const SizedBox(height: 4),
        ..._buildNetworkRows(context, _sessionStatus),
      ],
    );
  }

  /// 总览的「网络」区行集（协议状态；缺能力时单行提示）。
  List<Widget> _buildNetworkRows(
    BuildContext context,
    TorrentSessionStatusInfo? session,
  ) {
    if (!_detailCapable) {
      return <Widget>[
        if (_loaded)
          Text(
            _backendUnavailableMessage,
            style: context.fushiType.bodySmall.copyWith(
              color: FushiRoleColors.of(context).secondaryLabel,
            ),
          ),
      ];
    }
    if (session == null) {
      return <Widget>[Text('…', style: context.fushiType.bodySmall)];
    }
    final ValueListenable<TorrentNetworkIssue>? networkIssue =
        widget.networkIssue;
    return <Widget>[
      // BUG-2950：诊断是本机内置引擎会话级的结论，qBittorrent / 借来的远端引擎
      // 任务不套用。判据是种子所在那台后端宣告的能力（包装层原样转发），不认具体
      // 类型，也不认新任务落点那一台。
      if (networkIssue != null &&
          (_backend?.capabilities.has(
                TorrentEngineFeature.localSessionDiagnostics,
              ) ??
              false))
        ValueListenableBuilder<TorrentNetworkIssue>(
          valueListenable: networkIssue,
          builder: (BuildContext context, TorrentNetworkIssue issue, _) =>
              TorrentNetworkIssueBanner(
                issue: issue,
                margin: const EdgeInsets.only(bottom: 8),
              ),
        ),
      if (session.dhtEnabled != null)
        _statRow(
          'DHT',
          session.dhtEnabled!
              ? (session.dhtNodes >= 0
                    ? '${t.download_detail_dht_nodes}: ${session.dhtNodes}'
                    : '✓')
              : '✗',
        ),
      if (session.lsdEnabled != null)
        _statRow('LSD', session.lsdEnabled! ? '✓' : '✗'),
      if (session.pexEnabled != null)
        _statRow('PEX', session.pexEnabled! ? '✓' : '✗'),
      if (session.listenPort > 0)
        _statRow(t.download_detail_listen_port, '${session.listenPort}'),
      if (session.downRateBps >= 0 || session.upRateBps >= 0)
        _statRow(
          t.download_detail_session_rates,
          '↓ ${FushiByteFormat.speed(session.downRateBps.toDouble())} · '
          '↑ ${FushiByteFormat.speed(session.upRateBps.toDouble())}',
        ),
      for (final TorrentPortMappingInfo mapping in session.portMappings)
        _statRow(
          '${t.download_detail_port_mapping} '
          '(${mapping.transport}'
          '${mapping.protocol.isEmpty ? '' : '/${mapping.protocol}'})',
          mapping.ok ? '✓ ${mapping.externalPort}' : '✗ ${mapping.error}',
        ),
    ];
  }

  String _priorityLabel(TorrentFilePriority priority) {
    return switch (priority) {
      TorrentFilePriority.skip => t.download_detail_priority_skip,
      TorrentFilePriority.normal => t.download_detail_priority_normal,
      TorrentFilePriority.high => t.download_detail_priority_high,
    };
  }

  /// 文件 / 节点 / Tracker 共用的一行：标题（可两行）、次行、行尾。
  Widget _listRow(
    BuildContext context, {
    required String title,
    required Widget subtitle,
    Widget? trailing,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.bodyMedium,
              ),
              const SizedBox(height: 4),
              DefaultTextStyle.merge(
                style: context.fushiType.bodySmall.tabular.copyWith(
                  color: FushiRoleColors.of(context).secondaryLabel,
                ),
                child: subtitle,
              ),
            ],
          ),
        ),
        if (trailing != null) ...<Widget>[const SizedBox(width: 12), trailing],
      ],
    ),
  );

  Widget _separated(int count, IndexedWidgetBuilder builder) =>
      SliverList.separated(
        itemCount: count,
        separatorBuilder: (_, _) => const FushiDividerControl(height: 1),
        itemBuilder: builder,
      );

  Widget _buildFiles(BuildContext context) {
    final List<TorrentFileEntry>? files = _files.value;
    if (files == null) return _buildMissingData(_files);
    if (files.isEmpty) {
      return _buildEmptyNote(
        _backend == null
            ? _backendUnavailableMessage
            : t.download_task_status_metadata,
      );
    }
    final List<TorrentFilePriority>? priorities = _filePriorities;
    return _separated(files.length, (BuildContext context, int index) {
      final TorrentFileEntry file = files[index];
      final TorrentFilePriority? priority =
          (priorities != null &&
              file.index >= 0 &&
              file.index < priorities.length)
          ? priorities[file.index]
          : null;
      return _listRow(
        context,
        title: file.name,
        subtitle: Row(
          children: <Widget>[
            Expanded(
              child: FushiLinearProgressIndicator(
                value: file.progress.clamp(0.0, 1.0),
                minHeight: 4,
                wavy: false,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${(file.progress * 100).toStringAsFixed(0)}% · '
              '${FushiByteFormat.bytes(file.size)}',
            ),
          ],
        ),
        trailing: priority == null
            ? null
            : FushiDropdownButton<TorrentFilePriority>(
                key: ValueKey<String>(
                  'torrent-detail-file-priority-${file.index}',
                ),
                value: priority,
                isDense: true,
                underline: const SizedBox.shrink(),
                style: context.fushiType.bodySmall.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                ),
                items: <DropdownMenuItem<TorrentFilePriority>>[
                  for (final TorrentFilePriority p
                      in TorrentFilePriority.values)
                    DropdownMenuItem<TorrentFilePriority>(
                      value: p,
                      child: Text(_priorityLabel(p)),
                    ),
                ],
                onChanged: (TorrentFilePriority? next) {
                  if (next != null && next != priority) {
                    unawaited(_changeFilePriority(file.index, next));
                  }
                },
              ),
      );
    });
  }

  Widget _buildPeers(BuildContext context) {
    if (_loaded && !_detailCapable) {
      return _buildEmptyNote(_backendUnavailableMessage);
    }
    final List<TorrentPeerDetail>? peers = _peers.value;
    if (peers == null) return _buildMissingData(_peers);
    if (peers.isEmpty) return _buildEmptyNote(t.download_detail_no_peers);
    return _separated(peers.length, (BuildContext context, int index) {
      final TorrentPeerDetail peer = peers[index];
      return _listRow(
        context,
        title: '${peer.address}:${peer.port}',
        subtitle: Text(
          <String>[
            if (peer.client.isNotEmpty) peer.client,
            '${(peer.progress * 100).toStringAsFixed(0)}%',
            if (peer.flags.isNotEmpty) peer.flags,
          ].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            Text(
              '↓ ${FushiByteFormat.speed(peer.downSpeedBps.toDouble())} '
              '↑ ${FushiByteFormat.speed(peer.upSpeedBps.toDouble())}',
              style: context.fushiType.bodySmall.tabular,
            ),
            Text(
              '↓ ${FushiByteFormat.bytes(peer.downloadedBytes)} '
              '↑ ${FushiByteFormat.bytes(peer.uploadedBytes)}',
              style: context.fushiType.bodySmall.tabular.copyWith(
                color: FushiRoleColors.of(context).secondaryLabel,
              ),
            ),
          ],
        ),
      );
    });
  }

  String _trackerStatusLabel(TorrentTrackerStatus status) {
    return switch (status) {
      TorrentTrackerStatus.working => t.download_detail_tracker_working,
      TorrentTrackerStatus.updating => t.download_detail_tracker_updating,
      TorrentTrackerStatus.notContacted =>
        t.download_detail_tracker_not_contacted,
      TorrentTrackerStatus.notWorking => t.download_detail_tracker_not_working,
      TorrentTrackerStatus.disabled => t.download_detail_tracker_disabled,
    };
  }

  Widget _buildTrackers(BuildContext context) {
    if (_loaded && !_detailCapable) {
      return _buildEmptyNote(_backendUnavailableMessage);
    }
    final List<TorrentTrackerDetail>? trackers = _trackers.value;
    if (trackers == null) return _buildMissingData(_trackers);
    if (trackers.isEmpty) return _buildEmptyNote(t.download_detail_no_trackers);
    return _separated(trackers.length, (BuildContext context, int index) {
      final TorrentTrackerDetail tracker = trackers[index];
      final bool failing = tracker.status == TorrentTrackerStatus.notWorking;
      return _listRow(
        context,
        title: tracker.url,
        subtitle: Text(
          <String>[
            _trackerStatusLabel(tracker.status),
            if (tracker.message.isNotEmpty) tracker.message,
          ].join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: failing
              ? TextStyle(color: FushiRoleColors.of(context).destructive)
              : null,
        ),
        trailing: Text(
          '${t.download_detail_seeds_label} '
          '${tracker.seeds >= 0 ? tracker.seeds : '—'}\n'
          '${t.download_detail_leechers_label} '
          '${tracker.leeches >= 0 ? tracker.leeches : '—'}',
          textAlign: TextAlign.end,
          style: context.fushiType.bodySmall.tabular.copyWith(
            color: FushiRoleColors.of(context).secondaryLabel,
          ),
        ),
      );
    });
  }
}

/// 一路异步数据的加载状态（BUG-1532 / BUG-1535 的统一状态模型）。
///
/// 三条互斥解读，四段共用：
/// * `!attempted` —— 还没有过任何结果 → 转圈；
/// * `attempted && failed` —— 最近一次尝试抛异常 / 后端明确答不上来 → 失败态；
/// * `attempted && !failed && value == null` —— 后端答「确实没有」→ 空态。
///
/// [withFailure] 刻意**保留**上一次成功的 [value]：2s 轮询里偶发一次失败不该
/// 把已经渲染出来的列表闪成失败态再闪回来。
@immutable
class _LoadState<T extends Object> {
  const _LoadState.initial() : value = null, attempted = false, failed = false;

  const _LoadState._(
    this.value, {
    required this.attempted,
    required this.failed,
  });

  final T? value;
  final bool attempted;
  final bool failed;

  _LoadState<T> withData(T value) =>
      _LoadState<T>._(value, attempted: true, failed: false);

  /// 请求成功但后端里确实没有这项（例如任务已从后端消失）：清空旧值，
  /// 让总览如实说「任务已不在后端」而不是继续展示过期快照。
  _LoadState<T> withAbsent() =>
      _LoadState<T>._(null, attempted: true, failed: false);

  _LoadState<T> withFailure() =>
      _LoadState<T>._(value, attempted: true, failed: true);
}

/// piece 位图条：按可用宽度把 piece 折进桶里，桶色 = 缺→有 的插值
/// （下载中的 piece 记半权重）。公开类以便测试直接构造。
class TorrentPieceBarPainter extends CustomPainter {
  TorrentPieceBarPainter({
    required this.states,
    required this.haveColor,
    required this.downloadingColor,
    required this.missingColor,
  });

  /// 0 = 缺、1 = 下载中、2 = 已持有（[TorrentPieceStates.states] 同值域）。
  final List<int> states;
  final Color haveColor;
  final Color downloadingColor;
  final Color missingColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (states.isEmpty || size.width <= 0) return;
    // 每桶至少 2 逻辑像素，桶数不超过 piece 数。
    final int buckets = (size.width ~/ 2).clamp(1, states.length);
    final double bucketWidth = size.width / buckets;
    final Paint paint = Paint();
    for (int b = 0; b < buckets; b++) {
      final int start = (b * states.length) ~/ buckets;
      int end = ((b + 1) * states.length) ~/ buckets;
      if (end <= start) end = start + 1;
      double weight = 0;
      bool downloading = false;
      for (int i = start; i < end && i < states.length; i++) {
        if (states[i] == 2) {
          weight += 1;
        } else if (states[i] == 1) {
          weight += 0.5;
          downloading = true;
        }
      }
      final double fraction = weight / (end - start);
      final Color base = downloading && fraction < 1
          ? downloadingColor
          : haveColor;
      paint.color = Color.lerp(missingColor, base, fraction) ?? missingColor;
      canvas.drawRect(
        Rect.fromLTWH(b * bucketWidth, 0, bucketWidth + 0.5, size.height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(TorrentPieceBarPainter oldDelegate) =>
      oldDelegate.states != states ||
      oldDelegate.haveColor != haveColor ||
      oldDelegate.downloadingColor != downloadingColor ||
      oldDelegate.missingColor != missingColor;
}
