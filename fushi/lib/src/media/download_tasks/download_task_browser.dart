import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/download_tasks/apple/apple_download_task_slice.dart';
import 'package:fushi/src/media/download_tasks/download_batch.dart';
import 'package:fushi/src/media/download_tasks/download_batch_failures_dialog.dart';
import 'package:fushi/src/media/download_tasks/download_task_card.dart';
import 'package:fushi/src/media/download_tasks/download_task_clear_completed_confirm.dart';
import 'package:fushi/src/media/download_tasks/download_task_delete_confirm.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/download_tasks/download_task_groups.dart';
import 'package:fushi/src/pages/shared/fushi_header_search_keys.dart'
    show FushiSearchFocusKeys;
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart'
    show isEinkTheme, isGlassDesign;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/batch_action_bar.dart';
import 'package:fushi/src/utils/components/browse_rail.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeInset;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_feedback.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart'
    show FushiRoleColors;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart'
    show FushiButtonSize;
import 'package:fushi/src/utils/components/glass/fushi_glass_bars.dart'
    show FushiShellTitleScope;
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

export 'package:fushi/src/media/download_tasks/download_task_groups.dart';

part 'download_task_toolbar.part.dart';

/// 本页内容区至少这么宽，详情画成列表右侧的面板；再窄推整页。
const double kDownloadDetailPanelBreakpoint = 960;

/// 面板宽与它和列表之间的空。
const double kDownloadDetailPanelWidth = 440;
const double kDownloadDetailPanelGap = 28;

/// 所有下载引擎共用的一份列表：一套筛选、一套排序、一个滚动面。
///
/// 筛选（状态 + 类型）在左栏 / chip / Apple 分段里（[BrowseRailScaffold]）；正文是
/// 搜索行（搜索 + 总速度 + 分组 + 添加任务 + 下载设置 +「⋯」）加分组列表。点一条任务
/// 打开详情：够宽时是列表右侧的面板（左栏收起，列表照常可操作），否则推整页；两处
/// 画的都是同一张 [DownloadTaskCard]，数据随列表实时刷新。
///
/// @design dual
/// Fushi / 墨水屏：组标题带下划线、行间一条分隔线；Apple：组标题在卡外、每组一张
/// inset 分组卡，行可左右滑（暂停 / 继续、删除）。
class DownloadTaskBrowser extends StatefulWidget {
  const DownloadTaskBrowser({
    required this.tasks,
    super.key,
    this.loading = false,
    this.onAddTask,
    this.onOpenSettings,
    this.onOpenDiscover,
    this.executionDeviceLabel,
    this.header,
    this.workFocus,
    this.onClearWorkFocus,
    this.onDetailPageChanged,
  });
  final List<DownloadTaskEntry> tasks;

  /// 只看某部作品的任务（发现详情页「任务」入口）。由宿主持有：宿主换一个新对象
  /// 就是「新的一次定位」，本页据此清掉会把这部作品的任务藏起来的筛选（状态段、
  /// 类型、搜索词）。筛选在界面上以一枚可清除的条显示，不偷偷过滤。
  final DownloadTaskWorkFocus? workFocus;

  /// 用户点了「显示全部任务」：宿主把 [workFocus] 置空。
  final VoidCallback? onClearWorkFocus;

  /// 列表最上方随列表一起滚动的一块（网络问题 / 下载器连不上 / 加载失败提示）。
  final Widget? header;

  /// 首个数据快照还没到：画骨架而不是「没有下载任务」。
  final bool loading;

  /// 添加任务（磁力 / 种子 / 链接）；null = 宿主不接。
  final VoidCallback? onAddTask;

  /// 去下载设置；「下载到」那一项也去这里改。
  final VoidCallback? onOpenSettings;

  /// 空状态的「去发现」；null = 不给这个按钮。
  final VoidCallback? onOpenDiscover;

  /// 新任务的执行设备：null = 本机；非 null = 已配对互联主机的名字。
  final String? executionDeviceLabel;

  /// 整页详情盖住 / 离开本页。盖住时本页的 TickerMode 会关，靠它判断「页面不可见」
  /// 而停掉实时数据的宿主要据此继续供数（详情正看着这些数据）。
  final ValueChanged<bool>? onDetailPageChanged;

  @override
  State<DownloadTaskBrowser> createState() => _DownloadTaskBrowserState();
}

class _DownloadTaskBrowserState extends State<DownloadTaskBrowser>
    with StateResourceScope<DownloadTaskBrowser> {
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode();

  /// 窄屏的搜索行只在用到时展开；宽屏恒在。
  bool _searchOpen = false;

  /// null = 全部类型。
  DownloadTaskKindFilter? _kindFilter;
  DownloadTaskStatusFilter _statusFilter = DownloadTaskStatusFilter.all;
  DownloadTaskSort _sort = DownloadTaskSort.created;
  DownloadTaskGrouping _grouping = DownloadTaskGrouping.status;
  bool _reverse = false;
  bool _collapseAll = false;
  final Map<String, bool> _expandedGroups = <String, bool>{};
  bool _selectionMode = false;

  /// 整批执行中：期间禁掉全部批量按钮。没有这道锁，连点两下就是整批跑两遍
  /// （同一 hash 被 addTorrent 两次 / 对已删条目再删一遍），也把 runDownloadTaskBatch
  /// 的串行保证在整批层面破掉了。
  bool _batchRunning = false;

  /// 选中的任务 id。可见集合会随筛选 / 刷新变化，所以每次真正执行前都拿当前
  /// 可见列表与它取交集（见 [_selectedVisible]）——不这么做，批量动作会作用在
  /// 用户已经看不见、甚至已经不存在的条目上。
  final Set<String> _selectedIds = <String>{};

  // ───────────── 详情 ─────────────

  /// 详情正开着的任务（面板或整页）。
  String? _openId;

  /// 此刻的宽度放得下面板（每次布局时更新）。
  bool _panelFits = false;

  /// 窗口宽度比本页内容区多出来的部分（主导航栏等），每次布局时更新。
  double _chromeWidth = 0;

  /// 整页详情的路由；null = 没推整页。
  Route<void>? _detailRoute;

  /// 喂给整页详情的当前条目：列表每次刷新后在帧后更新（那棵子树不是本页的后代，
  /// 不能在本页 build 途中通知它）。
  final ValueNotifier<DownloadTaskEntry?> _pageEntry =
      ValueNotifier<DownloadTaskEntry?>(null);

  DownloadTaskEntry? _entryOf(String? id) => id == null
      ? null
      : widget.tasks
            .where((DownloadTaskEntry task) => task.id == id)
            .firstOrNull;

  @override
  void initState() {
    super.initState();
    listenTo(_searchFocus, _onSearchFocusChanged);
  }

  /// Ctrl+F 把焦点给了收着的搜索框：展开它。
  void _onSearchFocusChanged() {
    if (_searchFocus.hasFocus && !_searchOpen) {
      setState(() => _searchOpen = true);
    }
  }

  @override
  void didUpdateWidget(DownloadTaskBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    final DownloadTaskWorkFocus? focus = widget.workFocus;
    if (focus != null && !identical(focus, oldWidget.workFocus)) {
      // 一次新的定位要看到这部作品的**全部**任务（含已完成 / 出错 / 已取消）：
      // 之前留下的状态段、类型和搜索词会把其中一部分藏掉，让用户以为任务丢了。
      _statusFilter = DownloadTaskStatusFilter.all;
      _kindFilter = null;
      _search.clear();
      // 所在分组展开：列表里只剩这部作品，折叠着等于什么都没定位到。之后用户
      // 再折叠 / 全部折叠照常生效。
      _collapseAll = false;
      _expandedGroups.clear();
    }
    if (_openId != null) {
      final DownloadTaskEntry? entry = _entryOf(_openId);
      if (entry == null) {
        // 任务被删了 / 移出了列表：面板跟着收，整页弹出。
        _openId = null;
        _removeDetailRoute();
      } else if (_detailRoute != null) {
        schedulePostFrame((_) {
          if (_openId == entry.id) _pageEntry.value = entry;
        });
      }
    }
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    final Route<void>? route = _detailRoute;
    _detailRoute = null;
    if (route == null) {
      _pageEntry.dispose();
    } else {
      // 本页先没了：它推的整页详情没有数据来源了，一起收。dispose 期间不能动
      // Navigator，等这一帧收尾。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (route.isActive) route.navigator?.removeRoute(route);
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _pageEntry.dispose(),
        );
      });
    }
    super.dispose();
  }

  void _openDetail(String id) {
    if (_openId == id && _panelFits) {
      _closeDetail();
      return;
    }
    setState(() => _openId = id);
    if (!_panelFits) _pushDetailPage();
  }

  void _closeDetail() {
    if (_openId == null) return;
    setState(() => _openId = null);
    _removeDetailRoute();
  }

  void _pushDetailPage() {
    final DownloadTaskEntry? entry = _entryOf(_openId);
    if (entry == null || _detailRoute != null) return;
    _pageEntry.value = entry;
    final Route<void> route = adaptivePageRoute<void>(
      context: context,
      builder: (BuildContext context) => _DownloadTaskDetailPage(
        entry: _pageEntry,
        fallbackOf: _fallbackFor,
        onWindowWidth: _handlePageWindowWidth,
      ),
    );
    _detailRoute = route;
    widget.onDetailPageChanged?.call(true);
    unawaited(
      Navigator.of(context).push<void>(route).whenComplete(() {
        if (!identical(_detailRoute, route)) return;
        _detailRoute = null;
        if (!mounted) return;
        widget.onDetailPageChanged?.call(false);
        // 窗口变宽转成面板时详情还开着；用户自己返回则关掉。
        setState(() {
          if (!_panelFits) _openId = null;
        });
      }),
    );
  }

  void _removeDetailRoute() {
    final Route<void>? route = _detailRoute;
    if (route == null) return;
    _detailRoute = null;
    schedulePostFrame((_) {
      widget.onDetailPageChanged?.call(false);
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  /// 整页详情盖着时本页在不透明路由下面，不再布局，[_syncDetailHost] 看不到窗口
  /// 变宽；由整页把窗口宽度报上来。放得下面板就先收掉整页，本页随即重新布局，
  /// 由它按真实宽度决定画面板还是再推回整页（此时 [_chromeWidth] 也已更新）。
  void _handlePageWindowWidth(double windowWidth) {
    if (windowWidth - _chromeWidth < kDownloadDetailPanelBreakpoint) return;
    final Route<void>? route = _detailRoute;
    if (route == null) return;
    // 已经在帧后：当场收，不再排一次帧后（没有下一帧时它不会跑）。
    _detailRoute = null;
    widget.onDetailPageChanged?.call(false);
    if (route.isActive) route.navigator?.removeRoute(route);
  }

  /// 按当前宽度把开着的详情放进对应的容器：放得下画面板，放不下推整页。
  void _syncDetailHost({
    required double windowWidth,
    required double contentWidth,
  }) {
    // 整页盖着时这里会拿新窗口宽度配上旧约束重建一次，那一次的差值不作数。
    if (_detailRoute == null) _chromeWidth = windowWidth - contentWidth;
    _panelFits = contentWidth >= kDownloadDetailPanelBreakpoint;
    if (_openId == null || _panelFits == (_detailRoute == null)) return;
    schedulePostFrame((_) {
      if (_openId == null) return;
      if (_panelFits) {
        _removeDetailRoute();
      } else if (_detailRoute == null) {
        // 页签不在屏上时不凭空推一页出来，下次再点开。
        if (TickerMode.valuesOf(context).enabled) {
          _pushDetailPage();
        } else {
          setState(() => _openId = null);
        }
      }
    });
  }

  /// 从条目的动作槽位派生的通用动作（见 [DownloadTaskFallbackActions]）。
  DownloadTaskFallbackActions _fallbackFor(DownloadTaskEntry task) {
    DownloadTaskMenuAction? of(
      DownloadBatchAction action,
      IconData icon,
      String label, {
      bool destructive = false,
    }) {
      if (downloadTaskBatchCallable(task, action) == null) return null;
      return DownloadTaskMenuAction(
        id: action.name,
        icon: icon,
        label: label,
        destructive: destructive,
        onSelected: () => unawaited(
          action == DownloadBatchAction.delete
              ? _confirmDelete(<DownloadTaskEntry>[task])
              : _runBatchOn(<DownloadTaskEntry>[task], action),
        ),
      );
    }

    final List<DownloadTaskMenuAction> transport = <DownloadTaskMenuAction>[
      ?of(DownloadBatchAction.pause, FushiIcons.pause, t.download_task_pause),
      ?of(DownloadBatchAction.resume, FushiIcons.play, t.download_task_resume),
      ?of(DownloadBatchAction.retry, FushiIcons.refresh, t.retry),
    ];
    final DownloadTaskMenuAction? cancel = of(
      DownloadBatchAction.cancel,
      FushiIcons.close,
      t.dialog_cancel,
    );
    // 不能暂停的来源（直链、转录……）：行尾主操作就是取消，不藏进菜单。
    return DownloadTaskFallbackActions(
      transport: transport.isEmpty
          ? <DownloadTaskMenuAction>[?cancel]
          : transport,
      manage: <DownloadTaskMenuAction>[
        if (transport.isNotEmpty) ?cancel,
        ?of(
          DownloadBatchAction.clear,
          FushiIcons.remove,
          t.download_batch_clear,
        ),
        ?of(
          DownloadBatchAction.delete,
          FushiIcons.delete,
          t.download_task_delete,
          destructive: true,
        ),
      ],
    );
  }

  /// 给搜索行（part 里的 extension）用的 setState 入口。
  void _update(VoidCallback fn) => setState(fn);

  bool _groupExpanded(String key) => _expandedGroups[key] ?? !_collapseAll;

  Widget _buildWorkFocusBar(DownloadTaskWorkFocus focus) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Material(
      key: const ValueKey<String>('download-task-work-focus'),
      color: cs.secondaryContainer,
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 16, end: 4),
        child: Row(
          children: <Widget>[
            FushiIcon(
              FushiIcons.filterList,
              size: 18,
              color: cs.onSecondaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                t.download_task_work_focus_label(title: focus.title),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: context.fushiType.labelLarge.copyWith(
                  color: cs.onSecondaryContainer,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${widget.tasks.where(focus.matches).length} / '
              '${widget.tasks.length}',
              style: context.fushiType.labelLarge.tabular.copyWith(
                color: cs.onSecondaryContainer,
              ),
            ),
            if (widget.onClearWorkFocus != null)
              FushiIconButton(
                key: const ValueKey<String>('download-task-work-focus-clear'),
                tooltip: t.download_task_work_focus_clear,
                icon: FushiIcons.close,
                enabledColor: cs.onSecondaryContainer,
                onTap: widget.onClearWorkFocus,
              ),
          ],
        ),
      ),
    );
  }

  /// 选中集与**屏幕上真正渲染出来的行**的交集，按渲染顺序排列。
  ///
  /// 传进来的必须是 rows 里的 entry（见 build 末尾的 `_visibleEntries`），**不是**
  /// 筛选后的全集 `visible`：分组折叠时被收起来的成员仍在 `visible` 里，拿它当域
  /// 会让「全选 → 删除」把用户根本没看见的条目连同磁盘文件一起删掉——确认框写
  /// 「删除 15 个」而屏幕上只有 3 张卡。
  ///
  /// 选中集是纯 id，渲染集合会随筛选、搜索、分组折叠与后台刷新变化，所以每次都
  /// 现取交集：既避免动到用户看不见的条目，也天然剔掉已经消失的幽灵 id（任务跑完
  /// 被清出列表、直链/mokuro 的自增 id 随进程重启作废）。
  List<DownloadTaskEntry> _selectedVisible(List<DownloadTaskEntry> rendered) {
    return rendered
        .where((DownloadTaskEntry task) => _selectedIds.contains(task.id))
        .toList();
  }

  void _exitSelection() {
    setState(() {
      _selectionMode = false;
      _selectedIds.clear();
    });
  }

  void _toggleTask(String id) {
    setState(() {
      if (!_selectedIds.remove(id)) _selectedIds.add(id);
    });
  }

  /// 批量执行一个动作（目标集已定死）。
  ///
  /// [targets] 由调用方在**任何 await 之前**取好并定死：执行期间列表会因后台刷新
  /// 重建，跨 await 两侧各求一次交集会让「确认框里的 N」和「真正动过的条目」对不上。
  Future<void> _runBatchOn(
    List<DownloadTaskEntry> targets,
    DownloadBatchAction action, {
    bool deleteFiles = false,
  }) async {
    if (targets.isEmpty || _batchRunning) return;
    setState(() => _batchRunning = true);
    DownloadBatchOutcome outcome = const DownloadBatchOutcome();
    try {
      outcome = await runDownloadTaskBatch(
        tasks: targets,
        action: action,
        deleteFiles: deleteFiles,
        // 失败条目只在计数里体现是不够的：没有 stack trace 就没法查根因。
        onError: (Object error, StackTrace stackTrace) => debugPrint(
          '[fushi-downloads] batch ${action.name} failed: $error\n$stackTrace',
        ),
      );
    } finally {
      if (mounted) setState(() => _batchRunning = false);
    }
    if (!mounted) return;
    setState(() {
      // 已处理的条目退出选中：留着会让下一次批量重复作用在它们身上。
      for (final DownloadTaskEntry task in targets) {
        _selectedIds.remove(task.id);
      }
      _pruneSelection();
    });
    final String message = describeDownloadBatchOutcome(outcome);
    if (message.isEmpty) return;
    final List<DownloadBatchFailedTask> failures = outcome.failures;
    ScaffoldMessenger.of(context).showSnackBar(
      FushiSnackBar(
        content: Text(message),
        // 只有个数用户没法判断是哪条、为什么失败（BUG-5212）。
        action: failures.isEmpty
            ? null
            : SnackBarAction(
                key: const ValueKey<String>('download_batch_failed_details'),
                label: t.download_batch_failed_details,
                onPressed: () {
                  if (!mounted) return;
                  unawaited(showDownloadBatchFailuresDialog(context, failures));
                },
              ),
      ),
    );
  }

  /// 剔掉选中集里已经不存在的 id，并在真的空了之后退出选择态。
  ///
  /// 判据用**任务全集**而不是当前渲染集：被搜索或折叠暂时藏起来的选中项还活着，
  /// 拿渲染集判会让批量栏卡在「已选 0」——全部按钮禁用、看着像卡死，清空搜索后
  /// 那几条又带着选中态冒出来。
  void _pruneSelection() {
    final Set<String> alive = <String>{
      for (final DownloadTaskEntry task in widget.tasks) task.id,
    };
    _selectedIds.removeWhere((String id) => !alive.contains(id));
    if (_selectedIds.isEmpty) _selectionMode = false;
  }

  /// 批量删除：整批只问一次「要不要连文件一起删」。
  ///
  /// 目标集在弹确认框**之前**就定死并一路带到执行：确认框可能停留好几秒，期间
  /// 后台轮询会重建列表，跨 await 重算一次交集会让确认框里的 N 与实际删除量对不上，
  /// 甚至对已经消失的条目调 delete。
  Future<void> _confirmBatchDelete(List<DownloadTaskEntry> rendered) =>
      _confirmDelete(List<DownloadTaskEntry>.of(_selectedVisible(rendered)));

  /// 删除一个已定死的目标集（多选批量 / 整组删除共用）：整批只问一次「要不要连
  /// 文件一起删」。确认框里的 N 就是 [targets] 的条数。
  Future<void> _confirmDelete(List<DownloadTaskEntry> targets) async {
    if (targets.isEmpty || _batchRunning) return;
    // 「同时删除文件」只在选中集里真有条目兑现得了时才摆出来——mokuro / 直链
    // 只能把条目移出列表，勾了也删不掉盘上的东西（与单条删除确认框同一纪律）。
    final bool offerDeleteFiles = targets.any(
      (DownloadTaskEntry task) => task.actions.deletesFiles,
    );
    final bool? deleteFiles = await showDownloadTaskDeleteConfirm(
      context,
      title: '',
      message: t.download_batch_delete_confirm(n: targets.length),
      keySuffix: 'batch',
      offerDeleteFiles: offerDeleteFiles,
    );
    if (deleteFiles == null || !mounted) return;
    await _runBatchOn(
      targets,
      DownloadBatchAction.delete,
      deleteFiles: deleteFiles,
    );
  }

  /// 「清除已完成」：只处理**屏幕上真正渲染出来的**已完成任务，弹一次确认框问
  /// 要不要连已下载文件一起删（默认不勾，只移出列表、行为与旧版一致）。
  ///
  /// 目标集在弹框之前定死（理由同 [_confirmDelete]）。不勾时没有「只清记录」
  /// 能力的来源（video job、扩展源成品）保持不动、计入「未处理」——拿它们的
  /// delete 冒充清除会联动删库行、摘种子。
  Future<void> _confirmClearCompleted(List<DownloadTaskEntry> rendered) async {
    if (_batchRunning) return;
    final List<DownloadTaskEntry> targets = selectCompletedDownloadTasks(
      rendered,
    );
    if (!canClearCompletedDownloadTasks(targets)) return;
    final bool? deleteFiles = await showDownloadClearCompletedConfirm(
      context,
      tasks: targets,
    );
    if (deleteFiles == null || !mounted || _batchRunning) return;
    setState(() => _batchRunning = true);
    DownloadClearCompletedOutcome outcome =
        const DownloadClearCompletedOutcome();
    try {
      outcome = await runDownloadClearCompleted(
        tasks: targets,
        deleteFiles: deleteFiles,
        onError: (Object error, StackTrace stackTrace) => debugPrint(
          '[fushi-downloads] clear completed failed: $error\n$stackTrace',
        ),
      );
    } finally {
      if (mounted) setState(() => _batchRunning = false);
    }
    if (!mounted) return;
    setState(_pruneSelection);
    final String message = describeDownloadClearCompletedOutcome(outcome);
    if (message.isEmpty) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(FushiSnackBar(content: Text(message)));
  }

  /// 选择态下的一行：勾选框 + 原卡片，整行点按翻转选中。
  ///
  /// 卡片里的重试 / 删除是真正可聚焦的按钮，光挡指针的话手柄 / 键盘用户方向键仍会
  /// 走进去，按 Enter 直接删任务——「想勾第三条变成把第三条删了」，所以焦点也挡。
  Widget _selectableRow(DownloadTaskEntry task, Widget card) {
    final bool selected = _selectedIds.contains(task.id);
    return Semantics(
      checked: selected,
      child: FushiAppleRow(
        key: ValueKey<String>('download-entry-select-${task.id}'),
        onTap: () => _toggleTask(task.id),
        child: Row(
          children: <Widget>[
            // 纯展示：点按 / 焦点 / 语义都由整行承担。
            ExcludeSemantics(
              child: ExcludeFocus(
                child: IgnorePointer(
                  child: FushiCheckbox(
                    value: selected,
                    onChanged: (bool? _) {},
                  ),
                ),
              ),
            ),
            Expanded(
              child: ExcludeFocus(child: IgnorePointer(child: card)),
            ),
          ],
        ),
      ),
    );
  }

  /// 底部批量操作栏。动作按钮按「选中集里有几条真支持它」决定可用态。
  ///
  /// [rendered] 必须是屏幕上真正渲染出来的行（rows 里的 entry），不是筛选后的
  /// 全集——分组折叠时被收起来的成员不该被「全选」卷进来。
  Widget _buildBatchBar(List<DownloadTaskEntry> rendered) {
    final List<DownloadTaskEntry> selected = _selectedVisible(rendered);
    final ThemeData theme = Theme.of(context);
    Widget action({
      required String id,
      required IconData icon,
      required String tooltip,
      required DownloadBatchAction batchAction,
      VoidCallback? onTap,
      Color? enabledColor,
    }) {
      final bool enabled =
          !_batchRunning &&
          countDownloadTasksSupporting(selected, batchAction) > 0;
      return FushiIconButton(
        key: ValueKey<String>('download-batch-$id'),
        enabled: enabled,
        tooltip: tooltip,
        icon: icon,
        enabledColor: enabledColor,
        onTap:
            onTap ??
            () => unawaited(
              _runBatchOn(List<DownloadTaskEntry>.of(selected), batchAction),
            ),
      );
    }

    return BatchActionBar(
      selectedCount: selected.length,
      onSelectAll: () => setState(
        () => _selectedIds.addAll(
          rendered.map((DownloadTaskEntry task) => task.id),
        ),
      ),
      onInvertSelection: () => setState(() {
        final Set<String> next = <String>{
          for (final DownloadTaskEntry task in rendered)
            if (!_selectedIds.contains(task.id)) task.id,
        };
        _selectedIds
          ..clear()
          ..addAll(next);
      }),
      actions: <Widget>[
        action(
          id: 'resume',
          icon: FushiIcons.play,
          tooltip: t.download_task_resume,
          batchAction: DownloadBatchAction.resume,
        ),
        action(
          id: 'pause',
          icon: FushiIcons.pause,
          tooltip: t.download_task_pause,
          batchAction: DownloadBatchAction.pause,
        ),
        action(
          id: 'retry',
          icon: FushiIcons.refresh,
          tooltip: t.retry,
          batchAction: DownloadBatchAction.retry,
        ),
        action(
          id: 'cancel',
          icon: FushiIcons.close,
          tooltip: t.dialog_cancel,
          batchAction: DownloadBatchAction.cancel,
        ),
        action(
          id: 'clear',
          icon: Icons.playlist_remove,
          // 多选里的「清除」作用于用户亲手选中的条目（来源只给终态条目开 clear，
          // 含失败 / 已取消），不是「清除已完成」：文案按真实范围写。
          tooltip: t.download_batch_clear,
          batchAction: DownloadBatchAction.clear,
        ),
        action(
          id: 'delete',
          icon: FushiIcons.delete,
          tooltip: t.download_task_delete,
          batchAction: DownloadBatchAction.delete,
          enabledColor: theme.colorScheme.error,
          onTap: () => unawaited(_confirmBatchDelete(rendered)),
        ),
      ],
    );
  }

  String _sortLabel(DownloadTaskSort value) => switch (value) {
    DownloadTaskSort.created => t.download_task_sort_created,
    DownloadTaskSort.title => t.sort_title,
    DownloadTaskSort.progress => t.download_task_sort_progress,
    DownloadTaskSort.status => t.download_task_sort_status,
  };

  String _groupLabel(DownloadTaskGrouping value) => switch (value) {
    DownloadTaskGrouping.none => t.download_task_group_none,
    DownloadTaskGrouping.collection => t.download_task_group_collection,
    DownloadTaskGrouping.kind => t.download_task_group_kind,
    DownloadTaskGrouping.status => t.download_task_group_status,
  };

  String _groupKey(DownloadTaskEntry task) => switch (_grouping) {
    DownloadTaskGrouping.none => '',
    DownloadTaskGrouping.collection => task.collectionKey ?? 'unassigned',
    DownloadTaskGrouping.kind => task.kind.name,
    DownloadTaskGrouping.status => downloadTaskBucketOf(task).name,
  };

  String _groupTitle(DownloadTaskEntry task) => switch (_grouping) {
    DownloadTaskGrouping.none => '',
    DownloadTaskGrouping.collection =>
      task.collectionKey == null
          ? t.download_task_collection_unassigned
          : task.collectionTitle ?? task.title,
    DownloadTaskGrouping.kind => downloadTaskKindLabel(task.kind),
    DownloadTaskGrouping.status => downloadTaskBucketLabel(
      downloadTaskBucketOf(task),
    ),
  };

  /// 「全部暂停 / 全部继续」：对**全部**任务（不只当前筛选）执行，走与多选批量
  /// 同一个串行执行器——逐条 fire-and-forget 会把几十条暂停变成并发打同一后端。
  VoidCallback? _allAction(DownloadBatchAction action) {
    if (_batchRunning ||
        countDownloadTasksSupporting(widget.tasks, action) == 0) {
      return null;
    }
    return () => unawaited(
      _runBatchOn(List<DownloadTaskEntry>.of(widget.tasks), action),
    );
  }

  /// 左栏条目：状态（各带条数，「需要处理」带「重试」）+ 类型（只列有任务的；再点一次
  /// 选中的类型 = 全部类型）。[matched] 是作品定位 / 搜索之后、两种筛选之前的任务；
  /// 每一组的计数都按另一组此刻的筛选算。
  List<BrowseRailSection> _railSections(List<DownloadTaskEntry> matched) {
    final DownloadTaskKindFilter? kind = _kindFilter;
    final List<DownloadTaskEntry> inKind = kind == null
        ? matched
        : matched.where(kind.matches).toList();
    final List<DownloadTaskEntry> inStatus = matched
        .where(
          (DownloadTaskEntry task) =>
              downloadTaskMatchesStatusFilter(task, _statusFilter),
        )
        .toList();
    final List<DownloadTaskEntry> retryable = inKind
        .where(
          (DownloadTaskEntry task) =>
              task.status == DownloadTaskStatus.attention &&
              task.actions.retry != null,
        )
        .toList();
    return <BrowseRailSection>[
      BrowseRailSection(
        id: 'status',
        title: t.browse_rail_status,
        items: <BrowseRailItem>[
          for (final DownloadTaskStatusFilter filter
              in DownloadTaskStatusFilter.values)
            BrowseRailItem(
              id: 'status-${filter.name}',
              title: downloadTaskStatusFilterLabel(filter),
              icon: downloadTaskStatusFilterIcon(filter),
              count: inKind
                  .where(
                    (DownloadTaskEntry task) =>
                        downloadTaskMatchesStatusFilter(task, filter),
                  )
                  .length,
              selected: _statusFilter == filter,
              onSelect: () => setState(() => _statusFilter = filter),
              action:
                  filter == DownloadTaskStatusFilter.attention &&
                      retryable.isNotEmpty &&
                      !_batchRunning
                  ? BrowseRailItemAction.text(
                      label: t.retry,
                      onTap: () => unawaited(
                        _runBatchOn(retryable, DownloadBatchAction.retry),
                      ),
                    )
                  : null,
            ),
        ],
      ),
      BrowseRailSection(
        id: 'kind',
        title: t.download_task_kind_label,
        independent: true,
        items: <BrowseRailItem>[
          for (final DownloadTaskKindFilter filter
              in DownloadTaskKindFilter.values)
            if (filter == kind || widget.tasks.any(filter.matches))
              BrowseRailItem(
                id: 'kind-${filter.name}',
                title: downloadTaskKindFilterLabel(filter),
                icon: downloadTaskKindFilterIcon(filter),
                count: inStatus.where(filter.matches).length,
                selected: filter == kind,
                onSelect: () => setState(
                  () => _kindFilter = _kindFilter == filter ? null : filter,
                ),
              ),
        ],
      ),
    ];
  }

  // ───────────── 分组 ─────────────

  /// 组标题右侧的文字动作：要处理的整组重试、在跑的全部暂停、停着的全部继续、
  /// 做完的清掉记录。只作用于这一组。
  (String label, VoidCallback onTap)? _groupAction(
    List<DownloadTaskEntry> group,
  ) {
    if (_grouping != DownloadTaskGrouping.status ||
        _selectionMode ||
        _batchRunning) {
      return null;
    }
    (String, VoidCallback)? batch(DownloadBatchAction action, String label) =>
        countDownloadTasksSupporting(group, action) == 0
        ? null
        : (
            label,
            () => unawaited(
              _runBatchOn(<DownloadTaskEntry>[
                for (final DownloadTaskEntry task in group)
                  if (downloadTaskBatchCallable(task, action) != null) task,
              ], action),
            ),
          );
    return switch (downloadTaskBucketOf(group.first)) {
      DownloadTaskBucket.attention => batch(DownloadBatchAction.retry, t.retry),
      DownloadTaskBucket.active => batch(
        DownloadBatchAction.pause,
        t.download_pause_all,
      ),
      DownloadTaskBucket.waiting =>
        batch(DownloadBatchAction.resume, t.download_resume_all) ??
            batch(DownloadBatchAction.pause, t.download_pause_all),
      DownloadTaskBucket.completed =>
        canClearCompletedDownloadTasks(selectCompletedDownloadTasks(group))
            ? (
                t.download_task_clear_records,
                () => unawaited(
                  _confirmClearCompleted(List<DownloadTaskEntry>.of(group)),
                ),
              )
            : null,
    };
  }

  Widget _buildGroupHeader(MapEntry<String, List<DownloadTaskEntry>> group) {
    final String key = '${_grouping.name}:${group.key}';
    final bool expanded = _groupExpanded(key);
    final bool apple = isGlassDesign(context);
    final FushiRoleColors roles = FushiRoleColors.of(context);
    final (String, VoidCallback)? action = _groupAction(group.value);
    final bool summarized = _grouping != DownloadTaskGrouping.status;
    final List<DownloadTaskEntry> deletable = <DownloadTaskEntry>[
      if (summarized && !_selectionMode)
        for (final DownloadTaskEntry task in group.value)
          if (downloadTaskBatchCallable(task, DownloadBatchAction.delete) !=
              null)
            task,
    ];
    final double inset = apple
        ? FushiAppleMetrics.of(context).rowHorizontal
        : kDownloadTaskRowInset;
    final Widget title = Row(
      children: <Widget>[
        Flexible(
          child: Text(
            _groupTitle(group.value.first),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.fushiType.titleMediumEmphasized,
          ),
        ),
        const SizedBox(width: 4),
        AnimatedRotation(
          turns: expanded ? 0 : -0.25,
          duration: fushiMotionDuration(context, FushiMotion.short),
          curve: FushiMotion.standard,
          child: FushiIcon(
            FushiIcons.expandMore,
            size: 18,
            color: roles.tertiaryLabel,
          ),
        ),
        if (!expanded && !summarized) ...<Widget>[
          const SizedBox(width: 6),
          Text(
            '${group.value.length}',
            style: context.fushiType.labelLarge.tabular.copyWith(
              color: roles.secondaryLabel,
            ),
          ),
        ],
      ],
    );
    return Padding(
      padding: EdgeInsets.only(top: apple ? 22 : 20, bottom: apple ? 6 : 0),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          // 窄屏（或字号放大）放不下「标题 + 汇总 + 删除」一行：汇总另起一行。
          final double scale = MediaQuery.textScalerOf(context).scale(1);
          final bool stacked = summarized && constraints.maxWidth < 420 * scale;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: Semantics(
                      header: true,
                      expanded: expanded,
                      child: FushiAppleRow(
                        key: ValueKey<String>('download-group-$key'),
                        borderRadius: const BorderRadius.all(
                          Radius.circular(12),
                        ),
                        onTap: () =>
                            setState(() => _expandedGroups[key] = !expanded),
                        child: Padding(
                          padding: EdgeInsetsDirectional.fromSTEB(
                            inset,
                            8,
                            8,
                            8,
                          ),
                          child: title,
                        ),
                      ),
                    ),
                  ),
                  if (summarized && !stacked)
                    ..._groupSummary(key, group.value, expanded: expanded),
                  if (action case (
                    final String label,
                    final VoidCallback onTap,
                  ))
                    FushiTextButton(
                      key: ValueKey<String>('download-group-action-$key'),
                      onPressed: onTap,
                      child: Text(label, maxLines: 1),
                    ),
                  if (deletable.isNotEmpty)
                    FushiIconButton(
                      key: ValueKey<String>('download-group-delete-$key'),
                      enabled: !_batchRunning,
                      tooltip: t.download_task_group_delete,
                      icon: FushiIcons.delete,
                      size: 20,
                      // 只交可删的成员：确认框里的 N 必须等于真会删掉的条数。
                      onTap: () => unawaited(_confirmDelete(deletable)),
                    ),
                ],
              ),
              if (stacked)
                Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(inset, 0, 8, 8),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: _groupSummary(
                      key,
                      group.value,
                      expanded: expanded,
                    ),
                  ),
                ),
              if (!apple)
                const FushiDividerControl(
                  height: 1,
                  indent: kDownloadTaskRowInset,
                  endIndent: kDownloadTaskRowInset,
                ),
            ],
          );
        },
      ),
    );
  }

  /// 按合集 / 类型分组时组标题右侧：整体进度、组内总速度、已完成 / 总数；折叠时多
  /// 一条细进度条（成员收起后「0 / 4」看不出跑到哪了）。
  List<Widget> _groupSummary(
    String key,
    List<DownloadTaskEntry> group, {
    required bool expanded,
  }) {
    final int completed = group
        .where(
          (DownloadTaskEntry task) =>
              task.status == DownloadTaskStatus.completed,
        )
        .length;
    final double progress = downloadGroupProgress(group);
    int down = 0;
    for (final DownloadTaskEntry task in group) {
      down += task.downRateBps ?? 0;
    }
    final TextStyle style = context.fushiType.labelLarge.tabular.copyWith(
      color: FushiRoleColors.of(context).secondaryLabel,
    );
    return <Widget>[
      if (!expanded && progress < 1) ...<Widget>[
        SizedBox(
          width: 72,
          child: FushiLinearProgressIndicator(
            key: ValueKey<String>('download-group-progress-$key'),
            value: progress,
            minHeight: 4,
            wavy: false,
          ),
        ),
        const SizedBox(width: 10),
      ],
      Text('${(progress * 100).round()}%', style: style),
      if (down > 0) ...<Widget>[
        const SizedBox(width: 12),
        Text('↓ ${FushiByteFormat.speed(down.toDouble())}', style: style),
      ],
      const SizedBox(width: 12),
      Text('$completed / ${group.length}', style: style),
      const SizedBox(width: 8),
    ];
  }

  // ───────────── 行 ─────────────

  AppleDownloadSwipeAction? _leadingSwipe(DownloadTaskEntry task) {
    if (_selectionMode) return null;
    for (final (DownloadBatchAction action, IconData icon, String label)
        in <(DownloadBatchAction, IconData, String)>[
          (DownloadBatchAction.pause, FushiIcons.pause, t.download_task_pause),
          (DownloadBatchAction.resume, FushiIcons.play, t.download_task_resume),
        ]) {
      if (downloadTaskBatchCallable(task, action) == null) continue;
      return AppleDownloadSwipeAction(
        icon: icon,
        label: label,
        onTriggered: () =>
            unawaited(_runBatchOn(<DownloadTaskEntry>[task], action)),
      );
    }
    return null;
  }

  AppleDownloadSwipeAction? _trailingSwipe(DownloadTaskEntry task) {
    if (_selectionMode ||
        downloadTaskBatchCallable(task, DownloadBatchAction.delete) == null) {
      return null;
    }
    return AppleDownloadSwipeAction(
      icon: FushiIcons.delete,
      label: t.download_task_delete,
      destructive: true,
      onTriggered: () => unawaited(_confirmDelete(<DownloadTaskEntry>[task])),
    );
  }

  Widget _buildTaskRow(
    DownloadTaskEntry task,
    int index,
    int count,
    DownloadTaskColumns columns,
  ) {
    final Widget card = DownloadTaskCardScope(
      columns: columns,
      selected: !_selectionMode && task.id == _openId,
      onOpen: _selectionMode ? null : () => _openDetail(task.id),
      fallback: _fallbackFor(task),
      child: Builder(builder: task.builder),
    );
    final Widget row = _selectionMode ? _selectableRow(task, card) : card;
    if (isGlassDesign(context)) {
      return AppleDownloadTaskSlice(
        key: ValueKey<String>('download-task-slice-${task.id}'),
        index: index,
        count: count,
        leading: _leadingSwipe(task),
        trailing: _trailingSwipe(task),
        separatorIndent: FushiAppleMetrics.of(context).rowHorizontal + 42 + 14,
        child: row,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (index > 0)
          const FushiDividerControl(
            height: 1,
            indent: kDownloadTaskRowInset,
            endIndent: kDownloadTaskRowInset,
          ),
        row,
      ],
    );
  }

  // ───────────── 空与加载 ─────────────

  Widget _buildSkeleton() => FushiSkeletonShimmer(
    child: Column(
      key: const ValueKey<String>('download-task-skeleton'),
      children: <Widget>[
        const SizedBox(height: 24),
        for (int i = 0; i < 5; i++)
          SizedBox(
            height: 74,
            child: Row(
              children: <Widget>[
                const SizedBox(width: kDownloadTaskRowInset),
                const FushiSkeleton(width: 42, height: 60),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      FushiSkeleton.line(widthFactor: 0.5, height: 14),
                      const SizedBox(height: 8),
                      FushiSkeleton.line(widthFactor: 0.3),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );

  Widget _buildEmpty() {
    if (widget.tasks.isNotEmpty) {
      return Center(
        child: FushiPlaceholderMessage(
          icon: FushiIcons.searchOff,
          message: t.download_task_no_match,
          // 定位到的作品一条任务都没有：给出回到全部任务的出口，别让「没有匹配」
          // 看起来像任务被清掉了。
          action: widget.workFocus != null && widget.onClearWorkFocus != null
              ? FushiFilledButton.tonalIcon(
                  key: const ValueKey<String>(
                    'download-task-empty-clear-work-focus',
                  ),
                  onPressed: widget.onClearWorkFocus,
                  icon: const FushiIcon(FushiIcons.close),
                  label: Text(t.download_task_work_focus_clear),
                )
              : null,
        ),
      );
    }
    return Center(
      child: FushiPlaceholderMessage(
        icon: FushiIcons.downloading,
        message: t.download_empty_title,
        detail: widget.onAddTask == null ? null : t.download_empty_hint,
        action: widget.onAddTask == null
            ? null
            : Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: <Widget>[
                  if (widget.onOpenDiscover != null)
                    FushiFilledButton(
                      key: const ValueKey<String>(
                        'download-task-empty-discover',
                      ),
                      onPressed: widget.onOpenDiscover,
                      child: Text(t.download_empty_discover),
                    ),
                  FushiFilledButton.tonalIcon(
                    key: const ValueKey<String>('download-task-empty-add'),
                    onPressed: widget.onAddTask,
                    icon: const FushiIcon(FushiIcons.add),
                    label: Text(t.download_task_add),
                  ),
                ],
              ),
      ),
    );
  }

  // ───────────── 版式 ─────────────

  @override
  Widget build(BuildContext context) {
    final DownloadTaskWorkFocus? focus = widget.workFocus;
    final List<DownloadTaskEntry> matched = selectDownloadTasks(
      focus == null ? widget.tasks : widget.tasks.where(focus.matches).toList(),
      query: _search.text,
      sort: _sort,
      reverse: _reverse,
    );
    final DownloadTaskKindFilter? kind = _kindFilter;
    final List<DownloadTaskEntry> visible = matched
        .where(
          (DownloadTaskEntry task) =>
              (kind == null || kind.matches(task)) &&
              downloadTaskMatchesStatusFilter(task, _statusFilter),
        )
        .toList();
    final Map<String, List<DownloadTaskEntry>> groups =
        <String, List<DownloadTaskEntry>>{};
    for (final DownloadTaskEntry task in visible) {
      groups
          .putIfAbsent(_groupKey(task), () => <DownloadTaskEntry>[])
          .add(task);
    }
    final List<MapEntry<String, List<DownloadTaskEntry>>> sections = groups
        .entries
        .toList();
    if (_grouping == DownloadTaskGrouping.status) {
      sections.sort(
        (
          MapEntry<String, List<DownloadTaskEntry>> a,
          MapEntry<String, List<DownloadTaskEntry>> b,
        ) => downloadTaskBucketOf(
          a.value.first,
        ).index.compareTo(downloadTaskBucketOf(b.value.first).index),
      );
    }
    // 扁平化：组标题与展开组的成员行，每行记下它在组里的位置（懒构建）。
    final List<(Object, int, int)> rows = <(Object, int, int)>[];
    for (final MapEntry<String, List<DownloadTaskEntry>> group in sections) {
      final bool headed = _grouping != DownloadTaskGrouping.none;
      if (headed) rows.add((group, 0, 0));
      if (headed && !_groupExpanded('${_grouping.name}:${group.key}')) continue;
      for (int i = 0; i < group.value.length; i++) {
        rows.add((group.value[i], i, group.value.length));
      }
    }
    // 屏幕上真正渲染出来的任务行（折叠分组的成员不在内）：批量栏与「清除已完成」
    // 都只对它们动手。
    final List<DownloadTaskEntry> rendered = <DownloadTaskEntry>[
      for (final (Object row, int _, int _) in rows)
        if (row is DownloadTaskEntry) row,
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        _syncDetailHost(
          windowWidth: MediaQuery.sizeOf(context).width,
          contentWidth: constraints.maxWidth,
        );
        final DownloadTaskEntry? panel = _panelFits && !_selectionMode
            ? _entryOf(_openId)
            : null;
        return BrowseRailScaffold(
          focusIdPrefix: 'download-task',
          // 面板开着时左栏收起，地方让给列表与详情；Apple 的分段在列表上方，不挤。
          sections: panel != null && !isGlassDesign(context)
              ? const <BrowseRailSection>[]
              : _railSections(matched),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: _buildList(
                  visible: visible,
                  rendered: rendered,
                  rows: rows,
                  inlineTools: constraints.maxWidth >= kBrowseRailBreakpoint,
                  besidePanel: panel != null,
                ),
              ),
              // 页头占位要在骨架里取：Apple 的分段压在内容上方，也算页头。
              if (panel != null)
                Builder(
                  builder: (BuildContext context) =>
                      _buildPanel(context, panel),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPanel(BuildContext context, DownloadTaskEntry entry) {
    final double page = FushiDesignTokens.of(context).spacing.page;
    final bool eink = isEinkTheme(context);
    final ColorScheme cs = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: math.max(0, kDownloadDetailPanelGap - page),
        end: page,
        top: FushiFloatingChromeInset.of(context) + 8,
        bottom: page + MediaQuery.paddingOf(context).bottom,
      ),
      child: SizedBox(
        width: kDownloadDetailPanelWidth,
        // 面板自己的滚动不带动浮动页头收放。
        child: NotificationListener<ScrollNotification>(
          onNotification: (_) => true,
          child: Align(
            alignment: Alignment.topCenter,
            child: FushiEntranceScope(
              replayKey: entry.id,
              child: FushiStaggeredEntrance(
                key: ValueKey<String>('download-task-panel-${entry.id}'),
                index: 0,
                child: CallbackShortcuts(
                  bindings: <ShortcutActivator, VoidCallback>{
                    const SingleActivator(LogicalKeyboardKey.escape):
                        _closeDetail,
                  },
                  child: Material(
                    key: const ValueKey<String>('download-task-detail-panel'),
                    color: eink
                        ? cs.surface
                        : FushiRoleColors.of(context).groupedSurface,
                    clipBehavior: Clip.antiAlias,
                    shape: RoundedRectangleBorder(
                      borderRadius: const BorderRadius.all(Radius.circular(24)),
                      side: eink
                          ? BorderSide(color: cs.outline)
                          : BorderSide.none,
                    ),
                    child: DownloadTaskCardScope(
                      presentation: DownloadTaskPresentation.panel,
                      onClose: _closeDetail,
                      fallback: _fallbackFor(entry),
                      child: Builder(builder: entry.builder),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildList({
    required List<DownloadTaskEntry> visible,
    required List<DownloadTaskEntry> rendered,
    required List<(Object, int, int)> rows,
    required bool inlineTools,
    required bool besidePanel,
  }) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final FushiDesignTokens tokens = FushiDesignTokens.of(context);
      final double page = tokens.spacing.page;
      final double width = constraints.maxWidth - page * 2;
      final DownloadTaskColumns columns = width < 600
          ? DownloadTaskColumns.compact
          : width < 880 || besidePanel
          ? DownloadTaskColumns.medium
          : DownloadTaskColumns.full;
      // 平铺行自带内缩（悬停 / 选中底比文字宽出一截）；列表页边相应少给，文字仍与
      // 搜索框左缘对齐。
      final double rowPage = isGlassDesign(context)
          ? page
          : math.max(0, page - kDownloadTaskRowInset);
      Widget rowAt(BuildContext context, int index) {
        final (Object row, int position, int count) = rows[index];
        if (row is DownloadTaskEntry) {
          return FushiStaggeredEntrance(
            key: ValueKey<String>('download-entry-${row.id}'),
            index: index,
            child: _buildTaskRow(row, position, count, columns),
          );
        }
        return FushiStaggeredEntrance(
          index: index,
          child: _buildGroupHeader(
            row as MapEntry<String, List<DownloadTaskEntry>>,
          ),
        );
      }

      final Widget body = widget.loading
          ? SliverToBoxAdapter(child: _buildSkeleton())
          : rows.isEmpty
          ? SliverFillRemaining(hasScrollBody: false, child: _buildEmpty())
          : SliverList.builder(
              findChildIndexCallback: (Key key) {
                final int index = rows.indexWhere(
                  ((Object, int, int) row) =>
                      row.$1 is DownloadTaskEntry &&
                      key ==
                          ValueKey<String>(
                            'download-entry-${(row.$1 as DownloadTaskEntry).id}',
                          ),
                );
                return index < 0 ? null : index;
              },
              itemCount: rows.length,
              itemBuilder: rowAt,
            );

      // 叠放的浮动头部（浏览页页签行）让出的高度：主滚动视图自己在顶部占位，内容
      // 滚到头部之下（BUG-2975）；不在浮动头部下时为 0。
      final double chromeInset = FushiFloatingChromeInset.of(context);
      // 底部同理：手机外壳的悬浮导航 + 查词 FAB 叠在正文上，占的高度经 MediaQuery
      // bottom padding 传下来（10-06 反馈）。多选时批量条贴在列表下方并自己让出，
      // 列表本身不再重复让。
      final double bottomInset = MediaQuery.paddingOf(context).bottom;
      final double listBottomInset = _selectionMode ? 0 : bottomInset;
      // 自动滚动条的轨道按 MediaQuery padding 让位：顶部让出浮动头部，拇指才不会
      // 画进页签行。
      final MediaQueryData media = MediaQuery.of(context);
      final Widget scroller = FushiEntranceScope(
        replayKey: (_statusFilter, _kindFilter),
        child: MediaQuery(
          data: media.copyWith(
            padding: media.padding.copyWith(top: chromeInset),
          ),
          child: CustomScrollView(
            key: const PageStorageKey<String>('download-task-list'),
            slivers: <Widget>[
              SliverToBoxAdapter(child: SizedBox(height: chromeInset)),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(page, 8, page, 0),
                sliver: SliverToBoxAdapter(
                  child: _buildToolbar(
                    visible,
                    rendered,
                    compact: columns == DownloadTaskColumns.compact,
                    singleRow: width >= 760,
                    inlineTools: inlineTools,
                  ),
                ),
              ),
              if (widget.header != null)
                SliverPadding(
                  // 横幅自带上边距、无内容时零高度：这里只给页边。
                  padding: EdgeInsets.symmetric(horizontal: page),
                  sliver: SliverToBoxAdapter(child: widget.header),
                ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  rowPage,
                  0,
                  rowPage,
                  listBottomInset + 24,
                ),
                sliver: body,
              ),
            ],
          ),
        ),
      );
      // Ctrl+F（librarySearch）聚焦任务搜索框：浏览页外面没有 FushiHeaderSearchKeys，
      // 不在这里接就没人处理（反馈 zOC-x2RB4w）。
      return FushiSearchFocusKeys(
        focusNode: _searchFocus,
        controller: _search,
        child: Column(
          children: <Widget>[
            Expanded(child: scroller),
            if (_selectionMode)
              Padding(
                padding: EdgeInsets.only(bottom: bottomInset),
                child: _buildBatchBar(rendered),
              ),
          ],
        ),
      );
    },
  );
}

/// 窄屏的整页详情。标题在正文里（封面旁），滚过去后才在顶栏出现。
class _DownloadTaskDetailPage extends StatefulWidget {
  const _DownloadTaskDetailPage({
    required this.entry,
    required this.fallbackOf,
    required this.onWindowWidth,
  });

  final ValueNotifier<DownloadTaskEntry?> entry;
  final DownloadTaskFallbackActions Function(DownloadTaskEntry entry)
  fallbackOf;

  /// 窗口宽度变了（帧后调用）。
  final ValueChanged<double> onWindowWidth;

  @override
  State<_DownloadTaskDetailPage> createState() =>
      _DownloadTaskDetailPageState();
}

class _DownloadTaskDetailPageState extends State<_DownloadTaskDetailPage>
    with StateResourceScope<_DownloadTaskDetailPage> {
  double? _windowWidth;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final double width = MediaQuery.sizeOf(context).width;
    final bool changed = _windowWidth != null && _windowWidth != width;
    _windowWidth = width;
    if (!changed) return;
    schedulePostFrame((_) {
      if (mounted) widget.onWindowWidth(width);
    });
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<DownloadTaskEntry?>(
        valueListenable: widget.entry,
        builder: (BuildContext context, DownloadTaskEntry? value, Widget? _) =>
            FushiPageScaffold(
              title: value?.title ?? '',
              revealTitleAfterScroll: 120,
              body: value == null
                  ? const SizedBox.shrink()
                  : Builder(
                      builder: (BuildContext context) => Padding(
                        padding: EdgeInsets.only(
                          top: MediaQuery.paddingOf(context).top,
                        ),
                        child: DownloadTaskCardScope(
                          presentation: DownloadTaskPresentation.page,
                          fallback: widget.fallbackOf(value),
                          child: Builder(builder: value.builder),
                        ),
                      ),
                    ),
            ),
      );
}
