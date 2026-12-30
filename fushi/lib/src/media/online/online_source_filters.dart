/// 单源浏览的筛选：三域各自的筛选定义（Mihon 的 `MihonFilter` 列表、LNReader 的插件
/// 筛选表）映射成同一套字段 [OnlineFilterField]，面板 [OnlineFilterPanel] 只认字段。
///
/// 改动先落在草稿 [OnlineFilterDraft] 上，点「应用」才写回取数会话——筛选一次要发一趟
/// 请求，不能每点一枚就搜一次。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/online/host/online_source_session.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';

/// 三态选项的状态；普通多选只用 [off] / [include]。
enum OnlineFilterMark { off, include, exclude }

/// 面板里的一个字段。回调改的是草稿，改完由草稿通知面板重建。
sealed class OnlineFilterField {
  const OnlineFilterField(this.label);

  final String label;
}

/// 小节标题（只有文字）。
final class OnlineFilterHeading extends OnlineFilterField {
  const OnlineFilterHeading(super.label);
}

/// 分隔。
final class OnlineFilterDivider extends OnlineFilterField {
  const OnlineFilterDivider() : super('');
}

/// 单选：选项少画成 chip，多画成下拉。
final class OnlineFilterChoice extends OnlineFilterField {
  const OnlineFilterChoice(
    super.label, {
    required this.id,
    required this.options,
    required this.selected,
    required this.onSelected,
  });

  /// 控件 key（`online_filter_<id>`）。
  final String id;
  final List<String> options;

  /// 选中项下标；null = 都没选。
  final int? selected;
  final ValueChanged<int> onSelected;
}

/// 多选 / 三态的一个选项。
@immutable
class OnlineFilterToggle {
  const OnlineFilterToggle({
    required this.id,
    required this.label,
    required this.mark,
    required this.onTap,
  });

  final String id;
  final String label;
  final OnlineFilterMark mark;
  final VoidCallback onTap;
}

/// 一组多选 / 三态选项。
final class OnlineFilterToggles extends OnlineFilterField {
  const OnlineFilterToggles(super.label, {required this.items});

  final List<OnlineFilterToggle> items;
}

/// 单个开关。
final class OnlineFilterSwitch extends OnlineFilterField {
  const OnlineFilterSwitch(
    super.label, {
    required this.id,
    required this.value,
    required this.onChanged,
  });

  final String id;
  final bool value;
  final ValueChanged<bool> onChanged;
}

/// 文本输入。
final class OnlineFilterText extends OnlineFilterField {
  const OnlineFilterText(
    super.label, {
    required this.id,
    required this.value,
    required this.onChanged,
  });

  final String id;
  final String value;
  final ValueChanged<String> onChanged;
}

/// 排序：选项 + 升降序。
final class OnlineFilterSort extends OnlineFilterField {
  const OnlineFilterSort(
    super.label, {
    required this.id,
    required this.options,
    required this.index,
    required this.ascending,
    required this.onChanged,
  });

  final String id;
  final List<String> options;
  final int index;
  final bool ascending;
  final void Function(int index, bool ascending) onChanged;
}

/// 混着几种字段的一组（全是多选的组直接映射成 [OnlineFilterToggles]）。
final class OnlineFilterGroup extends OnlineFilterField {
  const OnlineFilterGroup(super.label, {required this.children});

  final List<OnlineFilterField> children;
}

/// 本机不支持的筛选种类：照实写出来，不静默丢掉。
final class OnlineFilterUnsupported extends OnlineFilterField {
  const OnlineFilterUnsupported(super.label);
}

/// 一次打开源期间的筛选草稿。宿主实现持有自己类型的筛选值，[fields] 每次按当前草稿
/// 重新映射。
abstract class OnlineFilterDraft extends ChangeNotifier {
  List<OnlineFilterField> get fields;

  /// 回到源的默认值（还没应用）。
  void reset();

  /// 写进取数会话，返回浏览该落到搜索还是第一个列表。
  OnlineBrowseFilterTarget apply();
}

/// 筛选面板：标题 + 重置，字段列表，底部「应用」。宽屏固定在右侧，窄屏放进底部弹层，
/// 两处同一个 widget。
///
/// 与设计系统无关：控件都是已分外观的公共组件。
class OnlineFilterPanel extends StatelessWidget {
  const OnlineFilterPanel({
    required this.draft,
    required this.keyPrefix,
    required this.onApply,
    super.key,
    this.padding = const EdgeInsets.all(24),
    this.inSheet = false,
  });

  final OnlineFilterDraft draft;
  final String keyPrefix;
  final VoidCallback onApply;
  final EdgeInsets padding;

  /// 放在底部弹层里：「应用」按弹层动作区的样子画。Apple 下弹层本身是玻璃，主按钮
  /// 再画成着色玻璃会糊成一片、字看不清。
  final bool inSheet;

  Widget _buildApply() {
    final Widget button = FushiFilledButton(
      key: ValueKey<String>('${keyPrefix}_filters_apply'),
      onPressed: onApply,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(t.novel_source_filters_apply),
      ),
    );
    return inSheet ? FushiDialogActionScope(child: button) : button;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: draft,
    builder: (BuildContext context, _) {
      final List<OnlineFilterField> fields = draft.fields;
      return FocusTraversalGroup(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: padding.left,
                end: padding.right - 12,
                top: padding.top - 8,
                bottom: 4,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      t.novel_source_filters_title,
                      style: context.fushiType.titleMedium.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  FushiTextButton(
                    key: ValueKey<String>('${keyPrefix}_filters_reset'),
                    onPressed: draft.reset,
                    child: Text(t.novel_source_filters_reset),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                primary: false,
                padding: EdgeInsets.fromLTRB(
                  padding.left,
                  0,
                  padding.right,
                  16,
                ),
                itemCount: fields.length,
                itemBuilder: (BuildContext context, int index) =>
                    _FilterFieldView(
                      key: ValueKey<String>('field-$index'),
                      field: fields[index],
                      keyPrefix: keyPrefix,
                      first: index == 0,
                    ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                padding.left,
                0,
                padding.right,
                padding.bottom,
              ),
              child: _buildApply(),
            ),
          ],
        ),
      );
    },
  );
}

/// 单选超过这么多项就用下拉，不铺成一墙 chip。
const int _kChoiceChipLimit = 8;

/// 多选一次先摆这么多枚，其余（标签动辄上百）点「全部」再展开。
const int _kToggleCollapsedCount = 14;

class _FilterFieldView extends StatefulWidget {
  const _FilterFieldView({
    required this.field,
    required this.keyPrefix,
    super.key,
    this.first = false,
  });

  final OnlineFilterField field;
  final String keyPrefix;
  final bool first;

  @override
  State<_FilterFieldView> createState() => _FilterFieldViewState();
}

class _FilterFieldViewState extends State<_FilterFieldView> {
  bool _expanded = false;

  Widget _labelled(BuildContext context, String label, Widget child) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: <Widget>[
      if (label.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            label,
            style: context.fushiType.bodyMedium.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      child,
    ],
  );

  Widget _chips(List<Widget> children) =>
      Wrap(spacing: 8, runSpacing: 8, children: children);

  Key _key(String id) => ValueKey<String>('${widget.keyPrefix}_filter_$id');

  Widget _choice({
    required String id,
    required String label,
    required List<String> options,
    required int? selected,
    required ValueChanged<int> onSelected,
  }) {
    if (options.length > _kChoiceChipLimit) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: FushiInlineFilterButton(
          filter: FushiInlineFilter(
            key: _key(id),
            title: label,
            options: <FushiInlineFilterOption>[
              for (int i = 0; i < options.length; i++)
                FushiInlineFilterOption(value: '$i', label: options[i]),
            ],
            value: selected == null ? null : '$selected',
            onChanged: (String? value) {
              if (value != null) onSelected(int.parse(value));
            },
          ),
        ),
      );
    }
    return _chips(<Widget>[
      for (int i = 0; i < options.length; i++)
        FushiFlatChip(
          key: _key('${id}_$i'),
          label: options[i],
          selected: i == selected,
          onTap: () => onSelected(i),
        ),
    ]);
  }

  Widget _toggles(OnlineFilterToggles field) {
    final bool long = field.items.length > _kToggleCollapsedCount;
    final List<OnlineFilterToggle> shown = !long || _expanded
        ? field.items
        : <OnlineFilterToggle>[
            for (int i = 0; i < field.items.length; i++)
              // 选过的永远看得见，不会因为收着就忘了还筛着它。
              if (i < _kToggleCollapsedCount ||
                  field.items[i].mark != OnlineFilterMark.off)
                field.items[i],
          ];
    return _chips(<Widget>[
      for (final OnlineFilterToggle item in shown)
        FushiFlatChip(
          key: _key(item.id),
          label: item.label,
          selected: item.mark == OnlineFilterMark.include,
          excluded: item.mark == OnlineFilterMark.exclude,
          onTap: item.onTap,
        ),
      if (long)
        FushiTextButton(
          onPressed: () => setState(() => _expanded = !_expanded),
          child: Text(
            _expanded
                ? t.online_source_filter_less
                : t.online_source_filter_more(n: field.items.length),
          ),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final OnlineFilterField field = widget.field;
    final Widget child = switch (field) {
      OnlineFilterHeading() => Text(
        field.label,
        style: context.fushiType.titleSmall.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      OnlineFilterDivider() => SizedBox(
        height: 1,
        child: ColoredBox(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      OnlineFilterChoice() => _labelled(
        context,
        field.label,
        _choice(
          id: field.id,
          label: field.label,
          options: field.options,
          selected: field.selected,
          onSelected: field.onSelected,
        ),
      ),
      OnlineFilterToggles() => _labelled(context, field.label, _toggles(field)),
      OnlineFilterSwitch() => MergeSemantics(
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(field.label, style: context.fushiType.bodyLarge),
            ),
            const SizedBox(width: 12),
            FushiSwitch(
              key: _key(field.id),
              value: field.value,
              onChanged: field.onChanged,
            ),
          ],
        ),
      ),
      // 重置把草稿换掉时，输入框要跟着换（initialValue 只读一次）。
      OnlineFilterText() => _DraftTextField(
        key: _key(field.id),
        label: field.label,
        value: field.value,
        onChanged: field.onChanged,
      ),
      OnlineFilterSort() => _labelled(
        context,
        field.label,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: <Widget>[
            _choice(
              id: field.id,
              label: field.label,
              options: field.options,
              selected: field.index,
              onSelected: (int index) =>
                  field.onChanged(index, field.ascending),
            ),
            _chips(<Widget>[
              FushiFlatChip(
                key: _key('${field.id}_descending'),
                label: t.mihon_filter_descending,
                selected: !field.ascending,
                onTap: () => field.onChanged(field.index, false),
              ),
              FushiFlatChip(
                key: _key('${field.id}_ascending'),
                label: t.mihon_filter_ascending,
                selected: field.ascending,
                onTap: () => field.onChanged(field.index, true),
              ),
            ]),
          ],
        ),
      ),
      OnlineFilterGroup() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            field.label,
            style: context.fushiType.titleSmall.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          for (int i = 0; i < field.children.length; i++)
            _FilterFieldView(
              key: ValueKey<String>('child-$i'),
              field: field.children[i],
              keyPrefix: widget.keyPrefix,
            ),
        ],
      ),
      OnlineFilterUnsupported() => Text(
        '${field.label} · ${t.mihon_extension_incompatible}',
        style: context.fushiType.bodyMedium.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    };
    return Padding(
      padding: EdgeInsets.only(top: widget.first ? 4 : 20),
      child: child,
    );
  }
}

/// 文本字段：草稿被重置（值从外面变了）时跟着换，自己输入时不动光标。
class _DraftTextField extends StatefulWidget {
  const _DraftTextField({
    required this.label,
    required this.value,
    required this.onChanged,
    super.key,
  });

  final String label;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  State<_DraftTextField> createState() => _DraftTextFieldState();
}

class _DraftTextFieldState extends State<_DraftTextField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );

  @override
  void didUpdateWidget(_DraftTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) _controller.text = widget.value;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FushiTextFieldControl(
    controller: _controller,
    decoration: InputDecoration(labelText: widget.label),
    onChanged: widget.onChanged,
  );
}
