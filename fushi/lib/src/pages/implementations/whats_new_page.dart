/// 「本版新内容」页：从上次看过的版本到现在这个版本，多了什么。
///
/// 内容不手写，取两处现成数据：
/// - 本机跑的是**调试包**且两端序号都知道：调试版流水线（`debug-pulse-fushi.json`）
///   里落在 `(上次, 现在]` 的各个包的 PR 标题，按 新功能 / 修复 / 优化 / 其他 分组
///   （与更新中心的流水线面板同一个列表组件）。流水线只留最近一批包，区间开头被
///   截掉时页尾提示打开发布页看完整历史。
/// - 否则（正式版 / 预发布）：GitHub release 里版本落在区间内的发布说明
///   （[ChangelogReleaseCard]）。
library;

import 'dart:async' show unawaited;

import 'package:flutter/material.dart' as legacy show Theme;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:fushi_engine/updates/release_model.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/fushi_page_placeholders.dart';
import 'package:fushi/src/pages/implementations/debug_pulse_panel.dart';
import 'package:fushi/src/updates/debug_pulse_service.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/update_checker.dart'
    show fetchAllGitHubReleases, kGitHubRepo;
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/fushi_color_roles.dart' show FushiTone;
import 'package:fushi_engine/updates/debug_pulse.dart';

/// 版本落在 `(fromVersion, toVersion]` 的应用版本 release（保持输入顺序）。
List<Map<String, dynamic>> releasesBetween(
  List<Map<String, dynamic>> releases, {
  required String fromVersion,
  required String toVersion,
}) => <Map<String, dynamic>>[
  for (final Map<String, dynamic> r in releases)
    if (isAppVersionRelease(r))
      if (_releaseVersion(r) case final String v
          when isVersionNewer(v, fromVersion) && !isVersionNewer(v, toVersion))
        r,
];

/// release 的版本串（release 模型的规范化：去前导 v、剪掉 `+build`）。
/// [isAppVersionRelease] 已保证 tag 是版本号。
String? _releaseVersion(Map<String, dynamic> release) {
  final Object? tag = release['tag_name'];
  return tag is String ? normalizeReleaseVersionTag(tag) : null;
}

/// 调试包走流水线的条件：本机是调试包，且上次 / 现在的序号都知道。
bool whatsNewUsesDebugPulse({
  required String toVersion,
  required int fromSeq,
  required int? toSeq,
}) =>
    channelForUpdateVersion(toVersion) == UpdateChannel.debug &&
    fromSeq > 0 &&
    toSeq != null &&
    toSeq > fromSeq;

class WhatsNewPage extends StatefulWidget {
  const WhatsNewPage({
    super.key,
    required this.fromVersion,
    required this.fromSeq,
    required this.toVersion,
    required this.toSeq,
    this.customProxy = '',
    this.pulseService,
    this.fetchReleases,
    this.openExternalUrl,
  });

  final String fromVersion;

  /// 0 = 未知。
  final int fromSeq;
  final String toVersion;
  final int? toSeq;
  final String customProxy;

  /// 测试注入口；生产用 [DebugPulseService.instance]。
  final DebugPulseService? pulseService;

  /// 测试注入口；生产用 [fetchAllGitHubReleases]。
  final Future<List<Map<String, dynamic>>> Function()? fetchReleases;

  /// 测试注入口；生产用 `launchUrl(..., mode: LaunchMode.externalApplication)`。
  final Future<void> Function(Uri url)? openExternalUrl;

  @override
  State<WhatsNewPage> createState() => _WhatsNewPageState();
}

sealed class _Content {
  const _Content();
}

final class _PulseContent extends _Content {
  const _PulseContent(this.report, this.range);
  final DebugPulseReport report;
  final DebugPulseRange range;
}

final class _ReleaseContent extends _Content {
  const _ReleaseContent(this.releases);
  final List<Map<String, dynamic>> releases;
}

final class _EmptyContent extends _Content {
  const _EmptyContent();
}

class _WhatsNewPageState extends State<WhatsNewPage>
    with FushiPagePlaceholders<WhatsNewPage> {
  _Content? _content;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _content = null);
    final _Content content = await _fetch();
    if (!mounted) return;
    setState(() => _content = content);
  }

  Future<_Content> _fetch() async {
    final int? toSeq = widget.toSeq;
    if (toSeq != null &&
        whatsNewUsesDebugPulse(
          toVersion: widget.toVersion,
          fromSeq: widget.fromSeq,
          toSeq: toSeq,
        )) {
      final DebugPulseService service =
          widget.pulseService ?? DebugPulseService.instance;
      final DebugPulseReport? report = await service.refresh(
        customProxy: widget.customProxy,
      );
      if (report != null) {
        final DebugPulseRange range = report.changesBetween(
          afterSeq: widget.fromSeq,
          throughSeq: toSeq,
        );
        if (!range.isEmpty) return _PulseContent(report, range);
      }
    }
    final List<Map<String, dynamic>> all =
        await (widget.fetchReleases?.call() ??
            fetchAllGitHubReleases(customProxy: widget.customProxy));
    final List<Map<String, dynamic>> inRange = releasesBetween(
      all,
      fromVersion: widget.fromVersion,
      toVersion: widget.toVersion,
    );
    return inRange.isEmpty ? const _EmptyContent() : _ReleaseContent(inRange);
  }

  static const String _releasesPageUrl =
      'https://github.com/$kGitHubRepo/releases';

  Future<void> _openReleasesPage() async {
    final Uri uri = Uri.parse(_releasesPageUrl);
    if (widget.openExternalUrl case final Future<void> Function(Uri) open) {
      await open(uri);
      return;
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    return FushiPageScaffold(
      title: t.whats_new_title,
      actions: <Widget>[
        FushiIconButton(
          icon: FushiIcons.openInNew,
          tooltip: t.changelog_open_releases,
          onTap: () => unawaited(_openReleasesPage()),
        ),
        FushiIconButton(
          icon: FushiIcons.refresh,
          tooltip: t.refresh,
          onTap: _content == null ? null : () => unawaited(_load()),
        ),
      ],
      body: Builder(builder: _buildBody),
    );
  }

  Widget _buildBody(BuildContext context) {
    final _Content? content = _content;
    if (content == null) {
      return SafeArea(bottom: false, child: buildLoading());
    }
    if (content is _EmptyContent) {
      return SafeArea(
        bottom: false,
        child: FushiPlaceholderMessage(
          icon: FushiIcons.celebration,
          message: t.whats_new_empty,
          action: FushiFilledButton.icon(
            onPressed: () => unawaited(_openReleasesPage()),
            icon: const FushiIcon(FushiIcons.openInNew),
            label: Text(t.changelog_open_releases),
          ),
        ),
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<Widget> items = <Widget>[
      _RangeHeader(
        fromVersion: widget.fromVersion,
        toVersion: widget.toVersion,
        content: content,
      ),
      ...switch (content) {
        _PulseContent(:final DebugPulseReport report, :final range) => <Widget>[
          DebugPulseChangeList(report: report, changes: range),
          if (!range.complete)
            _IncompleteNote(
              onOpenReleases: () => unawaited(_openReleasesPage()),
            ),
        ],
        _ReleaseContent(:final List<Map<String, dynamic>> releases) => <Widget>[
          for (int i = 0; i < releases.length; i++)
            ChangelogReleaseCard(release: releases[i], latest: i == 0),
        ],
        _EmptyContent() => const <Widget>[],
      },
    ];
    return FushiEntranceScope(
      replayKey: content,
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
          (BuildContext context, int index) => Padding(
            padding: EdgeInsets.only(bottom: tokens.spacing.card),
            child: items[index],
          ),
        ),
      ),
    );
  }
}

/// 页首：「从 A 更新到 B」+（调试包时）各类改动数。
class _RangeHeader extends StatelessWidget {
  const _RangeHeader({
    required this.fromVersion,
    required this.toVersion,
    required this.content,
  });

  final String fromVersion;
  final String toVersion;
  final _Content content;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiBannerStyle banner = FushiBannerStyle.of(
      context,
      FushiTone.tertiary,
    );
    final Color fill = banner.fill;
    final Color onFill = banner.onFill;
    final Map<DebugPulsePrKind, int> counts = <DebugPulsePrKind, int>{};
    if (content case _PulseContent(:final report, :final range)) {
      for (final int n in range.prNumbers) {
        final DebugPulsePrKind kind = report.pr(n).kind;
        counts[kind] = (counts[kind] ?? 0) + 1;
      }
    }
    return DecoratedBox(
      key: const ValueKey<String>('whats-new-header'),
      decoration: BoxDecoration(color: fill, borderRadius: banner.radius),
      child: Padding(
        padding: EdgeInsets.all(tokens.spacing.card),
        child: Row(
          children: <Widget>[
            FushiIcon(FushiIcons.celebration, size: 28, color: onFill),
            SizedBox(width: tokens.spacing.card),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    t.whats_new_range(from: fromVersion, to: toVersion),
                    style: context.fushiType.titleMedium.copyWith(
                      color: onFill,
                    ),
                  ),
                  if (counts.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        for (final DebugPulsePrKind kind
                            in DebugPulsePrKind.values)
                          if (counts[kind] case final int n)
                            FushiTag(
                              text: '${debugPulseKindLabel(kind)} $n',
                              tone: debugPulseKindTone(kind),
                            ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IncompleteNote extends StatelessWidget {
  const _IncompleteNote({required this.onOpenReleases});

  final VoidCallback onOpenReleases;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Column(
      key: const ValueKey<String>('whats-new-incomplete'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          t.whats_new_incomplete,
          style: context.fushiType.bodySmall.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        FushiTextButton(
          onPressed: onOpenReleases,
          child: Text(t.changelog_open_releases),
        ),
      ],
    );
  }
}

/// 单个版本卡片：版本号 + 通道徽标 + 发布日期 + Markdown 正文。
class ChangelogReleaseCard extends StatelessWidget {
  const ChangelogReleaseCard({
    super.key,
    required this.release,
    this.latest = false,
  });

  final Map<String, dynamic> release;

  /// 列表首条（最新版本）：M3E 抬升卡 + primary 版本形状，与历史版本区分。
  final bool latest;

  /// 发布日期取 `published_at`（ISO8601）的日期段（`YYYY-MM-DD`）；缺失返空串。
  String get _publishedDate {
    final Object? raw = release['published_at'];
    if (raw is! String || raw.isEmpty) return '';
    final int tIndex = raw.indexOf('T');
    return tIndex > 0 ? raw.substring(0, tIndex) : raw;
  }

  /// 是否预发布：轨道由 release 模型的 [releaseTrackOf] 认（beta/debug 统一显示一个
  /// 「预发布」徽标）。
  ///
  /// 认不出轨道（null）也算预发布：上游已滤掉草稿与非版本 tag，剩下的 null 只可能是
  /// GitHub 标了 prerelease、tag 却不是 beta/debug 形状的 release——那仍是预发布。
  bool get _isPrerelease => releaseTrackOf(release) != UpdateChannel.stable;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Object? tagName = release['tag_name'];
    final String title = tagName is String && tagName.isNotEmpty
        ? tagName
        : '—';
    final Object? bodyRaw = release['body'];
    final String body = bodyRaw is String ? bodyRaw.trim() : '';
    final String date = _publishedDate;

    return FushiCard(
      variant: latest ? FushiCardVariant.elevated : FushiCardVariant.filled,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              FushiListLeadingIcon(
                FushiIcons.tag,
                shape: latest
                    ? FushiLeadingShape.cookie
                    : FushiLeadingShape.circle,
                tone: latest ? FushiCardTone.primary : FushiCardTone.neutral,
              ),
              SizedBox(width: tokens.spacing.gap),
              Flexible(
                child: Text(
                  title,
                  style: context.fushiType.titleLargeEmphasized,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_isPrerelease) ...<Widget>[
                SizedBox(width: tokens.spacing.gap / 2),
                _ChannelBadge(label: t.changelog_prerelease),
              ],
            ],
          ),
          if (date.isNotEmpty) ...<Widget>[
            SizedBox(height: tokens.spacing.gap / 4),
            Text(date, style: tokens.type.metadata),
          ],
          if (body.isNotEmpty) ...<Widget>[
            SizedBox(height: tokens.spacing.gap),
            MarkdownBody(
              data: body,
              selectable: true,
              // TODO-966: flutter_markdown 0.6.23 在 selectable 时会无条件解引用
              // onSelectionChanged!，不传则选中文本即崩；补空回调保留可选能力
              // （与 UpdateAvailableDialog 同一约定）。
              onSelectionChanged:
                  (
                    String? text,
                    TextSelection selection,
                    SelectionChangedCause? cause,
                  ) {},
              onTapLink: (_, String? href, __) {
                if (href == null) return;
                launchUrl(
                  Uri.parse(href),
                  mode: LaunchMode.externalApplication,
                );
              },
              // flutter_markdown 0.6 未迁 material_ui，只收 SDK 旧 ThemeData：经
              // LegacyDesignCompatibility 桥出来的旧主题（与 app 主题同色同字）。
              styleSheet: MarkdownStyleSheet.fromTheme(
                legacy.Theme.of(context),
              ).copyWith(p: tokens.type.listSubtitle),
            ),
          ],
        ],
      ),
    );
  }
}

class _ChannelBadge extends StatelessWidget {
  const _ChannelBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    // 标签统一（2026-10-04）：不可交互小标签走共享 FushiTag（MD3 圆角 6
    // secondaryContainer，Apple 空心胶囊 + secondaryLabel 字）。
    return FushiTag(
      text: label,
      backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
      dense: true,
    );
  }
}
