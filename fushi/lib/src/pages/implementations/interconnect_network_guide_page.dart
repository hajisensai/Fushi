/// 互联网络指南：「固定 IP / 开启 IPv6 / 公网 IPv4」三块。
///
/// - 固定 IP：各平台对家里 Wi-Fi 关掉随机 MAC 的路径 + 路由器 DHCP 按 MAC 保留。
///   桌面读得到本机 MAC 时给「复制本机 MAC 与 IP」，并在检测到本地管理位（随机
///   MAC）时提醒先关随机 MAC；Android 10+ / iOS 读不到真实 MAC，只教用户去路由器的
///   设备列表里看，不假装检测。
/// - 开启 IPv6：光猫双栈、路由器 WAN / LAN、防火墙放行互联端口（本机开着主机服务时
///   显示本机实际端口）。
/// - 公网 IPv4：运营商大内网是什么、怎么看、申请公网 IP + 端口映射、P2P 兜底。
///
/// 数据来自检测页的最近一次报告（可为 null：还没测完时打开，只给通用说明）。
library;

import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/sync/interconnect_network_check.dart';
import 'package:fushi/src/sync/interconnect_network_probe.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 指南的三块。
enum InterconnectNetworkGuideTab { fixed, ipv6, publicV4 }

/// 路由器后台地址的猜测：局域网 IPv4 同网段的 `.1`（家用路由器绝大多数如此）；没有
/// 局域网地址 → 最常见的 192.168.1.1。只用于提示与「打开」按钮，文案写明是猜测。
String guessInterconnectGateway(InterconnectLocalAddress? lan) {
  if (lan == null) return '192.168.1.1';
  final List<int> raw = lan.address.rawAddress;
  return '${raw[0]}.${raw[1]}.${raw[2]}.1';
}

class InterconnectNetworkGuidePage extends StatefulWidget {
  const InterconnectNetworkGuidePage({
    super.key,
    this.initialTab = InterconnectNetworkGuideTab.fixed,
    this.report,
  });

  final InterconnectNetworkGuideTab initialTab;
  final InterconnectNetworkReport? report;

  @override
  State<InterconnectNetworkGuidePage> createState() =>
      _InterconnectNetworkGuidePageState();
}

class _InterconnectNetworkGuidePageState
    extends State<InterconnectNetworkGuidePage> {
  late InterconnectNetworkGuideTab _tab = widget.initialTab;

  InterconnectNetworkReport? get _report => widget.report;

  @override
  Widget build(BuildContext context) {
    return FushiPageScaffold(
      title: t.interconnect_netcheck_guide_title,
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
        title: t.interconnect_netcheck_guide_title,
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

  Widget _buildBody(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<Widget> items = switch (_tab) {
      InterconnectNetworkGuideTab.fixed => _fixedItems(context, tokens),
      InterconnectNetworkGuideTab.ipv6 => _ipv6Items(context, tokens),
      InterconnectNetworkGuideTab.publicV4 => _v4Items(context, tokens),
    };
    final EdgeInsets padding = withBottomSafeInset(
      context,
      EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap + MediaQuery.paddingOf(context).top,
        tokens.spacing.page,
        tokens.spacing.section,
      ),
    );
    return Padding(
      padding: EdgeInsets.only(top: padding.top),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.symmetric(horizontal: tokens.spacing.page),
            child: adaptiveSegmentedButton<InterconnectNetworkGuideTab>(
              context: context,
              segments: <ButtonSegment<InterconnectNetworkGuideTab>>[
                ButtonSegment<InterconnectNetworkGuideTab>(
                  value: InterconnectNetworkGuideTab.fixed,
                  label: Text(t.interconnect_netcheck_guide_tab_fixed),
                ),
                ButtonSegment<InterconnectNetworkGuideTab>(
                  value: InterconnectNetworkGuideTab.ipv6,
                  label: Text(t.interconnect_netcheck_guide_tab_ipv6),
                ),
                ButtonSegment<InterconnectNetworkGuideTab>(
                  value: InterconnectNetworkGuideTab.publicV4,
                  label: Text(t.interconnect_netcheck_guide_tab_v4),
                ),
              ],
              selected: <InterconnectNetworkGuideTab>{_tab},
              onSelectionChanged: (Set<InterconnectNetworkGuideTab> next) =>
                  setState(() => _tab = next.first),
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: fushiMotionDuration(context, FushiMotion.medium),
              child: FushiEntranceScope(
                key: ValueKey<InterconnectNetworkGuideTab>(_tab),
                child: ListView.builder(
                  padding: padding.copyWith(top: tokens.spacing.gap),
                  itemCount: items.length,
                  itemBuilder: fushiStaggeredItemBuilder(
                    (BuildContext context, int index) => items[index],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _gap(FushiDesignTokens tokens) =>
      SizedBox(height: tokens.spacing.section);

  List<Widget> _fixedItems(BuildContext context, FushiDesignTokens tokens) {
    final InterconnectNetworkReport? report = _report;
    final InterconnectLocalAddress? lan = report?.primaryLanV4;
    final InterconnectMacInfo? mac = report?.mac;
    final String gateway = guessInterconnectGateway(lan);
    final String ip = lan?.ip ?? '—';
    return <Widget>[
      if (report?.macVerdict == InterconnectMacVerdict.randomized) ...<Widget>[
        FushiInlineNotice(
          key: const ValueKey<String>('guide-mac-random'),
          severity: FushiNoticeSeverity.warning,
          message: t.interconnect_netcheck_guide_mac_random_detected,
        ),
        SizedBox(height: tokens.spacing.gap),
      ],
      InterconnectReportGroup(
        key: const ValueKey<String>('guide-fixed-step1'),
        title: t.interconnect_netcheck_guide_fixed_step1,
        children: <Widget>[
          for (final (int i, String platform, String path)
              in <(int, String, String)>[
                (1, 'Android', t.interconnect_netcheck_guide_mac_android),
                (2, 'iPhone / iPad', t.interconnect_netcheck_guide_mac_ios),
                (3, 'Windows', t.interconnect_netcheck_guide_mac_windows),
                (4, 'macOS', t.interconnect_netcheck_guide_mac_macos),
              ])
            AdaptiveSettingsRow(
              leading: _StepBadge(i),
              title: platform,
              subtitle: path,
            ),
        ],
      ),
      _gap(tokens),
      InterconnectReportGroup(
        key: const ValueKey<String>('guide-fixed-step2'),
        title: t.interconnect_netcheck_guide_fixed_step2,
        footer: mac == null
            ? Padding(
                padding: EdgeInsets.symmetric(horizontal: tokens.spacing.gap),
                child: Text(
                  t.interconnect_netcheck_guide_mac_unreadable_note,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              )
            : null,
        children: <Widget>[
          AdaptiveSettingsRow(
            leading: const _StepBadge(1),
            title: t.interconnect_netcheck_guide_router_open(gateway: gateway),
          ),
          AdaptiveSettingsRow(
            leading: const _StepBadge(2),
            title: t.interconnect_netcheck_guide_router_find,
          ),
          AdaptiveSettingsRow(
            leading: const _StepBadge(3),
            title: mac == null
                ? t.interconnect_netcheck_guide_router_add_mobile(ip: ip)
                : t.interconnect_netcheck_guide_router_add(
                    mac: mac.mac,
                    ip: ip,
                  ),
          ),
          AdaptiveSettingsRow(
            leading: const _StepBadge(4),
            title: t.interconnect_netcheck_guide_router_save,
          ),
        ],
      ),
      SizedBox(height: tokens.spacing.gap),
      Wrap(
        spacing: tokens.spacing.gap,
        runSpacing: tokens.spacing.gap,
        children: <Widget>[
          if (mac != null && lan != null)
            FushiFilledButton(
              key: const ValueKey<String>('guide-copy-mac'),
              onPressed: () => unawaited(_copy('${mac.mac}  ${lan.ip}')),
              child: Text(t.interconnect_netcheck_guide_copy_mac_ip),
            ),
          FushiOutlinedButton(
            key: const ValueKey<String>('guide-open-router'),
            onPressed: () => unawaited(
              launchUrl(
                Uri.parse('http://$gateway'),
                mode: LaunchMode.externalApplication,
              ),
            ),
            child: Text(t.interconnect_netcheck_guide_open_router),
          ),
        ],
      ),
    ];
  }

  List<Widget> _ipv6Items(BuildContext context, FushiDesignTokens tokens) {
    final InterconnectNetworkReport? report = _report;
    final bool hosting = report?.hosting ?? false;
    return <Widget>[
      InterconnectReportGroup(
        key: const ValueKey<String>('guide-ipv6'),
        title: t.interconnect_netcheck_guide_v6_section,
        children: <Widget>[
          AdaptiveSettingsRow(
            leading: const _StepBadge(1),
            title: t.interconnect_netcheck_guide_v6_modem,
          ),
          AdaptiveSettingsRow(
            leading: const _StepBadge(2),
            title: t.interconnect_netcheck_guide_v6_router,
          ),
          AdaptiveSettingsRow(
            key: const ValueKey<String>('guide-ipv6-firewall'),
            leading: const _StepBadge(3),
            title: hosting && report != null
                ? t.interconnect_netcheck_guide_v6_firewall(
                    port: report.port.toString(),
                  )
                : t.interconnect_netcheck_guide_v6_firewall_client,
          ),
          AdaptiveSettingsRow(
            leading: const _StepBadge(4),
            title: t.interconnect_netcheck_guide_v6_retest,
          ),
        ],
      ),
    ];
  }

  List<Widget> _v4Items(BuildContext context, FushiDesignTokens tokens) {
    final InterconnectNetworkReport? report = _report;
    final bool hosting = report?.hosting ?? false;
    return <Widget>[
      InterconnectReportGroup(
        key: const ValueKey<String>('guide-v4-cgnat'),
        title: t.interconnect_netcheck_guide_v4_cgnat_title,
        children: <Widget>[
          AdaptiveSettingsRow(
            leading: const _StepBadge(null),
            title: t.interconnect_netcheck_guide_v4_cgnat_body,
          ),
        ],
      ),
      _gap(tokens),
      InterconnectReportGroup(
        key: const ValueKey<String>('guide-v4-options'),
        title: t.interconnect_netcheck_guide_v4_options,
        children: <Widget>[
          AdaptiveSettingsRow(
            leading: const _StepBadge(1),
            title: t.interconnect_netcheck_guide_v4_check_wan,
          ),
          AdaptiveSettingsRow(
            leading: const _StepBadge(2),
            title: t.interconnect_netcheck_guide_v4_ask_isp,
          ),
          if (hosting && report != null)
            AdaptiveSettingsRow(
              key: const ValueKey<String>('guide-v4-port-forward'),
              leading: const _StepBadge(3),
              title: t.interconnect_netcheck_guide_v4_port_forward(
                port: report.port.toString(),
              ),
            ),
          AdaptiveSettingsRow(
            leading: _StepBadge(hosting && report != null ? 4 : 3),
            title: t.interconnect_netcheck_guide_v4_p2p,
          ),
        ],
      ),
    ];
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    FushiToast.show(msg: t.interconnect_netcheck_guide_copied);
  }
}

/// 网络检测报告 / 网络指南里的一组行：可选组标题 + 设计系统分组列表
/// （[FushiGroupedList]：MD3 分段卡组 / Apple inset grouped）+ 可选组下说明。
///
/// 这两页是诊断报告与操作指南，不是设置项（没有存着的值，不进设置搜索 / CLI；进入它们
/// 的那一行「网络检测」照常在设置 schema 里声明），所以不借设置分组组件
/// `AdaptiveSettingsSection`。两套设计系统的差异全在 [FushiGroupedList] 与
/// [FushiSectionTitle] 里，本组件只做排列。
class InterconnectReportGroup extends StatelessWidget {
  const InterconnectReportGroup({
    super.key,
    this.title,
    required this.children,
    this.footer,
  });

  final String? title;
  final List<Widget> children;

  /// 贴在分组下方的说明。
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final String? title = this.title;
    final Widget? footer = this.footer;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (title != null) FushiSectionTitle.group(title),
        FushiGroupedList(children: children),
        if (footer != null) ...<Widget>[const SizedBox(height: 6), footer],
      ],
    );
  }
}

/// 步骤序号徽标（[number] 为 null 时画一个说明点）。内容层，与设计系统无关。
class _StepBadge extends StatelessWidget {
  const _StepBadge(this.number);

  final int? number;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Container(
      width: 28,
      height: 28,
      alignment: Alignment.center,
      decoration: ShapeDecoration(
        color: cs.secondaryContainer,
        shape: const CircleBorder(),
      ),
      child: Text(
        number?.toString() ?? 'i',
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
          color: cs.onSecondaryContainer,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
