import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show PrefKey;
import 'package:fushi_engine/media/video/subtitle/subtitle_user_choices.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/mcp/ai_mcp_tool_host.dart';
import 'package:fushi/src/ai/mcp/external_ai_confirm.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';

/// 问用户的一件事。
sealed class SubtitleChoiceQuestion {
  const SubtitleChoiceQuestion();

  /// 勾了「以后都这样」时存进哪个偏好。
  PrefKey<String> get pref;

  /// 用户已经固定、不用再问的答案；null = 要问。
  String? fixedAnswer(SubtitleUserChoices choices);
}

/// 优先哪种格式。
class SubtitleFormatQuestion extends SubtitleChoiceQuestion {
  const SubtitleFormatQuestion();

  @override
  PrefKey<String> get pref => kSubtitleFormatChoicePref;

  @override
  String? fixedAnswer(SubtitleUserChoices choices) => choices.format?.name;
}

typedef SubtitleMissingItem = ({
  String bookUid,
  String title,
  SubtitleSearchFinding finding,
});

/// 这几集找不到现成字幕，怎么办。
class SubtitleMissingQuestion extends SubtitleChoiceQuestion {
  const SubtitleMissingQuestion(this.items);

  final List<SubtitleMissingItem> items;

  @override
  PrefKey<String> get pref => kSubtitleMissingChoicePref;

  /// 固定选了「识别」，也只在确实搜过、确实没有时算数。
  @override
  String? fixedAnswer(SubtitleUserChoices choices) => switch (choices.missing) {
    SubtitleMissingChoice.leave => SubtitleMissingChoice.leave.name,
    SubtitleMissingChoice.recognize
        when items.every(
          (SubtitleMissingItem i) => i.finding == SubtitleSearchFinding.none,
        ) =>
      SubtitleMissingChoice.recognize.name,
    _ => null,
  };
}

/// [choice] 为 null = 没得到回答；[always] = 用户自己勾了「以后都这样」。
typedef SubtitleChoiceAnswer = ({
  AiMcpConfirmOutcome outcome,
  String? choice,
  bool always,
});

Future<SubtitleChoiceAnswer> confirmSubtitleChoice(
  OpContext context,
  SubtitleChoiceQuestion question,
  CtlCallOrigin origin,
) async {
  final McpCallContext? call = AiMcpToolHost.currentCall;
  final McpCancellation cancellation =
      call?.cancellation ?? const McpCancellation.never();
  SubtitleChoiceAnswer? answer;
  final AiMcpConfirmOutcome outcome = await confirmForExternalAi(
    context,
    cancellation: cancellation,
    show: (BuildContext ui) async {
      final SubtitleChoiceAnswer shown = await showSubtitleChoiceDialog(
        ui,
        question: question,
        client: switch (origin) {
          CtlCallOrigin.mcp => call?.client.label ?? 'MCP',
          CtlCallOrigin.assistant => t.ai_agent_title,
          CtlCallOrigin.cli || CtlCallOrigin.app => 'fushi_cli',
        },
        cancellation: cancellation,
      );
      answer = shown;
      return shown.outcome;
    },
  );
  return outcome == AiMcpConfirmOutcome.approved && answer != null
      ? answer!
      : (outcome: outcome, choice: null, always: false);
}

/// 弹窗本身（单独暴露给测试）。「以后都这样」默认不勾。
Future<SubtitleChoiceAnswer> showSubtitleChoiceDialog(
  BuildContext ui, {
  required SubtitleChoiceQuestion question,
  required String client,
  McpCancellation cancellation = const McpCancellation.never(),
  Duration timeout = kExternalAiConfirmTimeout,
}) async {
  String choice = switch (question) {
    SubtitleFormatQuestion() => SubtitleFormatChoice.any.name,
    SubtitleMissingQuestion() => SubtitleMissingChoice.leave.name,
  };
  bool always = false;
  final AiMcpConfirmOutcome outcome = await showExternalAiConfirmDialog(
    ui,
    cancellation: cancellation,
    timeout: timeout,
    title: switch (question) {
      SubtitleFormatQuestion() => t.video_subtitle_choice_format_title,
      SubtitleMissingQuestion() => t.video_subtitle_choice_missing_title,
    },
    confirmLabel: t.video_subtitle_choice_confirm,
    cancelLabel: t.dialog_cancel,
    content: (BuildContext context) => _SubtitleChoiceContent(
      question: question,
      client: client,
      initial: choice,
      onChanged: (String value, bool remember) {
        choice = value;
        always = remember;
      },
    ),
  );
  return outcome == AiMcpConfirmOutcome.approved
      ? (outcome: outcome, choice: choice, always: always)
      : (outcome: outcome, choice: null, always: false);
}

class _SubtitleChoiceContent extends StatefulWidget {
  const _SubtitleChoiceContent({
    required this.question,
    required this.client,
    required this.initial,
    required this.onChanged,
  });

  final SubtitleChoiceQuestion question;
  final String client;
  final String initial;
  final void Function(String choice, bool always) onChanged;

  @override
  State<_SubtitleChoiceContent> createState() => _SubtitleChoiceContentState();
}

class _SubtitleChoiceContentState extends State<_SubtitleChoiceContent> {
  late String _choice = widget.initial;
  bool _always = false;

  void _update({String? choice, bool? always}) {
    setState(() {
      _choice = choice ?? _choice;
      _always = always ?? _always;
    });
    widget.onChanged(_choice, _always);
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    final SubtitleChoiceQuestion question = widget.question;
    final List<(String, String, String?)> options = switch (question) {
      SubtitleFormatQuestion() => <(String, String, String?)>[
        (
          SubtitleFormatChoice.ass.name,
          t.video_subtitle_choice_format_ass,
          t.video_subtitle_choice_format_ass_hint,
        ),
        (
          SubtitleFormatChoice.srt.name,
          t.video_subtitle_choice_format_srt,
          t.video_subtitle_choice_format_srt_hint,
        ),
        (
          SubtitleFormatChoice.any.name,
          t.video_subtitle_choice_format_any,
          null,
        ),
      ],
      SubtitleMissingQuestion() => <(String, String, String?)>[
        (
          SubtitleMissingChoice.leave.name,
          t.video_subtitle_choice_missing_leave,
          null,
        ),
        (
          SubtitleMissingChoice.recognize.name,
          t.video_subtitle_choice_missing_recognize,
          t.video_subtitle_choice_missing_recognize_hint,
        ),
      ],
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          t.video_subtitle_choice_from(client: widget.client),
          style: text.bodyLarge,
        ),
        if (question is SubtitleMissingQuestion) ...<Widget>[
          const SizedBox(height: 8),
          for (final SubtitleMissingItem item in question.items.take(6))
            Text(
              '${item.title}：${switch (item.finding) {
                SubtitleSearchFinding.none => t.video_subtitle_choice_found_none,
                SubtitleSearchFinding.found => t.video_subtitle_choice_found_some,
                SubtitleSearchFinding.failed => t.video_subtitle_choice_found_failed,
              }}',
              style: text.bodyMedium,
            ),
          if (question.items.length > 6)
            Text(
              t.video_subtitle_choice_more(n: question.items.length - 6),
              style: text.bodyMedium,
            ),
        ],
        const SizedBox(height: 8),
        for (final (String value, String label, String? hint) in options)
          FushiRadioListTile<String>(
            key: ValueKey<String>('subtitle-choice-$value'),
            value: value,
            groupValue: _choice,
            contentPadding: EdgeInsets.zero,
            title: Text(label),
            subtitle: hint == null ? null : Text(hint),
            onChanged: (String? v) => _update(choice: v),
          ),
        FushiCheckboxListTile(
          key: const ValueKey<String>('subtitle-choice-always'),
          value: _always,
          contentPadding: EdgeInsets.zero,
          title: Text(t.video_subtitle_choice_always),
          subtitle: Text(t.video_subtitle_choice_always_hint),
          onChanged: (bool? v) => _update(always: v ?? false),
        ),
      ],
    );
  }
}
