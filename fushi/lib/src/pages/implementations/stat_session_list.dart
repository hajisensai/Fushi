import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/pages/implementations/stat_dashboard.dart';
import 'package:fushi/src/pages/implementations/stat_delete_confirm_dialog.dart';
import 'package:fushi/src/pages/implementations/stat_session_edit_dialog.dart';
import 'package:fushi/src/pages/implementations/stat_shared.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_engine/stats/study_sessions.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';

/// 统计页「会话流」（用户 2026-09-08：每个域都要会话级统计 + 能删掉误点的会话）。
///
/// 数据只有一处来源 `StatFacts.sessions`（段按 gap 归并 + 游玩会话骨架）；这里是它
/// 唯一的展示件，统计中心总览、阅读 / 视频 / 游戏三个域 tab 与「按媒体」的会话
/// sheet 都用同一个列表：一行 = 封面 · 标题 · 起止时刻 · 时长 / 字数 / 页数 · 垃圾桶。
/// 删除走确认 → [onDelete]（页面里落 `deleteStudySession(db, session)` 再重聚合；
/// 那个 helper 先让段 uid 在在跑的 StudyClock 上退役，别绕过它直接调 DB 层）。
///
/// 没有点击跳转：会话是统计事实，不是媒体入口（按媒体列表 / 时段明细已有跳转）。
/// **整行点击 = 编辑这次会话**（改日期 / 字数，走 [showStatSessionEditDialog] →
/// `applyStudySessionEdit`），区块标题行上另有「清除全部会话」（防呆确认 →
/// [onClearAll]）：四个挂会话区块的页面（三个域 tab + 总览）用的是同一份区块，
/// 所以这两件事天然四处同形。
///
/// 编辑入口**刻意不是 trailing 上的第二颗图标按钮**：`trailing` 只有一颗按钮的
/// 48dp 宽度预算，塞第二颗会把标题挤到单行省略——正是 BUG-2417 报的那条回归
/// （守卫 `test/pages/stat_session_list_test.dart` 的「长标题排到第二行」在 400dp
/// 手机宽下当场变红，实测 448dp 才放得下两颗）。行本来就没有任何点击语义，拿它
/// 当编辑入口不与谁冲突，且焦点驱动下 Tab 到行按 Enter 即可（集成测试友好）。

/// 会话行展示名：段 title 快照 → 调用方按域换成当前显示名（书走 override 书名）。
typedef StatSessionTitleOf = String Function(StudySession session);

/// 会话行所属合集名（'<mediaType>|<entryKey>' 归属键 → 主合集名，见
/// [statCollectionName]）；不属于任何合集返回 null。
///
/// BUG-2417：段 title 快照是**条目名**，合集里就是分集名（「暗中行动」「威胁」）。
/// 单看一行认不出是哪部作品——会话流是跨媒体时间序，没有时段明细 sheet 那种
/// 合集组头兜底，所以合集名必须贴在行上。
typedef StatSessionCollectionOf = String? Function(StudySession session);

/// 会话行封面（书架 / 视频库 / 游戏库同一条 `resolveMediaCoverImage` 解析链）；
/// 没有封面返回 null，行上画域图标占位。总览是三域混排的时间序，单看标题认
/// 不出是哪部作品时，封面是最快的辨认线索（与「按媒体」行同一个 2:3 槽）。
typedef StatSessionCoverOf = ImageProvider? Function(StudySession session);

/// 编辑一次会话：调用页落 `applyStudySessionEdit(db, session, edit)` 再整页重聚合。
typedef StatSessionEditOf =
    Future<void> Function(StudySession session, StudySessionEdit edit);

/// 清除这一批会话：调用页落 `deleteStudySessions(db, sessions)` 再整页重聚合。
typedef StatSessionClearAll =
    Future<void> Function(List<StudySession> sessions);

/// 一行的量纲文案：时长 · 字数 · 页数 · 速度（字/时），为 0 的量纲不显示；全 0
/// 显示 0 分钟。速度只在有字数且时长够 1 分钟样本时出现（[formatStatCphOf]），
/// 用户 2026-09-12：每个会话都要能看到「每小时多少字」，排查读速异常。
String formatStatSessionMeta(StudySession s) {
  final String? cph = formatStatCphOf(s.chars, s.durationMs);
  final List<String> parts = <String>[
    if (s.durationMs > 0) formatStatTime(s.durationMs),
    if (s.chars > 0) formatStatChars(s.chars),
    if (s.pages > 0) t.stat_format_pages(n: s.pages),
    if (cph != null) cph,
    // 不是计时器记下的，写明来源（反馈 9NDvo0LHas：手动补记与文件导入分开标识）。
    ...switch (s.origin) {
      StudyEntryOrigin.recorded => const <String>[],
      StudyEntryOrigin.imported => <String>[t.stat_session_origin_import],
      StudyEntryOrigin.manual => <String>[t.stat_session_origin_manual],
    },
  ];
  return parts.isEmpty ? formatStatTime(0) : parts.join(' · ');
}

/// 域图标（总览里三域混排时区分来源；域 tab 里也保留，形状统一）。
IconData statSessionIcon(StudySession s) => s.isVideo
    ? Icons.movie
    : s.isGame
    ? Icons.videogame_asset
    : Icons.menu_book;

/// 页面持有重聚合结果。弹层在写入回调完成后重新读该结果，不能复用打开时的段集。
/// 返回 null 表示页面已卸载或加载失败，此时收起弹层，不能在过期数据上继续写。
typedef StatSessionSource = List<StudySession>? Function();

/// 页面内的「最近会话」区块：标题行（右侧「全部会话」进 sheet）+ 最多 [limit] 行。
/// [readSessions] 返回值已按结束时刻倒序（`StatFacts.sessions` 的契约）。
Widget buildStatSessionSection(
  BuildContext context, {
  required StatSessionSource readSessions,
  required StatSessionTitleOf titleOf,
  required Future<void> Function(StudySession session) onDelete,
  required StatSessionEditOf onEdit,
  required StatSessionClearAll onClearAll,
  StatSessionCollectionOf? collectionOf,
  StatSessionCoverOf? coverOf,
  int limit = 8,
}) {
  final FushiDesignTokens tokens = FushiDesignTokens.of(context);
  final List<StudySession> sessions = readSessions() ?? const <StudySession>[];
  final List<StudySession> shown = sessions.length <= limit
      ? sessions
      : sessions.sublist(0, limit);
  // 2026-10 统计中心重设计：会话区块是一张与图表卡同形的 [StatSectionCard]。
  // 2026-10-09（PDF 图 3「最近沉浸」按钮乱了）：卡头行尾此前是「全部会话 (N)」
  // 文字按钮 + 清除图标塞进一个 Wrap，手机宽下两颗各占一行、把标题挤到中间。
  // 现在卡头只留一颗图标按钮（清除），「全部会话 (N)」挪到列表下方整行。
  final Widget? showAll = sessions.length > shown.length
      ? Align(
          alignment: AlignmentDirectional.centerEnd,
          child: FushiTextButton(
            key: const ValueKey<String>('stat-sessions-show-all'),
            onPressed: () => unawaited(
              showStatSessionsSheet(
                context,
                title: t.stat_sessions_show_all,
                readSessions: readSessions,
                titleOf: titleOf,
                collectionOf: collectionOf,
                coverOf: coverOf,
                onDelete: onDelete,
                onEdit: onEdit,
                onClearAll: onClearAll,
              ),
            ),
            child: Text('${t.stat_sessions_show_all} (${sessions.length})'),
          ),
        )
      : null;
  return StatSectionCard(
    key: const ValueKey<String>('stat-sessions-section'),
    icon: Icons.history,
    title: t.stat_sessions_recent,
    // 清的是**这一页拿到的整批**会话（域 tab = 本域全部，总览 = 跨域全部），
    // 不是屏幕上截断显示的那 8 条——按钮文案与防呆勾选项复述的都是 N。
    trailing: sessions.isEmpty
        ? null
        : _StatSessionsClearAllButton(
            sessions: sessions,
            onClearAll: onClearAll,
          ),
    child: shown.isEmpty
        ? Padding(
            padding: EdgeInsets.symmetric(vertical: tokens.spacing.gap),
            child: Text(t.stat_sessions_empty, style: tokens.type.metadata),
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              StatSessionList(
                sessions: shown,
                titleOf: titleOf,
                collectionOf: collectionOf,
                coverOf: coverOf,
                onDelete: onDelete,
                onEdit: onEdit,
              ),
              if (showAll != null) showAll,
            ],
          ),
  );
}

/// 「清除全部会话」按钮：防呆确认（[confirmClearAllStatSessions]，必须先勾确认）
/// → [onClearAll]。区块标题行与 sheet 头共用同一颗，别在两处各写一遍。
class _StatSessionsClearAllButton extends StatelessWidget {
  const _StatSessionsClearAllButton({
    required this.sessions,
    required this.onClearAll,
  });

  final List<StudySession> sessions;
  final StatSessionClearAll onClearAll;

  Future<void> _confirmAndClear(BuildContext context) async {
    final bool confirmed = await confirmClearAllStatSessions(
      context,
      sessions.length,
    );
    if (!confirmed) return;
    await onClearAll(sessions);
  }

  // 图标刻意**不用** `delete_sweep_outlined`：顶栏那颗「清空全部统计」已经是它，
  // 同屏两颗一样的扫帚、清的范围却差着一个数量级（会话事实 vs 整个域的全部统计），
  // 是最典型的误点来源。`playlist_remove` 读作「把这张列表清空」，范围一眼就对。
  @override
  Widget build(BuildContext context) => FushiIconButtonControl(
    key: const ValueKey<String>('stat-sessions-clear-all'),
    tooltip: t.stat_sessions_clear_all,
    icon: const FushiIcon(Icons.playlist_remove, size: 20),
    onPressed: () => unawaited(_confirmAndClear(context)),
  );
}

/// 会话列表（区块与 sheet 共用）。行直接取自重聚合结果：编辑可能新增段、改变
/// 排序或者合并多条会话，展示副本不能提供后续编辑和删除所需的段 uid。
///
/// 两种形态：默认是一个 box（[Column]，区块里最多 limit 行，全量建无所谓）；
/// [sliver] 为 true 时返回**懒加载**的 [SliverList]，只建视口内（含缓存区）的行，
/// 供「全部会话」sheet 放进 [CustomScrollView]。反馈 bXmmmN1vLZ：sheet 曾是
/// SingleChildScrollView + Column，600 条会话就是 600 行（带封面）全量建出来；
/// 底部 sheet 路由依赖整份 MediaQuery，编辑框拉起软键盘时 viewInsets 每帧一变，
/// sheet 每帧整批重建 600 行——点开一条记录就卡。会话数量没有上限，列全量的
/// 地方一律走 sliver 形态。
class StatSessionList extends StatefulWidget {
  const StatSessionList({
    required this.sessions,
    required this.titleOf,
    required this.onDelete,
    required this.onEdit,
    this.collectionOf,
    this.coverOf,
    this.staggered = false,
    this.sliver = false,
    super.key,
  });

  final List<StudySession> sessions;
  final StatSessionTitleOf titleOf;
  final Future<void> Function(StudySession session) onDelete;

  /// 保存一次会话编辑（日期 / 字数）。
  final StatSessionEditOf onEdit;

  /// 行的合集名解析器；不传（或返回 null）的行只显示条目名。
  final StatSessionCollectionOf? collectionOf;

  /// 行的封面解析器；不传时 leading 只画域图标（无封面槽），传了则每行一个定宽
  /// 2:3 封面槽（[buildStatCoverSlot]，无封面的行画域图标占位、左缘照样对齐）。
  final StatSessionCoverOf? coverOf;

  /// 行错峰进场（sheet 打开时用；页面区块整卡已在页面的错峰序列里，不再逐行）。
  final bool staggered;

  /// true = 返回懒加载 [SliverList]（调用方放进 [CustomScrollView]）；false = box。
  final bool sliver;

  @override
  State<StatSessionList> createState() => _StatSessionListState();
}

class _StatSessionListState extends State<StatSessionList> {
  List<StudySession> get _rows => widget.sessions;

  @override
  Widget build(BuildContext context) {
    final Widget list = widget.sliver
        ? SliverList.builder(
            itemCount: _rows.length,
            // 行带 key（会话 key）：删掉中间一行后其余行按 key 找回原 element，
            // 不因下标平移而整批重建 / 重播进场。
            findChildIndexCallback: _indexOfKey,
            itemBuilder: _buildEntryAt,
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              for (int i = 0; i < _rows.length; i++) _buildEntryAt(context, i),
            ],
          );
    return widget.staggered ? FushiEntranceScope(child: list) : list;
  }

  /// 第 [index] 行（错峰时外包一层 [FushiStaggeredEntrance]）。最外层恒带会话
  /// key：懒列表的 [_indexOfKey] 认的是最外层 key。
  Widget _buildEntryAt(BuildContext context, int index) {
    final StudySession s = _rows[index];
    final Widget row = _buildRow(context, s);
    return widget.staggered
        ? FushiStaggeredEntrance(
            key: ValueKey<String>(s.key),
            index: index,
            child: row,
          )
        : row;
  }

  int? _indexOfKey(Key key) {
    if (key is! ValueKey<String>) return null;
    final int at = _rows.indexWhere((StudySession s) => s.key == key.value);
    return at < 0 ? null : at;
  }

  Widget _buildRow(BuildContext context, StudySession s) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    return FushiListItem(
      key: ValueKey<String>(s.key),
      density: FushiListDensity.compact,
      // 2026-10 体验优化：统计各列表行最小高度统一 48（触控目标）。
      minHeight: kStatRowMinHeight,
      padding: EdgeInsets.symmetric(vertical: tokens.spacing.gap / 4),
      leading: _buildLeading(s, colors),
      // BUG-2417：媒体名常年比一行宽（长篇番剧标题、带副标题的书名），
      // 单行 ellipsis 只看得到开头几个字。本区块的父容器（页面 sliver /
      // sheet 的滚动视图）高度自由，放到 2 行不会撑破谁。
      // 带封面槽时文本列窄了一个槽宽（400dp 手机宽下 2 行恰好装不下同一个
      // 长标题），放宽到 3 行；行高本来就被 2:3 封面撑高，多一行不额外撑破。
      titleMaxLines: widget.coverOf == null ? 2 : 3,
      title: _buildTitle(context, s),
      subtitle: Text(
        '${formatStatSessionRange(s.startAt, s.endAt)} · '
        '${formatStatSessionMeta(s)}',
      ),
      // 整行 = 编辑入口（见文件头：trailing 放不下第二颗按钮）。
      onTap: () => unawaited(_edit(s)),
      trailing: FushiIconButtonControl(
        tooltip: t.stat_session_delete,
        icon: const FushiIcon(Icons.delete_outline),
        onPressed: () => unawaited(_confirmAndDelete(s)),
      ),
    );
  }

  Widget _buildLeading(StudySession s, ColorScheme colors) {
    final StatSessionCoverOf? coverOf = widget.coverOf;
    if (coverOf == null) {
      return FushiIcon(
        statSessionIcon(s),
        size: 18,
        color: colors.onSurfaceVariant,
      );
    }
    return buildStatCoverSlot(
      context,
      icon: statSessionIcon(s),
      source: s.isVideo
          ? StatSourceKind.video
          : s.isGame
          ? StatSourceKind.game
          : StatSourceKind.book,
      cover: coverOf(s),
      width: kStatSessionCoverWidth,
    );
  }

  /// 行标题：命中合集时在条目名上方挂合集小标签（与「按书 / 按视频」tile
  /// 同一 [buildStatCollectionLabel] 视觉），未命中只有条目名。
  Widget _buildTitle(BuildContext context, StudySession s) {
    final String? collection = _collectionOf(s);
    final Text title = Text(_titleOf(s));
    if (collection == null) return title;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[buildStatCollectionLabel(context, collection), title],
    );
  }

  String _titleOf(StudySession s) {
    final String title = widget.titleOf(s);
    return title.isEmpty ? s.mediaKey : title;
  }

  /// 合集名，空串按「无合集」处理（解析器可能给出空名合集）。
  String? _collectionOf(StudySession s) {
    final String? name = widget.collectionOf?.call(s);
    return name == null || name.isEmpty ? null : name;
  }

  /// 确认框是纯文本单行，合集名走 ' - ' 前缀（[collectionQualifiedTitle] 同口径）。
  String _confirmName(StudySession s) {
    final String? collection = _collectionOf(s);
    final String title = _titleOf(s);
    return collection == null ? title : '$collection - $title';
  }

  Future<void> _edit(StudySession s) async {
    final StudySessionEdit? edit = await showStatSessionEditDialog(
      context,
      itemTitle: _confirmName(s),
      startAt: s.startAt,
      chars: s.chars,
    );
    if (edit == null || !mounted) return;
    await widget.onEdit(s, edit);
  }

  Future<void> _confirmAndDelete(StudySession s) async {
    final bool confirmed = await confirmDeleteStatistics(
      context,
      '${_confirmName(s)}\n${formatStatSessionRange(s.startAt, s.endAt)}',
      message: t.stat_session_delete_message,
    );
    if (!confirmed || !mounted) return;
    await widget.onDelete(s);
  }
}

/// 全部会话 / 某媒体的会话 sheet。写入回调须等页面重聚合完成，随后再读同一范围。
///
/// 与页面内区块用的是同一个 [StatSessionList]，所以「每条都能改、能删、能一次清光」
/// 在这里和在区块里逐字节同形——用户 2026-09-10「所有会话都要可编辑」指的正是
/// 「全部会话」这一屏也算数。
Future<void> showStatSessionsSheet(
  BuildContext context, {
  required String title,
  required StatSessionSource readSessions,
  required StatSessionTitleOf titleOf,
  required Future<void> Function(StudySession session) onDelete,
  required StatSessionEditOf onEdit,
  required StatSessionClearAll onClearAll,
  StatSessionCollectionOf? collectionOf,
  StatSessionCoverOf? coverOf,
}) async {
  final List<StudySession>? initial = readSessions();
  if (initial == null) return;
  List<StudySession> sessions = initial;
  bool saving = false;
  // 移动端底部 sheet、桌面端居中对话框（[showStatDetailSurface]）。
  await showStatDetailSurface(
    context,
    builder: (BuildContext _) => StatefulBuilder(
      builder: (BuildContext sheetContext, StateSetter setSheetState) {
        // 重聚合期间不允许旧行再次提交。成功后一次替换表头、清空目标与列表。
        Future<void> mutate(Future<void> Function() write) async {
          if (saving) return;
          setSheetState(() => saving = true);
          try {
            await write();
            if (!sheetContext.mounted) return;
            final List<StudySession>? refreshed = readSessions();
            if (refreshed == null) {
              if (ModalRoute.of(sheetContext)?.isCurrent ?? false) {
                Navigator.of(sheetContext).pop();
              }
              return;
            }
            sessions = refreshed;
          } finally {
            if (sheetContext.mounted) setSheetState(() => saving = false);
          }
        }

        final FushiDesignTokens tokens = FushiDesignTokens.of(sheetContext);
        final double pad = tokens.spacing.card;
        // 懒加载（反馈 bXmmmN1vLZ，见 [StatSessionList] 文档）：会话行是
        // [SliverList]，只建视口内的行。shrinkWrap：会话少时 sheet 按内容高度收拢，
        // 多时由 statSheetHeightCap / 桌面对话框的高度上限截住、在内部滚动——
        // shrinkWrap 的视口照样只布局到上限为止，不会退化成全量建。
        return AbsorbPointer(
          absorbing: saving,
          child: SafeArea(
            child: CustomScrollView(
              shrinkWrap: true,
              slivers: <Widget>[
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    pad,
                    pad,
                    pad,
                    sessions.isEmpty ? pad : 0,
                  ),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        StatSheetHeader(
                          title: title,
                          subtitle: t.stat_sessions_count(n: sessions.length),
                          trailing: sessions.isEmpty
                              ? null
                              : _StatSessionsClearAllButton(
                                  sessions: sessions,
                                  onClearAll: (List<StudySession> batch) =>
                                      mutate(() async {
                                        await onClearAll(batch);
                                        if (sheetContext.mounted) {
                                          Navigator.of(sheetContext).pop();
                                        }
                                      }),
                                ),
                        ),
                        SizedBox(height: tokens.spacing.gap),
                        if (sessions.isEmpty)
                          Text(
                            t.stat_sessions_empty,
                            style: tokens.type.metadata,
                          ),
                      ],
                    ),
                  ),
                ),
                if (sessions.isNotEmpty)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(pad, 0, pad, pad),
                    sliver: StatSessionList(
                      sessions: sessions,
                      titleOf: titleOf,
                      collectionOf: collectionOf,
                      coverOf: coverOf,
                      onDelete: (StudySession s) => mutate(() => onDelete(s)),
                      onEdit: (StudySession s, StudySessionEdit edit) =>
                          mutate(() => onEdit(s, edit)),
                      staggered: true,
                      sliver: true,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
