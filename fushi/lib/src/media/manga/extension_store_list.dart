import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_flat_list.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/utils/net/url_input_normalizer.dart';

/// 扩展仓库（漫画 Mihon / 视频 Aniyomi / 小说 LNReader 三域共用）的视觉零件：就地添加的
/// 地址栏、仓库行、改地址对话框（2026-12-25 重设计，板 s3）。
///
/// 三域的数据模型与动作各不相同（Mihon 有签名 / 明文确认，LNReader 没有签名），但仓库
/// 长什么样只在这里写一次。

/// 就地添加仓库：地址输入框 + 「添加仓库」+ 刷新全部。提交时就地校验（http(s) + 主机
/// 名），不合法用输入框的 errorText 说明，不丢输入；真正加进去了才清空。
///
/// 与设计系统无关：输入框与按钮各自分外观。
class ExtensionStoreAddBar extends StatefulWidget {
  const ExtensionStoreAddBar({
    required this.keyPrefix,
    required this.onAdd,
    required this.onRefresh,
    super.key,
  });

  /// `<prefix>_store_url_field` / `<prefix>_store_add` / `<prefix>_extension_refresh`。
  final String keyPrefix;

  /// 添加归一化后的地址；返回是否加上了。null = 不可用（刷新中）。
  final Future<bool> Function(String url)? onAdd;
  final VoidCallback? onRefresh;

  @override
  State<ExtensionStoreAddBar> createState() => _ExtensionStoreAddBarState();
}

class _ExtensionStoreAddBarState extends State<ExtensionStoreAddBar> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final Future<bool> Function(String url)? onAdd = widget.onAdd;
    if (onAdd == null) return;
    // 在出口处归一化一次，后面的 scheme 判定与 addStore 就都拿到半角地址；否则全角
    // 输入会让 `scheme == 'http'` 判空而漏掉明文确认。
    final String url = normalizeUrlInput(_controller.text);
    if (!isPlausibleExtensionStoreUrl(url)) {
      setState(() => _error = t.sync_pair_invalid_url);
      return;
    }
    if (await onAdd(url) && mounted) _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final Widget field = FushiTextFieldControl(
      key: ValueKey<String>('${widget.keyPrefix}_store_url_field'),
      controller: _controller,
      // 不声明就是普通文本键盘，中文/日文输入法会把 `:` `/` `.` 转成全角，用户根本
      // 输不进任何合法地址（BUG-1804）。
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        hintText: t.online_store_paste_url,
        prefixIcon: const FushiIcon(FushiIcons.link),
        // 与旁边的按钮同高（48）。
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 14,
        ),
        errorText: _error,
      ),
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => _submit(),
    );
    final Widget add = SizedBox(
      height: kFushiFlatToolbarHeight,
      child: FushiFilledButton.icon(
        key: ValueKey<String>('${widget.keyPrefix}_store_add'),
        onPressed: widget.onAdd == null ? null : _submit,
        icon: const FushiIcon(FushiIcons.add),
        label: Text(t.mihon_store_add),
      ),
    );
    // 与输入框首行竖直居中：地址报错时输入框变高，行仍按顶对齐。
    final Widget refresh = SizedBox(
      height: kFushiFlatToolbarHeight,
      child: Center(
        widthFactor: 1,
        child: FushiIconButton(
          key: ValueKey<String>('${widget.keyPrefix}_extension_refresh'),
          icon: FushiIcons.refresh,
          tooltip: t.mihon_store_refresh,
          enabled: widget.onRefresh != null,
          onTap: widget.onRefresh,
        ),
      ),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) =>
          constraints.maxWidth >= 560
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: <Widget>[
                Expanded(child: field),
                add,
                refresh,
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: <Widget>[
                field,
                Row(
                  spacing: 8,
                  children: <Widget>[
                    Expanded(child: add),
                    refresh,
                  ],
                ),
              ],
            ),
    );
  }
}

/// 仓库行的一个动作：宽行画成行尾图标按钮，窄行进「⋯」，同一份定义。
typedef ExtensionStoreRowAction = FushiFlatMenuAction;

/// 「复制地址」动作：三域同一实现。
ExtensionStoreRowAction extensionStoreCopyAction(String url, {Key? key}) =>
    ExtensionStoreRowAction(
      key: key,
      label: t.copy,
      icon: FushiIcons.copy,
      onTap: () {
        Clipboard.setData(ClipboardData(text: url));
        FushiToast.show(msg: t.copied_to_clipboard);
      },
    );

/// 仓库状态行的语气：null = 中性说明（扩展数），其余上状态色。
typedef ExtensionStoreStatus = ({String text, FushiStatusTone? tone});

/// 仓库列表的一行：标记 + 名称 + 地址（单行省略）+ 状态，行尾是动作。
///
/// 与设计系统无关：行与按钮各自分外观。
class ExtensionStoreTile extends StatelessWidget {
  const ExtensionStoreTile({
    required this.index,
    required this.count,
    required this.name,
    required this.url,
    required this.actions,
    super.key,
    this.rowKey,
    this.menuKey,
    this.status,
  });

  final int index;
  final int count;
  final String name;
  final String url;
  final List<ExtensionStoreRowAction> actions;

  /// 挂在行上的身份键。
  final Key? rowKey;

  /// 溢出菜单按钮的键。
  final Key? menuKey;
  final ExtensionStoreStatus? status;

  /// 行宽低于此值时动作收进「⋯」。
  static const double inlineActionsMinWidth = 520;

  @override
  Widget build(BuildContext context) => FushiFlatRow(
    key: rowKey,
    index: index,
    count: count,
    minHeight: 92,
    child: LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) => _buildRow(
        context,
        menu: constraints.maxWidth < inlineActionsMinWidth,
      ),
    ),
  );

  Widget _buildRow(BuildContext context, {required bool menu}) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final ExtensionStoreStatus? status = this.status;
    final FushiStatusTone? tone = status?.tone;
    final TextStyle sub = context.fushiType.bodyMedium.copyWith(
      color: scheme.onSurfaceVariant,
      height: 1.4,
    );
    return FushiFlatRowLayout(
      mark: FushiPolygonMark(name: name.isEmpty ? url : name),
      text: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          FushiFlatRowText(title: name.isEmpty ? url : name),
          Text(url, maxLines: 1, overflow: TextOverflow.ellipsis, style: sub),
          if (status != null)
            Text(
              status.text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: tone == null
                  ? sub
                  : sub.copyWith(color: fushiStatusColor(context, tone)),
            ),
        ],
      ),
      trailing: <Widget>[
        if (menu)
          KeyedSubtree(
            key: menuKey,
            child: FushiFlatOverflowMenu(actions: actions),
          )
        else
          for (final ExtensionStoreRowAction action in actions)
            FushiIconButton(
              key: action.key,
              icon: action.icon,
              size: 22,
              tooltip: action.label,
              enabled: action.onTap != null,
              onTap: action.onTap,
            ),
      ],
    );
  }
}

/// 输入仓库地址的标准对话框（改地址，以及没有就地输入框的扩展页上添加）：单行 URL 输入 + 主次按钮，
/// 提交时就地校验（http(s) + 主机名），不合法用输入框的 errorText 说明，
/// 不关框、不丢输入。返回归一化后的地址（全角符号已折半角，见
/// [normalizeUrlInput]）；取消返回 null。
///
/// [warning] 非空时在输入框上方放一条警告提示（[FushiInlineNotice]）。
Future<String?> showExtensionStoreUrlDialog({
  required BuildContext context,
  required String title,
  required String confirmLabel,
  String initial = '',
  String? warning,
  Key? fieldKey,
}) {
  return showAppDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) => _ExtensionStoreUrlDialog(
      title: title,
      confirmLabel: confirmLabel,
      initial: initial,
      warning: warning,
      fieldKey: fieldKey,
    ),
  );
}

/// 地址是否是仓库可用的形态：http / https 且带主机名（三域 manager 的同一判据）。
bool isPlausibleExtensionStoreUrl(String normalized) {
  final Uri? uri = Uri.tryParse(normalized);
  if (uri == null || uri.host.isEmpty) return false;
  return uri.scheme == 'https' || uri.scheme == 'http';
}

class _ExtensionStoreUrlDialog extends StatefulWidget {
  const _ExtensionStoreUrlDialog({
    required this.title,
    required this.confirmLabel,
    required this.initial,
    required this.warning,
    required this.fieldKey,
  });

  final String title;
  final String confirmLabel;
  final String initial;
  final String? warning;
  final Key? fieldKey;

  @override
  State<_ExtensionStoreUrlDialog> createState() =>
      _ExtensionStoreUrlDialogState();
}

class _ExtensionStoreUrlDialogState extends State<_ExtensionStoreUrlDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    // 在出口处归一化一次，后面的 scheme 判定与 addStore 就都拿到半角地址；
    // 否则全角输入会让 `scheme == 'http'` 判空而漏掉明文确认。
    final String url = normalizeUrlInput(_controller.text);
    if (!isPlausibleExtensionStoreUrl(url)) {
      setState(() => _error = t.sync_pair_invalid_url);
      return;
    }
    Navigator.pop(context, url);
  }

  @override
  Widget build(BuildContext context) {
    final String? warning = widget.warning;
    return FushiAlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (warning != null) ...<Widget>[
              FushiInlineNotice(
                severity: FushiNoticeSeverity.warning,
                icon: FushiIcons.shield,
                message: warning,
              ),
              const SizedBox(height: 16),
            ],
            FushiTextFieldControl(
              key: widget.fieldKey,
              controller: _controller,
              autofocus: true,
              // 不声明就是普通文本键盘，中文/日文输入法会把 `:` `/` `.` 转成
              // 全角，用户根本输不进任何合法地址（BUG-1804）。归一化在
              // normalizeUrlInput 里兜底，这里让键盘一开始就给半角。
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: t.mihon_store_url,
                hintText: 'https://example.org/repo.json',
                prefixIcon: const FushiIcon(FushiIcons.link),
                errorText: _error,
              ),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        adaptiveDialogAction(
          context: context,
          onPressed: () => Navigator.pop(context),
          child: Text(t.dialog_cancel),
        ),
        adaptiveDialogAction(
          context: context,
          isDefaultAction: true,
          onPressed: _submit,
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
