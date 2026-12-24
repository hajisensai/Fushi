import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/sync/delete_sync_everywhere_confirm.dart';
import 'package:fushi/src/sync/deletion_disclosure.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi/src/sync/deletion_propagation_availability.dart';
import 'package:fushi/src/sync/deletion_prompt_preferences.dart';
import 'package:fushi/src/sync/sync_conflict_prompter.dart'
    show ConflictSource, PromptQueue;
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';

/// 通用「删除范围」确认弹窗：正文 + 「从所有设备删除」勾选框 +
/// 「同时删除本地文件」勾选框（仅 [localFilesSubtitle] 非 null 时渲染）。传 [db] 时
/// 两个勾选框沿用上次确认删除时的状态，确认后再把这次的状态写回；从没确认过就采用
/// 安全默认值 false。取消不回写。
/// 确认返回用户的 [DeleteDecision]（scope：勾选=syncEverywhere 传播 / 不勾=
/// keepLocalOnly 仅本机；deleteLocalFiles：是否连磁盘上的原始文件一起删）；取消返回
/// null。供书架/视频/有声书等各删除入口共用（书架另有 ReaderHistoryDeleteDialog
/// 变体）。
///
/// [localFilesSubtitle] 一个参数同时编码「摆不摆勾选框」和「摆的话说什么」——这两件
/// 事本来就是一个决定：null = 这条目没有本机可删的原件（视频是 http(s) 远端流；书 /
/// 有声书没有显式登记在 app 目录之外的音频），非 null = 摆，且这句话必须如实说清
/// 删的是什么。拆成 `offerLocalFiles` + 可选副标题会出现「摆了框但说的是一句通用
/// 谎话」的非法组合。
///
/// 勾选框顺序：同步在前、删本地文件在后。破坏性最强的那个不该是列表第一行、也不该
/// 是 Tab 焦点第一个落点。
///
/// TODO-2470 死角②：传 [db] 时先查本机有没有删除传播通道（
/// [hasDeletionPropagationChannel]，纯本地零网络），没有就不渲染那个兑现不了的勾选框，
/// 改渲染一行说明。查询在 `showAppDialog` **之前**做完，弹窗自身仍是纯同步 widget、
/// 不做 IO。[db] 省略时保持旧行为（恒显示），供不便拿到 db 的入口与既有测试使用。
Future<DeleteDecision?> showDeleteScopeConfirm(
  BuildContext context, {
  required String title,
  required String message,
  DeletionDisclosure? disclosure,
  FushiDatabase? db,
  String? localFilesSubtitle,
  String? statisticsSubtitle,
}) async {
  final DeleteConfirmChoice? choice = await _showDeleteScopeDialog(
    context,
    title: title,
    message: message,
    disclosure: disclosure,
    db: db,
    localFilesSubtitle: localFilesSubtitle,
    statisticsSubtitle: statisticsSubtitle,
    archive: null,
  );
  return switch (choice) {
    DeleteEntriesChoice(:final DeleteDecision decision) => decision,
    ArchiveFilesChoice() || null => null,
  };
}

/// 删除确认框的结果：删条目（带范围决定），或只删文件、保留记录（视频归档）。
sealed class DeleteConfirmChoice {
  const DeleteConfirmChoice();
}

/// 删条目：[decision] 是用户在框里勾的范围 / 原件 / 统计。
final class DeleteEntriesChoice extends DeleteConfirmChoice {
  const DeleteEntriesChoice(this.decision);
  final DeleteDecision decision;
}

/// 只删本机原件、条目留作纪念（视频「删除文件，保留记录与封面」，用户 2026-12-17）。
final class ArchiveFilesChoice extends DeleteConfirmChoice {
  const ArchiveFilesChoice({this.syncMark = false});

  /// 用户勾了「把归档标记同步到其他设备」（[DeleteArchiveOption.syncLabel]）。只同步标记，
  /// 不删其他设备上的文件。
  final bool syncMark;
}

/// 「只删文件，保留记录」这一档的文案：分段标签、说明、确认按钮。
class DeleteArchiveOption {
  const DeleteArchiveOption({
    required this.deleteLabel,
    required this.archiveLabel,
    required this.description,
    required this.confirmLabel,
    this.syncLabel,
    this.syncDescription,
  });

  /// 分段里「删除条目」那一档。
  final String deleteLabel;

  /// 分段里「只删文件」那一档。
  final String archiveLabel;

  /// 选了「只删文件」时正文下的说明（删什么、留什么）。算它要去盘上核对路径，盘离线时会等很久，
  /// 所以可以是还没算完的：框先弹出来，这一档在算出来之前点不了确认，「删除条目」不受影响。
  final FutureOr<String> description;

  /// 选了「只删文件」时确认按钮的字。
  final String confirmLabel;

  /// 「把归档标记同步到其他设备」勾选的标题；null = 这个入口不提供。每次都从未勾开始（默认
  /// 只在本机），本机没有同步通道时不摆。
  final String? syncLabel;

  /// 上面那个勾选的副标题。
  final String? syncDescription;
}

/// [showDeleteScopeConfirm] 加一档「只删文件，保留记录」（[archive]，null = 这次没有可归档
/// 的对象，框与 [showDeleteScopeConfirm] 相同、只会返回 [DeleteEntriesChoice]）：框顶是两档分段
/// （删除条目 / 只删文件），选了后者勾选项收起、换成说明，确认按钮换成 [DeleteArchiveOption.confirmLabel]，
/// 返回 [ArchiveFilesChoice]。只给真有本机原件可删的入口用（调用方判，与
/// `localFilesSubtitle` 同一纪律：兑现不了就不摆）。每次打开都从「删除条目」开始——
/// 破坏面不同的两件事不沿用上次的选择。
Future<DeleteConfirmChoice?> showDeleteOrArchiveConfirm(
  BuildContext context, {
  required String title,
  required String message,
  required DeleteArchiveOption? archive,
  DeletionDisclosure? disclosure,
  FushiDatabase? db,
  String? localFilesSubtitle,
  String? statisticsSubtitle,
}) => _showDeleteScopeDialog(
  context,
  title: title,
  message: message,
  disclosure: disclosure,
  db: db,
  localFilesSubtitle: localFilesSubtitle,
  statisticsSubtitle: statisticsSubtitle,
  archive: archive,
);

Future<DeleteConfirmChoice?> _showDeleteScopeDialog(
  BuildContext context, {
  required String title,
  required String message,
  required DeletionDisclosure? disclosure,
  required FushiDatabase? db,
  required String? localFilesSubtitle,
  required String? statisticsSubtitle,
  required DeleteArchiveOption? archive,
}) async {
  final DeletePromptPreferenceStore? preferenceStore = db == null
      ? null
      : DeletePromptPreferenceStore(db);
  final DeletePromptRememberedChoices? rememberedChoices = await preferenceStore
      ?.load();
  final bool canSyncEverywhere =
      db == null || await hasDeletionPropagationChannel(SyncRepository(db));
  if (!context.mounted) return null;
  return showAppDialog<DeleteConfirmChoice>(
    context: context,
    builder: (_) => _DeleteScopeConfirmDialog(
      title: title,
      message: message,
      disclosure: disclosure,
      canSyncEverywhere: canSyncEverywhere,
      localFilesSubtitle: localFilesSubtitle,
      statisticsSubtitle: statisticsSubtitle,
      archive: archive,
      rememberedChoices: rememberedChoices,
      onPersistChoices: preferenceStore?.write,
    ),
  );
}

class _DeleteScopeConfirmDialog extends StatefulWidget {
  const _DeleteScopeConfirmDialog({
    required this.title,
    required this.message,
    this.disclosure,
    this.canSyncEverywhere = true,
    this.localFilesSubtitle,
    this.statisticsSubtitle,
    this.archive,
    this.rememberedChoices,
    this.onPersistChoices,
  });
  final String title;
  final String message;
  final DeletionDisclosure? disclosure;

  /// false = 本机无任何删除传播通道，勾了也不可能生效 → 不渲染勾选框，恒 keepLocalOnly。
  final bool canSyncEverywhere;

  /// null = 这条目没有本机可删的原件 → 不渲染勾选框，恒 deleteLocalFiles=false。
  /// 非 null = 渲染，且这句副标题必须如实说清这个入口到底删什么。
  final String? localFilesSubtitle;

  /// null = 这个入口不提供「同时删除统计数据」→ 恒 deleteStatistics=false。
  /// 非 null = 渲染勾选行，副标题如实说清删掉的是哪些统计口径。
  ///
  /// 与另外两个勾选不同，它**不沿用**上次的状态，每次都从未勾开始（见
  /// [DeleteStatisticsRow]）。
  final String? statisticsSubtitle;

  /// 非 null = 框顶摆「删除条目 / 只删文件」两档分段（见 [showDeleteOrArchiveConfirm]）。
  final DeleteArchiveOption? archive;
  final DeletePromptRememberedChoices? rememberedChoices;
  final Future<void> Function(DeletePromptRememberedChoices)? onPersistChoices;

  @override
  State<_DeleteScopeConfirmDialog> createState() =>
      _DeleteScopeConfirmDialogState();
}

class _DeleteScopeConfirmDialogState extends State<_DeleteScopeConfirmDialog> {
  late bool _syncDelete;
  late bool _deleteLocalFiles;
  bool _deleteStatistics = false;
  bool _saving = false;

  /// 选的是「只删文件，保留记录」（只在 [_DeleteScopeConfirmDialog.archive] 非 null 时可切）。
  bool _archiveMode = false;

  /// 「只删文件」那一档里勾了「把归档标记同步到其他设备」。不沿用上次、也不写回记忆。
  bool _syncArchiveMark = false;

  /// [DeleteArchiveOption.description] 算出来的文案；null = 还在算，或没算成（[_archiveError]）。
  String? _archiveDescription;
  Object? _archiveError;

  @override
  void initState() {
    super.initState();
    switch (widget.archive?.description) {
      case null:
        break;
      case final String ready:
        _archiveDescription = ready;
      case final Future<String> pending:
        unawaited(_loadArchiveDescription(pending));
    }
    _syncDelete = widget.rememberedChoices?.syncEverywhere ?? false;
    _deleteLocalFiles = widget.rememberedChoices?.deleteLocalFiles ?? false;
  }

  Future<void> _loadArchiveDescription(Future<String> pending) async {
    try {
      final String ready = await pending;
      if (mounted) setState(() => _archiveDescription = ready);
    } on Exception catch (error, stackTrace) {
      ErrorLogService.instance.log(
        'DeleteScopeConfirm.archivePlan',
        error,
        stackTrace,
      );
      if (mounted) setState(() => _archiveError = error);
    }
  }

  Future<void> _confirm() async {
    if (_saving) return;
    if (_archiveMode && widget.archive != null) {
      if (_archiveDescription == null) return;
      // 只删文件：删除范围 / 统计勾选都不适用，也不写回勾选记忆。
      Navigator.pop(
        context,
        ArchiveFilesChoice(
          syncMark: _offersArchiveSync(widget.archive!) && _syncArchiveMark,
        ),
      );
      return;
    }
    // 「从所有设备删除」不可撤销 → 二次确认；取消则留在本框、不写回勾选记忆。
    if (widget.canSyncEverywhere && _syncDelete) {
      final bool ok = await confirmSyncEverywhereDeletion(context);
      if (!ok || !mounted) return;
    }
    setState(() => _saving = true);
    try {
      // 本次勾选状态即下次默认值；被隐藏的那一项保持加载来的旧值，不会被覆盖。
      await widget.onPersistChoices?.call(
        DeletePromptRememberedChoices(
          syncEverywhere: _syncDelete,
          deleteLocalFiles: _deleteLocalFiles,
        ),
      );
    } catch (error, stackTrace) {
      debugPrint('Delete prompt preference write failed: $error\n$stackTrace');
    }
    if (!mounted) return;
    Navigator.pop(
      context,
      DeleteEntriesChoice(
        DeleteDecision(
          scope: widget.canSyncEverywhere && _syncDelete
              ? DeleteScope.syncEverywhere
              : DeleteScope.keepLocalOnly,
          deleteLocalFiles:
              widget.localFilesSubtitle != null && _deleteLocalFiles,
          deleteStatistics:
              widget.statisticsSubtitle != null && _deleteStatistics,
        ),
      ),
    );
  }

  /// 「删除条目 / 只删文件」两档分段（[DeleteArchiveOption]）。
  Widget _modeSelector(DeleteArchiveOption archive) => KeyedSubtree(
    key: const ValueKey<String>('delete-confirm-mode'),
    child: adaptiveSegmentedButton<bool>(
      context: context,
      segments: <ButtonSegment<bool>>[
        ButtonSegment<bool>(value: false, label: Text(archive.deleteLabel)),
        ButtonSegment<bool>(value: true, label: Text(archive.archiveLabel)),
      ],
      selected: <bool>{_archiveMode},
      onSelectionChanged: (Set<bool> next) {
        if (next.isEmpty) return;
        setState(() => _archiveMode = next.first);
      },
    ),
  );

  bool _offersArchiveSync(DeleteArchiveOption archive) =>
      widget.canSyncEverywhere && archive.syncLabel != null;

  /// 「只删文件」这一档：说明 + 「把归档标记同步到其他设备」勾选（提供且有同步通道时）。
  Widget _archiveOptions(
    DeleteArchiveOption archive,
    FushiDesignTokens tokens,
  ) => Column(
    key: const ValueKey<String>('delete-confirm-archive'),
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      if (_archiveDescription case final String description)
        Text(description, style: tokens.type.listSubtitle)
      else if (_archiveError case final Object error)
        Text(
          t.video_library_delete_failed(reason: '$error'),
          style: tokens.type.listSubtitle,
        )
      else
        Center(
          key: const ValueKey<String>('delete-confirm-archive-loading'),
          child: adaptiveIndicator(context: context),
        ),
      if (_offersArchiveSync(archive)) ...<Widget>[
        SizedBox(height: tokens.spacing.gap),
        FushiGroupedList(
          children: <Widget>[
            DeleteConfirmCheckboxRow(
              title: archive.syncLabel!,
              subtitle: archive.syncDescription,
              value: _syncArchiveMark,
              onChanged: (bool v) => setState(() => _syncArchiveMark = v),
            ),
          ],
        ),
      ],
    ],
  );

  /// 删除条目这一档的勾选项（同步范围 / 本地原件 / 统计）。
  Widget _deleteOptions(FushiDesignTokens tokens) => Column(
    key: const ValueKey<String>('delete-confirm-options'),
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      if (!widget.canSyncEverywhere) ...<Widget>[
        const DeleteScopeUnavailableNote(),
        SizedBox(height: tokens.spacing.gap / 2),
      ],
      // M3E：勾选项收成一组分段卡片（首尾大圆角、行间 2）。
      FushiGroupedList(
        children: <Widget>[
          if (widget.canSyncEverywhere)
            DeleteConfirmCheckboxRow(
              title: t.delete_scope_sync_everywhere,
              // 反馈 TXKXSgDhP6：副标题是条件句、不随勾选翻面。旧版不勾时显示「其他设备
              // 保留」，和标题「从所有设备删除」并排读成自相矛盾。
              subtitle: t.delete_scope_sync_everywhere_desc,
              value: _syncDelete,
              onChanged: (bool v) => setState(() => _syncDelete = v),
            ),
          if (widget.localFilesSubtitle != null)
            DeleteLocalFilesRow(
              value: _deleteLocalFiles,
              subtitle: widget.localFilesSubtitle!,
              onChanged: (bool v) => setState(() => _deleteLocalFiles = v),
            ),
          if (widget.statisticsSubtitle != null)
            DeleteStatisticsRow(
              value: _deleteStatistics,
              subtitle: widget.statisticsSubtitle!,
              onChanged: (bool v) => setState(() => _deleteStatistics = v),
            ),
        ],
      ),
    ],
  );

  /// 披露跟着两个二级勾选翻面：勾了哪个，对应条目就从「会被保留」挪进「会被删除」。
  DeletionDisclosure _shownDisclosure(DeletionDisclosure base) {
    DeletionDisclosure shown = base;
    if (_deleteLocalFiles) shown = shown.withLocalFilesDeleted();
    if (_deleteStatistics) shown = shown.withStatisticsDeleted();
    return shown;
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiDialogFrame(
      maxWidth: 420,
      maxHeightFactor: 0.74,
      // 底部「取消 / 删除」钉住，只让正文滚：M3E 分组勾选卡把正文撑高后，整框
      // 一起滚会把「删除」推到 74% 高度之外，矮窗口（800x600）里要先滚才按得到。
      scrollable: false,
      child: FushiModalSheetFrame(
        scrollable: true,
        title: widget.title,
        leadingIcon: FushiIcons.delete,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.archive
                case final DeleteArchiveOption archive) ...<Widget>[
              _modeSelector(archive),
              SizedBox(height: tokens.spacing.gap),
            ],
            Text(widget.message, style: tokens.type.listSubtitle),
            if (widget.disclosure != null && !_archiveMode) ...<Widget>[
              SizedBox(height: tokens.spacing.gap),
              DeletionDisclosureView(
                disclosure: _shownDisclosure(widget.disclosure!),
              ),
            ],
            SizedBox(height: tokens.spacing.gap),
            // 两档之间切换：勾选项与「只删文件」说明交叉淡入，高度随之过渡。
            FushiAnimatedSize(
              duration: fushiMotionDuration(context, FushiMotion.medium),
              curve: FushiMotion.standard,
              alignment: Alignment.topCenter,
              child: AnimatedSwitcher(
                duration: fushiMotionDuration(context, FushiMotion.short),
                child: _archiveMode && widget.archive != null
                    ? _archiveOptions(widget.archive!, tokens)
                    : _deleteOptions(tokens),
              ),
            ),
          ],
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: [
            adaptiveDialogAction(
              context: context,
              onPressed: () => Navigator.pop(context, null),
              child: Text(t.dialog_cancel),
            ),
            adaptiveDialogAction(
              context: context,
              isDestructiveAction: true,
              onPressed:
                  _saving ||
                      (_archiveMode &&
                          widget.archive != null &&
                          _archiveDescription == null)
                  ? null
                  : _confirm,
              child: Text(
                _archiveMode && widget.archive != null
                    ? widget.archive!.confirmLabel
                    : t.dialog_delete,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 一条删除候选 + 已解析的展示标题（itemKey 是 bookKey/bookUid/displayName，用户看不懂，
/// 由调用方预先解析成书名/视频名再传入）。
class DeletionCandidateView {
  const DeletionCandidateView({required this.candidate, required this.title});
  final DeletionPropagationCandidate candidate;
  final String title;
}

/// 应用用户确认的删除：逐条按 mediaType 删本地（keepLocalOnly，绝不回写墓碑）。
typedef ApplyDeletions =
    Future<void> Function(List<DeletionPropagationCandidate> confirmed);

/// 「其他设备已删除这些，本地也删？」逐条确认弹窗：候选列表 + 复选框（默认勾选），
/// 「全选 / 删除选中 / 取消」。确认返回勾选的候选列表；取消返回 null。
class DeletionPromptDialog extends StatefulWidget {
  const DeletionPromptDialog({required this.views, super.key});

  final List<DeletionCandidateView> views;

  @override
  State<DeletionPromptDialog> createState() => _DeletionPromptDialogState();
}

class _DeletionPromptDialogState extends State<DeletionPromptDialog> {
  late final Set<int> _checked;

  @override
  void initState() {
    super.initState();
    // 默认全选：同步删除是用户在源设备的明确意图，接收端默认跟随，用户可逐条取消保留。
    _checked = <int>{for (int i = 0; i < widget.views.length; i++) i};
  }

  void _toggle(int i) => setState(() {
    if (!_checked.remove(i)) _checked.add(i);
  });

  void _selectAll() => setState(() {
    if (_checked.length == widget.views.length) {
      _checked.clear();
    } else {
      _checked
        ..clear()
        ..addAll(<int>[for (int i = 0; i < widget.views.length; i++) i]);
    }
  });

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiDialogFrame(
      maxWidth: 460,
      maxHeightFactor: 0.8,
      scrollable: false,
      child: FushiModalSheetFrame(
        title: t.delete_prompt_title,
        leadingIcon: FushiIcons.deleteSweep,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.only(bottom: tokens.spacing.gap),
              child: Text(
                t.delete_prompt_message,
                style: tokens.type.listSubtitle,
              ),
            ),
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.44,
                ),
                child: FushiEntranceScope(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: widget.views.length,
                    // M3E：候选是分段卡片（首尾大圆角、行间 2），错峰进场。
                    itemBuilder: fushiStaggeredItemBuilder((
                      BuildContext context,
                      int i,
                    ) {
                      final DeletionCandidateView v = widget.views[i];
                      return FushiGroupedListItem(
                        index: i,
                        count: widget.views.length,
                        child: DeleteConfirmCheckboxRow(
                          title: v.title,
                          value: _checked.contains(i),
                          destructive: true,
                          onChanged: (bool _) => _toggle(i),
                        ),
                      );
                    }),
                  ),
                ),
              ),
            ),
          ],
        ),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: [
            adaptiveDialogAction(
              context: context,
              onPressed: _selectAll,
              child: Text(t.delete_prompt_select_all),
            ),
            adaptiveDialogAction(
              context: context,
              onPressed: () => Navigator.pop(context, null),
              child: Text(t.dialog_cancel),
            ),
            adaptiveDialogAction(
              context: context,
              isDestructiveAction: true,
              onPressed: () =>
                  Navigator.pop(context, <DeletionPropagationCandidate>[
                    for (final int i in _checked) widget.views[i].candidate,
                  ]),
              child: Text(t.delete_prompt_delete_selected),
            ),
          ],
        ),
      ),
    );
  }
}

/// 决定「删除确认框是否/此刻弹」+ 会话级防骚扰，经全局 navigatorKey 弹出并应用用户
/// 确认的删除，随后推进删除墓碑消费基线（已复核到 highWaterMs，压制已看过的、放行更新
/// 的删除）。范式仿 [SyncConflictPrompter]：纯内存单飞 + 随会话失效。
class DeletionPromptPrompter with PromptQueue {
  bool dialogOpen = false;
  final Set<String> _snoozed = <String>{};

  static String _fp(DeletionPropagationCandidate c) =>
      '${c.mediaType}|${c.itemKey}';

  bool shouldPrompt({
    required List<DeletionCandidateView> views,
    required ConflictSource source,
    required bool inBook,
  }) {
    if (views.isEmpty) return false;
    if (dialogOpen) return false;
    if (source == ConflictSource.background) return false;
    if (source == ConflictSource.auto) {
      if (inBook) return false;
      final bool allSnoozed = views.every(
        (DeletionCandidateView v) => _snoozed.contains(_fp(v.candidate)),
      );
      if (allSnoozed) return false;
    }
    return true;
  }

  void _markDismissed(List<DeletionCandidateView> views) {
    for (final DeletionCandidateView v in views) {
      _snoozed.add(_fp(v.candidate));
    }
  }

  /// 按 [shouldPrompt] 决策弹出确认框。用户确认（返回非 null 选择）→ [applyDeletions]
  /// 删本地并记录 [reviews] 中逐条展示的删除版本。取消时仅本会话静默，不写入。
  /// [highWaterMsByScope] 仅供老报告兼容，不能用来处理晚发布的删除。
  ///
  /// BUG-1571：双通道 sweep 逐通道调 present，两批候选会在同一次 sweep 内先后到达。
  /// 经 [PromptQueue] 串行排队呈现——旧实现在第一批弹窗还开着时把第二批直接判掉且
  /// 不 snooze、不推进基线，那批删除就此静默消失。
  Future<void> present({
    required GlobalKey<NavigatorState> navigatorKey,
    required FushiDatabase db,
    required List<DeletionCandidateView> views,
    required Map<String, int> highWaterMsByScope,
    List<DeletionReview> reviews = const <DeletionReview>[],
    required ApplyDeletions applyDeletions,
    required ConflictSource source,
    required bool inBook,
  }) => enqueuePrompt(
    () => _presentNow(
      navigatorKey: navigatorKey,
      db: db,
      views: views,
      highWaterMsByScope: highWaterMsByScope,
      reviews: reviews,
      applyDeletions: applyDeletions,
      source: source,
      inBook: inBook,
    ),
  );

  Future<void> _presentNow({
    required GlobalKey<NavigatorState> navigatorKey,
    required FushiDatabase db,
    required List<DeletionCandidateView> views,
    required Map<String, int> highWaterMsByScope,
    List<DeletionReview> reviews = const <DeletionReview>[],
    required ApplyDeletions applyDeletions,
    required ConflictSource source,
    required bool inBook,
  }) async {
    if (!shouldPrompt(views: views, source: source, inBook: inBook)) return;
    final BuildContext? ctx = navigatorKey.currentContext;
    if (ctx == null) return; // navigatorKey 未 attach，null 安全。
    dialogOpen = true;
    try {
      final List<DeletionPropagationCandidate>? confirmed =
          await showAppDialog<List<DeletionPropagationCandidate>>(
            context: ctx,
            barrierDismissible: false,
            builder: (_) => DeletionPromptDialog(views: views),
          );
      if (confirmed == null) {
        // 取消 = 稍后再提醒：本会话静默，基线不动。
        _markDismissed(views);
        return;
      }
      if (confirmed.isNotEmpty) await applyDeletions(confirmed);
      // 用户已复核这批（无论删了几条），只压制看过的版本。
      final SyncRepository repo = SyncRepository(db);
      if (reviews.isNotEmpty) {
        await repo.recordDeletionReviews(reviews);
        return;
      }
      // 仅兼容不携带逐条版本的老报告。
      for (final MapEntry<String, int> e in highWaterMsByScope.entries) {
        if (e.value <= 0) continue;
        await repo.setDeletionTombstonesBaselineMs(
          SyncChannelScope.byId(e.key),
          e.value,
        );
      }
    } finally {
      dialogOpen = false;
    }
  }
}
