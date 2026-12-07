import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/media/audiobook/audiobook_import_dialog.dart'
    show AudiobookImportDialog;

import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show throwIfAlignmentCancelled;
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart';
import 'package:fushi/src/media/import/audiobook_health_summary.dart'
    show summarizeCuesNotSplit;
import 'package:fushi_engine/media/audiobook/book_text_sections.dart'
    show loadBookTextSections;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/media/audiobook/subtitle_rematch_policy.dart';

/// Sasayaki 重匹配入口，被 [AudiobookImportDialog]（已附加视图）和书架
/// 长按菜单复用。把"弹 searchWindow slider" 和"跑 matcher + 落库 + toast"
/// 统一在这里，两处 UI 不再各持一份容易漂移的副本。
class SubtitleRematch {
  const SubtitleRematch._();

  /// 格式策略住在引擎 [SubtitleRematchPolicy]（对齐执行器也要用）；这里只是别名，
  /// 保住既有调用点。
  static const Set<String> supportedFormats =
      SubtitleRematchPolicy.supportedFormats;

  static const Set<String> nonMatcherFormats =
      SubtitleRematchPolicy.nonMatcherFormats;

  static bool isEligible(Audiobook ab) => SubtitleRematchPolicy.isEligible(ab);

  static Future<bool?> promptAndRun({
    required BuildContext context,
    required Audiobook ab,
    required AudiobookRepository repo,
    required String extractDir,
    void Function(bool running)? onRunningChanged,
  }) async {
    if (extractDir.isEmpty) {
      FushiToast.show(
        msg: t.reader_not_bound_cannot_rematch,
        severity: ToastSeverity.error,
      );
      return null;
    }
    // 上一次匹配留下的理由：健康度唯一真相是 audiobooks 行上的 health 列（重读，
    // [ab] 可能是打开会话时的旧快照）。
    final Audiobook? fresh = await repo.registrationForBook(ab.bookKey);
    if (!context.mounted) return null;
    final _MatchParams? picked = await _pickMatchParams(
      context: context,
      previousReason: fresh == null
          ? null
          : AudiobookHealth.fromAudiobook(fresh).reason,
      repo: repo,
      bookKey: ab.bookKey,
    );
    if (picked == null) {
      return false;
    }
    onRunningChanged?.call(true);
    try {
      await _run(
        ab: ab,
        repo: repo,
        searchWindow: picked.window,
        similarityThreshold: picked.threshold,
      );
      return true;
    } finally {
      onRunningChanged?.call(false);
    }
  }

  static Future<_MatchParams?> _pickMatchParams({
    required BuildContext context,
    required String? previousReason,
    required AudiobookRepository repo,
    required String bookKey,
  }) async {
    int window = EpubSrtMatcher.defaultSearchWindow;
    double threshold = EpubSrtMatcher.defaultSimilarityThreshold;
    if (previousReason != null) {
      final RegExpMatch? mw = RegExp(
        r'window=(\d+)',
      ).firstMatch(previousReason);
      final int? prev = mw == null ? null : int.tryParse(mw.group(1)!);
      if (prev != null) {
        window = prev.clamp(
          SubtitleRematchWindowSlider.minWindow,
          SubtitleRematchWindowSlider.maxWindow,
        );
      }
      final RegExpMatch? mt = RegExp(
        r'threshold=([\d.]+)',
      ).firstMatch(previousReason);
      final double? prevT = mt == null ? null : double.tryParse(mt.group(1)!);
      if (prevT != null) {
        threshold = prevT.clamp(0.1, 1.0);
      }
    }
    bool autoBusy = false;
    List<EpubSection>? probedSections;
    List<AudioCue>? probedCues;
    Widget buildSheetBody(BuildContext sheetCtx, StateSetter setSheet) {
      final FushiDesignTokens tokens = FushiDesignTokens.of(sheetCtx);
      Future<void> handleAuto() async {
        setSheet(() => autoBusy = true);
        try {
          probedSections ??= await _loadSections(repo: repo, bookKey: bookKey);
          probedCues ??= await repo.cuesForBook(bookKey);
          final int? best = await runAutoProbe(
            sections: probedSections ?? const <EpubSection>[],
            cues: probedCues ?? const <AudioCue>[],
          );
          if (best != null) {
            setSheet(() => window = best);
          }
        } finally {
          setSheet(() => autoBusy = false);
        }
      }

      return FushiModalSheetFrame(
        title: t.rematch_adjust_window,
        leadingIcon: Icons.manage_search_outlined,
        // TODO-1389：桌面路径外层 FushiDialogFrame(maxHeightFactor:0.62, scrollable:false)
        // 只给有界高度；最小窗高 480（客户区≈440）下 0.62 界不足以容下双滑条 Column
        // （~270-300px），非滚动 body 会 RenderFlex 底部溢出。scrollable:true 让 body
        // 在 Flexible 内滚动，矮窗可滚不溢出。
        scrollable: true,
        bodyPadding: EdgeInsets.symmetric(horizontal: tokens.spacing.card),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SubtitleRematchWindowSlider(
              value: window,
              onChanged: (v) => setSheet(() => window = v),
              onAutoTap: handleAuto,
              autoBusy: autoBusy,
            ),
            SizedBox(height: tokens.spacing.rowVertical),
            SubtitleRematchThresholdSlider(
              value: threshold,
              onChanged: (v) => setSheet(() => threshold = v),
            ),
          ],
        ),
        footer: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            FushiTextButton(
              onPressed: autoBusy ? null : () => Navigator.pop(sheetCtx),
              child: Text(t.cancel),
            ),
            SizedBox(width: tokens.spacing.gap),
            FushiFilledButton.icon(
              icon: const FushiIcon(Icons.play_arrow_outlined, size: 18),
              label: Text(t.rematch_run),
              onPressed: autoBusy
                  ? null
                  : () => Navigator.pop(
                      sheetCtx,
                      _MatchParams(window, threshold),
                    ),
            ),
          ],
        ),
      );
    }

    if (isDesktopPlatform) {
      return showAppDialog<_MatchParams>(
        context: context,
        builder: (ctx) => FushiDialogFrame(
          maxWidth: 480,
          maxHeightFactor: 0.62,
          scrollable: false,
          child: StatefulBuilder(builder: buildSheetBody),
        ),
      );
    }
    return adaptiveModalSheet<_MatchParams>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(builder: buildSheetBody),
    );
  }

  static Future<int?> runAutoProbe({
    required List<EpubSection> sections,
    required List<AudioCue> cues,
    List<int> windows = EpubCueMatcher.defaultProbeWindows,
  }) async {
    if (sections.isEmpty) {
      FushiToast.show(
        msg: t.audiobook_rematch_no_sections,
        severity: ToastSeverity.error,
      );
      return null;
    }
    if (cues.isEmpty) {
      FushiToast.show(
        msg: t.audiobook_rematch_no_cues_to_match,
        severity: ToastSeverity.error,
      );
      return null;
    }
    try {
      final ProbeResult r = await EpubCueMatcher.probeInIsolate(
        sections: sections,
        cues: cues,
        windows: windows,
      );
      final MapEntry<int, double>? best = r.best;
      if (best == null || best.value <= 0) {
        FushiToast.show(
          msg: t.audiobook_rematch_all_zero,
          severity: ToastSeverity.warning,
        );
        return null;
      }
      final String pctStr = (best.value * 100).toStringAsFixed(2);
      FushiToast.show(
        msg: t.audiobook_rematch_auto_picked(window: best.key, pct: pctStr),
        severity: ToastSeverity.success,
      );
      return best.key;
    } on Exception catch (e, st) {
      debugPrint('[fushi-audiobook] autoProbe failed: $e\n$st');
      FushiToast.show(
        msg: t.audiobook_rematch_auto_failed(error: e),
        severity: ToastSeverity.error,
      );
      return null;
    }
  }

  static Future<List<EpubSection>> _loadSections({
    required AudiobookRepository repo,
    required String bookKey,
  }) async {
    try {
      // 按书的 format 取正文（EPUB 逐章 / PDF 逐页文本层）。
      return await loadBookTextSections(repo.database, bookKey);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('SubtitleRematch.loadSections', e, stack);
      debugPrint('[fushi-audiobook] loadSections failed: $e');
      return const <EpubSection>[];
    }
  }

  static Future<void> _run({
    required Audiobook ab,
    required AudiobookRepository repo,
    required int searchWindow,
    double similarityThreshold = EpubSrtMatcher.defaultSimilarityThreshold,
  }) async {
    try {
      final SubtitleRematchOutcome outcome = await rematchStoredAudiobookCues(
        repo: repo,
        bookKey: ab.bookKey,
        searchWindow: searchWindow,
        similarityThreshold: similarityThreshold,
      );
      final String pctStr = (outcome.result.matchRate * 100).toStringAsFixed(2);
      final String msg = t.audiobook_rematch_result(
        pct: pctStr,
        window: searchWindow,
      );
      final CueFileSplitFailed? cuesNotSplit = outcome.cuesNotSplit;
      if (cuesNotSplit != null) {
        FushiToast.show(
          msg: '$msg\n${summarizeCuesNotSplit(cuesNotSplit)}',
          toastLength: Toast.LENGTH_LONG,
          severity: ToastSeverity.warning,
        );
      } else {
        FushiToast.show(msg: msg, severity: ToastSeverity.success);
      }
    } on SubtitleRematchException catch (e) {
      FushiToast.show(
        msg: switch (e.reason) {
          SubtitleRematchFailure.noStoredCues =>
            t.audiobook_rematch_no_stored_cues,
          SubtitleRematchFailure.noChapters => t.audiobook_rematch_no_chapters,
          SubtitleRematchFailure.allWindowsZero => t.audiobook_rematch_all_zero,
        },
        severity: ToastSeverity.error,
      );
    } on Exception catch (e, st) {
      debugPrint('[fushi-audiobook] SubtitleRematch failed: $e\n$st');
      FushiToast.show(
        msg: t.audiobook_rematch_failed(error: e),
        severity: ToastSeverity.error,
      );
    }
  }
}

/// [rematchStoredAudiobookCues] 不执行的原因。
enum SubtitleRematchFailure {
  /// 库里没有存好的 cue（没导入过字幕）。
  noStoredCues,

  /// 正文解析不出章节。
  noChapters,

  /// 自动探测时所有窗口的匹配率都是 0。
  allWindowsZero,
}

class SubtitleRematchException implements Exception {
  const SubtitleRematchException(this.reason);

  final SubtitleRematchFailure reason;

  @override
  String toString() => 'SubtitleRematchException(${reason.name})';
}

/// 一次重新匹配的结果。
class SubtitleRematchOutcome {
  const SubtitleRematchOutcome({
    required this.result,
    required this.searchWindow,
    required this.similarityThreshold,
    required this.health,
    required this.cuesNotSplit,
  });

  final MatchResult result;
  final int searchWindow;
  final double similarityThreshold;

  /// 匹配率分档后的健康度；cue 仍没能分到各音频文件时已降级（BUG-5829）。
  final AudiobookHealth health;

  /// 单时间轴字幕 + 多个音频文件、cue 仍在第 0 个文件且这次也探不出时长；null =
  /// cue 已正确归文件或不需要归。
  final CueFileSplitFailed? cuesNotSplit;
}

/// Sasayaki 重匹配本体（无 UI）：用库里已存的 cue 对正文重跑 matcher、落 cue 与
/// 健康度 overlay。[SubtitleRematch] 的 UI 流程与桌面控制通道共用这一份。
///
/// [searchWindow] 为 null = 先按 [EpubCueMatcher.probeInIsolate] 在默认窗口档位里
/// 挑匹配率最高的那档（导入对话框「自动匹配」同一探测）。
///
/// [onPhase] 报当前步骤名（loading / probing / matching / saving）；[isCancelled]
/// 在每步之后、落库之前检查，为真时抛 `AudiobookAlignmentCancelled`（isolate 内的
/// 匹配不可中断，取消在该步结束后生效）。
Future<SubtitleRematchOutcome> rematchStoredAudiobookCues({
  required AudiobookRepository repo,
  required String bookKey,
  int? searchWindow,
  double similarityThreshold = EpubSrtMatcher.defaultSimilarityThreshold,
  void Function(String phase)? onPhase,
  bool Function()? isCancelled,
}) async {
  throwIfAlignmentCancelled(isCancelled);
  onPhase?.call('loading');
  final List<AudioCue> cues = await repo.cuesForBook(bookKey);
  if (cues.isEmpty) {
    throw const SubtitleRematchException(SubtitleRematchFailure.noStoredCues);
  }
  // 按书的 format 取正文（EPUB 逐章 / PDF 逐页文本层），与导入同一分派点。
  final List<EpubSection> sections = await loadBookTextSections(
    repo.database,
    bookKey,
  );
  if (sections.isEmpty) {
    throw const SubtitleRematchException(SubtitleRematchFailure.noChapters);
  }
  throwIfAlignmentCancelled(isCancelled);
  int window = searchWindow ?? EpubSrtMatcher.defaultSearchWindow;
  if (searchWindow == null) {
    onPhase?.call('probing');
    final ProbeResult probe = await EpubCueMatcher.probeInIsolate(
      sections: sections,
      cues: cues,
    );
    final MapEntry<int, double>? best = probe.best;
    if (best == null || best.value <= 0) {
      throw const SubtitleRematchException(
        SubtitleRematchFailure.allWindowsZero,
      );
    }
    window = best.key;
    throwIfAlignmentCancelled(isCancelled);
  }
  onPhase?.call('matching');
  final MatchResult result = await EpubCueMatcher.matchInIsolate(
    sections: sections,
    cues: cues,
    searchWindow: window,
    similarityThreshold: similarityThreshold,
  );
  // 最后一个检查点：之后落 cue 与健康度。
  throwIfAlignmentCancelled(isCancelled);
  onPhase?.call('saving');
  SubtitleRematchCodec.applyToCues(cues: cues, result: result);
  // BUG-5829：重新匹配重写健康度，不能把「cue 没能分到各音频文件」洗成健康。库里的
  // cue 还全在第 0 个文件时，按这本书的音频与字幕再走一次共享的归文件入口：这次探得
  // 出时长就顺手切好（已分过文件的 cue 原样返回），仍探不出就降级健康度并报出来。
  final Audiobook? ab = await repo.registrationForBook(bookKey);
  final CueFileSplitOutcome split =
      await splitSingleTimelineCuesAcrossAudioFiles(
        cues: cues,
        subtitlePath: ab?.alignmentPath ?? '',
        audioPaths: <String>[
          for (final File f in await resolveAudiobookPlaybackFiles(
            audioPaths: ab?.audioPaths,
            audioRoot: ab?.audioRoot,
          ))
            f.path,
        ],
      );
  final List<AudioCue> placed;
  CueFileSplitFailed? cuesNotSplit;
  switch (split) {
    case CueFileSplitNotNeeded(cues: final List<AudioCue> kept):
      placed = kept;
    case CueFileSplitDone(cues: final List<AudioCue> reindexed):
      placed = reindexed;
    case CueFileSplitFailed(cues: final List<AudioCue> kept):
      placed = kept;
      cuesNotSplit = split;
  }
  await repo.saveCues(bookKey: bookKey, cues: placed);
  final int pct = (result.matchRate * 100).round();
  final AudiobookHealth health = healthWithCueFileSplit(
    AudiobookHealth.fromRatePct(
      ratePct: pct,
      reason:
          '${result.matchedCues}/${result.totalCues} cues matched '
          '(window=$window threshold=$similarityThreshold)',
    ),
    split,
  );
  await repo.writeHealth(bookKey: bookKey, health: health);
  return SubtitleRematchOutcome(
    result: result,
    searchWindow: window,
    similarityThreshold: similarityThreshold,
    health: health,
    cuesNotSplit: cuesNotSplit,
  );
}

class _MatchParams {
  const _MatchParams(this.window, this.threshold);
  final int window;
  final double threshold;
}

/// 复用的 searchWindow 选择器。
class SubtitleRematchWindowSlider extends StatelessWidget {
  const SubtitleRematchWindowSlider({
    required this.value,
    required this.onChanged,
    this.onAutoTap,
    this.autoBusy = false,
    super.key,
  });

  static const int minWindow = 50;
  static const int maxWindow = 1000;
  static const int step = 25;
  static const int divisions = (maxWindow - minWindow) ~/ step;

  final int value;
  final ValueChanged<int> onChanged;
  final VoidCallback? onAutoTap;
  final bool autoBusy;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(t.audiobook_rematch_search_window, style: tokens.type.listTitle),
        SizedBox(height: tokens.spacing.gap / 2),
        Text(t.audiobook_rematch_window_hint, style: tokens.type.metadata),
        SizedBox(height: tokens.spacing.gap),
        Row(
          children: [
            Expanded(
              child: adaptiveSlider(
                context: context,
                min: minWindow.toDouble(),
                max: maxWindow.toDouble(),
                divisions: divisions,
                value: value.toDouble(),
                label: '$value',
                onChanged: autoBusy ? null : (v) => onChanged(v.round()),
              ),
            ),
            SizedBox(
              width: 48,
              child: Text(
                '$value',
                textAlign: TextAlign.end,
                style: tokens.type.listTitle,
              ),
            ),
          ],
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                t.audiobook_rematch_default_value(
                  n: EpubSrtMatcher.defaultSearchWindow,
                ),
                style: tokens.type.metadata,
              ),
            ),
            if (onAutoTap != null)
              FushiTextButton.icon(
                onPressed: autoBusy ? null : onAutoTap,
                icon: autoBusy
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: adaptiveIndicator(
                          context: context,
                          strokeWidth: 2,
                        ),
                      )
                    : const FushiIcon(Icons.auto_awesome_outlined, size: 16),
                label: Text(
                  autoBusy
                      ? t.audiobook_rematch_matching
                      : t.audiobook_rematch_auto_match,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// 复用的 similarityThreshold 选择器。
class SubtitleRematchThresholdSlider extends StatelessWidget {
  const SubtitleRematchThresholdSlider({
    required this.value,
    required this.onChanged,
    super.key,
  });

  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          t.audiobook_rematch_similarity_threshold,
          style: tokens.type.listTitle,
        ),
        SizedBox(height: tokens.spacing.gap / 2),
        Text(t.audiobook_rematch_threshold_hint, style: tokens.type.metadata),
        SizedBox(height: tokens.spacing.gap),
        Row(
          children: [
            Expanded(
              child: adaptiveSlider(
                context: context,
                min: 0.1,
                divisions: 9,
                value: value,
                label: value.toStringAsFixed(1),
                onChanged: (v) => onChanged(double.parse(v.toStringAsFixed(1))),
              ),
            ),
            SizedBox(
              width: 48,
              child: Text(
                value.toStringAsFixed(1),
                textAlign: TextAlign.end,
                style: tokens.type.listTitle,
              ),
            ),
          ],
        ),
        Text(
          t.audiobook_rematch_default_value(
            n: EpubSrtMatcher.defaultSimilarityThreshold,
          ),
          style: tokens.type.metadata,
        ),
      ],
    );
  }
}
