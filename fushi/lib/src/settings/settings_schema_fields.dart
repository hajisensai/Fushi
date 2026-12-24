import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

class SettingsSecretField extends StatefulWidget {
  const SettingsSecretField({
    super.key,
    required this.title,
    required this.icon,
    required this.initialValue,
    required this.onChanged,
    this.obscureText = false,
    this.revealToggle = false,
    this.copyable = false,
    this.keyboardType = TextInputType.text,
    this.hintText,
    this.subtitle,
    this.showIcon = false,
    this.debounce = const Duration(milliseconds: 500),
    this.resetValue,
    this.onReset,
  });

  final String title;
  final IconData? icon;
  final String initialValue;
  final bool obscureText;

  /// true 时在行尾提供眼睛按钮切换 [obscureText] 的显隐（SettingsTextItem 的
  /// secret 走此路径）；false 保持既有调用点行为（固定遮蔽、无切换）。
  final bool revealToggle;

  /// true 时行尾提供复制按钮（复制输入框当前内容，遮蔽态也复制明文）。
  final bool copyable;
  final TextInputType keyboardType;

  /// 可选占位提示（传给内部 TextField 的 decoration.hintText）。null = 不显示提示。
  final String? hintText;
  final String? subtitle;
  final bool showIcon;

  /// 击键到 [onChanged] 的防抖间隔；[Duration.zero] = 立即写。提交（回车）恒立即写。
  final Duration debounce;

  /// 非 null（连同 [onReset]）时行尾提供重置按钮：回填输入框 + 触发 [onReset]。
  final String? resetValue;
  final VoidCallback? onReset;
  final Future<void> Function(String value) onChanged;

  @override
  State<SettingsSecretField> createState() => SettingsSecretFieldState();
}

class SettingsSecretFieldState extends State<SettingsSecretField> {
  late final TextEditingController _controller;
  late bool _obscured;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
    _obscured = widget.obscureText;
  }

  /// 值被别处改写（如「生成密钥」按钮播种了 key）时回填输入框。此前输入框只在
  /// initState 读一次初值，播种后仍显示旧的空值。防抖未落（用户还有没提交的输入）
  /// 时不覆盖；已落盘的输入写穿后与新初值相同，自然不动。
  @override
  void didUpdateWidget(SettingsSecretField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialValue == oldWidget.initialValue) return;
    if (widget.initialValue == _controller.text) return;
    if (_debounce?.isActive ?? false) return;
    _controller.text = widget.initialValue;
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _controller.text));
    FushiToast.show(msg: t.copied_to_clipboard);
  }

  @override
  void dispose() {
    // 防抖窗口内关页不丢输入：还有 pending 写入（timer 未触发）时同步冲刷最新
    // 文本再销毁。[SettingsSecretField.onChanged] 是纯写穿闭包、不依赖本 widget
    // 树，dispose 后触发安全。
    if (_debounce?.isActive ?? false) {
      unawaited(widget.onChanged(_controller.text));
    }
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _scheduleChanged(String value) {
    _debounce?.cancel();
    if (widget.debounce == Duration.zero) {
      unawaited(widget.onChanged(value));
      return;
    }
    _debounce = Timer(widget.debounce, () {
      unawaited(widget.onChanged(value));
    });
  }

  void _submit(String value) {
    _debounce?.cancel();
    unawaited(widget.onChanged(value));
  }

  void _reset() {
    _debounce?.cancel();
    _controller.text = widget.resetValue!;
    widget.onReset!();
    FocusScope.of(context).unfocus();
  }

  Widget? _suffix() {
    final List<Widget> actions = <Widget>[
      if (widget.revealToggle)
        FushiIconButton(
          tooltip: _obscured ? t.settings_secret_show : t.settings_secret_hide,
          size: 18,
          icon: _obscured ? FushiIcons.visibility : FushiIcons.visibilityOff,
          onTap: () => setState(() => _obscured = !_obscured),
        ),
      if (widget.copyable)
        FushiIconButton(
          tooltip: t.copy,
          size: 18,
          icon: FushiIcons.copy,
          onTap: () => unawaited(_copy()),
        ),
      if (widget.resetValue != null && widget.onReset != null)
        FushiIconButton(
          tooltip: t.reset,
          size: 18,
          icon: FushiIcons.restoreBackup,
          onTap: _reset,
        ),
    ];
    if (actions.isEmpty) return null;
    if (actions.length == 1) return actions.single;
    return Row(mainAxisSize: MainAxisSize.min, children: actions);
  }

  @override
  Widget build(BuildContext context) {
    return AdaptiveSettingsRow(
      title: widget.title,
      subtitle: widget.subtitle,
      icon: widget.icon,
      showIcon: widget.showIcon,
      controlBelow: true,
      trailing: AdaptiveSettingsTextField(
        controller: _controller,
        obscureText: _obscured,
        keyboardType: widget.keyboardType,
        textInputAction: TextInputAction.done,
        labelText: widget.title,
        hintText: widget.hintText,
        suffixIcon: _suffix(),
        onChanged: _scheduleChanged,
        onSubmitted: _submit,
      ),
    );
  }
}

class SettingsNumberField extends StatefulWidget {
  const SettingsNumberField({
    super.key,
    required this.title,
    required this.icon,
    required this.initialValue,
    required this.onChanged,
    this.resetValue,
    this.onReset,
    this.suffixText,
    this.subtitle,
    this.showIcon = false,
    this.committedText,
  });

  final String title;
  final IconData? icon;
  final String initialValue;

  /// 非 null（连同 [onReset]）且当前值不是它时，行尾提供重置按钮：回填输入框 +
  /// 触发 [onReset]。
  final String? resetValue;
  final String? suffixText;

  /// TODO-1353: 可选副标题（如「Ctrl+滚轮可直接缩放弹窗内容」提示）。null 时不渲染，
  /// 现有调用点行为不变。
  final String? subtitle;
  final bool showIcon;
  final ValueChanged<String> onChanged;
  final VoidCallback? onReset;

  /// 当前已提交（解析 + 夹取后）值的格式化文本。非 null 时失焦同步输入框——键入
  /// 中不打扰（越界值在编辑途中很常见），编辑结束把「9999 实存 100」这类静默夹取
  /// 显性化，输入框回显真实存储值。null = 保持旧行为（不回写）。
  final String Function()? committedText;

  @override
  State<SettingsNumberField> createState() => SettingsNumberFieldState();
}

class SettingsNumberFieldState extends State<SettingsNumberField> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialValue);
    _focusNode = FocusNode();
    _focusNode.addListener(_syncCommittedOnUnfocus);
    _modified = _differsFromReset();
  }

  @override
  void didUpdateWidget(SettingsNumberField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focusNode.hasFocus) _modified = _differsFromReset();
  }

  /// 此刻的值不是默认值：只有这时才给重置钮。编辑途中不变，免得一边打字一边冒出
  /// 按钮把输入框挤走。
  late bool _modified;

  bool _differsFromReset() {
    final String? reset = widget.resetValue;
    if (reset == null) return false;
    final String text = _controller.text.trim();
    final num? value = num.tryParse(text);
    final num? target = num.tryParse(reset);
    return value == null || target == null ? text != reset : value != target;
  }

  @override
  void dispose() {
    _focusNode.removeListener(_syncCommittedOnUnfocus);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// 失焦把输入框文本对齐到已提交值（见 [SettingsNumberField.committedText]）。
  void _syncCommittedOnUnfocus() {
    if (_focusNode.hasFocus) return;
    final String? committed = widget.committedText?.call();
    if (committed != null && committed != _controller.text) {
      _controller.text = committed;
    }
    final bool modified = _differsFromReset();
    if (modified != _modified) setState(() => _modified = modified);
  }

  @override
  Widget build(BuildContext context) {
    final bool resettable =
        _modified && widget.resetValue != null && widget.onReset != null;
    return AdaptiveSettingsRow(
      title: widget.title,
      subtitle: widget.subtitle,
      icon: widget.icon,
      showIcon: widget.showIcon,
      controlBelow: true,
      trailing: FushiTextField(
        controller: _controller,
        focusNode: _focusNode,
        keyboardType: TextInputType.number,
        suffixText: widget.suffixText,
        suffixIcon: resettable
            ? FushiIconButton(
                tooltip: t.reset,
                size: 18,
                icon: FushiIcons.restoreBackup,
                onTap: () {
                  _controller.text = widget.resetValue!;
                  widget.onReset!();
                  setState(() => _modified = false);
                  FocusScope.of(context).unfocus();
                },
              )
            : null,
        labelText: widget.title,
        onChanged: widget.onChanged,
      ),
    );
  }
}
