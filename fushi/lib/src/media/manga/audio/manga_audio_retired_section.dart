/// 演出稿页里「换过图或被删掉的页」一节（BUG-6339）：卷就地更新后对不上现在画面的旧台词。
/// 列出每一页现在的情形、点开看旧台词，待重标的可以直接重新标注；只有在这里明确点了删除，
/// 旧台词与声音才会删掉。
///
/// 只拼已有的设置行与弹窗组件（它们各自分 M3E / Cupertino），本身不画系统控件外观。
library;

import 'package:fushi_engine/tts/manga_audio/manga_audio_retired.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';

String mangaRetiredStateLabel(MangaRetiredState state) => switch (state) {
  MangaRetiredState.awaitingAnnotation => t.manga_audio_retired_awaiting,
  MangaRetiredState.reannotated => t.manga_audio_retired_reannotated,
  MangaRetiredState.pageDeleted => t.manga_audio_retired_deleted,
};

String mangaRetiredPageTitle(MangaRetiredPage page) => page.toPage == null
    ? t.manga_audio_retired_was_page(page: page.fromPage + 1)
    : t.manga_audio_page(page: page.toPage! + 1);

class MangaAudioRetiredSection extends StatelessWidget {
  const MangaAudioRetiredSection({
    required this.script,
    required this.onReannotate,
    required this.onOpen,
    super.key,
  });

  static const Key reannotateKey = ValueKey<String>(
    'manga-audio-retired-reannotate',
  );

  static Key pageKey(MangaRetiredPage page) =>
      ValueKey<String>('manga-audio-retired-${page.key}');

  final MangaAudioScript script;

  /// 重新标注待重标的页；null = 现在不能（有任务在跑）。
  final VoidCallback? onReannotate;

  /// 点开一页旧台词。
  final ValueChanged<MangaRetiredPage> onOpen;

  @override
  Widget build(BuildContext context) {
    final int awaiting = script.pagesAwaitingReannotation.length;
    return AdaptiveSettingsSection(
      title: t.manga_audio_retired_section,
      children: <Widget>[
        if (awaiting > 0)
          AdaptiveSettingsRow(
            key: reannotateKey,
            icon: FushiIcons.ai,
            showIcon: true,
            title: t.manga_audio_retired_reannotate,
            subtitle: t.manga_audio_retired_pages(n: awaiting),
            subtitleMaxLines: 3,
            onTap: onReannotate,
          ),
        for (final MangaRetiredPage page in script.retired)
          AdaptiveSettingsRow(
            key: pageKey(page),
            icon:
                script.retiredStateOf(page) ==
                    MangaRetiredState.awaitingAnnotation
                ? FushiIcons.warning
                : null,
            showIcon:
                script.retiredStateOf(page) ==
                MangaRetiredState.awaitingAnnotation,
            title: mangaRetiredPageTitle(page),
            subtitle: <String>[
              mangaRetiredStateLabel(script.retiredStateOf(page)),
              t.manga_audio_retired_lines(n: page.lines.length),
              if (page.userEditedLines > 0)
                t.manga_audio_retired_edited(n: page.userEditedLines),
            ].join(' · '),
            subtitleMaxLines: 2,
            onTap: () => onOpen(page),
          ),
      ],
    );
  }
}

/// 看一页旧台词；用户点了删除返回 true。
Future<bool> showMangaRetiredPageDialog(
  BuildContext context, {
  required MangaAudioScript script,
  required MangaRetiredPage page,
  required String Function(String speaker) speakerLabel,
}) => showFushiConfirmDialog(
  context: context,
  title: mangaRetiredPageTitle(page),
  message: t.manga_audio_retired_hint,
  confirmLabel: t.manga_audio_retired_discard,
  cancelLabel: t.dialog_close,
  icon: FushiIcons.voice,
  destructive: true,
  content: SizedBox(
    width: double.maxFinite,
    height: 280,
    child: ListView(
      key: const ValueKey<String>('manga-audio-retired-lines'),
      children: <Widget>[
        for (final MangaRetiredLine l in page.lines)
          AdaptiveSettingsRow(
            title: l.text.isEmpty ? '—' : l.text,
            titleMaxLines: 6,
            subtitle: <String>[
              speakerLabel(l.line.speaker),
              if (l.line.source == TtsCastSource.user)
                t.manga_audio_user_edited,
            ].join(' · '),
          ),
      ],
    ),
  ),
);
