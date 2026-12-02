import 'dart:async' show unawaited;
import 'dart:io' show File;

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_core/fushi_core.dart' show UpdateFeedEntryRow;

import 'package:fushi/src/pages/fushi_page_placeholders.dart';
import 'package:fushi/src/pages/shared/library_section_tabs.dart';
import 'package:fushi/src/utils/components/library_section_tab.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_destructive_confirm_dialog.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_palette.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';

/// 更新中心（v101）：四个域的更新事件汇成一页。
///
/// 页头（2026-10-09 精简）只有一行悬浮工具栏：`[返回] [域筛选 …]`，没有「全部」
/// ——番剧新集 / 漫画新章会被成串的应用新版、扩展更新淹没。默认打开哪个域见
/// [pickDefaultUpdateFeedFilter]。刷新 / 全部标为已读 / 清空记录是低频页面动作，
/// 恒在「⋯」里；筛选放不下时按 [FushiFloatingTopBar] 的自适应溢出从最低优先级
/// （应用新版）起收进同一个「⋯」。
///
/// 页面**不认识**任何一个域的打开方式——跳转由 [onOpenEntry] 注入。理由与
/// `UpdateFeedService` 不 import slang 同源：这一页要能在 widget 测试里独立构建，
/// 而「打开合集 / 打开漫画作品页 / 打开扩展页 / 打开发布页」四条链路各自拖着一
/// 整棵依赖树。
class UpdatesCenterPage extends StatefulWidget {
  const UpdatesCenterPage({
    super.key,
    required this.service,
    this.onOpenEntry,
    this.appReleaseHeader,
  });

  final UpdateFeedService service;

  /// 打开一条更新。null = 只标已读不跳转。
  final Future<void> Function(UpdateFeedEntryRow entry)? onOpenEntry;

  /// 「应用新版」域列表顶部的附加内容（debug 通道的调试版流水线面板）。与
  /// [onOpenEntry] 同理由由外部注入：页面不认识流水线数据从哪来。有它时这个域
  /// 没有条目也不显示空态。
  final Widget? appReleaseHeader;

  @override
  State<UpdatesCenterPage> createState() => _UpdatesCenterPageState();
}

class _UpdatesCenterPageState extends State<UpdatesCenterPage>
    with FushiPagePlaceholders<UpdatesCenterPage> {
  bool _loading = true;
  List<UpdateFeedEntryRow> _entries = const <UpdateFeedEntryRow>[];

  /// 当前域筛选。null 只出现在进页面、默认域还没算出来的那一刻（筛选条此时
  /// 不高亮任何一项，免得先亮「番剧新集」再跳到别的域）。
  UpdateFeedKind? _filter;

  /// 进页面那一刻的未读条目。进页面即全部标已读（见 [_enter]），之后切到别的
  /// 域从库里读回来的已经全是已读——「这次停留里哪些是新的」只能看这份快照。
  /// 点开一条 / 「全部标为已读」时从这里摘掉。
  Set<String> _fresh = <String>{};

  /// 进页面快照最多看这么多条（按时间倒序）：只用来定默认域与本次高亮，
  /// 远超一屏的旧条目不影响这两个判断。
  static const int _kSnapshotLimit = 1000;

  @override
  void initState() {
    super.initState();
    _enter();
  }

  /// 进页面 = 已读。用户点进来的动作本身就是「我看到了」，不该进来之后还要再
  /// 按一次「全部已读」才能把首页角标和系统通知消掉。先取未读快照（定默认域 +
  /// 本次停留的高亮）再标；[markAllSeen] 顺带撤系统通知。
  Future<void> _enter() async {
    final List<UpdateFeedEntryRow> all = await widget.service.entries(
      limit: _kSnapshotLimit,
    );
    if (!mounted) return;
    final Set<UpdateFeedKind> unseen = <UpdateFeedKind>{};
    final Set<UpdateFeedKind> present = <UpdateFeedKind>{};
    final Set<String> fresh = <String>{};
    for (final UpdateFeedEntryRow row in all) {
      final UpdateFeedKind? kind = UpdateFeedKind.fromDbValue(row.kind);
      if (kind == null) continue;
      present.add(kind);
      if (row.seenAt == null) {
        unseen.add(kind);
        fresh.add(row.entryId);
      }
    }
    _fresh = fresh;
    _filter = pickDefaultUpdateFeedFilter(unseen: unseen, present: present);
    await _load();
    await widget.service.markAllSeen();
  }

  Future<void> _load() async {
    final UpdateFeedKind? kind = _filter;
    if (kind == null) return;
    setState(() => _loading = true);
    final List<UpdateFeedEntryRow> rows = await widget.service.entries(
      kinds: <UpdateFeedKind>{kind},
    );
    // 加载期间又切了域：这份结果已经过时，交给后发的那次加载。
    if (!mounted || kind != _filter) return;
    setState(() {
      _entries = rows;
      _loading = false;
    });
  }

  void _select(UpdateFeedKind kind) {
    if (kind == _filter) return;
    setState(() => _filter = kind);
    unawaited(_load());
  }

  /// 全部域标已读。进页面时库里已经全标过了，这里收掉的是本次停留的「新」
  /// 高亮。不再按当前域标：「全部」页签没了，按域标就得逐个切过去按一遍。
  Future<void> _markAllSeen() async {
    await widget.service.markAllSeen();
    if (!mounted) return;
    setState(() => _fresh = <String>{});
    await _load();
  }

  /// 清空当前域的全部记录。破坏性操作，先确认。
  Future<void> _clear() async {
    final UpdateFeedKind? kind = _filter;
    if (kind == null) return;
    final FushiDestructiveConfirmResult? confirmed =
        await showAppDialog<FushiDestructiveConfirmResult>(
          context: context,
          builder: (BuildContext dialogContext) =>
              FushiDestructiveConfirmDialog(
                title: t.updates_history_clear_confirm_title,
                message: t.updates_history_clear_confirm_body(
                  scope: updateFeedKindLabel(kind),
                ),
                confirmLabel: t.updates_history_clear_confirm_action,
                leadingIcon: FushiIcons.deleteSweep,
              ),
        );
    if (confirmed == null || !mounted) return;
    final int removed = await widget.service.clear(kind: kind);
    if (!mounted) return;
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      FushiSnackBar(content: Text(t.updates_history_cleared(count: removed))),
    );
  }

  Future<void> _open(UpdateFeedEntryRow entry) async {
    // 先标已读再跳转：跳转可能把本页顶掉（push 新路由），之后的 setState 就到不
    // 了了；而「点开过」这个事实不该取决于跳转成功与否。
    await widget.service.markSeen(<String>[entry.entryId]);
    if (mounted) {
      setState(() => _fresh.remove(entry.entryId));
      await _load();
    }
    await widget.onOpenEntry?.call(entry);
  }

  @override
  Widget build(BuildContext context) {
    // Apple：iOS / macOS 导航栏（返回 + 标题 + 右侧动作），域筛选是标题下方
    // 的分段控件——不再用 M3E 悬浮工具栏顶替导航栏。
    // 重设计外壳（墨水屏除外）：页头大字——页名 + 平铺的三项动作，域筛选是页名
    // 下一行（与库页二级页签同一组件，[_buildMastheadFilter]）。
    final bool masthead = shellRedesignActive(context);
    final bool apple = isGlassDesign(context);
    final bool split = masthead || apple;
    return FushiPageScaffold(
      masthead: true,
      title: t.updates_center_title,
      header: split ? null : _buildTopBar(context),
      actions: split ? _buildAppleActions() : const <Widget>[],
      headerBottom: masthead
          ? _buildMastheadFilter()
          : apple
          ? _buildAppleFilter()
          : null,
      // Builder：正文要在页头脚手架之内取 MediaQuery 顶部让位（状态栏 + 浮动
      // 页头）。
      body: Builder(builder: _buildList),
    );
  }

  /// Apple 导航栏右侧动作：与 MD3「⋯」里同三项，默认平铺、放不下时由
  /// [FushiPageHeader] 收进它自己的 ⋯ 菜单。
  List<Widget> _buildAppleActions() {
    return <Widget>[
      FushiIconButton(
        key: const ValueKey<String>('updates_refresh'),
        icon: FushiIcons.refresh,
        tooltip: t.refresh,
        enabled: !_loading,
        onTap: () => unawaited(_load()),
      ),
      FushiIconButton(
        key: const ValueKey<String>('updates_mark_all_seen'),
        icon: FushiIcons.checklist,
        tooltip: t.updates_mark_all_seen,
        enabled: _fresh.isNotEmpty,
        onTap: () => unawaited(_markAllSeen()),
      ),
      FushiIconButton(
        key: const ValueKey<String>('updates_clear'),
        icon: FushiIcons.deleteSweep,
        tooltip: t.updates_history_clear,
        enabled: !_loading && _entries.isNotEmpty,
        onTap: () => unawaited(_clear()),
      ),
    ];
  }

  /// 页头大字的域筛选：页名下一行，与库页二级页签同一组件（[LibrarySectionTabs]
  /// 在页头下方一行里画成连体按钮组，焦点 / 方向键切换 / Semantics 同库页）。
  /// 默认域还没定（首轮加载前 [_filter] 为 null）时不画——页签必须有一个选中项。
  Widget? _buildMastheadFilter() {
    final UpdateFeedKind? filter = _filter;
    if (filter == null) return null;
    return LibrarySectionTabs<UpdateFeedKind>(
      key: const ValueKey<String>('updates_filter_segments'),
      tabs: <LibrarySectionTab<UpdateFeedKind>>[
        for (final UpdateFeedKind kind in UpdateFeedKind.values)
          LibrarySectionTab<UpdateFeedKind>(
            value: kind,
            label: updateFeedKindLabel(kind),
            labelKey: ValueKey<String>('updates_filter_${kind.dbValue}'),
          ),
      ],
      selected: filter,
      onChanged: _select,
      focusIdPrefix: 'updates-filter-tab',
    );
  }

  /// Apple 域筛选：导航栏下方一条 iOS 分段控件（四个域，单选）。
  Widget _buildAppleFilter() {
    final UpdateFeedKind? filter = _filter;
    return FushiSegmentedButton<UpdateFeedKind>(
      key: const ValueKey<String>('updates_filter_segments'),
      showSelectedIcon: false,
      emptySelectionAllowed: filter == null,
      segments: <ButtonSegment<UpdateFeedKind>>[
        for (final UpdateFeedKind kind in UpdateFeedKind.values)
          ButtonSegment<UpdateFeedKind>(
            value: kind,
            tooltip: updateFeedKindLabel(kind),
            label: Text(
              updateFeedKindLabel(kind),
              key: ValueKey<String>('updates_filter_${kind.dbValue}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      selected: <UpdateFeedKind>{if (filter != null) filter},
      onSelectionChanged: (Set<UpdateFeedKind> picked) {
        if (picked.isNotEmpty) _select(picked.first);
      },
    );
  }

  /// 唯一一行页头：返回胶囊 + 紧跟其后的域筛选按钮组（选中 = 选中胶囊底），
  /// 页面动作恒在组尾「⋯」。宽度不够时筛选从最低优先级（枚举末位）起收进同一
  /// 个「⋯」——测宽与展开回差全走 [FushiFloatingTopBar] 那一套。
  Widget _buildTopBar(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final NavigatorState? navigator = Navigator.maybeOf(context);
    final bool canPop = navigator?.canPop() ?? false;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        tokens.spacing.page,
        tokens.spacing.gap,
        tokens.spacing.page,
        tokens.spacing.gap,
      ),
      child: FushiFloatingTopBar(
        actionsFollowLeading: true,
        // 纯图标认不出是哪一类通知：宽度够就带字，放不下先只给选中项带字，
        // 再把低优先级收进「⋯」，最后才退成纯图标。
        inlineLabels: true,
        leading: <FushiToolbarItem>[
          if (canPop)
            FushiToolbarItem(
              key: const ValueKey<String>('updates_back'),
              icon: FushiIcons.back,
              label: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: () => unawaited(navigator!.maybePop()),
            ),
        ],
        actions: <List<FushiToolbarItem>>[
          <FushiToolbarItem>[
            for (final UpdateFeedKind kind in UpdateFeedKind.values)
              FushiToolbarItem(
                key: ValueKey<String>('updates_filter_${kind.dbValue}'),
                icon: updateFeedKindIcon(kind),
                label: updateFeedKindLabel(kind),
                selected: _filter == kind,
                onPressed: () => _select(kind),
              ),
          ],
        ],
        menu: <FushiToolbarItem>[
          FushiToolbarItem(
            key: const ValueKey<String>('updates_refresh'),
            icon: FushiIcons.refresh,
            label: t.refresh,
            onPressed: _loading ? null : () => unawaited(_load()),
          ),
          FushiToolbarItem(
            key: const ValueKey<String>('updates_mark_all_seen'),
            icon: FushiIcons.checklist,
            label: t.updates_mark_all_seen,
            onPressed: _fresh.isEmpty ? null : () => unawaited(_markAllSeen()),
          ),
          FushiToolbarItem(
            key: const ValueKey<String>('updates_clear'),
            icon: FushiIcons.deleteSweep,
            label: t.updates_history_clear,
            onPressed: _loading || _entries.isEmpty
                ? null
                : () => unawaited(_clear()),
          ),
        ],
      ),
    );
  }

  /// 当前域列表顶部的附加内容。
  Widget? get _header =>
      _filter == UpdateFeedKind.appRelease ? widget.appReleaseHeader : null;

  Widget _buildList(BuildContext context) {
    // 切域时「加载 → 列表 / 空态」交叉淡入，列表本身再按首屏错峰进场；时长走
    // fushiMotionDuration（减弱动态效果 / 墨水屏下归零）。有顶部附加内容时
    // 恒为同一相位：刷新条目不该把面板整个重挂（重挂 = 重拉、重播进场）。
    final String phase = _header != null
        ? 'header'
        : _loading
        ? 'loading'
        : _entries.isEmpty
        ? 'empty'
        : 'list';
    return AnimatedSwitcher(
      duration: fushiMotionDuration(context, FushiMotion.short),
      switchInCurve: FushiMotion.enter,
      switchOutCurve: FushiMotion.exit,
      child: KeyedSubtree(
        key: ValueKey<String>('${phase}_${_filter?.dbValue}'),
        child: _buildListBody(context),
      ),
    );
  }

  Widget _buildListBody(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final Widget? header = _header;
    final List<UpdateFeedEntryRow> entries = header != null && _loading
        ? const <UpdateFeedEntryRow>[]
        : _entries;
    if (header == null && _loading) {
      return SafeArea(bottom: false, child: buildLoading());
    }
    if (header == null && _entries.isEmpty) {
      return SafeArea(bottom: false, child: _UpdatesEmptyState(tokens: tokens));
    }
    // M3E 分段卡片列表（首尾大圆角、行间 2px），首屏错峰进场；切筛选重开窗口。
    return FushiEntranceScope(
      replayKey: _filter,
      child: ListView.builder(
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
        itemCount: entries.length + (header == null ? 0 : 1),
        itemBuilder: (BuildContext context, int index) {
          // 附加内容自带错峰进场，不再套一层。
          if (header != null && index == 0) return header;
          return _entryItem(context, header == null ? index : index - 1);
        },
      ),
    );
  }

  late final NullableIndexedWidgetBuilder _entryItem =
      fushiStaggeredItemBuilder((BuildContext context, int index) {
        final List<UpdateFeedEntryRow> entries = _entries;
        final UpdateFeedEntryRow entry = entries[index];
        return FushiGroupedListItem(
          index: index,
          count: entries.length,
          onTap: () => _open(entry),
          child: _UpdateEntryTile(
            entry: entry,
            fresh: _fresh.contains(entry.entryId),
          ),
        );
      });
}

/// 进更新中心默认落在哪个域。
///
/// 依次取：枚举序（番剧新集 → 漫画新章 → 漫画扩展 → 应用新版：内容在前，
/// 「有新版本」类提示在后）里第一个**有未读**的域；都没有未读时第一个**有记录**
/// 的域；一条记录都没有时番剧新集。番剧 / 漫画有新内容时不会被成串的应用新版
/// 盖住，而只有应用新版是新的时也能一进来就看到它。
UpdateFeedKind pickDefaultUpdateFeedFilter({
  required Set<UpdateFeedKind> unseen,
  required Set<UpdateFeedKind> present,
}) {
  for (final UpdateFeedKind kind in UpdateFeedKind.values) {
    if (unseen.contains(kind)) return kind;
  }
  for (final UpdateFeedKind kind in UpdateFeedKind.values) {
    if (present.contains(kind)) return kind;
  }
  return UpdateFeedKind.values.first;
}

/// 域的本地化名。放在这里而不是枚举里：`UpdateFeedKind` 要能在纯 Dart 单测里跑，
/// slang 的 `t` 需要 Flutter binding。
String updateFeedKindLabel(UpdateFeedKind kind) => switch (kind) {
  UpdateFeedKind.videoEpisode => t.updates_kind_video_episode,
  UpdateFeedKind.mangaChapter => t.updates_kind_manga_chapter,
  UpdateFeedKind.mangaExtension => t.updates_kind_manga_extension,
  UpdateFeedKind.animeExtension => t.updates_kind_anime_extension,
  UpdateFeedKind.novelExtension => t.updates_kind_novel_extension,
  UpdateFeedKind.appRelease => t.updates_kind_app_release,
};

/// 扩展后台自动更新结果条目的状态句（detailJson 的 `autoUpdate`，见
/// `runExtensionUpdateProbe`）；普通「有新版」条目返回 null。
///
/// 在渲染时本地化而不是投递时写死进 subtitle：用户之后换界面语言，旧条目也跟着换。
String? extensionAutoUpdateStatusLabel(Map<String, Object?> detail) {
  final Object? outcome = detail['autoUpdate'];
  if (outcome == ExtensionAutoUpdateOutcome.installed.name) {
    return t.updates_extension_auto_updated;
  }
  if (outcome != ExtensionAutoUpdateOutcome.failed.name) return null;
  final Object? code = detail['reasonCode'];
  final String reason = switch (code) {
    'SIGNATURE_CHANGED' ||
    'SIGNER_NOT_TRUSTED' ||
    'SIGNATURE_MISMATCH' => t.updates_extension_auto_update_reason_signature,
    // 其余原因（网络、包不合格……）原样给出运行时的说明，没有更好的人话。
    _ => (detail['reason'] as String?) ?? '',
  };
  return t.updates_extension_auto_update_failed(reason: reason);
}

IconData updateFeedKindIcon(UpdateFeedKind kind) => switch (kind) {
  UpdateFeedKind.videoEpisode => FushiIcons.video,
  UpdateFeedKind.mangaChapter => FushiIcons.manga,
  UpdateFeedKind.mangaExtension => FushiIcons.browserExtension,
  UpdateFeedKind.animeExtension => FushiIcons.browserExtension,
  UpdateFeedKind.novelExtension => FushiIcons.browserExtension,
  UpdateFeedKind.appRelease => FushiIcons.downloading,
};

class _UpdateEntryTile extends StatelessWidget {
  const _UpdateEntryTile({required this.entry, required this.fresh});

  final UpdateFeedEntryRow entry;

  /// 本次停留里算「新」（进页面时未读，见 `_fresh` 快照）。
  final bool fresh;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final UpdateFeedKind? kind = UpdateFeedKind.fromDbValue(entry.kind);
    final bool unseen = fresh;
    final Map<String, Object?> detail = decodeUpdateFeedDetail(
      entry.detailJson,
    );
    // 配图 / 发布时刻是域侧写进 detailJson 的可选投影（番剧域有，其余没有）；
    // 图文件可能已被封面 GC 收走，不在就退回域图标。
    final String? imagePath = detail['imagePath'] as String?;
    final bool hasImage = imagePath != null && File(imagePath).existsSync();
    final int? publishedAt = detail['publishedAt'] as int?;
    final String subtitle = <String>[
      if (extensionAutoUpdateStatusLabel(detail) case final String status)
        status,
      if (entry.subtitle case final String s when s.isNotEmpty) s,
      if (publishedAt != null)
        FushiTimeFormat.dateHourMinute(
          DateTime.fromMillisecondsSinceEpoch(publishedAt),
        ),
    ].join(' · ');
    final IconData kindIcon = kind == null
        ? FushiIcons.notifications
        : updateFeedKindIcon(kind);
    // 未读 = primary 色块形状底，已读 = 中性底（M3E 行首图标底；Apple 下
    // FushiListLeadingIcon 自己换成 iOS 设置式图标方块）。
    final Widget kindLeading = FushiListLeadingIcon(
      kindIcon,
      shape: unseen ? FushiLeadingShape.cookie : FushiLeadingShape.circle,
      tone: unseen ? FushiCardTone.primary : FushiCardTone.neutral,
    );
    // 走共享的 FushiListItem 而不是裸 ListTile：普通页面外壳的 MD3 决策收口在
    // 组件层（m3e_design_system_static_test 守着这条），每页自己拼一遍 ListTile
    // 正是那条守卫要拦的东西。
    return FushiListItem(
      leading: hasImage
          ? ClipRRect(
              borderRadius: FushiM3eShape.smallRadius,
              child: Image.file(
                File(imagePath),
                width: 64,
                height: 36,
                fit: BoxFit.cover,
                // BUG-2496：坏图（截断/非图片字节）解码失败不再是致命
                // FlutterError，退回域图标并留一条诊断痕迹。
                errorBuilder: (_, Object error, __) {
                  ErrorLogService.instance.logDiagnostic(
                    'UpdatesCenterPage.coverDecode',
                    '$imagePath: $error',
                  );
                  return kindLeading;
                },
              ),
            )
          : kindLeading,
      title: Text(
        entry.title,
        style: unseen
            ? context.fushiType.bodyLargeEmphasized
            : context.fushiType.bodyLarge,
      ),
      subtitle: subtitle.isEmpty ? null : Text(subtitle),
      subtitleMaxLines: 1,
      // 未读点：与「加粗 = 未读」同一个事实的第二个可见表征，不靠字重也能分辨。
      trailing: unseen
          ? DecoratedBox(
              decoration: BoxDecoration(
                color: isGlassDesign(context)
                    ? appleColorsOf(context).accent
                    : theme.colorScheme.primary,
                shape: BoxShape.circle,
              ),
              child: const SizedBox.square(dimension: 8),
            )
          : null,
    );
  }
}

class _UpdatesEmptyState extends StatelessWidget {
  const _UpdatesEmptyState({required this.tokens});

  final FushiDesignTokens tokens;

  @override
  Widget build(BuildContext context) {
    // 统一空态：MD3 中性分组底块 / Apple 无底块大图标 + 灰字，各自在
    // FushiPlaceholderMessage 里分派；提示语作次级说明。
    return FushiPlaceholderMessage(
      icon: FushiIcons.notifications,
      message: t.updates_center_empty,
      detail: t.updates_center_empty_hint,
    );
  }
}
