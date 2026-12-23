import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:fushi_anki/fushi_anki.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/anki/mined_card_main_definition.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiListDensity, FushiListItem;
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

/// 已有卡详情里的「换主释义」行（拍板 b3m0LAqu-p）：收起时一行说明，展开后列出这次
/// 查词里有释义的词典，点哪本就把卡上的主释义换成哪本；换过之后行尾出「撤销」。
///
/// 后端换不了（[BaseAnkiRepository.canSwapMainDefinition]）或宿主没交查词载荷时整行
/// 不出。[onBusyChanged] 让父对话框在写卡期间禁用它自己的写按钮；[onChanged] 在卡片
/// 内容变了之后调用（父对话框重读字段）。
///
/// 外观全部来自公共组件（M3E / Apple 两套由它们分），这里只排布局与动效。
class AnkiMainDefinitionSwapper extends StatefulWidget {
  const AnkiMainDefinitionSwapper({
    super.key,
    required this.repo,
    required this.note,
    required this.fields,
    this.enabled = true,
    this.onBusyChanged,
    this.onChanged,
  });

  final BaseAnkiRepository repo;
  final AnkiNoteHandle note;

  /// 查词弹窗的制卡载荷；null = 不是从查词弹窗打开的。
  final Map<String, String>? fields;
  final bool enabled;
  final ValueChanged<bool>? onBusyChanged;
  final VoidCallback? onChanged;

  @override
  State<AnkiMainDefinitionSwapper> createState() =>
      _AnkiMainDefinitionSwapperState();
}

class _AnkiMainDefinitionSwapperState extends State<AnkiMainDefinitionSwapper> {
  late final List<String> _dictionaries = widget.repo.canSwapMainDefinition
      ? mainDefinitionDictionaries(widget.fields)
      : const <String>[];
  bool _expanded = false;
  bool _busy = false;
  MainDefinitionReply? _reply;

  Future<void> _run(Future<MainDefinitionReply> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    widget.onBusyChanged?.call(true);
    final MainDefinitionReply reply = await action();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _reply = reply;
      if (reply.ok) _expanded = false;
    });
    widget.onBusyChanged?.call(false);
    if (reply.ok) widget.onChanged?.call();
  }

  void _swap(String dictionary) => unawaited(
    _run(
      () => MinedCardMainDefinition.instance.swap(
        repo: widget.repo,
        note: widget.note,
        fields: widget.fields!,
        dictionary: dictionary,
      ),
    ),
  );

  void _undo() => unawaited(
    _run(
      () => MinedCardMainDefinition.instance.undo(
        repo: widget.repo,
        note: widget.note,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (_dictionaries.isEmpty) return const SizedBox.shrink();
    final ThemeData theme = Theme.of(context);
    final bool enabled = widget.enabled && !_busy;
    final MainDefinitionReply? reply = _reply;
    final bool canUndo = MinedCardMainDefinition.instance.canUndo(widget.note);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        FushiListItem(
          key: const ValueKey<String>('anki-main-definition-toggle'),
          leading: const FushiListLeadingIcon(
            FushiIcons.dictionary,
            shape: FushiLeadingShape.square,
          ),
          title: Text(t.anki_main_definition_change),
          subtitle: Text(
            reply?.message ?? t.anki_main_definition_change_hint,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: reply != null && !reply.ok
                ? TextStyle(color: theme.colorScheme.error)
                : null,
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (canUndo)
                FushiIconButtonControl(
                  key: const ValueKey<String>('anki-main-definition-undo'),
                  tooltip: t.card_notice_undo,
                  icon: const FushiIcon(FushiIcons.undo),
                  onPressed: enabled ? _undo : null,
                ),
              AnimatedRotation(
                turns: _expanded ? 0.5 : 0,
                duration: fushiMotionDuration(context, FushiMotion.short),
                curve: FushiMotion.standard,
                child: const FushiIcon(FushiIcons.expandMore),
              ),
            ],
          ),
          onTap: enabled ? () => setState(() => _expanded = !_expanded) : null,
        ),
        if (_busy) const FushiLinearProgressIndicator(),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: Alignment.topCenter,
          child: !_expanded
              ? const SizedBox(width: double.infinity)
              : ConstrainedBox(
                  // 对话框高度有界、下面还有字段列表：词典多时在这块里自己滚。
                  constraints: const BoxConstraints(maxHeight: 220),
                  child: FushiEntranceScope(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          for (int i = 0; i < _dictionaries.length; i++)
                            FushiStaggeredEntrance(
                              index: i,
                              child: FushiListItem(
                                key: ValueKey<String>(
                                  'anki-main-definition-${_dictionaries[i]}',
                                ),
                                density: FushiListDensity.compact,
                                title: Text(_dictionaries[i]),
                                onTap: enabled
                                    ? () => _swap(_dictionaries[i])
                                    : null,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}
