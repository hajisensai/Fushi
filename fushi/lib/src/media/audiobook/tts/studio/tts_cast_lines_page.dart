/// 逐句核对说话人：一章一屏，惰性列表；点一句改它的说话人（用户改的不会被重新
/// 标注覆盖）。改动即时反映在本页选角表副本，并经 [TtsCastLinesPage.onUpdate] 在
/// 最新落盘选角表上串行读-改-写，不覆盖后台并发改动（BUG-6321）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_text.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/settings/settings_kit_core.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';

class TtsCastLinesPage extends StatefulWidget {
  const TtsCastLinesPage({
    required this.plan,
    required this.chapters,
    required this.initialSection,
    required this.cast,
    required this.onUpdate,
    this.reviewOnly = false,
    super.key,
  });

  final TtsBookPlan plan;

  /// 计划里有句子的章（spine 下标 + 显示名）。
  final List<({int section, String label})> chapters;
  final int initialSection;
  final TtsCast cast;
  final Future<TtsCast?> Function(void Function(TtsCast cast) edit) onUpdate;

  /// 初始只列需要复核的行（页内可切换）。
  final bool reviewOnly;

  @override
  State<TtsCastLinesPage> createState() => _TtsCastLinesPageState();
}

class _TtsCastLinesPageState extends State<TtsCastLinesPage> {
  late TtsCast _cast = widget.cast;
  late int _section = widget.initialSection;
  late bool _reviewOnly = widget.reviewOnly;
  late List<TtsPlanSentence> _lines = _linesOf();

  List<TtsPlanSentence> _linesOf() => <TtsPlanSentence>[
    for (final TtsPlanSentence s in widget.plan.sentences)
      if (s.section == _section &&
          ttsCastIsReviewLine(_cast, s, reviewOnly: _reviewOnly))
        s,
  ];

  void _refilter() => _lines = _linesOf();

  Future<void> _pickChapter() async {
    final int? picked = await showFushiChoiceDialog<int>(
      context: context,
      title: t.audiobook_studio_chapters,
      selected: _section,
      options: <FushiChoiceOption<int>>[
        for (final ({int section, String label}) c in widget.chapters)
          FushiChoiceOption<int>(value: c.section, label: c.label),
      ],
    );
    if (picked == null || !mounted) return;
    setState(() {
      _section = picked;
      _refilter();
    });
  }

  Future<void> _pickSpeaker(TtsPlanSentence line) async {
    const String newSpeaker = '\u0000new';
    final String current = _cast.speakerOf(line.section, line.matchStart);
    final List<({String speaker, int count})> speakers = _cast.speakers();
    final String? picked = await showFushiChoiceDialog<String>(
      context: context,
      title: t.audiobook_studio_cast_line_speaker,
      message: line.text,
      selected: current,
      options: <FushiChoiceOption<String>>[
        FushiChoiceOption<String>(
          value: kTtsNarrator,
          label: t.audiobook_studio_cast_narrator,
        ),
        for (final ({String speaker, int count}) s in speakers)
          if (s.speaker != kTtsUnknown)
            FushiChoiceOption<String>(
              value: s.speaker,
              label: s.speaker,
              subtitle: t.audiobook_studio_cast_lines(n: s.count),
            ),
        // 角色表里有、但还没分到台词的人。
        for (final String name in _cast.roster.keys)
          if (!speakers.any(
            (({String speaker, int count}) s) => s.speaker == name,
          ))
            FushiChoiceOption<String>(value: name, label: name),
        FushiChoiceOption<String>(
          value: kTtsUnknown,
          label: t.audiobook_studio_cast_unknown,
        ),
        FushiChoiceOption<String>(
          value: newSpeaker,
          label: t.audiobook_studio_cast_new_speaker,
          icon: FushiIcons.add,
        ),
      ],
    );
    if (picked == null || !mounted) return;
    String speaker = picked;
    if (picked == newSpeaker) {
      final String? typed = await showFushiTextInputDialog(
        context: context,
        title: t.audiobook_studio_cast_new_speaker,
        message: line.text,
        labelText: t.audiobook_studio_cast_line_speaker,
        icon: FushiIcons.edit,
      );
      if (typed == null || typed.isEmpty || !mounted) return;
      speaker = typed;
    }
    if (speaker == current) return;
    // 只看待复核时，改完的行（已成为用户标注）留在列表里直到切换筛选，
    // 免得列表在用户眼前跳动。
    setState(
      () => _cast.setUserSpeaker(line.section, line.matchStart, speaker),
    );
    final TtsCast? fresh = await widget.onUpdate(
      (TtsCast cast) =>
          cast.setUserSpeaker(line.section, line.matchStart, speaker),
    );
    if (fresh != null && mounted) {
      setState(() => _cast = fresh);
    }
  }

  /// 有名字的角色：标到台词的在前（按台词数），再是角色表里还没分到台词的人。
  List<String> get _namedSpeakers => <String>{
    for (final ({String speaker, int count}) s in _cast.speakers())
      if (s.speaker != kTtsUnknown) s.speaker,
    ..._cast.roster.keys,
  }.toList();

  /// 指定本章主角（可多位）；全部取消 = 恢复自动。
  Future<void> _pickLeads() async {
    final int section = _section;
    final Set<String> current = _cast.leadsOf(section).toSet();
    final Set<String>? picked = await showFushiMultiChoiceDialog<String>(
      context: context,
      title: t.audiobook_studio_cast_leads,
      message: t.audiobook_studio_cast_leads_hint,
      initial: current,
      options: <FushiChoiceOption<String>>[
        // 合声不是一个人：列里面的每个人。
        for (final String name in <String>{
          for (final String s in _namedSpeakers) ..._cast.membersOf(s),
        })
          FushiChoiceOption<String>(value: name, label: name),
      ],
    );
    if (picked == null || !mounted) return;
    // 没改就点确定：自动的仍是自动，不钉死成指定。
    if (setEquals(picked, current)) return;
    setState(() => _cast.setLeads(section, picked));
    final TtsCast? fresh = await widget.onUpdate(
      (TtsCast cast) => cast.setLeads(section, picked),
    );
    if (fresh != null && mounted) setState(() => _cast = fresh);
  }

  /// 「太郎、花子」；没指定时标明是自动定的。
  String _leadsLabel() {
    final String names = _cast.leadsOf(_section).join(' · ');
    if (names.isEmpty) return t.audiobook_studio_cast_leads_none;
    return _cast.leads.containsKey(_section)
        ? names
        : t.audiobook_studio_cast_leads_auto(names: names);
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double inset = settingsDetailHorizontalInset(context);
    final String chapterLabel =
        widget.chapters
            .where((({int section, String label}) c) => c.section == _section)
            .firstOrNull
            ?.label ??
        '';
    return SettingsKitScaffold(
      title: t.audiobook_studio_cast_lines_title,
      leadingIcon: FushiIcons.checklist,
      leadingTone: SettingsIconTone.purple,
      bodyConsumesTopPadding: true,
      bodyBuilder:
          (
            BuildContext context,
            ScrollController controller,
            SettingsSectionSpy spy,
          ) => ListView.builder(
            key: const ValueKey<String>('tts-studio-cast-lines-list'),
            controller: controller,
            padding: EdgeInsets.fromLTRB(
              inset,
              tokens.spacing.gap + MediaQuery.paddingOf(context).top,
              inset,
              tokens.spacing.page + bottomSafeInsetOf(context),
            ),
            itemCount: _lines.length + 1,
            itemBuilder: (BuildContext context, int index) {
              if (index == 0) {
                return AdaptiveSettingsSection(
                  key: const ValueKey<String>('tts-studio-cast-lines-header'),
                  children: <Widget>[
                    AdaptiveSettingsRow(
                      key: const ValueKey<String>(
                        'tts-studio-cast-lines-chapter',
                      ),
                      icon: FushiIcons.audiobook,
                      showIcon: true,
                      title: chapterLabel,
                      subtitle: _lines.isEmpty
                          ? t.audiobook_studio_cast_empty
                          : t.audiobook_studio_cast_lines(n: _lines.length),
                      onTap: () => unawaited(_pickChapter()),
                    ),
                    if (_namedSpeakers.isNotEmpty)
                      AdaptiveSettingsRow(
                        key: const ValueKey<String>(
                          'tts-studio-cast-lines-leads',
                        ),
                        icon: FushiIcons.forum,
                        showIcon: true,
                        title: t.audiobook_studio_cast_leads,
                        subtitle: _leadsLabel(),
                        onTap: () => unawaited(_pickLeads()),
                      ),
                    AdaptiveSettingsSwitchRow(
                      key: const ValueKey<String>(
                        'tts-studio-cast-lines-review-only',
                      ),
                      title: t.audiobook_studio_cast_review_only,
                      value: _reviewOnly,
                      onChanged: (bool v) => setState(() {
                        _reviewOnly = v;
                        _refilter();
                      }),
                    ),
                  ],
                );
              }
              final TtsPlanSentence line = _lines[index - 1];
              final String key = ttsLineKey(line.section, line.matchStart);
              return AdaptiveSettingsRow(
                key: ValueKey<String>('tts-studio-cast-line-$key'),
                title: line.text,
                titleMaxLines: 6,
                subtitle: ttsCastLineSubtitle(_cast.lines[key]),
                onTap: () => unawaited(_pickSpeaker(line)),
              );
            },
          ),
    );
  }
}
