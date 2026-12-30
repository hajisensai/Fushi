part of 'download_task_browser.dart';

/// 「⋯」里的命令。
enum _DownloadToolCommand {
  group,
  sort,
  reverse,
  collapse,
  select,
  pauseAll,
  resumeAll,
  retryVisible,
  clearCompleted,
  executionDevice,
  settings,
}

/// 搜索行：搜索框、总速度、分组与排序、添加任务、下载设置、「⋯」。
///
/// 放得下时一行排完；中等宽度搜索框独占一行；窄屏搜索收成图标，用到才展开，分组 /
/// 排序进「⋯」。
extension _DownloadTaskToolbar on _DownloadTaskBrowserState {
  Widget _buildToolbar(
    List<DownloadTaskEntry> visible,
    List<DownloadTaskEntry> rendered, {
    required bool compact,
    required bool singleRow,
    required bool inlineTools,
  }) {
    final bool searchVisible =
        !compact || _searchOpen || _search.text.isNotEmpty;
    // 收起的搜索框仍留在树里：Ctrl+F 要有东西可聚焦，聚焦后再展开。
    final Widget search = Offstage(
      offstage: !searchVisible,
      child: FushiSearchBar(
        fieldKey: const ValueKey<String>('download-task-search'),
        size: FushiSearchFieldSize.page,
        controller: _search,
        focusNode: _searchFocus,
        escapeBehavior: FushiSearchEscapeBehavior.clearThenUnfocus,
        hintText: t.download_task_search_hint,
        onQueryChanged: (_) => _update(() {}),
        onSubmitted: (_) => _update(() {}),
        onClear: () => _update(() {}),
        onEscape: () => _update(() => _searchOpen = false),
      ),
    );
    // 浏览页外壳的导航栏（Apple）已经有「＋」与设置，页内不重复。
    final bool shellTools =
        isGlassDesign(context) &&
        FushiShellTitleScope.maybeActionsSlotOf(context) != null;
    final List<Widget> tools = _selectionMode
        ? <Widget>[
            FushiTextButton(
              key: const ValueKey<String>('download-task-select-done'),
              onPressed: _exitSelection,
              child: Text(t.dialog_done),
            ),
          ]
        : <Widget>[
            if (!compact) _viewMenu(),
            if (compact)
              FushiIconButton(
                key: const ValueKey<String>('download-task-search-toggle'),
                tooltip: t.download_task_search_hint,
                icon: FushiIcons.search,
                onTap: () {
                  if (searchVisible) {
                    _search.clear();
                    _searchFocus.unfocus();
                    _update(() => _searchOpen = false);
                  } else {
                    _update(() => _searchOpen = true);
                    _searchFocus.requestFocus();
                  }
                },
              ),
            if (widget.onAddTask != null && !shellTools)
              FushiFilledButton.icon(
                key: const ValueKey<String>('download-task-add'),
                size: compact ? FushiButtonSize.s : null,
                onPressed: widget.onAddTask,
                icon: const FushiIcon(FushiIcons.add, size: 20),
                label: Text(
                  compact ? t.dialog_add : t.download_task_add,
                  maxLines: 1,
                ),
              ),
            if (widget.onOpenSettings != null && inlineTools && !shellTools)
              FushiIconButton(
                key: const ValueKey<String>('browse-download-settings'),
                tooltip: t.download_settings,
                icon: FushiIcons.settings,
                onTap: widget.onOpenSettings,
              ),
            _moreMenu(visible, rendered, compact: compact),
          ];
    final Widget? speeds = widget.tasks.isEmpty || widget.loading
        ? null
        : _speeds(compact: compact);
    final Widget toolRow = Row(
      children: <Widget>[
        // 速度拿走按钮之外的全部宽度（放不下时整体等比缩小）。
        Expanded(child: speeds ?? const SizedBox.shrink()),
        for (final Widget tool in tools) ...<Widget>[
          const SizedBox(width: 4),
          tool,
        ],
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (singleRow)
          Row(
            children: <Widget>[
              Expanded(child: search),
              if (speeds != null) ...<Widget>[
                const SizedBox(width: 20),
                speeds,
              ],
              const SizedBox(width: 12),
              for (final Widget tool in tools) ...<Widget>[
                const SizedBox(width: 4),
                tool,
              ],
            ],
          )
        else if (compact) ...<Widget>[
          toolRow,
          if (searchVisible) const SizedBox(height: 8),
          search,
        ] else ...<Widget>[search, const SizedBox(height: 8), toolRow],
        if (widget.workFocus
            case final DownloadTaskWorkFocus focus) ...<Widget>[
          const SizedBox(height: 12),
          _buildWorkFocusBar(focus),
        ],
      ],
    );
  }

  /// 总速度：只计报得出实时速率的来源（torrent）。
  Widget _speeds({required bool compact}) {
    int down = 0;
    int up = 0;
    for (final DownloadTaskEntry task in widget.tasks) {
      down += task.downRateBps ?? 0;
      up += task.upRateBps ?? 0;
    }
    Widget figure(String key, IconData icon, int bps) {
      final FushiRoleColors roles = FushiRoleColors.of(context);
      final String text = FushiByteFormat.speed(bps.toDouble());
      final int split = text.lastIndexOf(' ');
      return Row(
        key: ValueKey<String>(key),
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          FushiIcon(icon, size: 16, color: roles.accent),
          const SizedBox(width: 4),
          Text.rich(
            TextSpan(
              children: <InlineSpan>[
                TextSpan(
                  text: split < 0 ? text : text.substring(0, split),
                  style:
                      (compact
                              ? context.fushiType.titleMediumEmphasized
                              : context.fushiType.titleLargeEmphasized)
                          .tabular,
                ),
                if (split >= 0)
                  TextSpan(
                    text: text.substring(split),
                    style: context.fushiType.bodyMedium.copyWith(
                      color: roles.secondaryLabel,
                    ),
                  ),
              ],
            ),
            maxLines: 1,
          ),
        ],
      );
    }

    return Semantics(
      label: t.download_summary_speed_title,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            figure('download-summary-down', FushiIcons.arrowDown, down),
            const SizedBox(width: 16),
            figure('download-summary-up', FushiIcons.arrowUp, up),
          ],
        ),
      ),
    );
  }

  String _groupMenuLabel(DownloadTaskGrouping value) => switch (value) {
    DownloadTaskGrouping.status => t.download_task_view_by_status,
    DownloadTaskGrouping.collection => t.download_task_view_by_collection,
    DownloadTaskGrouping.kind => t.download_task_view_by_kind,
    DownloadTaskGrouping.none => t.download_task_group_none,
  };

  /// 「按状态 ▾」：分组、排序与方向在同一个菜单里。
  Widget _viewMenu() => FushiOverflowMenu<Object>(
    key: const ValueKey<String>('download-task-view'),
    tooltip: t.download_task_group_by,
    onSelected: _onViewSelected,
    items: <PopupMenuEntry<Object>>[
      for (final DownloadTaskGrouping value in DownloadTaskGrouping.values)
        _viewItem(value, _groupMenuLabel(value), _grouping == value),
      const PopupMenuDivider(),
      for (final DownloadTaskSort value in DownloadTaskSort.values)
        _viewItem(value, _sortLabel(value), _sort == value),
      const PopupMenuDivider(),
      _viewItem(
        _DownloadToolCommand.reverse,
        t.download_task_sort_direction,
        _reverse,
      ),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            _groupMenuLabel(_grouping),
            maxLines: 1,
            style: context.fushiType.labelLargeEmphasized,
          ),
          const SizedBox(width: 2),
          const FushiIcon(FushiIcons.dropDown, size: 20),
        ],
      ),
    ),
  );

  FushiPopupMenuItem<Object> _viewItem(
    Object value,
    String label,
    bool selected,
  ) => FushiPopupMenuItem<Object>(
    key: ValueKey<String>(
      'download-task-view-${switch (value) {
        final DownloadTaskGrouping grouping => 'group-${grouping.name}',
        final DownloadTaskSort sort => 'sort-${sort.name}',
        _ => 'reverse',
      }}',
    ),
    value: value,
    label: label,
    selected: selected,
  );

  void _onViewSelected(Object value) => _update(() {
    switch (value) {
      case final DownloadTaskGrouping grouping:
        _grouping = grouping;
      case final DownloadTaskSort sort:
        _sort = sort;
      default:
        _reverse = !_reverse;
    }
  });

  Widget _moreMenu(
    List<DownloadTaskEntry> visible,
    List<DownloadTaskEntry> rendered, {
    required bool compact,
  }) {
    PopupMenuEntry<_DownloadToolCommand> item(
      _DownloadToolCommand value,
      IconData icon,
      String label, {
      bool selected = false,
      bool enabled = true,
    }) => FushiPopupMenuItem<_DownloadToolCommand>(
      key: ValueKey<String>('download-task-more-${value.name}'),
      value: value,
      icon: icon,
      label: label,
      selected: selected,
      enabled: enabled,
    );
    final String? device = widget.executionDeviceLabel;
    return Builder(
      builder: (BuildContext anchor) => FushiOverflowMenu<_DownloadToolCommand>(
        key: const ValueKey<String>('download-task-more'),
        tooltip: t.common_more_actions,
        onSelected: (_DownloadToolCommand command) =>
            _onCommand(anchor, command, visible, rendered),
        items: <PopupMenuEntry<_DownloadToolCommand>>[
          item(
            _DownloadToolCommand.select,
            FushiIcons.checklist,
            t.batch_select,
          ),
          if (compact) ...<PopupMenuEntry<_DownloadToolCommand>>[
            item(
              _DownloadToolCommand.group,
              FushiIcons.collection,
              '${t.download_task_group_by} · ${_groupLabel(_grouping)}',
            ),
            item(
              _DownloadToolCommand.sort,
              FushiIcons.sort,
              '${t.sort_by} · ${_sortLabel(_sort)}',
            ),
            item(
              _DownloadToolCommand.reverse,
              FushiIcons.swapVert,
              t.download_task_sort_direction,
              selected: _reverse,
            ),
          ],
          if (_grouping != DownloadTaskGrouping.none)
            item(
              _DownloadToolCommand.collapse,
              _collapseAll ? FushiIcons.expandMore : FushiIcons.expandLess,
              _collapseAll
                  ? t.download_task_groups_expand
                  : t.download_task_groups_collapse,
            ),
          const PopupMenuDivider(),
          item(
            _DownloadToolCommand.pauseAll,
            FushiIcons.pause,
            t.download_pause_all,
            enabled: _allAction(DownloadBatchAction.pause) != null,
          ),
          item(
            _DownloadToolCommand.resumeAll,
            FushiIcons.play,
            t.download_resume_all,
            enabled: _allAction(DownloadBatchAction.resume) != null,
          ),
          // 这两个「对可见集合全体执行」的入口与多选批量走同一个串行执行器：
          // 逐条 fire-and-forget 会把 40 条重试变成 40 路并发打向同一后端，且任何
          // 一条抛错都是没人接的 async 异常。
          if (visible.any(
            (DownloadTaskEntry task) => task.actions.retry != null,
          ))
            item(
              _DownloadToolCommand.retryVisible,
              FushiIcons.refresh,
              t.retry,
              enabled: !_batchRunning,
            ),
          if (canClearCompletedDownloadTasks(
            selectCompletedDownloadTasks(rendered),
          ))
            item(
              _DownloadToolCommand.clearCompleted,
              FushiIcons.deleteSweep,
              t.download_clear_finished,
              enabled: !_batchRunning,
            ),
          if (widget.onOpenSettings !=
              null) ...<PopupMenuEntry<_DownloadToolCommand>>[
            const PopupMenuDivider(),
            item(
              _DownloadToolCommand.executionDevice,
              device == null ? FushiIcons.devices : FushiIcons.hub,
              '${t.download_target_label} · ${device == null ? t.download_target_local : t.download_target_remote(device: device)}',
            ),
            item(
              _DownloadToolCommand.settings,
              FushiIcons.settings,
              t.download_settings,
            ),
          ],
        ],
      ),
    );
  }

  void _onCommand(
    BuildContext anchor,
    _DownloadToolCommand command,
    List<DownloadTaskEntry> visible,
    List<DownloadTaskEntry> rendered,
  ) {
    switch (command) {
      case _DownloadToolCommand.group:
        unawaited(
          _pickView(anchor, <PopupMenuEntry<Object>>[
            for (final DownloadTaskGrouping value
                in DownloadTaskGrouping.values)
              _viewItem(value, _groupLabel(value), _grouping == value),
          ]),
        );
      case _DownloadToolCommand.sort:
        unawaited(
          _pickView(anchor, <PopupMenuEntry<Object>>[
            for (final DownloadTaskSort value in DownloadTaskSort.values)
              _viewItem(value, _sortLabel(value), _sort == value),
          ]),
        );
      case _DownloadToolCommand.reverse:
        _onViewSelected(command);
      case _DownloadToolCommand.collapse:
        _update(() {
          _collapseAll = !_collapseAll;
          _expandedGroups.clear();
        });
      case _DownloadToolCommand.select:
        _update(() => _selectionMode = true);
      case _DownloadToolCommand.pauseAll:
        _allAction(DownloadBatchAction.pause)?.call();
      case _DownloadToolCommand.resumeAll:
        _allAction(DownloadBatchAction.resume)?.call();
      case _DownloadToolCommand.retryVisible:
        unawaited(
          _runBatchOn(
            List<DownloadTaskEntry>.of(visible),
            DownloadBatchAction.retry,
          ),
        );
      case _DownloadToolCommand.clearCompleted:
        unawaited(_confirmClearCompleted(List<DownloadTaskEntry>.of(rendered)));
      case _DownloadToolCommand.executionDevice:
      case _DownloadToolCommand.settings:
        widget.onOpenSettings?.call();
    }
  }

  /// 「⋯」里点了分组 / 排序：在同一锚点弹出第二层选项。
  Future<void> _pickView(
    BuildContext anchor,
    List<PopupMenuEntry<Object>> items,
  ) async {
    final Object? picked = await showFushiMenu<Object>(
      context: anchor,
      positionBuilder: fushiMenuAnchorPosition(anchor),
      items: items,
    );
    if (picked != null && mounted) _onViewSelected(picked);
  }
}
