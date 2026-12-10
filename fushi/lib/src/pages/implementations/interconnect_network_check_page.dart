/// 设置 › 互联 › 网络检测：汇总 + 重测、每台已配对设备哪条地址通 / 不通与延迟、
/// 本机局域网 IPv4 / IPv6 / 公网 IPv4 / P2P 隧道、「在外面能不能连回家」。
///
/// 检测只在打开本页 / 点「重测」时跑（会访问 Fushi 自己的回显服务拿出口 IP，页脚
/// 写明）。手输地址不通、局域网里按设备 ID 找到同一台设备的新地址时给「换成新地址」，
/// 弹确认后才改（[applyInterconnectRelocation]）。数据与判定在
/// `sync/interconnect_network_check.dart`，本文件只管呈现。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/interconnect_network_guide_page.dart';
import 'package:fushi/src/sync/interconnect_network_check.dart';
import 'package:fushi/src/sync/interconnect_network_probe.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show FushiSnackBar;
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:material_ui/material_ui.dart';

/// 落库「换成新地址」：返回是否真的改了。
typedef InterconnectRelocationApplier =
    Future<bool> Function(InterconnectRelocationSuggestion suggestion);

/// 从 app 装配真实依赖并打开检测页；[focusUrl] 是出错那台设备的任一地址（检测完
/// 滚到它）。
Future<void> openInterconnectNetworkCheckPage(
  BuildContext context, {
  String? focusUrl,
}) => _pushCheckPage(
  Navigator.of(context),
  _appModelOf(context),
  focusUrl: focusUrl,
);

AppModel _appModelOf(BuildContext context) =>
    ProviderScope.containerOf(context, listen: false).read(appProvider);

/// 真实的「换成新地址」落库口（改配对列表 + 跟着改按 URL 存的下载执行设备偏好）。
InterconnectRelocationApplier _appApplier(AppModel appModel) =>
    (InterconnectRelocationSuggestion s) => applyInterconnectRelocation(
      SyncRepository(appModel.database),
      s,
      readExecutionHostUrl: () => appModel.prefsRepo.downloadExecutionHostUrl,
      writeExecutionHostUrl: appModel.prefsRepo.setDownloadExecutionHostUrl,
    );

Future<void> _pushCheckPage(
  NavigatorState navigator,
  AppModel appModel, {
  String? focusUrl,
}) => navigator.push<void>(
  adaptivePageRoute<void>(
    context: navigator.context,
    builder: (BuildContext context) => InterconnectNetworkCheckPage(
      deps: InterconnectNetworkCheckDeps.of(SyncRepository(appModel.database)),
      focusUrl: focusUrl,
      applyRelocation: _appApplier(appModel),
    ),
  ),
);

/// 「连不上主机」的报错：原文后面带「检测网络」（打开检测页并定位到 [hostUrl] 那台
/// 设备）。[hostUrl] 非空时同时在后台核一次这台设备：手输地址不通、局域网里按设备
/// ID 找到了它的新地址，就再弹一条带「换成新地址」的提示（确认后才改），用户不必
/// 先进检测页。
void showInterconnectUnreachableNotice(
  BuildContext context,
  String message, {
  required String? hostUrl,
  Duration duration = const Duration(seconds: 6),
}) {
  final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(context);
  final NavigatorState? navigator = Navigator.maybeOf(context);
  if (messenger == null || navigator == null) {
    FushiToast.show(msg: message);
    return;
  }
  final AppModel appModel = _appModelOf(context);
  messenger.showSnackBar(
    FushiSnackBar(
      content: Text(message),
      duration: duration,
      action: SnackBarAction(
        label: t.interconnect_netcheck_open_check,
        onPressed: () =>
            unawaited(_pushCheckPage(navigator, appModel, focusUrl: hostUrl)),
      ),
    ),
  );
  if (hostUrl != null) {
    unawaited(_offerRelocation(messenger, navigator, appModel, hostUrl));
  }
}

Future<void> _offerRelocation(
  ScaffoldMessengerState messenger,
  NavigatorState navigator,
  AppModel appModel,
  String hostUrl,
) async {
  final InterconnectPeerCheck? peer = await checkInterconnectPeerOwning(
    InterconnectNetworkCheckDeps.of(SyncRepository(appModel.database)),
    hostUrl,
  );
  final InterconnectRelocationSuggestion? s = peer?.suggestion;
  if (peer == null || s == null || !messenger.mounted || !navigator.mounted) {
    return;
  }
  messenger.showSnackBar(
    FushiSnackBar(
      content: Text(
        t.interconnect_netcheck_relocate_snackbar(
          device: peer.name,
          address: interconnectAddressDisplay(s.newUrl),
        ),
      ),
      action: SnackBarAction(
        label: t.interconnect_netcheck_relocate_apply,
        onPressed: () => unawaited(
          confirmInterconnectRelocation(
            navigator.context,
            deviceName: peer.name,
            suggestion: s,
            apply: _appApplier(appModel),
          ),
        ),
      ),
    ),
  );
}

/// 弹确认后落库一条「换成新地址」建议；返回是否改了。检测页与连不上的报错处共用。
Future<bool> confirmInterconnectRelocation(
  BuildContext context, {
  required String deviceName,
  required InterconnectRelocationSuggestion suggestion,
  required InterconnectRelocationApplier apply,
}) async {
  final bool ok = await showFushiConfirmDialog(
    context: context,
    icon: FushiIcons.swap,
    title: t.interconnect_netcheck_relocate_confirm_title,
    message: t.interconnect_netcheck_relocate_confirm_body(
      device: deviceName,
      from: interconnectAddressDisplay(suggestion.deadRow.url),
      to: interconnectAddressDisplay(suggestion.newUrl),
    ),
    confirmLabel: t.interconnect_netcheck_relocate_apply,
  );
  if (!ok) return false;
  final bool changed = await apply(suggestion);
  FushiToast.show(
    msg: changed
        ? t.interconnect_netcheck_relocate_done
        : t.interconnect_netcheck_relocate_stale,
  );
  return changed;
}

/// 地址的人读形式：IP / 主机名（带非默认端口时不显示端口——同一台设备的地址端口
/// 都一样，界面只关心「哪个 IP」）。
String interconnectAddressDisplay(String url) {
  if (url.startsWith('p2p://')) return t.interconnect_netcheck_kind_p2p;
  final Uri? uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty) return url;
  return uri.host;
}

class InterconnectNetworkCheckPage extends StatefulWidget {
  const InterconnectNetworkCheckPage({
    super.key,
    required this.deps,
    required this.applyRelocation,
    this.focusUrl,
  });

  final InterconnectNetworkCheckDeps deps;
  final InterconnectRelocationApplier applyRelocation;
  final String? focusUrl;

  @override
  State<InterconnectNetworkCheckPage> createState() =>
      _InterconnectNetworkCheckPageState();
}

class _InterconnectNetworkCheckPageState
    extends State<InterconnectNetworkCheckPage> {
  late final InterconnectNetworkCheckController _controller =
      InterconnectNetworkCheckController(widget.deps);
  final GlobalKey _focusKey = GlobalKey(debugLabel: 'netcheck-focus');
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    unawaited(_controller.run());
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onChanged)
      ..dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    if (!_focused && _controller.report != null && widget.focusUrl != null) {
      _focused = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final BuildContext? target = _focusKey.currentContext;
        if (target == null || !target.mounted) return;
        unawaited(
          Scrollable.ensureVisible(
            target,
            alignment: 0.2,
            duration: fushiMotionDuration(context, FushiMotion.medium),
          ),
        );
      });
    }
  }

  void _openGuide(InterconnectNetworkGuideTab tab) {
    unawaited(
      Navigator.of(context).push<void>(
        adaptivePageRoute<void>(
          context: context,
          builder: (BuildContext context) => InterconnectNetworkGuidePage(
            initialTab: tab,
            report: _controller.report,
          ),
        ),
      ),
    );
  }

  Future<void> _applySuggestion(InterconnectPeerCheck peer) async {
    final InterconnectRelocationSuggestion? s = peer.suggestion;
    if (s == null) return;
    final bool changed = await confirmInterconnectRelocation(
      context,
      deviceName: peer.name,
      suggestion: s,
      apply: widget.applyRelocation,
    );
    // 换了（或没换成：列表已变）都重测一轮，让页面反映落库后的真实状态。
    if (mounted && changed) unawaited(_controller.run());
  }

  @override
  Widget build(BuildContext context) {
    return FushiPageScaffold(
      title: t.interconnect_netcheck_title,
      masthead: true,
      header: _buildTopBar(context),
      body: Builder(builder: _buildBody),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final NavigatorState? navigator = Navigator.maybeOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: FushiFloatingTopBar(
        title: t.interconnect_netcheck_title,
        leading: <FushiToolbarItem>[
          if (navigator != null && navigator.canPop())
            FushiToolbarItem(
              icon: FushiIcons.back,
              label: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: () => unawaited(navigator.maybePop()),
            ),
        ],
      ),
    );
  }

  Widget _section(FushiDesignTokens tokens, Widget child) => Padding(
    padding: EdgeInsets.only(top: tokens.spacing.section),
    child: child,
  );

  Widget _buildBody(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final InterconnectNetworkReport? report = _controller.report;
    final List<Widget> items = <Widget>[
      _buildSummary(context, report),
      if (report != null) ...<Widget>[
        _section(tokens, _buildPeers(context, report)),
        _section(tokens, _buildDevice(context, report)),
        _section(tokens, _buildRemote(context, report)),
      ],
      Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.gap,
          tokens.spacing.section,
          tokens.spacing.gap,
          0,
        ),
        child: Text(
          t.interconnect_netcheck_privacy_note,
          key: const ValueKey<String>('netcheck-privacy-note'),
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    ];
    return FushiEntranceScope(
      child: ListView.builder(
        padding: withBottomSafeInset(
          context,
          EdgeInsets.fromLTRB(
            tokens.spacing.page,
            tokens.spacing.gap + MediaQuery.paddingOf(context).top,
            tokens.spacing.page,
            tokens.spacing.section,
          ),
        ),
        itemCount: items.length,
        itemBuilder: fushiStaggeredItemBuilder(
          (BuildContext context, int index) => items[index],
        ),
      ),
    );
  }

  Widget _buildSummary(
    BuildContext context,
    InterconnectNetworkReport? report,
  ) {
    final bool running = _controller.running || report == null;
    final int issues = report?.issueCount ?? 0;
    final String title = running
        ? t.interconnect_netcheck_summary_running
        : issues == 0
        ? t.interconnect_netcheck_summary_ok
        : t.interconnect_netcheck_summary_issues(n: issues);
    final String? meta = report == null
        ? null
        : t.interconnect_netcheck_summary_meta(
            time: TimeOfDay.fromDateTime(report.checkedAt).format(context),
            seconds: (report.elapsed.inMilliseconds / 1000).toStringAsFixed(1),
          );
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('netcheck-summary'),
      children: <Widget>[
        AdaptiveSettingsRow(
          title: title,
          subtitle: meta,
          animateSubtitle: true,
          leading: SizedBox.square(
            dimension: 48,
            child: AnimatedSwitcher(
              duration: fushiMotionDuration(context, FushiMotion.medium),
              child: running
                  ? Center(
                      key: const ValueKey<String>('running'),
                      child: SizedBox.square(
                        dimension: 32,
                        child: adaptiveIndicator(context: context),
                      ),
                    )
                  : _IssueRing(key: ValueKey<int>(issues), count: issues),
            ),
          ),
          trailing: FushiOutlinedButton(
            key: const ValueKey<String>('netcheck-retest'),
            onPressed: _controller.running
                ? null
                : () => unawaited(_controller.run()),
            child: Text(t.interconnect_netcheck_retest),
          ),
        ),
      ],
    );
  }

  Widget _buildPeers(BuildContext context, InterconnectNetworkReport report) {
    final InterconnectPeerCheck? focus = widget.focusUrl == null
        ? null
        : report.peerOwning(widget.focusUrl!);
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('netcheck-peers'),
      title: t.interconnect_netcheck_section_peers,
      children: <Widget>[
        if (report.peers.isEmpty)
          AdaptiveSettingsRow(
            title: t.interconnect_netcheck_peers_empty,
            leading: const _ToneGlyph(InterconnectCheckTone.neutral),
          ),
        for (final InterconnectPeerCheck peer in report.peers)
          KeyedSubtree(
            key: identical(peer, focus) ? _focusKey : null,
            child: _PeerBlock(
              peer: peer,
              highlighted: identical(peer, focus),
              onApply: () => unawaited(_applySuggestion(peer)),
              onHowToKeep: () => _openGuide(InterconnectNetworkGuideTab.fixed),
            ),
          ),
      ],
    );
  }

  Widget _buildDevice(BuildContext context, InterconnectNetworkReport report) {
    final InterconnectLocalAddress? lan = report.primaryLanV4;
    final String? mac = report.mac?.mac;
    final String v6Address = report.local.globalV6.isEmpty
        ? ''
        : report.local.globalV6.first.ip;
    final String? egress = report.publicV4.ip;
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('netcheck-device'),
      title: t.interconnect_netcheck_section_device,
      children: <Widget>[
        AdaptiveSettingsRow(
          key: const ValueKey<String>('netcheck-lan'),
          leading: _ToneGlyph(report.lanTone),
          title: t.interconnect_netcheck_lan_title,
          subtitle: lan == null
              ? t.interconnect_netcheck_lan_none
              : t.interconnect_netcheck_lan_value(
                  address: lan.ip,
                  iface: lan.interfaceName,
                ),
        ),
        AdaptiveSettingsRow(
          key: const ValueKey<String>('netcheck-mac'),
          leading: _ToneGlyph(report.macTone),
          title: t.interconnect_netcheck_mac_title,
          subtitle: switch (report.macVerdict) {
            InterconnectMacVerdict.randomized =>
              t.interconnect_netcheck_mac_random(mac: mac ?? ''),
            InterconnectMacVerdict.hardware =>
              t.interconnect_netcheck_mac_hardware(mac: mac ?? ''),
            InterconnectMacVerdict.unreadable =>
              t.interconnect_netcheck_mac_unreadable,
          },
          trailing: FushiTextButton(
            onPressed: () => _openGuide(InterconnectNetworkGuideTab.fixed),
            child: Text(t.interconnect_netcheck_teach),
          ),
        ),
        AdaptiveSettingsRow(
          key: const ValueKey<String>('netcheck-v6'),
          leading: _ToneGlyph(report.v6Tone),
          title: t.interconnect_netcheck_v6_title,
          subtitle: switch (report.v6Verdict) {
            InterconnectV6Verdict.global => t.interconnect_netcheck_v6_global(
              address: v6Address,
            ),
            InterconnectV6Verdict.globalNoRoute =>
              t.interconnect_netcheck_v6_global_no_route(address: v6Address),
            InterconnectV6Verdict.localOnly =>
              t.interconnect_netcheck_v6_local_only,
            InterconnectV6Verdict.none => t.interconnect_netcheck_v6_none,
          },
          trailing: report.v6Verdict == InterconnectV6Verdict.global
              ? null
              : FushiTextButton(
                  onPressed: () => _openGuide(InterconnectNetworkGuideTab.ipv6),
                  child: Text(t.interconnect_netcheck_teach),
                ),
        ),
        AdaptiveSettingsRow(
          key: const ValueKey<String>('netcheck-v4'),
          leading: _ToneGlyph(report.v4Tone),
          title: t.interconnect_netcheck_v4_title,
          subtitle: switch (report.v4Verdict) {
            InterconnectPublicV4Verdict.onDevice =>
              t.interconnect_netcheck_v4_on_device(ip: egress ?? ''),
            InterconnectPublicV4Verdict.routerPublic =>
              t.interconnect_netcheck_v4_router_public(ip: egress ?? ''),
            InterconnectPublicV4Verdict.carrierNat =>
              egress == null
                  ? t.interconnect_netcheck_v4_carrier_nat_plain
                  : t.interconnect_netcheck_v4_carrier_nat(ip: egress),
            InterconnectPublicV4Verdict.behindRouter =>
              t.interconnect_netcheck_v4_behind_router(ip: egress ?? ''),
            InterconnectPublicV4Verdict.unknown =>
              t.interconnect_netcheck_v4_unknown,
          },
          trailing: FushiTextButton(
            onPressed: () => _openGuide(InterconnectNetworkGuideTab.publicV4),
            child: Text(t.interconnect_netcheck_explain),
          ),
        ),
        AdaptiveSettingsRow(
          key: const ValueKey<String>('netcheck-p2p'),
          leading: _ToneGlyph(report.p2pTone),
          title: t.interconnect_netcheck_p2p_title,
          subtitle: report.p2p == InterconnectP2pState.available
              ? t.interconnect_netcheck_p2p_ok
              : t.interconnect_netcheck_p2p_unavailable,
        ),
      ],
    );
  }

  Widget _buildRemote(BuildContext context, InterconnectNetworkReport report) {
    final (String title, String hint) = switch (report.remoteVerdict) {
      InterconnectRemoteVerdict.direct => (
        t.interconnect_netcheck_remote_direct,
        t.interconnect_netcheck_remote_direct_hint,
      ),
      InterconnectRemoteVerdict.p2p => (
        t.interconnect_netcheck_remote_p2p,
        t.interconnect_netcheck_remote_p2p_hint,
      ),
      InterconnectRemoteVerdict.no => (
        t.interconnect_netcheck_remote_no,
        t.interconnect_netcheck_remote_no_hint,
      ),
      InterconnectRemoteVerdict.unknown => (
        t.interconnect_netcheck_remote_unknown,
        t.interconnect_netcheck_remote_unknown_hint,
      ),
    };
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('netcheck-remote'),
      title: t.interconnect_netcheck_section_remote,
      children: <Widget>[
        AdaptiveSettingsRow(
          leading: _ToneGlyph(report.remoteTone),
          title: title,
          subtitle: hint,
        ),
      ],
    );
  }
}

/// 一台设备：状态 + 逐地址结果；有「换成新地址」建议时下面挂一条提示。
class _PeerBlock extends StatelessWidget {
  const _PeerBlock({
    required this.peer,
    required this.highlighted,
    required this.onApply,
    required this.onHowToKeep,
  });

  final InterconnectPeerCheck peer;
  final bool highlighted;
  final VoidCallback onApply;
  final VoidCallback onHowToKeep;

  static String _kindLabel(InterconnectAddressLabel l) => switch (l) {
    InterconnectAddressLabel.lan => t.interconnect_netcheck_kind_lan,
    InterconnectAddressLabel.lanV6 => t.interconnect_netcheck_kind_lan_v6,
    InterconnectAddressLabel.ipv6 => t.interconnect_netcheck_kind_ipv6,
    InterconnectAddressLabel.overlay => t.interconnect_netcheck_kind_overlay,
    InterconnectAddressLabel.public => t.interconnect_netcheck_kind_public,
    InterconnectAddressLabel.p2p => t.interconnect_netcheck_kind_p2p,
  };

  static String _failureLabel(InterconnectAddressFailure? f) => switch (f) {
    InterconnectAddressFailure.timeout =>
      t.interconnect_netcheck_failure_timeout,
    InterconnectAddressFailure.tls => t.interconnect_netcheck_failure_tls,
    InterconnectAddressFailure.notFushi =>
      t.interconnect_netcheck_failure_not_fushi,
    InterconnectAddressFailure.otherDevice =>
      t.interconnect_netcheck_failure_other_device,
    InterconnectAddressFailure.tunnelUnavailable =>
      t.interconnect_netcheck_failure_tunnel,
    InterconnectAddressFailure.unreachable ||
    null => t.interconnect_netcheck_failure_unreachable,
  };

  static String addressLine(InterconnectAddressCheck a) {
    if (a.reachable) {
      return t.interconnect_netcheck_addr_ok(
        kind: _kindLabel(a.label),
        ms: (a.latency?.inMilliseconds ?? 0).toString(),
      );
    }
    final String origin = a.row.learned
        ? t.interconnect_netcheck_addr_learned
        : t.interconnect_netcheck_addr_manual;
    return t.interconnect_netcheck_addr_failed(
      address: interconnectAddressDisplay(a.row.url),
      reason: '${_failureLabel(a.failure)} · $origin',
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final InterconnectRelocationSuggestion? s = peer.suggestion;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        AdaptiveSettingsRow(
          key: ValueKey<String>('netcheck-peer-${peer.rows.first.url}'),
          leading: _ToneGlyph(peer.tone, emphasized: highlighted),
          title: peer.name,
          subtitle: peer.addresses.map(addressLine).join('\n'),
        ),
        if (s != null)
          Padding(
            padding: EdgeInsets.fromLTRB(
              tokens.spacing.gap,
              0,
              tokens.spacing.gap,
              tokens.spacing.gap,
            ),
            child: FushiInlineNotice(
              key: ValueKey<String>('netcheck-relocate-${s.deadRow.url}'),
              severity: FushiNoticeSeverity.warning,
              icon: FushiIcons.swap,
              message: t.interconnect_netcheck_relocate_found(
                address: interconnectAddressDisplay(s.newUrl),
              ),
              actions: <Widget>[
                FushiFilledButton(
                  key: const ValueKey<String>('netcheck-relocate-apply'),
                  onPressed: onApply,
                  child: Text(t.interconnect_netcheck_relocate_apply),
                ),
                FushiTextButton(
                  onPressed: onHowToKeep,
                  child: Text(t.interconnect_netcheck_relocate_how),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// 状态图标（内容层：语义图标 + 配色，两套设计系统共用；图标本身由 [FushiIcon]
/// 按设计系统换字形）。
class _ToneGlyph extends StatelessWidget {
  const _ToneGlyph(this.tone, {this.emphasized = false});

  final InterconnectCheckTone tone;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final (IconData icon, Color color) = switch (tone) {
      InterconnectCheckTone.ok => (FushiIcons.check, cs.primary),
      InterconnectCheckTone.warn => (FushiIcons.warning, cs.tertiary),
      InterconnectCheckTone.error => (FushiIcons.error, cs.error),
      InterconnectCheckTone.neutral => (FushiIcons.info, cs.onSurfaceVariant),
    };
    return AnimatedContainer(
      duration: fushiMotionDuration(context, FushiMotion.medium),
      width: 32,
      height: 32,
      decoration: ShapeDecoration(
        color: color.withValues(alpha: emphasized ? 0.24 : 0.12),
        shape: const CircleBorder(),
      ),
      alignment: Alignment.center,
      child: FushiIcon(icon, size: 18, color: color),
    );
  }
}

/// 汇总环：需要处理的项数（0 = 勾）。内容层，与设计系统无关。
class _IssueRing extends StatelessWidget {
  const _IssueRing({super.key, required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color color = count == 0 ? cs.primary : cs.tertiary;
    return Container(
      width: 48,
      height: 48,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        shape: CircleBorder(side: BorderSide(color: color, width: 4)),
      ),
      child: count == 0
          ? FushiIcon(FushiIcons.check, size: 22, color: color)
          : Text(
              '$count',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
            ),
    );
  }
}
