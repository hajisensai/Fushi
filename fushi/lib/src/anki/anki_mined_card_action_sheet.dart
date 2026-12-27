import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/mining/popup_mining_scheme_summary.dart'
    show miningDeckPath;
import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/src/anki/anki_field_value_view.dart';
import 'package:fushi/src/anki/anki_main_definition_swapper.dart';
import 'package:fushi/src/anki/anki_overwrite_fields_selector.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveSegmentedButton;
import 'package:fushi/src/anki/mined_card_tap_policy.dart';
import 'package:fushi/src/anki/mined_card_undo.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart'
    show FushiDialogHeroIcon, FushiHeroTone;
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/components/fushi_text_selection.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiListItem;

/// BUG-1040：把「一段期间内让查词弹窗让位」的执行权交回宿主页面的钩子。
///
/// 查词弹窗是**原生平台视图**（桌面 WebView2 / Android platform view），靠 airspace
/// 永远画在 Flutter 层之上——任何 `showDialog` 弹出来的东西都会被它盖住（BUG-797 已
/// 在「选择句子上下文」对话框上踩过同一个坑）。所以本文件的对话框不能自己解决层级，
/// 必须由持有弹窗层的宿主页面在对话框期间把弹窗停靠屏外。两条查词车道
/// （`BaseSourcePageState` / `DictionaryPageMixin`）各实现一份并传进来；为 null 时
/// 原样执行（无弹窗层的宿主，如纯查词页）。
typedef LookupPopupHiddenRunner =
    Future<T> Function<T>(Future<T> Function() body);

/// [LookupPopupHiddenRunner] 缺省实现：直接跑，不动任何层级。
Future<T> _runDirect<T>(Future<T> Function() body) => body();

/// TODO-1007/1008：点查词弹窗「✓」（卡已存在）时弹出操作选择 + note viewer。
/// 根因修复：旧行为点 ✓ 默默 return / 只覆写最近一张，把别处/上次会话建的同词卡挡死。
/// 现在每次点 ✓ 都显式让用户选：命中多张全部列出；每张可覆写/查看·打开；顶部恒有
/// 新增为重复卡。两后端解耦：repo 提供 findMatchingNotes/noteFields/openNoteInAnki；
/// mineNew/overwrite 复用宿主已有制卡/覆盖链路，本文件只负责 UI 选择。

/// 宿主制卡 / 覆写动作的回传：是否 AnkiConnect 成功（可进第三态）+ 笔记句柄。
typedef AnkiCardMutationResult = ({bool ankiConnect, AnkiNoteHandle? note});

/// 用户选定动作的结果（回传 popup.js 刷新 ✓/+ 态）。
@immutable
class AnkiMinedCardActionResult {
  const AnkiMinedCardActionResult({
    required this.mined,
    this.ankiConnect = false,
    this.note,
  });

  const AnkiMinedCardActionResult.unchanged()
    : mined = true,
      ankiConnect = false,
      note = null;

  final bool mined;
  final bool ankiConnect;
  final AnkiNoteHandle? note;
}

/// 弹出操作选择并执行用户选择，返回结果。matches 由调用方先用
/// BaseAnkiRepository.findMatchingNotes 查好（命中多张全部传入）。
///
/// BUG-1040：从底部 sheet 改为**居中对话框**。这是个「必须当场做决定」的模态选择
/// （覆写哪张 / 新增重复卡 / 去 Anki 看），不是可下拉浏览的内容面板；底部 sheet 贴在
/// 屏幕下沿、在视频页还会被播放器控件与窗口边缘裁掉半截（用户附图里进度条已被切）。
/// 与同族的 [showAnkiNoteViewer] / `showAdvancedMiningDialog` 统一走 [showAppDialog]。
///
/// 反馈 JNyykxvuY9：后端删得了（[BaseAnkiRepository.canDeleteMinedNotes]）时，每张
/// 命中卡多一个次要动作「从 Anki 删除这张卡」——在本对话框里先确认再删；✓ 单击
/// 行为不变，不新增手势。[expression] 用于删完通知界面重新探测这个词的制卡态。
///
/// [popupFields]：查词弹窗的制卡载荷，给卡片详情里的「换主释义」用
/// （[AnkiMainDefinitionSwapper]）；不给就不出那一行。
///
/// [target]：从哪颗制卡方案按钮来的（名字 + 它写进的牌组），标题下多一行（拍板台 pr5389b）。
Future<AnkiMinedCardActionResult> showAnkiMinedCardActionSheet({
  required BuildContext context,
  required List<MinedNoteRef> matches,
  required BaseAnkiRepository repo,
  required Future<AnkiCardMutationResult> Function() mineNew,
  required Future<AnkiCardMutationResult> Function(AnkiNoteHandle note)
  overwrite,
  String? expression,
  Map<String, String>? popupFields,
  MinedCardButtonTarget? target,
}) async {
  final result = await showAppDialog<AnkiMinedCardActionResult>(
    context: context,
    // 制卡/覆写是有副作用的选择，误触 barrier 就丢掉整次操作——只允许显式取消。
    barrierDismissible: false,
    // 制卡是阅读的一部分：操作单盖着学习页也照常计时（BUG-3994）。
    studyClockTransparent: true,
    builder: (dialogContext) => _MinedCardActionDialog(
      matches: matches,
      repo: repo,
      mineNew: mineNew,
      overwrite: overwrite,
      expression: expression,
      popupFields: popupFields,
      target: target,
    ),
  );
  return result ?? const AnkiMinedCardActionResult.unchanged();
}

/// 制卡载荷里的伴随键：这次点的是哪颗制卡方案按钮（弹窗桥 `minedCardAction` 的意图参数
/// `buttonLabel` 带来）。制卡后端不认它、原样忽略。
const String kMinedCardButtonLabelField = 'miningButtonLabel';

/// 操作单从哪颗制卡方案按钮来：按钮名 + 它写进的牌组全名（不知道时 null）。
typedef MinedCardButtonTarget = ({String label, String? deckName});

class _MinedCardActionDialog extends StatefulWidget {
  const _MinedCardActionDialog({
    required this.matches,
    required this.repo,
    required this.mineNew,
    required this.overwrite,
    this.expression,
    this.popupFields,
    this.target,
  });

  final MinedCardButtonTarget? target;
  final List<MinedNoteRef> matches;
  final String? expression;
  final Map<String, String>? popupFields;
  final BaseAnkiRepository repo;
  final Future<AnkiCardMutationResult> Function() mineNew;
  final Future<AnkiCardMutationResult> Function(AnkiNoteHandle note) overwrite;

  @override
  State<_MinedCardActionDialog> createState() => _MinedCardActionDialogState();
}

class _MinedCardActionDialogState extends State<_MinedCardActionDialog> {
  bool _busy = false;

  /// 拍板 lt2wobUYfE：「覆写哪些字段」一个都没勾时覆写按钮禁用。
  bool _nothingSelected = false;

  /// 反馈 u1ikGj0ams：这种笔记类型选了「追加语境」——同一颗按钮写的是下一个空编号槽，
  /// 文案跟着换。
  bool _appendContext = false;
  AnkiNoteHandle? _viewingNote;

  /// 还在的命中卡：删掉一张就从这里摘掉，删光了关对话框。
  late List<MinedNoteRef> _matches = List<MinedNoteRef>.of(widget.matches);

  /// 正在确认删除的那张（对话框内的状态切换，不叠第二个模态，同 BUG-2503）。
  MinedNoteRef? _confirmingDelete;

  Future<void> _runDelete(MinedNoteRef note) async {
    if (_busy) return;
    setState(() => _busy = true);
    final MinedCardDeleteResult result = await deleteMinedCard(
      repo: widget.repo,
      note: note.note,
      expression: widget.expression,
    );
    if (!mounted) return;
    FushiToast.show(
      msg: minedCardDeleteResultText(result),
      severity: minedCardDeleteResultSeverity(result),
    );
    if (result == MinedCardDeleteResult.failed) {
      setState(() {
        _busy = false;
        _confirmingDelete = null;
      });
      return;
    }
    final List<MinedNoteRef> remaining = <MinedNoteRef>[
      for (final MinedNoteRef m in _matches)
        if (m.note != note.note) m,
    ];
    if (remaining.isEmpty) {
      // 删光了：这个词已不在库里。弹窗收到回包后照常重问 duplicateCheck，✓ 变回 +。
      popAppDialog<AnkiMinedCardActionResult>(
        context,
        const AnkiMinedCardActionResult(mined: false),
      );
      return;
    }
    setState(() {
      _busy = false;
      _confirmingDelete = null;
      _matches = remaining;
    });
  }

  Widget _buildDeleteConfirm(BuildContext context, MinedNoteRef note) {
    final String preview = note.preview.isEmpty
        ? '#${note.note.noteId}'
        : note.preview;
    return FushiAlertDialog(
      icon: const FushiDialogHeroIcon(
        icon: FushiIcons.delete,
        tone: FushiHeroTone.destructive,
      ),
      title: Text(t.anki_mined_delete_confirm_title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(preview, maxLines: 3, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 8),
          Text(
            t.anki_mined_delete_confirm_body,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: FushiLinearProgressIndicator(),
            ),
        ],
      ),
      actions: [
        FushiTextButton(
          onPressed: _busy
              ? null
              : () => setState(() => _confirmingDelete = null),
          child: Text(t.dialog_cancel),
        ),
        FushiTextButton(
          key: const ValueKey<String>('anki-mined-delete-confirm'),
          destructive: true,
          onPressed: _busy ? null : () => _runDelete(note),
          child: Text(t.dialog_delete),
        ),
      ],
    );
  }

  Future<void> _runMineNew() async {
    if (_busy) return;
    setState(() => _busy = true);
    // TODO-1007 健壮性：宿主回调（repo.mineEntry/loadSettings 等网络/平台通道）
    // 可能抛错。无 try/catch 会让 _busy 永久卡 true（进度条不消、无任何反馈）。
    final AnkiCardMutationResult r;
    try {
      r = await widget.mineNew();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      FushiToast.show(
        msg: t.anki_card_action_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    // 等待期间制卡链路可能在同一导航器上叠出别的对话框（降级提示），只关自己。
    popAppDialog<AnkiMinedCardActionResult>(
      context,
      AnkiMinedCardActionResult(
        mined: true,
        ankiConnect: r.ankiConnect,
        note: r.note,
      ),
    );
  }

  Future<void> _runOverwrite(AnkiNoteHandle note) async {
    if (_busy) return;
    setState(() => _busy = true);
    // TODO-1007 健壮性：同 _runMineNew，宿主覆写回调抛错时复位 _busy + 反馈。
    final AnkiCardMutationResult r;
    try {
      r = await widget.overwrite(note);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      FushiToast.show(
        msg: t.anki_card_action_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    // 等待期间制卡链路可能在同一导航器上叠出别的对话框（降级提示），只关自己。
    popAppDialog<AnkiMinedCardActionResult>(
      context,
      AnkiMinedCardActionResult(
        mined: true,
        ankiConnect: r.ankiConnect,
        note: r.note,
      ),
    );
  }

  void _viewNote(AnkiNoteHandle note) {
    if (_busy) return;
    // BUG-2503: viewing a candidate is a state transition inside this route,
    // not a second modal placed over the still-open candidate dialog.
    setState(() => _viewingNote = note);
  }

  @override
  Widget build(BuildContext context) {
    final MinedNoteRef? confirming = _confirmingDelete;
    if (confirming != null) return _buildDeleteConfirm(context, confirming);
    final AnkiNoteHandle? viewingNoteId = _viewingNote;
    if (viewingNoteId != null) {
      return _AnkiNoteViewerDialog(
        key: ValueKey<AnkiNoteHandle>(viewingNoteId),
        repo: widget.repo,
        note: viewingNoteId,
        overwrite: widget.overwrite,
        popupFields: widget.popupFields,
        onBack: () => setState(() => _viewingNote = null),
      );
    }
    final theme = Theme.of(context);
    final matches = _matches;
    final bool canDelete = widget.repo.canDeleteMinedNotes;
    // 窄屏（手机）时不硬撑 420，取可用宽度的九成，避免对话框横向溢出。
    final double width = MediaQuery.sizeOf(context).width * 0.9 < 420
        ? MediaQuery.sizeOf(context).width * 0.9
        : 420;
    return FushiAlertDialog(
      icon: const FushiDialogHeroIcon(
        icon: FushiIcons.ankiCard,
        tone: FushiHeroTone.primary,
      ),
      title: Text(switch (widget.repo.minedNoteHome) {
        MinedNoteHome.anki => t.anki_mined_card_title,
        MinedNoteHome.fushiReview => t.anki_mined_card_title_review,
      }),
      content: SizedBox(
        width: width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.target case final MinedCardButtonTarget target)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text.rich(
                  TextSpan(
                    text: target.label,
                    style: theme.textTheme.titleSmall,
                    children: <InlineSpan>[
                      if (target.deckName case final String deck)
                        TextSpan(
                          text: '\n${t.anki_deck}  ${miningDeckPath(deck)}',
                          style: theme.textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
              ),
            Text(
              matches.length > 1
                  ? t.anki_mined_multiple_matches(count: matches.length)
                  : t.anki_mined_card_subtitle,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            // 反馈 nWWjBp3Clo：覆写只改勾选的字段（按笔记类型记住），预制卡组里的其余
            // 字段保留。字段清单取第一张命中卡（命中卡同为当前笔记类型）。
            if (matches.isNotEmpty)
              AnkiOverwriteFieldsSelector(
                key: ValueKey<AnkiNoteHandle>(matches.first.note),
                repo: widget.repo,
                note: matches.first.note,
                enabled: !_busy,
                onNothingSelectedChanged: (bool nothing) =>
                    setState(() => _nothingSelected = nothing),
                onAppendContextChanged: (bool append) =>
                    setState(() => _appendContext = append),
              ),
            // AlertDialog 的 content 拿到的是**有界**高度（Dialog 已按屏幕减 inset 收口），
            // 故此处 Flexible + shrinkWrap 列表安全：命中少时按内容高，多时自身滚动。
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: matches.length,
                itemBuilder: (context, i) {
                  final note = matches[i];
                  final preview = note.preview.isEmpty
                      ? '#${note.note.noteId}'
                      : note.preview;
                  // M3E 分段卡片：一张已有卡一段（首尾大圆角、行间 2px），
                  // 行首 Anki 卡方形色块。
                  return FushiGroupedListItem(
                    index: i,
                    count: matches.length,
                    child: FushiListItem(
                      leading: const FushiListLeadingIcon(
                        FushiIcons.ankiCard,
                        shape: FushiLeadingShape.square,
                      ),
                      title: Text(
                        preview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      titleMaxLines: 2,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          FushiIconButtonControl.filledTonal(
                            tooltip: _appendContext
                                ? t.anki_mined_action_append_context
                                : t.anki_mined_action_overwrite,
                            icon: FushiIcon(
                              _appendContext ? FushiIcons.add : FushiIcons.edit,
                            ),
                            onPressed: _busy || _nothingSelected
                                ? null
                                : () => _runOverwrite(note.note),
                          ),
                          FushiIconButtonControl(
                            tooltip: _viewLabel(widget.repo),
                            icon: const FushiIcon(FushiIcons.openInNew),
                            onPressed: _busy
                                ? null
                                : () => _viewNote(note.note),
                          ),
                          // 反馈 JNyykxvuY9：次要动作「从 Anki 删除这张卡」，点下先在
                          // 本对话框里确认。后端删不了（AnkiMobile / 互联转发）就不出。
                          if (canDelete)
                            FushiIconButtonControl(
                              key: ValueKey<String>(
                                'anki-mined-delete-${note.note.noteId}',
                              ),
                              tooltip: _deleteLabel(widget.repo),
                              icon: const FushiIcon(FushiIcons.delete),
                              onPressed: _busy
                                  ? null
                                  : () => setState(
                                      () => _confirmingDelete = note,
                                    ),
                            ),
                        ],
                      ),
                      onTap: _busy ? null : () => _viewNote(note.note),
                    ),
                  );
                },
              ),
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: FushiLinearProgressIndicator(),
              ),
          ],
        ),
      ),
      actions: [
        FushiTextButton(
          // 制卡请求期间也保持可点：本框是 `barrierDismissible: false`，iOS 上既没有
          // 系统返回键、对话框路由也没有侧滑返回，而远端制卡 POST 的超时是 60 秒
          // ——禁用这颗按钮就是「点了制卡，整屏冻住一分钟」。关闭只解绑 UI，请求
          // 继续跑完（下面每处 setState 都有 mounted 守卫）。
          onPressed: () => Navigator.of(context).pop(),
          child: Text(_busy ? t.dialog_background_close : t.dialog_cancel),
        ),
        FushiFilledButton.tonalIcon(
          onPressed: _busy ? null : _runMineNew,
          icon: const FushiIcon(FushiIcons.add),
          label: Text(t.anki_mined_action_add_duplicate),
        ),
      ],
    );
  }
}

/// TODO-1007/1008：只读 note viewer——拉取已存在卡片现有字段展示，提供覆写与在 Anki
/// 中打开。不做字段内联编辑（超范围）。覆写成功时返回结果给上层收口刷新。
Future<AnkiMinedCardActionResult?> showAnkiNoteViewer({
  required BuildContext context,
  required BaseAnkiRepository repo,
  required AnkiNoteHandle note,
  required Future<AnkiCardMutationResult> Function(AnkiNoteHandle note)
  overwrite,
}) {
  return showAppDialog<AnkiMinedCardActionResult>(
    context: context,
    barrierDismissible: false,
    studyClockTransparent: true,
    builder: (_) =>
        _AnkiNoteViewerDialog(repo: repo, note: note, overwrite: overwrite),
  );
}

class _AnkiNoteViewerDialog extends StatefulWidget {
  const _AnkiNoteViewerDialog({
    super.key,
    required this.repo,
    required this.note,
    required this.overwrite,
    this.popupFields,
    this.onBack,
  });

  final BaseAnkiRepository repo;
  final AnkiNoteHandle note;
  final Future<AnkiCardMutationResult> Function(AnkiNoteHandle note) overwrite;
  final Map<String, String>? popupFields;
  final VoidCallback? onBack;

  @override
  State<_AnkiNoteViewerDialog> createState() => _AnkiNoteViewerDialogState();
}

class _AnkiNoteViewerDialogState extends State<_AnkiNoteViewerDialog> {
  Map<String, String>? _fields;
  bool _loading = true;
  bool _busy = false;

  /// 拍板 lt2wobUYfE：「覆写哪些字段」一个都没勾时覆写按钮禁用。
  bool _nothingSelected = false;

  /// 反馈 u1ikGj0ams：这种笔记类型选了「追加语境」——同一颗按钮写的是下一个空编号槽，
  /// 文案跟着换。
  bool _appendContext = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    Map<String, String>? fields;
    try {
      fields = await widget.repo.noteFields(widget.note);
    } catch (e, stack) {
      // 拉字段失败（主机掉线 / Anki 没开 / 请求超时）不能就停在转圈上：一个永远
      // 转圈、又没有关闭按钮的框，在 iOS 上和卡死没有区别（见下面 actions 里补的
      // 关闭键）。失败落错误日志，UI 退出加载态。
      ErrorLogService.instance.log('AnkiNoteViewer.load', e, stack);
    }
    if (!mounted) return;
    setState(() {
      _fields = fields;
      _loading = false;
    });
  }

  Future<void> _openInAnki() async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await widget.repo.openNoteInAnki(widget.note);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!ok) {
      FushiToast.show(
        msg: switch (widget.repo.minedNoteHome) {
          MinedNoteHome.anki => t.anki_note_open_failed,
          MinedNoteHome.fushiReview => t.anki_note_open_failed_review,
        },
        severity: ToastSeverity.error,
      );
    }
  }

  Future<void> _overwrite() async {
    if (_busy) return;
    setState(() => _busy = true);
    // TODO-1007 健壮性：note viewer 覆写同样可能抛错，复位 _busy + 反馈，不卡进度。
    final AnkiCardMutationResult r;
    try {
      r = await widget.overwrite(widget.note);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      FushiToast.show(
        msg: t.anki_card_action_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    // 等待期间制卡链路可能在同一导航器上叠出别的对话框（降级提示），只关自己。
    popAppDialog<AnkiMinedCardActionResult>(
      context,
      AnkiMinedCardActionResult(
        mined: true,
        ankiConnect: r.ankiConnect,
        note: r.note,
      ),
    );
  }

  Widget _buildFields(List<MapEntry<String, String>> nonEmpty) {
    if (_loading) {
      return SizedBox(
        height: 80,
        child: Center(child: FushiLoadingView(compact: true)),
      );
    }
    if (nonEmpty.isEmpty) return Text(t.anki_note_viewer_empty);
    // 字段逐段铺成分段卡片：字段名 primary 小标题 + 可选中正文。
    return SingleChildScrollView(
      child: FushiGroupedList(
        children: [
          for (final e in nonEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: _AnkiNoteField(label: e.key, value: e.value),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final fields = _fields;
    final List<MapEntry<String, String>> nonEmpty = fields == null
        ? const []
        : fields.entries.where((e) => e.value.trim().isNotEmpty).toList();
    return FushiAlertDialog(
      title: Row(
        children: <Widget>[
          if (widget.onBack != null)
            FushiIconButtonControl.filledTonal(
              onPressed: _busy ? null : widget.onBack,
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              icon: const FushiIcon(FushiIcons.back),
            ),
          if (widget.onBack != null) const SizedBox(width: 8),
          Expanded(child: Text(t.anki_note_viewer_title)),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // 反馈 nWWjBp3Clo：从这里覆写同样只改勾选的字段。
            AnkiOverwriteFieldsSelector(
              repo: widget.repo,
              note: widget.note,
              enabled: !_busy,
              onNothingSelectedChanged: (bool nothing) =>
                  setState(() => _nothingSelected = nothing),
              onAppendContextChanged: (bool append) =>
                  setState(() => _appendContext = append),
            ),
            AnkiMainDefinitionSwapper(
              repo: widget.repo,
              note: widget.note,
              fields: widget.popupFields,
              enabled: !_busy,
              onBusyChanged: (bool busy) => setState(() => _busy = busy),
              onChanged: () => unawaited(_load()),
            ),
            Flexible(child: _buildFields(nonEmpty)),
          ],
        ),
      ),
      actions: [
        // 本框先前只有「在 Anki 中打开」「覆写」两颗按钮，没有任何关闭入口，全靠
        // barrier 可点兜底；iOS 上没有系统返回键、对话框路由也没有侧滑返回，用户
        // 看不到出口就会当成卡死（尤其字段还在转圈时）。
        FushiTextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t.dialog_close),
        ),
        // BUG-3790：按钮说的是卡真正住的地方（Anki / Fushi 复习）；后端打不开
        // （远端制卡、AnkiMobile 等）就不出这颗按钮。
        if (widget.repo.canOpenMinedNote)
          FushiTextButton(
            onPressed: _busy ? null : _openInAnki,
            child: Text(switch (widget.repo.minedNoteHome) {
              MinedNoteHome.anki => t.anki_note_viewer_open_in_anki,
              MinedNoteHome.fushiReview => t.anki_note_viewer_open_in_review,
            }),
          ),
        FushiFilledButton(
          onPressed: _busy || _nothingSelected ? null : _overwrite,
          child: Text(
            _appendContext
                ? t.anki_mined_action_append_context
                : t.anki_mined_action_overwrite,
          ),
        ),
      ],
    );
  }
}

/// 已有卡行尾「查看」按钮的提示：能打开时说去哪打开（BUG-3790），打不开只说查看。
/// 「删除」动作的文案：卡住在 Anki 还是 Fushi 复习里（BUG-3790 同口径）。
String _deleteLabel(BaseAnkiRepository repo) => switch (repo.minedNoteHome) {
  MinedNoteHome.anki => t.anki_mined_action_delete,
  MinedNoteHome.fushiReview => t.anki_mined_action_delete_review,
};

String _viewLabel(BaseAnkiRepository repo) {
  if (!repo.canOpenMinedNote) return t.anki_mined_action_view_only;
  return switch (repo.minedNoteHome) {
    MinedNoteHome.anki => t.anki_mined_action_view,
    MinedNoteHome.fushiReview => t.anki_mined_action_view_review,
  };
}

/// Shared original-note field UI for source review and the existing viewer.
/// Values remain selectable in view mode and retain their complete HTML in
/// diff mode; no hidden truncation is permitted when approving a patch.
class _AnkiNoteField extends StatelessWidget {
  const _AnkiNoteField({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String preview = BaseAnkiRepository.previewFromFieldValue(
      value,
      maxLen: value.length + 1,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: context.fushiType.labelMediumEmphasized.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: 2),
        FushiSelectableText(
          preview.isEmpty ? value : preview,
          style: theme.textTheme.bodyMedium,
        ),
      ],
    );
  }
}

/// Select the specific original-note fields to patch; no Anki mutation occurs
/// here. The repository verifies the snapshot before and after the write.
Future<Map<String, String>?> showAnkiSourceNoteChanges({
  required BuildContext context,
  required Map<String, String> original,
  required Map<String, String> candidate,
}) => showAppDialog<Map<String, String>>(
  context: context,
  barrierDismissible: false,
  studyClockTransparent: true,
  builder: (_) =>
      _AnkiSourceNoteChangesDialog(original: original, candidate: candidate),
);

class _AnkiSourceNoteChangesDialog extends StatefulWidget {
  const _AnkiSourceNoteChangesDialog({
    required this.original,
    required this.candidate,
  });
  final Map<String, String> original;
  final Map<String, String> candidate;
  @override
  State<_AnkiSourceNoteChangesDialog> createState() =>
      _AnkiSourceNoteChangesDialogState();
}

class _AnkiSourceNoteChangesDialogState
    extends State<_AnkiSourceNoteChangesDialog> {
  final Set<String> _selected = <String>{};
  AnkiFieldViewMode _mode = AnkiFieldViewMode.preview;
  @override
  Widget build(BuildContext context) {
    final List<String> changed = widget.candidate.keys
        .where(
          (String key) =>
              widget.original.containsKey(key) &&
              widget.original[key] != widget.candidate[key],
        )
        .toList();
    return FushiAlertDialog(
      icon: const FushiDialogHeroIcon(
        icon: FushiIcons.swap,
        tone: FushiHeroTone.tertiary,
      ),
      title: Text(t.card_source_review_changes),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(t.card_source_review_conflict_warning),
              const SizedBox(height: 12),
              if (changed.isNotEmpty) ...<Widget>[
                Row(
                  children: <Widget>[
                    FushiCheckbox(
                      key: const ValueKey<String>('anki-source-select-all'),
                      value: changed.every(_selected.contains),
                      onChanged: (bool? value) => setState(() {
                        _selected.clear();
                        if (value == true) _selected.addAll(changed);
                      }),
                    ),
                    Flexible(child: Text(t.batch_select_all)),
                  ],
                ),
                adaptiveSegmentedButton<AnkiFieldViewMode>(
                  context: context,
                  segments: <ButtonSegment<AnkiFieldViewMode>>[
                    ButtonSegment<AnkiFieldViewMode>(
                      value: AnkiFieldViewMode.preview,
                      label: Text(t.card_source_review_view_preview),
                    ),
                    ButtonSegment<AnkiFieldViewMode>(
                      value: AnkiFieldViewMode.source,
                      label: Text(t.card_source_review_view_source),
                    ),
                  ],
                  selected: <AnkiFieldViewMode>{_mode},
                  onSelectionChanged: (Set<AnkiFieldViewMode> s) =>
                      setState(() => _mode = s.first),
                ),
                const SizedBox(height: 12),
              ],
              if (changed.isEmpty) Text(t.card_source_review_no_changes),
              for (final String field in changed)
                FushiExpansionTile(
                  key: ValueKey<String>('anki-source-expand-$field'),
                  title: Text(field),
                  leading: FushiCheckbox(
                    key: ValueKey<String>('anki-source-change-$field'),
                    value: _selected.contains(field),
                    onChanged: (bool? value) => setState(() {
                      if (value == true) {
                        _selected.add(field);
                      } else {
                        _selected.remove(field);
                      }
                    }),
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  children: <Widget>[
                    AnkiFieldValueView(
                      label: t.card_source_review_before,
                      value: widget.original[field]!,
                      mode: _mode,
                    ),
                    const SizedBox(height: 12),
                    AnkiFieldValueView(
                      label: t.card_source_review_after,
                      value: widget.candidate[field]!,
                      mode: _mode,
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        FushiTextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t.dialog_cancel),
        ),
        FushiFilledButton(
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.of(context).pop(<String, String>{
                  for (final String field in _selected)
                    field: widget.candidate[field]!,
                }),
          child: Text(t.card_source_review_save),
        ),
      ],
    );
  }
}

/// 回读不了 Anki 的后端（AnkiMobile）上点 ✓ 时的裁决框。
///
/// 为什么单独一个框而不是复用 [showAnkiMinedCardActionSheet]：那个框的每一项都锚在一张
/// **真实的 note id** 上（覆写这张 / 查看这张），而这里一个 id 都拿不到——AnkiMobile 的
/// URL scheme 既不回传 note id，也没有按 id 打开的入口（见
/// [BaseAnkiRepository.canVerifyExistingCards]）。能给的只有两个诚实的出口：
///   · 再加一张卡（卡确实还在、或就是想要第二张）→ [mineNew]；
///   · 「我已经在 Anki 里删了」→ [BaseAnkiRepository.forgetMinedCard]，✓ 立刻变回 +。
/// 「在 Anki 里查看」不在这里重复：词头旁边的 ↗ 按钮本来就是干这个的（按词搜索）。
Future<AnkiMinedCardActionResult> showAnkiUnverifiedMinedCardDialog({
  required BuildContext context,
  required BaseAnkiRepository repo,
  required String expression,
  required Future<AnkiCardMutationResult> Function() mineNew,
}) async {
  final AnkiMinedCardActionResult? result =
      await showAppDialog<AnkiMinedCardActionResult>(
        context: context,
        // 与同族操作单同口径：有副作用的选择，误触 barrier 不该丢掉整次操作。
        barrierDismissible: false,
        studyClockTransparent: true,
        builder: (dialogContext) => _UnverifiedMinedCardDialog(
          repo: repo,
          expression: expression,
          mineNew: mineNew,
        ),
      );
  // 取消 = 什么都没发生，制卡态保持原样（账本仍记着这个词）。
  return result ?? const AnkiMinedCardActionResult.unchanged();
}

class _UnverifiedMinedCardDialog extends StatefulWidget {
  const _UnverifiedMinedCardDialog({
    required this.repo,
    required this.expression,
    required this.mineNew,
  });

  final BaseAnkiRepository repo;
  final String expression;
  final Future<AnkiCardMutationResult> Function() mineNew;

  @override
  State<_UnverifiedMinedCardDialog> createState() =>
      _UnverifiedMinedCardDialogState();
}

class _UnverifiedMinedCardDialogState
    extends State<_UnverifiedMinedCardDialog> {
  bool _busy = false;

  Future<void> _runMineNew() async {
    if (_busy) return;
    setState(() => _busy = true);
    // 宿主回调会打平台通道（AnkiMobile 是 openUrl），抛错时必须复位 _busy，
    // 否则进度条不消、两个出口全灰（与 [_MinedCardActionDialogState] 同口径）。
    final AnkiCardMutationResult r;
    try {
      r = await widget.mineNew();
    } catch (e, stack) {
      ErrorLogService.instance.log('AnkiUnverifiedMinedCard.mineNew', e, stack);
      if (!mounted) return;
      setState(() => _busy = false);
      FushiToast.show(
        msg: t.anki_card_action_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    // 等待期间制卡链路可能在同一导航器上叠出别的对话框（降级提示），只关自己。
    popAppDialog<AnkiMinedCardActionResult>(
      context,
      AnkiMinedCardActionResult(
        mined: true,
        ankiConnect: r.ankiConnect,
        note: r.note,
      ),
    );
  }

  Future<void> _runForget() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      // 返回值刻意不分流：账本里本来就没有这个词（别处清过 / 溢出淘汰了）与刚划掉
      // 是同一个终态——「Anki 里没有这张卡」，提示与回传都一样。
      await widget.repo.forgetMinedCard(widget.expression);
    } catch (e, stack) {
      ErrorLogService.instance.log('AnkiUnverifiedMinedCard.forget', e, stack);
      if (!mounted) return;
      setState(() => _busy = false);
      FushiToast.show(
        msg: t.anki_card_action_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    FushiToast.show(msg: t.anki_mined_forget_done);
    popAppDialog<AnkiMinedCardActionResult>(
      context,
      const AnkiMinedCardActionResult(mined: false),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // 窄屏（手机）时不硬撑 420，与同族对话框同一口径。
    final double available = MediaQuery.sizeOf(context).width * 0.9;
    final double width = available < 420 ? available : 420;
    return FushiAlertDialog(
      icon: const FushiDialogHeroIcon(
        icon: FushiIcons.help,
        tone: FushiHeroTone.tertiary,
      ),
      title: Text(t.anki_mined_unverified_title),
      content: SizedBox(
        width: width,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              t.anki_mined_unverified_subtitle,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            // 反馈 JNyykxvuY9：AnkiMobile 只有 URL scheme，Fushi 删不了卡——说清楚去哪删。
            Text(
              t.anki_mined_delete_in_ankimobile_hint,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            // 两个出口做成一组分段卡片行：再加一张 = primary 色块，划掉 = error 色块。
            FushiGroupedList(
              children: <Widget>[
                FushiListItem(
                  key: const ValueKey<String>('anki-mined-unverified-add'),
                  leading: const FushiListLeadingIcon(
                    FushiIcons.add,
                    tone: FushiCardTone.primary,
                  ),
                  title: Text(t.anki_mined_action_add_duplicate),
                  onTap: _busy ? null : _runMineNew,
                ),
                FushiListItem(
                  key: const ValueKey<String>('anki-mined-unverified-forget'),
                  leading: const FushiListLeadingIcon(
                    FushiIcons.delete,
                    tone: FushiCardTone.error,
                  ),
                  title: Text(t.anki_mined_action_forget),
                  onTap: _busy ? null : _runForget,
                ),
              ],
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: FushiLinearProgressIndicator(),
              ),
          ],
        ),
      ),
      actions: <Widget>[
        FushiTextButton(
          // 与同族操作单一致：制卡请求期间也保持可点（关闭只解绑 UI，请求跑完）。
          onPressed: () => Navigator.of(context).pop(),
          child: Text(_busy ? t.dialog_background_close : t.dialog_cancel),
        ),
      ],
    );
  }
}

/// TODO-1007/1008：点 ✓ 的宿主侧编排收口（mixin / base_source_page 两条车道共用，
/// 杜绝两份漂移）。单击（[openChooser] 为 false）且 [ankiMinedTapMinesNewDirectly] 成立时
/// 直接按新卡制（[mineNew]），下面的反查与选择都不走。
/// 否则据 [expression]/[reading] 反查 Anki 全部命中卡：
///   - 无命中（探测后被删 / 已不在）→ 直接按新卡制（[mineNew]），相当于「+」。
///   - 有命中 → 弹 [showAnkiMinedCardActionSheet] 让用户选（覆写哪张 / 新增重复卡 /
///     查看·在 Anki 中打开）。
/// 返回值映射成 popup.js 用的 (ankiConnect, note) 元组，由调用方包成 MinePopupResult。
///
/// BUG-2605：[mineNew] 的三条触发路径（「新增为重复卡」/ AnkiMobile「再加一张」/
/// 反查为空后重制）都发生在用户已被告知「这张卡已有」并选择继续之后，所以调用方
/// 构造它时必须给请求拍上 [AnkiMiningPayload.withAllowDuplicate]——否则三个后端的
/// `addNote` 仍按全局「允许重复」偏好（默认关）把这一次判成重复拒掉，按钮等于没有。
///
/// BUG-1040：[runHidden] 由宿主页面传入，用来在**对话框可见期间**把查词弹窗停靠屏外
/// （原生平台视图 airspace 会盖住对话框，见 [LookupPopupHiddenRunner]）。刻意只包住
/// 对话框那一段、不包 [BaseAnkiRepository.findMatchingNotes]——反查是网络往返，Anki
/// 不可达时会一直等到超时，若连它一起藏就会出现「弹窗凭空消失好几秒又回来、期间什么
/// 都没弹」的空窗。
Future<AnkiCardMutationResult> runAnkiMinedCardAction({
  required BuildContext context,
  required BaseAnkiRepository repo,
  required String expression,
  required String reading,
  required Future<AnkiCardMutationResult> Function() mineNew,
  required Future<AnkiCardMutationResult> Function(AnkiNoteHandle note)
  overwrite,
  LookupPopupHiddenRunner? runHidden,
  bool openChooser = false,
  MiningRequestOverrides? overrides,
  Map<String, String>? popupFields,
}) async {
  // 反馈 E0sdqm4h-F：「允许重复」开着时单击 ✓ 就是再制一张，不反查、不弹覆写 / 新增的
  // 选择框。✓ 仍照查重结果显示（告诉用户这词已有卡），只是不再拦住制卡。[mineNew] 本就带
  // allowDuplicate（BUG-2605）。右键 / 长按（[openChooser]）照旧弹选择，覆写 / 查看不丢。
  if (!openChooser && await ankiMinedTapMinesNewDirectly(repo)) {
    return mineNew();
  }
  // 制卡方案按钮（[overrides]，拍板台 b1JDe8McbS）列的是「这种卡」的同词卡。
  final matches = await repo.findMatchingNotesFor(
    expression,
    reading,
    overrides,
  );
  if (matches.isEmpty) {
    // 探测时显示已制卡，但现在 Anki 里查不到（被删/dupes）——直接按新卡制，
    // 等价旧的「点 ✓ 重验后已不在 → 重制」路径，但有反馈不再静默。
    //
    // 前提是这个后端**能回读 Anki**。AnkiMobile 回读不了（见
    // [BaseAnkiRepository.canVerifyExistingCards]）：那里的空结果什么都不证明，既不能
    // 当「卡还在」（用户可能早就在 Anki 里删了，那 ✓ 是谎），也不能当「卡没了」直接
    // 重制（卡还在时就默默多出第二张）。这个判断只有用户知道答案，交还给他。
    if (repo.canVerifyExistingCards) return mineNew();
    if (!context.mounted) {
      return const (ankiConnect: false, note: null);
    }
    final LookupPopupHiddenRunner hideUnverified = runHidden ?? _runDirect;
    final AnkiMinedCardActionResult unverified =
        await hideUnverified<AnkiMinedCardActionResult>(
          () => showAnkiUnverifiedMinedCardDialog(
            context: context,
            repo: repo,
            expression: expression,
            mineNew: mineNew,
          ),
        );
    return (ankiConnect: unverified.ankiConnect, note: unverified.note);
  }
  if (!context.mounted) {
    return const (ankiConnect: false, note: null);
  }
  final String? buttonLabel = popupFields?[kMinedCardButtonLabelField];
  final MinedCardButtonTarget? target = buttonLabel == null
      ? null
      : (
          label: buttonLabel,
          deckName: await repo.miningTargetDeckName(overrides),
        );
  if (!context.mounted) {
    return const (ankiConnect: false, note: null);
  }
  final LookupPopupHiddenRunner hide = runHidden ?? _runDirect;
  final result = await hide<AnkiMinedCardActionResult>(
    () => showAnkiMinedCardActionSheet(
      context: context,
      matches: matches,
      repo: repo,
      mineNew: mineNew,
      overwrite: overwrite,
      expression: expression,
      popupFields: popupFields,
      target: target,
    ),
  );
  return (ankiConnect: result.ankiConnect, note: result.note);
}
