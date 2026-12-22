/// 「重新定位新卡」对话框：起始位置 / 间隔 / 随机 / 后移现有卡片，边改边预览写下去的位置；确认交回那一份计划
/// （看到的就是写下的）。语义见 fushi_engine 的 srs_reposition.dart。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:fushi_engine/srs/srs_collection.dart';
import 'package:fushi_engine/srs/srs_reposition.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/srs/srs_fushi_card_fields.dart' show srsPlainText;
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_skin.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_toggles.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// 预览列出的卡数上限。
const int kSrsRepositionPreviewCards = 30;

/// 让用户设好重新定位的选项并看过预览。返回要落库的计划；null = 取消。[source] 里至少有一张新卡。
Future<SrsRepositionPlan?> showSrsRepositionDialog(
  BuildContext context, {
  required SrsCollection store,
  required SrsRepositionSource source,
}) => showAppDialog<SrsRepositionPlan>(
  context: context,
  builder: (_) => SrsRepositionDialog(
    source: source,
    loadTitles: (List<String> noteIds) => srsNoteTitles(store, noteIds),
  ),
);

/// 这几条笔记的正面文字（笔记类型的排序字段，去 HTML）。[noteIds] 只给要显示的那几条。
Future<Map<String, String>> srsNoteTitles(
  SrsCollection store,
  List<String> noteIds,
) async {
  final Map<String, String> out = <String, String>{};
  await store.forEachNoteViews(noteIds, (
    Map<String, SrsNoteView?> chunk,
  ) async {
    final Map<String, SrsNoteTypeView?> types = await store.noteTypesById(
      <String>{for (final SrsNoteView? n in chunk.values) ?n?.noteTypeId},
    );
    for (final MapEntry<String, SrsNoteView?> e in chunk.entries) {
      final SrsNoteView? note = e.value;
      final String? field = types[note?.noteTypeId]?.effectiveSortFieldId;
      if (note == null || field == null) continue;
      out[e.key] = srsPlainText(note.field(field)).replaceAll('\n', ' ');
    }
  });
  return out;
}

class SrsRepositionDialog extends StatefulWidget {
  const SrsRepositionDialog({
    super.key,
    required this.source,
    required this.loadTitles,
  });

  final SrsRepositionSource source;

  /// 笔记 id → 正面文字。
  final Future<Map<String, String>> Function(List<String> noteIds) loadTitles;

  @override
  State<SrsRepositionDialog> createState() => _SrsRepositionDialogState();
}

class _SrsRepositionDialogState extends State<SrsRepositionDialog> {
  final TextEditingController _start = TextEditingController(text: '0');
  final TextEditingController _step = TextEditingController(text: '1');
  int? _seed;
  bool _shift = false;

  /// 此刻输入对应的计划；输入不合法时 null。
  SrsRepositionPlan? _plan;

  /// 已读到的正面文字，与已经要过的笔记（换随机顺序时只补缺的）。
  final Map<String, String> _titles = <String, String>{};
  final Set<String> _asked = <String>{};

  @override
  void initState() {
    super.initState();
    _start.addListener(_replan);
    _step.addListener(_replan);
    _replan();
  }

  @override
  void dispose() {
    _start.dispose();
    _step.dispose();
    super.dispose();
  }

  void _replan() {
    final int? start = int.tryParse(_start.text);
    final int? step = int.tryParse(_step.text);
    setState(() {
      _plan = start == null || step == null || step < 1
          ? null
          : widget.source.plan(
              SrsRepositionOptions(
                start: start,
                step: step,
                randomSeed: _seed,
                shiftExisting: _shift,
              ),
            );
    });
    unawaited(_loadTitles());
  }

  Future<void> _loadTitles() async {
    final List<String> missing = <String>[
      for (final SrsRepositionItem i in _shown)
        if (_asked.add(i.noteId)) i.noteId,
    ];
    if (missing.isEmpty) return;
    try {
      final Map<String, String> got = await widget.loadTitles(missing);
      if (mounted) setState(() => _titles.addAll(got));
    } on Exception catch (e, stack) {
      // 只是预览里的文字：读不到就显示「—」，位置照样看得到。
      ErrorLogService.instance.log('SrsReposition.titles', e, stack);
    }
  }

  Iterable<SrsRepositionItem> get _shown =>
      _plan?.items.take(kSrsRepositionPreviewCards) ??
      const <SrsRepositionItem>[];

  Widget _number(String keyName, TextEditingController c, String label) =>
      FushiTextField(
        key: ValueKey<String>('srs-reposition-$keyName'),
        controller: c,
        labelText: label,
        keyboardType: TextInputType.number,
        // 9 位以内：加上间隔也不会在算的时候溢出；超出 Anki `due` 上限由计划判。
        inputFormatters: <TextInputFormatter>[
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(9),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final TextStyle hint = context.fushiType.bodySmall.copyWith(
      color: FushiRoleColors.of(context).secondaryLabel,
    );
    final SrsRepositionSource source = widget.source;
    final SrsRepositionPlan? plan = _plan;
    final bool outOfRange = plan?.outOfRange ?? false;
    final int writes = plan?.writes.length ?? 0;
    final (int, int)? range = source.range;
    return FushiAlertDialog(
      icon: const FushiDialogHeroIcon(icon: FushiIcons.sort),
      title: Text(t.srs_browse_reposition),
      scrollable: true,
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: tokens.spacing.gap,
          children: <Widget>[
            Text(
              <String>[
                t.srs_browse_reposition_hint(n: source.cards.length),
                if (source.skipped > 0)
                  t.srs_browse_reposition_skipped(n: source.skipped),
                if (range != null)
                  t.srs_browse_reposition_range(min: range.$1, max: range.$2),
              ].join('\n'),
              style: hint,
            ),
            // 与按词频出卡的关系：所在牌组按词频出卡时这里写的位置基本看不出效果，先说清楚。
            FushiInlineNotice(
              key: const ValueKey<String>('srs-reposition-frequency'),
              severity: source.byFrequency > 0
                  ? FushiNoticeSeverity.warning
                  : FushiNoticeSeverity.info,
              message: source.byFrequency > 0
                  ? t.srs_browse_reposition_by_frequency(n: source.byFrequency)
                  : t.srs_browse_reposition_frequency_note,
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spacing.gap,
              children: <Widget>[
                Expanded(
                  child: _number(
                    'start',
                    _start,
                    t.srs_browse_reposition_start,
                  ),
                ),
                Expanded(
                  child: _number('step', _step, t.srs_browse_reposition_step),
                ),
              ],
            ),
            FushiSwitchListTile(
              key: const ValueKey<String>('srs-reposition-random'),
              contentPadding: EdgeInsets.zero,
              title: Text(t.srs_browse_reposition_random),
              value: _seed != null,
              onChanged: (bool v) {
                _seed = v ? math.Random().nextInt(1 << 31) : null;
                _replan();
              },
            ),
            FushiSwitchListTile(
              key: const ValueKey<String>('srs-reposition-shift'),
              contentPadding: EdgeInsets.zero,
              title: Text(t.srs_browse_reposition_shift),
              value: _shift,
              onChanged: (bool v) {
                _shift = v;
                _replan();
              },
            ),
            FushiAnimatedSize(
              duration: fushiMotionDuration(context, FushiMotion.short),
              curve: FushiMotion.standard,
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: tokens.spacing.gap,
                children: <Widget>[
                  Text(
                    plan == null
                        ? t.srs_browse_reposition_invalid
                        : outOfRange
                        ? t.srs_browse_reposition_out_of_range(
                            max: kSrsMaxNewPosition,
                          )
                        : <String>[
                            t.srs_browse_reposition_summary(n: writes),
                            if (plan.shifted.isNotEmpty)
                              t.srs_browse_reposition_shifted(
                                n: plan.shifted.length,
                              ),
                            if (plan.interleaved > 0)
                              t.srs_browse_reposition_interleaved(
                                n: plan.interleaved,
                              ),
                          ].join('\n'),
                    key: const ValueKey<String>('srs-reposition-summary'),
                    style: context.fushiType.bodyMedium,
                  ),
                  if (plan != null) _preview(context, plan, hint),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        FushiDialogAction(
          label: t.cancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
        FushiDialogAction(
          key: const ValueKey<String>('srs-reposition-apply'),
          label: t.srs_browse_reposition_apply,
          kind: FushiDialogActionKind.primary,
          onPressed: plan == null || outOfRange || writes == 0
              ? null
              : () => Navigator.of(context).pop(plan),
        ),
      ],
    );
  }

  /// 「词 · 旧位置 → 新位置」，按新的先后。
  Widget _preview(
    BuildContext context,
    SrsRepositionPlan plan,
    TextStyle hint,
  ) {
    final List<SrsRepositionItem> shown = _shown.toList();
    final int more = plan.items.length - shown.length;
    return Column(
      key: const ValueKey<String>('srs-reposition-preview'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < shown.length; i++)
          FushiStaggeredEntrance(
            index: i,
            child: FushiGroupedListItem(
              index: i,
              count: shown.length,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Row(
                  spacing: 12,
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        switch (_titles[shown[i].noteId]) {
                          null || '' => '—',
                          final String title => title,
                        },
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      '${shown[i].before ?? '—'} → ${shown[i].after}',
                      key: ValueKey<String>(
                        'srs-reposition-row-${shown[i].cardId}',
                      ),
                      style: hint.tabular,
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (more > 0) Text(t.srs_browse_reposition_more(n: more), style: hint),
      ],
    );
  }
}
