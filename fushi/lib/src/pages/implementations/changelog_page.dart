import 'package:fushi_engine/updates/release_model.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/material.dart' as legacy show Theme;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:fushi/src/pages/fushi_page_placeholders.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_tag.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/update_checker.dart';

/// 「查看更新日志」页（TODO-1310）：应用内在线拉取本仓库的 app 版本 GitHub releases
/// （[isAppVersionRelease]：只挂资产的 `vendored-binaries` / `flutter-engine-*` 等不算），
/// 用 Markdown 渲染每个版本的发布说明（版本号 / 发布日期 / 预发布标记 / 正文）。
///
/// 数据经 [fetchAllGitHubReleases] 拉取，复用「检查更新」同一套镜像回退 + 代理注入
/// + 超时管线。`api.github.com` 列表 API 无镜像/302 逃生口（见该函数注释），纯 GFW
/// 无代理会拿到空列表——空态给「打开发布页」逃生口。
///
/// [customProxy] 由设置页透传（`appModel.prefsRepo.updateCustomProxy`），与检查更新同源。
class ChangelogPage extends StatefulWidget {
  const ChangelogPage({super.key, this.customProxy = '', this.initialReleases});

  final String customProxy;

  /// 测试注入口：非 null 时跳过网络拉取，直接以给定列表渲染（widget 测试无法也不该
  /// 打真实 GitHub API）。生产路径恒为 null，走 [UpdateChecker.fetchAllReleases]。
  @visibleForTesting
  final List<Map<String, dynamic>>? initialReleases;

  @override
  State<ChangelogPage> createState() => _ChangelogPageState();
}

class _ChangelogPageState extends State<ChangelogPage>
    with FushiPagePlaceholders<ChangelogPage> {
  bool _loading = true;
  List<Map<String, dynamic>> _releases = const <Map<String, dynamic>>[];

  static const String _releasesPageUrl =
      'https://github.com/$kGitHubRepo/releases';

  @override
  void initState() {
    super.initState();
    if (widget.initialReleases != null) {
      _releases = widget.initialReleases!;
      _loading = false;
      return;
    }
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final List<Map<String, dynamic>> releases = await fetchAllGitHubReleases(
      customProxy: widget.customProxy,
    );
    if (!mounted) return;
    setState(() {
      _releases = releases;
      _loading = false;
    });
  }

  Future<void> _openReleasesPage() async {
    await launchUrl(
      Uri.parse(_releasesPageUrl),
      mode: LaunchMode.externalApplication,
    );
  }

  @override
  Widget build(BuildContext context) {
    return FushiPageScaffold(
      title: t.settings_view_changelog,
      actions: <Widget>[
        FushiIconButton(
          icon: FushiIcons.openInNew,
          tooltip: t.changelog_open_releases,
          onTap: _openReleasesPage,
        ),
        FushiIconButton(
          icon: FushiIcons.refresh,
          tooltip: t.refresh,
          onTap: _loading ? null : _load,
        ),
      ],
      // Builder：正文要在页头脚手架之内取 MediaQuery 顶部让位（状态栏 + 浮动页头）。
      body: Builder(builder: _buildBody),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return SafeArea(bottom: false, child: buildLoading());
    }
    if (_releases.isEmpty) {
      return SafeArea(
        bottom: false,
        child: _ChangelogEmptyState(
          onRetry: _load,
          onOpenReleases: _openReleasesPage,
        ),
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 首屏错峰进场（spring 上移 + 淡入）；重新拉取后重开窗口。
    return FushiEntranceScope(
      replayKey: _releases,
      child: ListView.builder(
        // BUG-2440：scaffold 底部安全区不再从 viewport 扣掉，末条卡片得靠内容
        // padding 自己让开 home indicator / 手势条。
        padding: withBottomSafeInset(
          context,
          EdgeInsets.fromLTRB(
            tokens.spacing.page,
            // 正文滚到浮动页头底下：顶部让出「状态栏 + 页头」。
            tokens.spacing.gap + MediaQuery.paddingOf(context).top,
            tokens.spacing.page,
            tokens.spacing.section,
          ),
        ),
        itemCount: _releases.length,
        itemBuilder: fushiStaggeredItemBuilder((
          BuildContext context,
          int index,
        ) {
          return Padding(
            padding: EdgeInsets.only(bottom: tokens.spacing.card),
            child: ChangelogReleaseCard(
              release: _releases[index],
              latest: index == 0,
            ),
          );
        }),
      ),
    );
  }
}

/// 空态 / 拉取失败：给「重试」与「打开发布页」两个逃生口。
class _ChangelogEmptyState extends StatelessWidget {
  const _ChangelogEmptyState({
    required this.onRetry,
    required this.onOpenReleases,
  });

  final VoidCallback onRetry;
  final VoidCallback onOpenReleases;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 统一空态：MD3 中性分组底块 / Apple 无底块大图标 + 灰字（各自在
    // FushiPlaceholderMessage 里分派），不再自画 outline 色图标 + 裸文字。
    return FushiPlaceholderMessage(
      icon: FushiIcons.cloudOff,
      message: t.changelog_empty,
      action: Wrap(
        alignment: WrapAlignment.center,
        spacing: tokens.spacing.gap,
        runSpacing: tokens.spacing.gap,
        children: <Widget>[
          FushiOutlinedButton.icon(
            onPressed: onRetry,
            icon: const FushiIcon(FushiIcons.refresh),
            label: Text(t.retry),
          ),
          FushiFilledButton.icon(
            onPressed: onOpenReleases,
            icon: const FushiIcon(FushiIcons.openInNew),
            label: Text(t.changelog_open_releases),
          ),
        ],
      ),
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

  /// 是否预发布：轨道由 release 模型的 [releaseTrackOf] 认（beta/debug 对「看更新
  /// 日志」的用户无区分意义，统一显示一个「预发布」徽标）。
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
