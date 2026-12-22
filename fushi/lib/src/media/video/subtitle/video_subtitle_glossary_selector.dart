/// 「共用哪份专名表」选择框（反馈 6nGZMKyxke）：合集选一份，没单独选过的单集继承；
/// 单集可以另选或单独一份。合集详情页（合集管理 / 集卡菜单）与生成面板共用。
///
/// 只改之后的生成任务：已生成的字幕与正在跑的任务不动。
library;

import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/video/subtitle/app_video_subtitle_service.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_glossary_binding.dart';

/// [target] 有没有可以记住选择的身份（合集或库内视频）。
bool canSelectVideoSubtitleGlossary(AppVideoSubtitleTarget target) =>
    !target.isMusic && (target.collectionId != null || target.bookUid != null);

/// 弹出选择框并存下选择；返回带上新选择的目标，取消 / 没改返回 null。
Future<AppVideoSubtitleTarget?> showVideoSubtitleGlossarySelector({
  required BuildContext context,
  required AppVideoSubtitleService service,
  required AppVideoSubtitleTarget target,
}) async {
  final int? collectionId = target.collectionId;
  final String ownKey = collectionId != null
      ? subtitleCollectionGlossaryKey(collectionId)
      : subtitleBookGlossaryKey(target.bookUid!);
  final SubtitleGlossaryBindings bindings = await loadSubtitleGlossaryBindings(
    service.database,
  );
  final String? initial = collectionId != null
      ? bindings.forCollection(collectionId)
      : bindings.forBook(target.bookUid!);
  final List<SubtitleGlossaryOption> options =
      await loadSubtitleGlossaryOptions(service.database);
  if (!context.mounted) return null;
  final _Choice? choice = await showAppDialog<_Choice>(
    context: context,
    builder: (_) => _GlossarySelectorDialog(
      forCollection: collectionId != null,
      ownKey: ownKey,
      initial: initial,
      options: options,
    ),
  );
  if (choice == null || choice.glossaryKey == initial) return null;
  return service.selectGlossary(target, choice.glossaryKey);
}

/// 与「取消」（null）区分开的选择结果：键本身可以是 null（默认）。
class _Choice {
  const _Choice(this.glossaryKey);

  final String? glossaryKey;
}

class _GlossarySelectorDialog extends StatefulWidget {
  const _GlossarySelectorDialog({
    required this.forCollection,
    required this.ownKey,
    required this.initial,
    required this.options,
  });

  final bool forCollection;
  final String ownKey;
  final String? initial;
  final List<SubtitleGlossaryOption> options;

  @override
  State<_GlossarySelectorDialog> createState() =>
      _GlossarySelectorDialogState();
}

class _GlossarySelectorDialogState extends State<_GlossarySelectorDialog> {
  late String? _selected = widget.initial;

  @override
  Widget build(BuildContext context) {
    SubtitleGlossaryOption? optionOf(String key) {
      for (final SubtitleGlossaryOption o in widget.options) {
        if (o.glossaryKey == key) return o;
      }
      return null;
    }

    String detail(SubtitleGlossaryOption? o) => o == null
        ? t.video_subtitle_glossary_empty
        : <String>[
            t.video_subtitle_glossary_select_count(n: o.entryCount),
            o.sample.join('、'),
          ].join(' · ');

    final String? initial = widget.initial;
    final List<({String? key, String title, String detail})> rows =
        <({String? key, String title, String detail})>[
          (
            key: null,
            title: widget.forCollection
                ? t.video_subtitle_glossary_select_by_work
                : t.video_subtitle_glossary_select_inherit,
            detail: widget.forCollection
                ? t.video_subtitle_glossary_select_by_work_hint
                : t.video_subtitle_glossary_select_inherit_hint,
          ),
          (
            key: widget.ownKey,
            title: widget.forCollection
                ? t.video_subtitle_glossary_select_own_collection
                : t.video_subtitle_glossary_select_own_episode,
            detail: detail(optionOf(widget.ownKey)),
          ),
          for (final SubtitleGlossaryOption o in widget.options)
            if (o.glossaryKey != widget.ownKey)
              (
                key: o.glossaryKey,
                title: o.title ?? t.video_subtitle_glossary_select_unnamed,
                detail: detail(o),
              ),
          // 选着的那份现在是空的 / 已不在：照样列出来，不让它看起来像没选过。
          if (initial != null &&
              initial != widget.ownKey &&
              optionOf(initial) == null)
            (
              key: initial,
              title: t.video_subtitle_glossary_select_unnamed,
              detail: detail(null),
            ),
        ];
    return FushiAlertDialog(
      icon: const FushiIcon(FushiIcons.checklist),
      title: Text(t.video_subtitle_glossary_select),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: FushiEntranceScope(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                widget.forCollection
                    ? t.video_subtitle_glossary_select_collection_hint
                    : t.video_subtitle_glossary_select_episode_hint,
                style: FushiDesignTokens.of(context).type.metadata,
              ),
              const SizedBox(height: 16),
              for (int i = 0; i < rows.length; i++)
                FushiStaggeredEntrance(
                  index: i,
                  child: FushiGroupedListItem(
                    index: i,
                    count: rows.length,
                    selected: _selected == rows[i].key,
                    child: FushiRadioListTile<String?>(
                      key: ValueKey<String>(
                        'video-subtitle-glossary-select-'
                        '${rows[i].key ?? 'default'}',
                      ),
                      value: rows[i].key,
                      groupValue: _selected,
                      title: Text(rows[i].title),
                      subtitle: Text(rows[i].detail),
                      onChanged: (String? key) =>
                          setState(() => _selected = key),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        FushiDialogAction(
          label: t.dialog_cancel,
          onPressed: () => Navigator.pop(context),
        ),
        FushiDialogAction(
          kind: FushiDialogActionKind.primary,
          label: t.dialog_save,
          onPressed: () => Navigator.pop(context, _Choice(_selected)),
        ),
      ],
    );
  }
}
