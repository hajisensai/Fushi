import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptiveSegmentedButton;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiListItem, FushiListDensity;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';

/// 存下来的选择对照这张卡**实际有的**字段：笔记类型改过字段名后，旧名字不再算数
/// （与后端 `fieldsForOverwrite` 只点名卡上有的字段同口径）。`null`（全部字段）原样返回。
Set<String>? effectiveOverwriteSelection({
  required List<String> allFields,
  required Set<String>? stored,
}) {
  if (stored == null) return null;
  return <String>{
    for (final String f in allFields)
      if (stored.contains(f)) f,
  };
}

/// 反馈 nWWjBp3Clo：勾 / 取消勾一个字段后的选择（纯函数）。返回值 `null` = 全部字段，
/// 空集 = 一个都不写（[AnkiSettings.overwriteFieldsFor] 同一口径）。
///
/// - 从「全部字段」取消勾一个 → 其余字段；
/// - 勾满全部字段 → 收回 `null`（全部字段，不在设置里留一份等价清单）；
/// - 取消勾最后一个 → 空集（拍板 lt2wobUYfE：允许暂时空选，覆写入口随之禁用）。
Set<String>? toggleOverwriteField({
  required List<String> allFields,
  required Set<String>? selection,
  required String field,
  required bool checked,
}) {
  final Set<String> next = <String>{...(selection ?? allFields.toSet())};
  if (checked) {
    next.add(field);
  } else {
    next.remove(field);
  }
  if (next.isNotEmpty && allFields.every(next.contains)) return null;
  return next;
}

/// 拍板 lt2wobUYfE：「全部字段」行的勾选——勾上 = 全部字段（`null`），取消 = 一个都
/// 不写（空集），即常见的「全选 / 全不选」开关。
Set<String>? toggleAllOverwriteFields({required bool checked}) =>
    checked ? null : <String>{};

/// 一个字段都没勾（覆写按钮应禁用）。
bool isOverwriteSelectionEmpty(Set<String>? selection) =>
    selection != null && selection.isEmpty;

/// 覆写对话框里的「覆写哪些字段」行：收起时一行摘要，展开后逐字段勾选，改动当场写进
/// 设置（按笔记类型记住，[AnkiSettings.withOverwriteFields]）——对话框里的覆写按钮、
/// 查词弹窗里直接点 ✓ 覆写都读同一份选择，由各后端的 `updateMinedNote` 统一执行。
///
/// [note] 是用来取字段清单与笔记类型的那张已有卡。后端读不到字段（远端制卡等不
/// 支持覆写的后端）时整行不出。
///
/// [onNothingSelectedChanged]：「一个字段都没勾」状态变化时回调（加载完成时也报一次），
/// 父对话框据此禁用覆写按钮（拍板 lt2wobUYfE）。
///
/// 反馈 u1ikGj0ams：这张卡的笔记类型有编号槽（`Sentence1` / `Sentence2`…，判据
/// [hasContextSlots]）时，上面多一行「已有卡片时：覆写 / 追加语境」，同样按笔记类型
/// 记住（[AnkiSettings.withAppendContext]）、由各后端的 `updateMinedNote` 执行。选了
/// 追加语境后「覆写哪些字段」不再适用，整行收起；[onAppendContextChanged] 把当前
/// 模式报给父对话框（加载完成时也报一次），它据此改按钮文案。
class AnkiOverwriteFieldsSelector extends StatefulWidget {
  const AnkiOverwriteFieldsSelector({
    super.key,
    required this.repo,
    required this.note,
    this.enabled = true,
    this.onNothingSelectedChanged,
    this.onAppendContextChanged,
  });

  final BaseAnkiRepository repo;
  final AnkiNoteHandle note;
  final bool enabled;
  final ValueChanged<bool>? onNothingSelectedChanged;
  final ValueChanged<bool>? onAppendContextChanged;

  @override
  State<AnkiOverwriteFieldsSelector> createState() =>
      _AnkiOverwriteFieldsSelectorState();
}

class _AnkiOverwriteFieldsSelectorState
    extends State<AnkiOverwriteFieldsSelector> {
  bool _loading = true;
  String? _noteTypeName;
  List<String> _fields = const <String>[];
  Set<String>? _selection;
  bool _expanded = false;
  bool _reportedNothingSelected = false;

  /// 出不出「覆写 / 追加语境」这一行：笔记类型有编号槽，或者已经存着「追加语境」
  /// （笔记类型后来删了编号字段时，也得让用户能改回覆写）。
  bool _showMode = false;
  bool _append = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    Map<String, String>? fields;
    String? noteTypeName;
    AnkiSettings? settings;
    try {
      fields = await widget.repo.noteFields(widget.note);
      noteTypeName = await widget.repo.overwriteNoteTypeName(widget.note);
      settings = await widget.repo.loadSettings();
    } catch (e, stack) {
      // 读不到字段（主机掉线 / Anki 没开）：这一行不出，覆写照旧按已存的选择执行。
      ErrorLogService.instance.log(
        'AnkiOverwriteFieldsSelector.load',
        e,
        stack,
      );
      fields = null;
    }
    if (!mounted) return;
    final List<String> names = fields?.keys.toList() ?? const <String>[];
    final bool append = settings?.appendsContextFor(noteTypeName) ?? false;
    setState(() {
      _append = append;
      _showMode = append || hasContextSlots(names);
      _loading = false;
      _noteTypeName = noteTypeName;
      _fields = names;
      _selection = effectiveOverwriteSelection(
        allFields: names,
        stored: settings?.overwriteFieldsFor(noteTypeName),
      );
      // 一个都没勾时默认展开，让用户直接看到为什么覆写按钮是灰的。
      if (_visible && isOverwriteSelectionEmpty(_selection)) _expanded = true;
    });
    _reportNothingSelected(force: true);
    widget.onAppendContextChanged?.call(_visible && _append);
  }

  /// 这一行真的出现（读到了字段与笔记类型）；不出时不拦父对话框的覆写。
  bool get _visible => _noteTypeName != null && _fields.isNotEmpty;

  void _reportNothingSelected({bool force = false}) {
    // 追加语境不看「覆写哪些字段」，空选择不拦它。
    final bool nothing =
        _visible && !_append && isOverwriteSelectionEmpty(_selection);
    if (!force && nothing == _reportedNothingSelected) return;
    _reportedNothingSelected = nothing;
    widget.onNothingSelectedChanged?.call(nothing);
  }

  Future<void> _apply(Set<String>? selection) async {
    final String? name = _noteTypeName;
    if (name == null) return;
    setState(() => _selection = selection);
    _reportNothingSelected();
    try {
      await widget.repo.updateSettings(
        (AnkiSettings s) => s.withOverwriteFields(name, selection),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AnkiOverwriteFieldsSelector.save',
        e,
        stack,
      );
    }
  }

  Future<void> _applyAppend(bool append) async {
    final String? name = _noteTypeName;
    if (name == null || append == _append) return;
    setState(() => _append = append);
    _reportNothingSelected();
    widget.onAppendContextChanged?.call(append);
    try {
      await widget.repo.updateSettings(
        (AnkiSettings s) => s.withAppendContext(name, append: append),
      );
    } catch (e, stack) {
      ErrorLogService.instance.log(
        'AnkiOverwriteFieldsSelector.saveMode',
        e,
        stack,
      );
    }
  }

  Widget _buildMode(BuildContext context, ThemeData theme) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(t.anki_existing_card_mode, style: theme.textTheme.labelLarge),
        const SizedBox(height: 8),
        KeyedSubtree(
          key: const ValueKey<String>('anki-existing-card-mode'),
          child: adaptiveSegmentedButton<bool>(
            context: context,
            segments: <ButtonSegment<bool>>[
              ButtonSegment<bool>(
                value: false,
                label: Text(t.anki_existing_card_mode_overwrite),
              ),
              ButtonSegment<bool>(
                value: true,
                label: Text(t.anki_existing_card_mode_append),
              ),
            ],
            selected: <bool>{_append},
            onSelectionChanged: (Set<bool> next) {
              if (!widget.enabled || next.isEmpty) return;
              unawaited(_applyAppend(next.first));
            },
          ),
        ),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: !_append
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    t.anki_existing_card_mode_append_hint,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
        ),
      ],
    ),
  );

  void _toggle(String field, bool checked) => unawaited(
    _apply(
      toggleOverwriteField(
        allFields: _fields,
        selection: _selection,
        field: field,
        checked: checked,
      ),
    ),
  );

  void _toggleAll(bool checked) =>
      unawaited(_apply(toggleAllOverwriteFields(checked: checked)));

  String _summary() {
    final Set<String>? selection = _selection;
    if (selection == null) return t.anki_overwrite_fields_all;
    if (selection.isEmpty) return t.anki_overwrite_fields_none_selected;
    return _fields.where(selection.contains).join(', ');
  }

  @override
  Widget build(BuildContext context) {
    if (_loading || !_visible) {
      return const SizedBox.shrink();
    }
    final ThemeData theme = Theme.of(context);
    final bool enabled = widget.enabled;
    final Set<String>? selection = _selection;
    final bool nothingSelected = isOverwriteSelectionEmpty(selection);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_showMode) _buildMode(context, theme),
        if (!_append) ...<Widget>[
          FushiListItem(
            key: const ValueKey<String>('anki-overwrite-fields-toggle'),
            leading: const FushiListLeadingIcon(
              FushiIcons.checklist,
              shape: FushiLeadingShape.square,
            ),
            title: Text(t.anki_overwrite_fields),
            subtitle: Text(
              _summary(),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: nothingSelected
                  ? TextStyle(color: theme.colorScheme.error)
                  : null,
            ),
            trailing: AnimatedRotation(
              turns: _expanded ? 0.5 : 0,
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              child: const FushiIcon(FushiIcons.expandMore),
            ),
            onTap: () => setState(() => _expanded = !_expanded),
          ),
          FushiAnimatedSize(
            duration: fushiMotionDuration(context, FushiMotion.medium),
            curve: FushiMotion.standard,
            alignment: Alignment.topCenter,
            child: !_expanded
                ? const SizedBox(width: double.infinity)
                : ConstrainedBox(
                    // 对话框高度有界、命中卡列表也要留位置：字段多（Lapis 二十来个）时
                    // 在这块里自己滚。
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: FushiEntranceScope(
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                              child: Text(
                                nothingSelected
                                    ? t.anki_overwrite_fields_none_selected
                                    : t.anki_overwrite_fields_hint,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: nothingSelected
                                      ? theme.colorScheme.error
                                      : theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            FushiStaggeredEntrance(
                              index: 0,
                              child: _FieldRow(
                                key: const ValueKey<String>(
                                  'anki-overwrite-fields-all',
                                ),
                                label: t.anki_overwrite_fields_all,
                                checked: selection == null,
                                onChanged: !enabled ? null : _toggleAll,
                              ),
                            ),
                            for (int i = 0; i < _fields.length; i++)
                              FushiStaggeredEntrance(
                                index: i + 1,
                                child: _FieldRow(
                                  key: ValueKey<String>(
                                    'anki-overwrite-field-${_fields[i]}',
                                  ),
                                  label: _fields[i],
                                  checked:
                                      selection == null ||
                                      selection.contains(_fields[i]),
                                  onChanged: !enabled
                                      ? null
                                      : (bool checked) =>
                                            _toggle(_fields[i], checked),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ],
    );
  }
}

class _FieldRow extends StatelessWidget {
  const _FieldRow({
    super.key,
    required this.label,
    required this.checked,
    required this.onChanged,
  });

  final String label;
  final bool checked;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final ValueChanged<bool>? onChanged = this.onChanged;
    return FushiListItem(
      density: FushiListDensity.compact,
      leading: FushiCheckbox(
        value: checked,
        onChanged: onChanged == null
            ? null
            : (bool? value) => onChanged(value ?? false),
        semanticLabel: label,
      ),
      title: Text(label),
      onTap: onChanged == null ? null : () => onChanged(!checked),
    );
  }
}
