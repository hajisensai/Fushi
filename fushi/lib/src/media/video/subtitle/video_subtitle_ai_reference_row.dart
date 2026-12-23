/// 「AI 参考」里的一行：AI 校对会看什么（画面 / 其它语言字幕 / 专名表），各自一个开关。
/// 本机生成面板与互联 host 面板共用。开关走 [adaptiveSwitch]，两套设计系统由它分。
library;

import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';

class VideoSubtitleAiReferenceRow extends StatelessWidget {
  const VideoSubtitleAiReferenceRow({
    super.key,
    required this.switchKey,
    required this.icon,
    required this.label,
    required this.hint,
    required this.value,
    required this.onChanged,
    this.note,
    this.noteKey,
    this.action,
  });

  final Key switchKey;
  final IconData icon;
  final String label;

  /// 这一样参考从哪来、拿来干什么。
  final String hint;
  final bool value;

  /// null = 现在改不了（任务在跑，或这次用不上——原因写在 [note]）。
  final ValueChanged<bool>? onChanged;

  /// 开着却用不上的原因。
  final String? note;
  final Key? noteKey;

  /// 说明下面的动作（专名表的「编辑」）。
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String? note = this.note;
    final Widget? action = this.action;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: FushiIcon(icon, size: 20),
        ),
        SizedBox(width: tokens.spacing.gap),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 4,
            children: <Widget>[
              Text(label, style: context.fushiType.bodyMedium),
              Text(hint, style: tokens.type.metadata),
              if (note != null)
                Text(note, key: noteKey, style: tokens.type.metadata),
              ?action,
            ],
          ),
        ),
        SizedBox(width: tokens.spacing.gap),
        KeyedSubtree(
          key: switchKey,
          child: adaptiveSwitch(
            context: context,
            value: value,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}
