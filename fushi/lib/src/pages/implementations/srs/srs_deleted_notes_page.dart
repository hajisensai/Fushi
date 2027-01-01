/// 已删除的笔记（拍板 1CJ-08rDtS 选 b）：列出删除了、内容还在的笔记，单条 / 多选 / 全部恢复或永久删除。清单与两种写入的
/// 规则在 engine `srs_trash.dart`；本页跑在 [SrsCollection] 上，远程复习里看的是主机那份库：能看、能恢复；永久删除
/// 要主机主人在主机上单独允许过这台设备（拍板 design-srs-remote-purge），默认不给。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/srs_browse_ops.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_sync.dart' show kSrsMediaRetention;
import 'package:fushi_engine/srs/srs_trash.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/pages/implementations/srs/srs_load_error.dart';
import 'package:fushi/src/pages/implementations/srs/srs_note_editor_page.dart';
import 'package:fushi/src/pages/implementations/srs/srs_ui.dart';
import 'package:fushi/src/srs/srs_kept_libraries.dart';
import 'package:fushi/src/srs/srs_navigation.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_remote_store_client.dart';
import 'package:fushi/src/srs/srs_retained_copy.dart';
import 'package:fushi/src/utils/adaptive/shell_style.dart'
    show shellRedesignActive;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_floating_toolbar.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 一次读多少条；滚到末尾再读下一段。
const int _kPageSize = 200;

class SrsDeletedNotesPage extends ConsumerStatefulWidget {
  const SrsDeletedNotesPage({super.key});

  @override
  ConsumerState<SrsDeletedNotesPage> createState() =>
      _SrsDeletedNotesPageState();
}

class _SrsDeletedNotesPageState extends ConsumerState<SrsDeletedNotesPage> {
  List<SrsTrashEntry> _entries = const <SrsTrashEntry>[];
  int _total = 0;
  SrsDeckTree? _tree;
  String _defaultDeck = '';

  /// 能不能永久删除：库就在本机，或主机允许过这台设备。
  bool _canPurge = false;
  final Set<String> _selected = <String>{};
  final SrsBatchUndoStack _undo = SrsBatchUndoStack();
  bool _loading = true;
  bool _loadingMore = false;
  bool _busy = false;
  Object? _error;

  /// 每次整份重读的序号：慢的旧读回来时作废。
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  /// 从头读，长度保持已经翻到的位置（写完之后不跳回开头）。
  Future<void> _reload() async {
    final int generation = ++_generation;
    final int want = _entries.length > _kPageSize
        ? _entries.length
        : _kPageSize;
    try {
      final SrsCollection store = await requireSrsCollection(ref);
      final SrsDeckTree tree = await store.deckTree();
      final bool canPurge = switch (store) {
        final SrsRemoteStore remote => await remote.mayPurgeTrash(),
        _ => store is SrsDbStore,
      };
      final List<SrsTrashEntry> entries = <SrsTrashEntry>[];
      int total = 0;
      do {
        final SrsTrashPage page = await store.trash(
          limit: _kPageSize,
          offset: entries.length,
        );
        total = page.total;
        if (page.entries.isEmpty) break;
        entries.addAll(page.entries);
      } while (entries.length < want && entries.length < total);
      if (!mounted || generation != _generation) return;
      setState(() {
        _entries = entries;
        _total = total;
        _tree = tree;
        _defaultDeck = store.defaultDeckId;
        _canPurge = canPurge;
        final Set<String> listed = <String>{
          for (final SrsTrashEntry e in entries) e.noteId,
        };
        _selected.retainWhere(listed.contains);
        _loading = false;
        _error = null;
      });
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SrsTrash.load', e, stack);
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _retry() {
    setState(() {
      _loading = true;
      _error = null;
    });
    unawaited(_reload());
  }

  Future<void> _more() async {
    if (_loadingMore || _busy || _entries.length >= _total) return;
    _loadingMore = true;
    final int generation = _generation;
    try {
      final SrsCollection store = await requireSrsCollection(ref);
      final SrsTrashPage page = await store.trash(
        limit: _kPageSize,
        offset: _entries.length,
      );
      if (!mounted || generation != _generation) return;
      final Set<String> have = <String>{
        for (final SrsTrashEntry e in _entries) e.noteId,
      };
      setState(() {
        _entries = <SrsTrashEntry>[
          ..._entries,
          for (final SrsTrashEntry e in page.entries)
            if (!have.contains(e.noteId)) e,
        ];
        // 读不到更多了：以手上的为准，不反复去读。
        _total = page.entries.isEmpty ? _entries.length : page.total;
      });
    } finally {
      _loadingMore = false;
    }
  }

  void _act(String where, Future<void> Function() body) {
    if (_busy) return;
    srsRunLogged('SrsTrash.$where', () async {
      setState(() => _busy = true);
      try {
        await body();
        if (mounted) await _reload();
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    });
  }

  Future<void> _restore(Iterable<String> ids) async {
    final SrsBatchOutcome out = await srsRestoreTrash(
      await requireSrsCollection(ref),
      ids.toList(),
    );
    _undo.push(out.revert);
    FushiToast.show(
      msg: out.changed == 0
          ? t.srs_browse_nothing_changed
          : t.srs_trash_restored(n: out.changed),
      severity: out.changed == 0
          ? ToastSeverity.neutral
          : ToastSeverity.success,
    );
  }

  Future<void> _undoLast() async {
    final SrsCollection store = await requireSrsCollection(ref);
    final SrsBatchRevertResult r = await _undo.pop()(store);
    FushiToast.show(
      msg: r.complete
          ? t.srs_browse_undone
          : t.srs_undo_kept_changed(n: r.edits.kept.length),
      severity: r.complete ? ToastSeverity.neutral : ToastSeverity.warning,
    );
  }

  /// 永久删除 [ids]（null = 全部，按确认那一刻的清单）：说明后果，确认后做。
  Future<void> _purge(List<String>? ids) async {
    final SrsCollection store = await requireSrsCollection(ref);
    final List<String> targets = ids ?? await srsTrashIds(store);
    if (targets.isEmpty || !mounted) return;
    final SrsRetainedCopyInfo? retained = store is SrsDbStore
        ? await ref.read(srsRetainedCopyProvider.future)
        : null;
    if (!mounted) return;
    final bool ok = await showFushiConfirmDialog(
      context: context,
      title: t.srs_trash_purge_title(n: targets.length),
      message: <String>[
        t.srs_trash_purge_body,
        if (store is SrsRemoteStore) t.srs_trash_purge_remote,
        if (retained?.state.present ?? false) t.srs_trash_purge_retained,
      ].join('\n\n'),
      confirmLabel: t.srs_trash_purge,
      icon: FushiIcons.deleteSweep,
      destructive: true,
    );
    if (!ok || !mounted) return;
    final SrsTrashPurge? r = switch (store) {
      final SrsDbStore local => await _purgeHere(local, targets),
      final SrsRemoteStore remote => await remote.purgeTrash(targets),
      _ => null,
    };
    if (r == null) return;
    FushiToast.show(
      msg: r.notes == 0
          ? t.srs_browse_nothing_changed
          : t.srs_trash_purged(n: r.notes),
      severity: r.notes == 0 ? ToastSeverity.neutral : ToastSeverity.success,
    );
    noteSrsPurgeKept(r.keptLibraries);
  }

  /// 清本机这份库；问保留的旧库要不要一起清时取消了 = null。
  Future<SrsTrashPurge?> _purgeHere(
    SrsDbStore store,
    List<String> targets,
  ) async {
    final SrsPurgeKept? kept = await askSrsPurgeKept(context, store);
    if (kept == null || !mounted) return null;
    final Directory? mediaRoot = (await ref.read(
      srsMediaStoreProvider.future,
    ))?.root;
    return srsPurgeTrash(store, targets, kept: kept, mediaRoot: mediaRoot);
  }

  Future<void> _open(SrsTrashEntry e) async {
    await srsPushPage<void>(
      context,
      (_) => SrsNoteEditorPage(noteId: e.noteId),
    );
    if (mounted) await _reload();
  }

  void _toggle(String id) => setState(() {
    if (!_selected.remove(id)) _selected.add(id);
  });

  // ------------------------------------------------------------------ 界面

  List<FushiToolbarItem> _items() {
    final bool selecting = _selected.isNotEmpty;
    return <FushiToolbarItem>[
      if (!_undo.isEmpty)
        FushiToolbarItem(
          key: const ValueKey<String>('srs-trash-undo'),
          icon: FushiIcons.undo,
          label: t.undo,
          onPressed: _busy ? null : () => _act('undo', _undoLast),
        ),
      if (selecting) ...<FushiToolbarItem>[
        FushiToolbarItem(
          key: const ValueKey<String>('srs-trash-restore-selected'),
          icon: FushiIcons.restoreBackup,
          label: t.srs_note_restore,
          onPressed: _busy
              ? null
              : () => _act('restore', () => _restore(_selected)),
        ),
        if (_canPurge)
          FushiToolbarItem(
            key: const ValueKey<String>('srs-trash-purge-selected'),
            icon: FushiIcons.delete,
            label: t.srs_trash_purge,
            onPressed: _busy
                ? null
                : () => _act('purge', () => _purge(_selected.toList())),
          ),
      ],
      if (_entries.isNotEmpty)
        FushiToolbarItem(
          key: const ValueKey<String>('srs-trash-select-all'),
          icon: selecting ? FushiIcons.close : FushiIcons.selectAll,
          label: selecting ? t.srs_browse_select_none : t.srs_browse_select_all,
          onPressed: _busy
              ? null
              : selecting
              ? () => setState(_selected.clear)
              : _entries.length >= _total
              // 都在手上：只是选中，不置忙、不重读。置忙的话选中后的按钮先以禁用露面，点了没反应。
              ? () => setState(_selectListed)
              : () => _act('selectAll', _selectAll),
        ),
      if (_canPurge && _entries.isNotEmpty && !selecting)
        FushiToolbarItem(
          key: const ValueKey<String>('srs-trash-purge-all'),
          icon: FushiIcons.deleteSweep,
          label: t.srs_trash_purge_all,
          onPressed: _busy ? null : () => _act('purgeAll', () => _purge(null)),
        ),
    ];
  }

  /// 全选 = 清单里的全部，不只是已经翻到的：先把余下的读进来。
  Future<void> _selectAll() async {
    while (_entries.length < _total && mounted) {
      final int before = _entries.length;
      final SrsCollection store = await requireSrsCollection(ref);
      final SrsTrashPage page = await store.trash(
        limit: _kPageSize,
        offset: before,
      );
      if (page.entries.isEmpty) break;
      _entries = <SrsTrashEntry>[..._entries, ...page.entries];
      _total = page.total;
    }
    _selectListed();
  }

  void _selectListed() =>
      _selected.addAll(_entries.map((SrsTrashEntry e) => e.noteId));

  @override
  Widget build(BuildContext context) {
    final List<FushiToolbarItem> items = _items();
    final String title = _selected.isEmpty
        ? t.srs_trash_title
        : t.srs_browse_selected_count(n: _selected.length);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiPageScaffold(
      title: title,
      masthead: true,
      header: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacing.page,
          tokens.spacing.gap,
          tokens.spacing.page,
          tokens.spacing.gap,
        ),
        child: FushiFloatingTopBar(
          title: title,
          leading: fushiRouteBackLeading(context),
          actions: <List<FushiToolbarItem>>[if (items.isNotEmpty) items],
        ),
      ),
      actions: <Widget>[
        if (shellRedesignActive(context))
          for (final FushiToolbarItem item in items)
            FushiIconButton(
              key: item.key,
              icon: item.icon,
              tooltip: item.tooltip ?? item.label,
              enabled: item.onPressed != null,
              onTap: item.onPressed,
            ),
      ],
      body: Builder(builder: _buildBody),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const SafeArea(bottom: false, child: FushiLoadingView());
    }
    if (_error != null) {
      return SrsLoadErrorView(
        error: _error,
        retryKey: const ValueKey<String>('srs-trash-load-retry'),
        onRetry: _retry,
      );
    }
    if (_entries.isEmpty) {
      return SafeArea(
        bottom: false,
        child: Center(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.delete,
            message: t.srs_trash_empty,
            detail: t.srs_trash_intro(days: kSrsMediaRetention.inDays),
          ),
        ),
      );
    }
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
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
        itemCount: _entries.length + 1,
        itemBuilder: fushiStaggeredItemBuilder((BuildContext context, int i) {
          if (i == 0) {
            return Padding(
              padding: EdgeInsets.only(bottom: tokens.spacing.gap),
              child: FushiInlineNotice(
                message: <String>[
                  t.srs_trash_intro(days: kSrsMediaRetention.inDays),
                  if (!_canPurge) t.srs_trash_purge_needs_grant,
                ].join(' '),
              ),
            );
          }
          if (i >= _entries.length - 20 && _entries.length < _total) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) srsRunLogged('SrsTrash.more', _more);
            });
          }
          return _row(context, i - 1);
        }),
      ),
    );
  }

  Widget _row(BuildContext context, int i) {
    final SrsTrashEntry e = _entries[i];
    final String label = e.label.isEmpty ? t.srs_trash_untitled : e.label;
    final String deck =
        _tree?.effectiveDeckNameOf(e.deckId ?? '', fallback: _defaultDeck) ??
        '';
    final bool mediaGone =
        e.mediaKeptUntil < DateTime.now().millisecondsSinceEpoch;
    return FushiGroupedListItem(
      key: ValueKey<String>('srs-trash-${e.noteId}'),
      index: i,
      count: _entries.length,
      onTap: () => srsRunLogged('SrsTrash.open', () => _open(e)),
      child: FushiListItem(
        density: srsListDensityOf(context),
        selected: _selected.contains(e.noteId),
        leading: FushiCheckbox(
          key: ValueKey<String>('srs-trash-select-${e.noteId}'),
          semanticLabel: label,
          value: _selected.contains(e.noteId),
          onChanged: _busy ? null : (_) => _toggle(e.noteId),
        ),
        title: Text(label),
        subtitle: SrsMetaLine(<String>[
          if (deck.isNotEmpty) deck,
          t.srs_trash_deleted_at(time: srsFormatMoment(e.deletedAt)),
          if (e.hasMedia)
            mediaGone
                ? t.srs_trash_media_expired
                : t.srs_trash_media_until(
                    date: MaterialLocalizations.of(context).formatMediumDate(
                      DateTime.fromMillisecondsSinceEpoch(e.mediaKeptUntil),
                    ),
                  ),
        ]),
        trailing: FushiIconButton(
          key: ValueKey<String>('srs-trash-restore-${e.noteId}'),
          icon: FushiIcons.restoreBackup,
          tooltip: t.srs_note_restore,
          enabled: !_busy,
          onTap: () => _act('restore', () => _restore(<String>[e.noteId])),
        ),
      ),
    );
  }
}
