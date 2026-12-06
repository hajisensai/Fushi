/// 限时远程调试的界面（拍板台 Q-VhIhw-1v）：
///
/// - [RemoteDebugWindowTile]：设置 › 互联里的开关行。打开前选时长（1 / 2 / 4 / 8 小时），
///   开着时副标题报「几点自动关、还剩多久」与推送状态；时长行随开关展开 / 收起（带动效）。
/// - [RemoteDebugViewerPage]：看别的设备的日志——所连主机（它自己开了窗口时）与推到本机
///   的各设备，点进去是 [RemoteDebugLogViewPage]（错峰进场、每 2 秒拉新、可复制）。
///
/// 两套设计系统：行、分组、分段、按钮全走公共组件（`AdaptiveSettings*` / `adaptiveSegmentedButton`
/// / `FushiIconButton` / `FushiPageScaffold`），本文件不直接用裸 Material 控件。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ops/ctl_remote_debug_routes.dart';
import 'package:fushi/src/sync/interconnect_sync_backend.dart'
    show RemoteDebugUnavailable;
import 'package:fushi/src/sync/remote_debug_service.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_details_dialog.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_inbox.dart';
import 'package:fushi_engine/sync/remote_debug/remote_debug_protocol.dart';

/// 「6:42 PM」这类本地时刻。
String _clock(BuildContext context, DateTime at) => MaterialLocalizations.of(
  context,
).formatTimeOfDay(TimeOfDay.fromDateTime(at.toLocal()));

/// 剩余时长：≥1 小时报「N 小时」，不足报「N 分钟」（向上取整，不出现「0 分钟」）。
String remoteDebugRemainingText(Duration remaining) {
  if (remaining.inMinutes >= 60) {
    return t.interconnect_remote_debug_hours(
      n: (remaining.inMinutes / 60).ceil(),
    );
  }
  final int minutes = remaining.inSeconds <= 0
      ? 1
      : (remaining.inSeconds / 60).ceil();
  return t.interconnect_remote_debug_minutes(n: minutes);
}

String _pushStateText(RemoteDebugPushState state) => switch (state) {
  RemoteDebugPushState.pushing => t.interconnect_remote_debug_push_pushing,
  RemoteDebugPushState.noHost => t.interconnect_remote_debug_push_no_host,
  RemoteDebugPushState.hostUnsupported =>
    t.interconnect_remote_debug_push_unsupported,
  RemoteDebugPushState.failing => t.interconnect_remote_debug_push_failing,
  RemoteDebugPushState.idle => '',
};

/// 设置里的开关行（本机窗口）。
class RemoteDebugWindowTile extends StatefulWidget {
  const RemoteDebugWindowTile({
    super.key,
    required this.repository,
    this.service,
  });

  /// 本机当 client 时往哪台 host 推（取配对）。
  final SyncRepository repository;

  /// 缺省 = [AppRemoteDebugService.instance]（测试注入）。
  final AppRemoteDebugService? service;

  @override
  State<RemoteDebugWindowTile> createState() => _RemoteDebugWindowTileState();
}

class _RemoteDebugWindowTileState extends State<RemoteDebugWindowTile>
    with StateResourceScope<RemoteDebugWindowTile> {
  AppRemoteDebugService get _service =>
      widget.service ?? AppRemoteDebugService.instance;

  Duration _choice = kRemoteDebugWindowChoices.first;

  /// 开着时每 30 秒刷一次「还剩多久」。
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    listenTo(_service, _onChanged);
    _syncTicker();
  }

  void _onChanged() {
    if (!mounted) return;
    _syncTicker();
    setState(() {});
  }

  void _syncTicker() {
    if (_service.window.isOpen) {
      _ticker ??= ownTimer(
        Timer.periodic(const Duration(seconds: 30), (_) {
          if (!mounted) return;
          // 到点由窗口自己关（定时器 + 每次读时比时钟），这里只是重画。
          if (!_service.window.isOpen) _stopTicker();
          setState(() {});
        }),
        slot: #ticker,
      );
    } else {
      _stopTicker();
    }
  }

  void _stopTicker() {
    releaseSlot(#ticker);
    _ticker = null;
  }

  void _toggle(bool on) {
    if (on) {
      _service.open(_choice, repo: widget.repository);
    } else {
      _service.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final DateTime? expiresAt = _service.window.expiresAt;
    final Duration? remaining = _service.window.remaining;
    final bool open = expiresAt != null && remaining != null;
    final String subtitle = open
        ? <String>[
            t.interconnect_remote_debug_open_until(
              time: _clock(context, expiresAt),
              remaining: remoteDebugRemainingText(remaining),
            ),
            _pushStateText(_service.pushState),
          ].where((String s) => s.isNotEmpty).join('\n')
        : t.interconnect_remote_debug_desc;
    final Duration motion = fushiMotionDuration(context, FushiMotion.medium);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        AdaptiveSettingsSwitchRow(
          title: t.interconnect_remote_debug_title,
          subtitle: subtitle,
          icon: FushiIcons.timer,
          showIcon: true,
          value: open,
          onChanged: _toggle,
        ),
        // 时长只在关着时可选（开着时改时长 = 关掉重开，避免误触延长暴露时间）。
        AnimatedSize(
          duration: motion,
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: AnimatedSwitcher(
            duration: motion,
            switchInCurve: FushiMotion.enter,
            switchOutCurve: FushiMotion.exit,
            child: open
                ? const SizedBox(width: double.infinity)
                : AdaptiveSettingsSegmentedRow<int>(
                    key: const ValueKey<String>('remote_debug.duration'),
                    title: t.interconnect_remote_debug_duration,
                    segments: <ButtonSegment<int>>[
                      for (final Duration d in kRemoteDebugWindowChoices)
                        ButtonSegment<int>(
                          value: d.inHours,
                          label: Text(
                            t.interconnect_remote_debug_hours(n: d.inHours),
                          ),
                        ),
                    ],
                    selected: _choice.inHours,
                    onChanged: (int hours) =>
                        setState(() => _choice = Duration(hours: hours)),
                  ),
          ),
        ),
      ],
    );
  }
}

/// 一个日志来源（所连主机 / 推到本机的某台设备）。
abstract interface class RemoteDebugViewSource {
  String get title;

  Future<RemoteDebugLogPage> read({required int after, String? epoch});
}

final class _HostSource implements RemoteDebugViewSource {
  _HostSource(this.reader);

  final RemoteDebugHostReader reader;

  @override
  String get title => t.interconnect_remote_debug_source_host;

  @override
  Future<RemoteDebugLogPage> read({required int after, String? epoch}) =>
      reader.logs(after: after, epoch: epoch);
}

final class _PeerSource implements RemoteDebugViewSource {
  _PeerSource(this.service, this.id, this.title);

  final AppRemoteDebugService service;
  final String id;

  @override
  final String title;

  @override
  Future<RemoteDebugLogPage> read({required int after, String? epoch}) async {
    final RemoteDebugPeerFeed? feed = service.inbox.byId(id);
    if (feed == null) throw const RemoteDebugUnavailable();
    return feed.read(after: after, clientEpoch: epoch);
  }
}

/// 来源列表：所连主机一行 + 推到本机的各设备。
class RemoteDebugViewerPage extends StatefulWidget {
  const RemoteDebugViewerPage({
    super.key,
    required this.repository,
    this.service,
  });

  final SyncRepository repository;
  final AppRemoteDebugService? service;

  @override
  State<RemoteDebugViewerPage> createState() => _RemoteDebugViewerPageState();
}

class _RemoteDebugViewerPageState extends State<RemoteDebugViewerPage>
    with StateResourceScope<RemoteDebugViewerPage> {
  AppRemoteDebugService get _service =>
      widget.service ?? AppRemoteDebugService.instance;

  @override
  void initState() {
    super.initState();
    // 收件箱是内存里的，推来新设备时这一页跟着长出来。
    ownTimer(
      Timer.periodic(const Duration(seconds: 3), (_) {
        if (mounted) setState(() {});
      }),
    );
  }

  Future<void> _open(RemoteDebugViewSource source) =>
      Navigator.of(context).push<void>(
        adaptivePageRoute<void>(
          context: context,
          builder: (BuildContext context) =>
              RemoteDebugLogViewPage(source: source),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final List<RemoteDebugPeerFeed> peers = _service.inbox.peers;
    final DateTime now = DateTime.now();
    final List<Widget> peerRows = <Widget>[
      for (final RemoteDebugPeerFeed f in peers)
        AdaptiveSettingsNavigationRow(
          title: f.device,
          subtitle: <String>[
            t.interconnect_remote_debug_source_peer_summary(
              count: f.recordCount,
              time: _clock(context, f.lastPushAt),
            ),
            if (!(f.expiresAt?.isAfter(now) ?? false))
              t.interconnect_remote_debug_peer_closed,
          ].join(' · '),
          icon: FushiIcons.devices,
          showIcon: true,
          onTap: () => _open(_PeerSource(_service, f.id, f.device)),
        ),
    ];
    return FushiPageScaffold(
      title: t.interconnect_remote_debug_viewer,
      body: FushiEntranceScope(
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            settingsDetailHorizontalInset(context),
            MediaQuery.paddingOf(context).top + 16,
            settingsDetailHorizontalInset(context),
            24,
          ),
          children: <Widget>[
            FushiStaggeredEntrance(
              index: 0,
              child: AdaptiveSettingsSection(
                children: <Widget>[
                  AdaptiveSettingsNavigationRow(
                    title: t.interconnect_remote_debug_source_host,
                    icon: FushiIcons.server,
                    showIcon: true,
                    onTap: () => _open(
                      _HostSource(
                        InterconnectRemoteDebugReader(widget.repository),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            FushiStaggeredEntrance(
              index: 1,
              child: peerRows.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        t.interconnect_remote_debug_no_peers,
                        style: settingsHintTextStyle(context),
                      ),
                    )
                  : AdaptiveSettingsSection(children: peerRows),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一个来源的日志：新的在上，每 2 秒拉一次新的（[RemoteDebugLogPage.next] / epoch 游标）。
class RemoteDebugLogViewPage extends StatefulWidget {
  const RemoteDebugLogViewPage({
    super.key,
    required this.source,
    this.pollInterval = const Duration(seconds: 2),
  });

  final RemoteDebugViewSource source;
  final Duration pollInterval;

  @override
  State<RemoteDebugLogViewPage> createState() => _RemoteDebugLogViewPageState();
}

class _RemoteDebugLogViewPageState extends State<RemoteDebugLogViewPage>
    with StateResourceScope<RemoteDebugLogViewPage> {
  /// 页面里最多留几条（老的从尾部丢）。
  static const int _maxKept = 2000;

  final List<RemoteDebugLogRecord> _records = <RemoteDebugLogRecord>[];
  int _after = 0;
  String? _epoch;
  int _dropped = 0;
  bool _unavailable = false;
  bool _polling = false;

  @override
  void initState() {
    super.initState();
    ownTimer(Timer.periodic(widget.pollInterval, (_) => unawaited(_poll())));
    // 首次取数放在最后一步（撤不回来的 Future，BUG-5604）。
    unawaited(_poll());
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    try {
      bool more = true;
      while (more && mounted) {
        final RemoteDebugLogPage page = await widget.source.read(
          after: _after,
          epoch: _epoch,
        );
        if (!mounted) return;
        setState(() {
          if (page.epoch != _epoch) {
            // 对端重启过（或第一页）：游标从头来，已显示的旧记录留着。
            _epoch = page.epoch;
          }
          _unavailable = false;
          _after = page.next;
          _dropped += page.dropped;
          _records.insertAll(0, page.records.reversed);
          if (_records.length > _maxKept) {
            _records.removeRange(_maxKept, _records.length);
          }
        });
        more = page.more;
      }
    } on RemoteDebugUnavailable {
      if (mounted) setState(() => _unavailable = true);
    } on Object {
      // 网络抖动：下一轮再拉，界面保留已有内容。
    } finally {
      _polling = false;
    }
  }

  Future<void> _copyAll() async {
    final String text = _records.reversed
        .map((RemoteDebugLogRecord r) => r.format())
        .join('\n${'─' * 40}\n');
    await Clipboard.setData(ClipboardData(text: text));
    FushiToast.show(msg: t.copied_to_clipboard);
  }

  @override
  Widget build(BuildContext context) {
    final String? notice = _unavailable
        ? t.interconnect_remote_debug_host_unavailable
        : (_dropped > 0
              ? t.interconnect_remote_debug_dropped(n: _dropped)
              : null);
    final double inset = settingsDetailHorizontalInset(context);
    return FushiPageScaffold(
      title: widget.source.title,
      actions: <Widget>[
        FushiIconButton(
          icon: FushiIcons.copyAll,
          tooltip: t.interconnect_remote_debug_copy_all,
          enabled: _records.isNotEmpty,
          onTap: _copyAll,
        ),
      ],
      body: FushiEntranceScope(
        child: ListView.builder(
          padding: EdgeInsets.fromLTRB(
            inset,
            MediaQuery.paddingOf(context).top + 16,
            inset,
            24,
          ),
          itemCount: _records.length + 1,
          itemBuilder: fushiStaggeredItemBuilder((
            BuildContext context,
            int index,
          ) {
            if (index == 0) {
              return AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                child: notice == null && _records.isNotEmpty
                    ? const SizedBox.shrink()
                    : Padding(
                        key: ValueKey<String?>(notice),
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          notice ?? t.interconnect_remote_debug_empty,
                          style: settingsHintTextStyle(context),
                        ),
                      ),
              );
            }
            final RemoteDebugLogRecord r = _records[index - 1];
            return AdaptiveSettingsRow(
              title:
                  '${_clock(context, r.at)} · ${r.kind.name.toUpperCase()} · '
                  '${r.source}',
              subtitle: r.message,
              subtitleMaxLines: 6,
              onTap: () => showErrorDetailsText(context, r),
            );
          }),
        ),
      ),
    );
  }
}

/// 点一条记录看全文（含栈），可复制。
Future<void> showErrorDetailsText(
  BuildContext context,
  RemoteDebugLogRecord record,
) => showErrorDetails(context, title: record.source, error: record.format());
