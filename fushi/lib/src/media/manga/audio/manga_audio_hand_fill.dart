/// 「有字却没进演出稿的页」在应用里的入口：用户手工补稿后的提示、演出稿页「用默认声音
/// 念没有演出稿的页」的那一行与确认、制作台生成前的提醒对话框，以及制作台「先用默认
/// 声音念这些页再生成」的补稿 + 存盘。
///
/// 判据与补法都只在引擎层 `manga_audio_unscripted.dart` 写一次（[mangaUnscriptedPages] /
/// [fillMangaPagesByHand]），这里只负责交互与落盘。补稿一律由用户点了才做，从不自动补。
library;

import 'package:fushi_engine/tts/manga_audio/manga_audio_unscripted.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/ai/ai_manga_audio_assistant.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_annotate_tasks.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 页码（0 起）写成给人看的区间串（1 起）：`3–5, 9, 12`。区间超过 [maxRanges] 个时
/// 只列前面几个，末尾加「…」。
String mangaPageRangesLabel(List<int> pages, {int maxRanges = 6}) {
  final List<int> sorted = pages.toSet().toList()..sort();
  final List<String> ranges = <String>[];
  int i = 0;
  while (i < sorted.length) {
    int j = i;
    while (j + 1 < sorted.length && sorted[j + 1] == sorted[j] + 1) {
      j++;
    }
    ranges.add(
      i == j ? '${sorted[i] + 1}' : '${sorted[i] + 1}–${sorted[j] + 1}',
    );
    i = j + 1;
  }
  if (ranges.length <= maxRanges) return ranges.join(', ');
  return '${ranges.take(maxRanges).join(', ')}, …';
}

/// 手工补稿之后的提示：补了几句、在哪几页，说话人去逐句复核里设。
String mangaHandFillMessage(MangaHandFill fill) {
  final List<int> pages = fill.filledPages;
  if (fill.lines == 0 || pages.isEmpty) return t.manga_audio_hand_fill_none;
  if (pages.length == 1) {
    return t.manga_audio_hand_fill_done_page(
      n: fill.lines,
      page: pages.single + 1,
    );
  }
  return t.manga_audio_hand_fill_done_pages(
    n: fill.lines,
    count: pages.length,
    pages: mangaPageRangesLabel(pages),
  );
}

/// 手工补稿存好之后告诉用户（单页、整批、制作台共用这一句）。
void announceMangaHandFill(MangaHandFill fill) => FushiToast.show(
  msg: mangaHandFillMessage(fill),
  severity: fill.lines > 0 ? ToastSeverity.success : ToastSeverity.neutral,
);

/// 演出稿页「没标成的部分」里的整批动作：用默认声音念没有演出稿的 [pages] 页。
/// 只是一行设置行（外观随设计系统由 [AdaptiveSettingsRow] 分 M3E / Cupertino）。
class MangaHandFillAllRow extends StatelessWidget {
  const MangaHandFillAllRow({
    required this.pages,
    required this.onTap,
    super.key,
  });

  /// 演出稿页上这一行的键。
  static const ValueKey<String> rowKey = ValueKey<String>(
    'manga-audio-hand-fill-all',
  );

  final int pages;

  /// null = 现在不能做（标注任务在跑等）。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => AdaptiveSettingsRow(
    icon: FushiIcons.voice,
    showIcon: true,
    title: t.manga_audio_hand_fill_all(n: pages),
    titleMaxLines: 3,
    subtitle: t.manga_audio_unscripted_fill_hint,
    subtitleMaxLines: 3,
    onTap: onTap,
  );
}

/// 整批手工补稿的交互：先确认（说清这些句子算手改、之后 AI 重标会保留），确认后调
/// [fillAndSave] 补稿并存盘（返回 null = 没写成，调用方已自行提示），写成就提示补了
/// 几句、在哪几页。返回补稿结果（取消 / 没写成为 null）。
Future<MangaHandFill?> confirmMangaHandFillAll(
  BuildContext context, {
  required int pages,
  required Future<MangaHandFill?> Function() fillAndSave,
}) async {
  if (pages <= 0) return null;
  final bool ok = await showFushiConfirmDialog(
    context: context,
    title: t.manga_audio_hand_fill_all(n: pages),
    message: t.manga_audio_hand_fill_confirm,
    confirmLabel: t.manga_audio_hand_fill_confirm_action,
    icon: FushiIcons.voice,
  );
  if (!ok || !context.mounted) return null;
  final MangaHandFill? fill = await fillAndSave();
  if (fill != null) announceMangaHandFill(fill);
  return fill;
}

/// 生成前对「没进稿的页」的选择。
enum MangaUnscriptedChoice {
  /// 先用默认声音念这些页（手工补稿并存盘），再生成。
  fillThenGenerate,

  /// 照样生成，这些页静音。
  generateSilent,

  /// 不生成。
  cancel,
}

/// 整卷生成前的覆盖检查：[unscriptedPages] 页有字却没进演出稿时问用户怎么办；返回
/// 是否接着排生成任务。选「先念再生成」时调 [fillByHand]（补稿并存盘，失败已自行提示），
/// 它返回 false 就不生成。没有这类页直接返回 true，不弹框。
Future<bool> confirmMangaGenerateCoverage(
  BuildContext context, {
  required int unscriptedPages,
  required Future<bool> Function() fillByHand,
}) async {
  if (unscriptedPages <= 0) return true;
  final MangaUnscriptedChoice? choice =
      await showFushiChoiceDialog<MangaUnscriptedChoice>(
        context: context,
        title: t.manga_audio_unscripted_title,
        message: t.manga_audio_unscripted_pages(n: unscriptedPages),
        icon: FushiIcons.warning,
        options: <FushiChoiceOption<MangaUnscriptedChoice>>[
          FushiChoiceOption<MangaUnscriptedChoice>(
            value: MangaUnscriptedChoice.fillThenGenerate,
            label: t.manga_audio_unscripted_fill,
            subtitle: t.manga_audio_unscripted_fill_hint,
            icon: FushiIcons.voice,
          ),
          FushiChoiceOption<MangaUnscriptedChoice>(
            value: MangaUnscriptedChoice.generateSilent,
            label: t.manga_audio_unscripted_silent,
            icon: FushiIcons.play,
          ),
          FushiChoiceOption<MangaUnscriptedChoice>(
            value: MangaUnscriptedChoice.cancel,
            label: t.dialog_cancel,
          ),
        ],
      );
  return switch (choice) {
    MangaUnscriptedChoice.fillThenGenerate => fillByHand(),
    MangaUnscriptedChoice.generateSilent => true,
    MangaUnscriptedChoice.cancel || null => false,
  };
}

/// [fillMangaUnscriptedPagesByHand] 的结果。
sealed class MangaHandFillOutcome {
  const MangaHandFillOutcome();
}

/// 补好并存盘了。
final class MangaHandFillDone extends MangaHandFillOutcome {
  const MangaHandFillDone(this.fill);
  final MangaHandFill fill;
}

/// 这一卷正在标注：不动演出稿（标注任务用自己的会话落盘）。
final class MangaHandFillBusy extends MangaHandFillOutcome {
  const MangaHandFillBusy();
}

/// 读盘后这卷被别处存过（[MangaAudioAnnotateSession.saveEdits] 拒写）：什么都没写。
final class MangaHandFillConflict extends MangaHandFillOutcome {
  const MangaHandFillConflict();
}

/// 卷读不出来（[MangaAudioAnnotateError.code]）。
final class MangaHandFillFailed extends MangaHandFillOutcome {
  const MangaHandFillFailed(this.code);
  final String code;
}

/// 制作台「先用默认声音念这些页」：开一份新会话（读盘上最新的演出稿与账本），把此刻
/// 没进稿的页全部手工补上，按读盘修订存盘——与复核页手工标注同一个补法、同一条
/// 防覆盖的存盘路径。本卷有标注任务在跑时不动。
Future<MangaHandFillOutcome> fillMangaUnscriptedPagesByHand(
  AudioProductionHost appModel,
  String bookKey,
) async {
  final MangaAnnotateTasks tasks = mangaAnnotateTasksFor(appModel);
  if (tasks.isRunning(bookKey)) return const MangaHandFillBusy();
  final MangaAudioAnnotateSession session;
  try {
    session = await MangaAudioAnnotateSession.open(appModel, bookKey);
  } on MangaAudioAnnotateError catch (e) {
    return MangaHandFillFailed(e.code);
  }
  final MangaHandFill fill = session.handFillPages(session.unscriptedPages);
  // 读盘期间标注任务起来了：它会用自己的会话落盘，这里不写。
  if (tasks.isRunning(bookKey)) return const MangaHandFillBusy();
  if (!await session.saveEdits()) return const MangaHandFillConflict();
  return MangaHandFillDone(fill);
}
