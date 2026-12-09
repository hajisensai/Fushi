import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart';
import 'package:fushi/src/utils/own_route_exit.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi/src/asr_host/asr_host.dart';
import 'package:fushi/src/media/audiobook/asr_transcribe_sheet.dart';
import 'package:fushi/src/media/audiobook/audiobook_file_order_section.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_m4b_export_flow.dart';
import 'package:fushi/src/media/audiobook/book_import_dialog.dart'
    show ImportMatchOptionsCard;
import 'package:fushi/src/media/import/import_progress_card.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show attachAsrCueTokenTiming, finalizeAlignedCues, parseCuesForFormat;
import 'package:fushi_engine/media/audiobook/book_text_sections.dart'
    show loadBookTextSections;
import 'package:fushi_engine/media/audiobook/audiobook_cue_file_split.dart';
import 'package:fushi_engine/media/audiobook/audiobook_subtitle_formats.dart';
import 'package:fushi/src/media/import/audiobook_health_summary.dart';
import 'package:fushi_engine/media/import/epub_backed_srt_book.dart';
import 'package:fushi/src/media/import/import_dialog_blocks.dart';
import 'package:fushi/src/media/import/import_dialog_frame.dart';
import 'package:fushi/src/media/import/import_surface_spec.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:path/path.dart' as p;
import 'package:material_ui/material_ui.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/media/drag_drop/drop_classification.dart';
import 'package:fushi/src/media/drag_drop/fushi_file_drop_target.dart';
import 'package:fushi/src/media/drag_drop/import_dialog_drop.dart';
import 'package:fushi/src/media/import/import_flow_mixin.dart';
import 'package:fushi/src/media/audiobook/subtitle_rematch.dart';
import 'package:fushi/src/sync/deletion_disclosure.dart';
import 'package:fushi/src/sync/deletion_prompt.dart';
import 'package:fushi_engine/sync/deletion_propagation.dart';
import 'package:fushi/src/sync/local_file_delete_feedback.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_m3e_list_card.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_neutral_decor.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_byte_format.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

/// 有声书导入/移除对话框。
///
/// UI 沿用 `BookImportDialog` 的图标按钮模式：音频来源行提供「选文件」按钮，
/// 用户明确多选音频文件（TODO-1031 删掉了旧的「选目录」整目录吞并入口）。
class AudiobookImportDialog extends StatefulWidget {
  const AudiobookImportDialog({
    this.prefs,
    required this.bookKey,
    required this.repo,
    this.extractDir,
    this.audioOnly = false,
    this.initialAudioPaths,
    this.initialAlignmentPath,
    super.key,
  });

  /// 书的唯一标识 = EpubBooks.bookKey（也用作有声书 / cue 的 key）。
  final String bookKey;
  final AudiobookRepository repo;

  /// 已导入书（EPUB / PDF）的书目录（`EpubBooks.extractDir`）。非空 = 绑定了正文，
  /// 走 Sasayaki 路径：按书的 format 读正文（EPUB 逐章、PDF 逐页文本层，见引擎
  /// `loadBookTextSections`）→ EpubSrtMatcher 匹配 → 把命中 cue 的偏移编码写回
  /// textFragmentId。standalone（无书）时为 null。
  final String? extractDir;

  /// When true, only audio files can be imported (alignment row and matcher
  /// settings are hidden). Used for SRT books that already have their own cues.
  final bool audioOnly;

  /// 拖拽导入预填：要附加到该书的音频文件路径（覆盖既有记录的推断音频源）。
  final List<String>? initialAudioPaths;

  /// 拖拽导入预填：对齐用的字幕/对齐文件路径（覆盖既有 alignmentPath）。
  final String? initialAlignmentPath;

  /// 记住「引用原文件（不复制）」上次选择的偏好仓库（[PreferencesRepository.
  /// audiobookImportReferenceOriginal]）。null = 不读不写（测试 / 无应用上下文）。
  final PreferencesRepository? prefs;
  @override
  State<AudiobookImportDialog> createState() => _AudiobookImportDialogState();
}

class _AudiobookImportDialogState extends State<AudiobookImportDialog>
    with ImportFlowMixin<AudiobookImportDialog> {
  // ── 音频来源 ── 两者互斥，最后选的那个生效 ─────────────────────────────────
  String? _audioDir; // folder 模式
  List<String>? _audioPaths; // files 模式

  String? _alignmentPath;
  String? _alignmentName;
  bool _pickerActive = false;

  /// TODO-935 ①A：导入时「引用原文件（不复制）」开关。仅桌面可见/可选；
  /// 移动端 file_picker 返回的是缓存临时副本，引用即指向会被系统清掉的文件，
  /// 故移动端恒 false（隐藏开关、保持复制行为，零回归）。桌面端初值取上次的
  /// 选择（[PreferencesRepository.audiobookImportReferenceOriginal]）。
  bool _referenceOriginal = false;

  /// 切换「引用原文件」并记住这次选择（下次打开任一导入对话框沿用）。
  void _setReferenceOriginal(bool value) {
    setState(() => _referenceOriginal = value);
    final PreferencesRepository? prefs = widget.prefs;
    if (prefs != null) {
      unawaited(prefs.setAudiobookImportReferenceOriginal(value: value));
    }
  }

  /// 已有记录但缺音频源 → 进入"补音频"模式，显示导入表单而非只读视图。
  bool _patchingAudio = false;

  Audiobook? _existing;
  bool _existingLoaded = false;

  /// 「导出有声书」进行中与进度（null = 不定进度）。
  bool _exporting = false;
  double? _exportProgress;
  Future<AudiobookHealth>? _healthFuture;

  int _searchWindow = EpubSrtMatcher.defaultSearchWindow;
  double _similarityThreshold = EpubSrtMatcher.defaultSimilarityThreshold;

  // ── 自动匹配 probe 缓存 ─────────────────────────────────────────────────────
  // 反复点"自动匹配"时只读一次 ttu IDB / 只 parse 一次 cues。dialog dispose 即释放。
  bool _autoProbing = false;
  List<EpubSection>? _probedSections;
  List<AudioCue>? _probedCues;
  String? _probedCuesSourcePath;

  /// 只有 srt/lrc/vtt/ass 才跑 matcher（SMIL/JSON 有硬时间码锚点，与
  /// window 无关），且必须绑定了 ttu 才有 sections 可查，否则 slider 隐藏。
  /// 是否绑定了一本已导入的 EPUB（有提取目录可供 matcher 读章节文本）。
  bool get _hasEpub =>
      widget.extractDir != null && widget.extractDir!.isNotEmpty;

  bool get _willRunMatcher {
    if (_alignmentPath == null) return false;
    if (!_hasEpub) return false;
    final String ext = _alignmentPath!.split('.').last.toLowerCase();
    return SubtitleRematch.supportedFormats.contains(ext);
  }

  bool get _canAutoProbe => _willRunMatcher;

  // ── 辅助 getter ─────────────────────────────────────────────────────────────

  bool get _hasAudioSource =>
      (_audioDir != null) || (_audioPaths != null && _audioPaths!.isNotEmpty);

  String get _audioSourceLabel {
    if (_audioPaths != null && _audioPaths!.isNotEmpty) {
      return t.srt_import_files_selected(n: _audioPaths!.length);
    }
    if (_audioDir != null) return p.basename(_audioDir!);
    return '';
  }

  @override
  void initState() {
    super.initState();
    _referenceOriginal =
        isDesktopPlatform &&
        (widget.prefs?.audiobookImportReferenceOriginal ?? false);
    _initExisting();
  }

  // 进度 ValueNotifier 由 ImportFlowMixin.dispose() 释放（无本地 dispose
  // override 时 mixin 的 dispose() 即生效）。

  Future<void> _initExisting() async {
    final Audiobook? existing = await widget.repo.registrationForBook(
      widget.bookKey,
    );
    if (!mounted) return;
    setState(() {
      _existing = existing;
      _existingLoaded = true;
      if (existing != null) {
        _healthFuture = Future<AudiobookHealth>.value(
          AudiobookHealth.fromAudiobook(existing),
        );
        if (!_existingHasAudio(existing)) {
          _patchingAudio = true;
          _alignmentPath = existing.alignmentPath;
        }
      }
      // 拖拽导入预填：拖入值覆盖 existing 推断的音频源 / 对齐文件。
      final List<String>? dropAudio = widget.initialAudioPaths;
      if (dropAudio != null && dropAudio.isNotEmpty) {
        _audioPaths = dropAudio;
        _audioDir = null;
      }
      final String? dropAlign = widget.initialAlignmentPath;
      if (dropAlign != null) {
        _alignmentPath = dropAlign;
        _alignmentName = p.basename(dropAlign);
      }
      // 有预填时强制走导入表单：书已有完整有声书时 showImportForm 默认为 false
      // （existing != null && !_patchingAudio）→ 只读视图会静默忽略预填值。
      // 复用"补音频"语义，让拖入的音频/对齐文件进入可保存的导入表单。
      final bool hasDropPrefill =
          (dropAudio != null && dropAudio.isNotEmpty) || dropAlign != null;
      if (hasDropPrefill) {
        _patchingAudio = true;
      }
    });
  }

  static bool _existingHasAudio(Audiobook ab) =>
      (ab.audioPaths != null && ab.audioPaths!.isNotEmpty) ||
      (ab.audioRoot != null && ab.audioRoot!.isNotEmpty);

  // ── 构建 ────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // 2026-10 体验优化：导入 / 重新匹配进行中禁止关闭（见 buildImportPopGuard）。
    return buildImportPopGuard(
      child: FushiFileDropTarget(
        enabled: !importing,
        debugLabel: 'audiobook-import-dialog',
        onDrop: _handleDialogDrop,
        child: _buildContent(context),
      ),
    );
  }

  /// 拖文件进本对话框 → 全部音频写 `_audioPaths`（清 `_audioDir`，两者互斥）、
  /// 第一个字幕写 `_alignmentPath`，并复用「强制进可保存导入表单」语义
  /// （`_patchingAudio = true`）——否则已有完整有声书时只读视图会静默丢弃拖入值。
  /// 纯解析交给 [resolveAudiobookDialogDrop]。
  void _handleDialogDrop(List<String> paths, Offset _) {
    if (importing) return;
    final DroppedFiles files = classifyDroppedFiles(paths);
    final AudiobookDialogDropResult r = resolveAudiobookDialogDrop(files);
    if (r.isEmpty) return;
    setState(() {
      if (r.audioPaths.isNotEmpty) {
        _audioPaths = r.audioPaths;
        _audioDir = null;
      }
      if (r.alignmentPath != null) {
        _alignmentPath = r.alignmentPath;
        _alignmentName = p.basename(r.alignmentPath!);
        _probedCues = null;
        _probedCuesSourcePath = null;
      }
      // 让拖入值进入可保存的导入表单（见 _initExisting 的同款闸门注释）。
      _patchingAudio = true;
    });
  }

  Widget _buildContent(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    if (!_existingLoaded) {
      return AudiobookImportDialogFrame(
        title: widget.audioOnly ? t.audio_import : t.audiobook_import,
        content: SizedBox(
          height: tokens.spacing.card * 4,
          child: Center(child: adaptiveIndicator(context: context)),
        ),
        actions: const <Widget>[],
      );
    }

    final Audiobook? existing = _existing;
    final bool showImportForm = existing == null || _patchingAudio;

    return AudiobookImportDialogFrame(
      title: showImportForm
          ? (widget.audioOnly ? t.audio_import : t.audiobook_import)
          : t.audiobook_attached,
      content: showImportForm
          ? _buildImportForm()
          : _buildAttachedView(existing),
      actions: showImportForm
          ? [
              buildCancelAction(context),
              buildImportAction(context, onImport: _doImport),
            ]
          : [
              FushiSheetAction.cancel(
                child: adaptiveDialogAction(
                  context: context,
                  onPressed: importing ? null : () => Navigator.pop(context),
                  child: Text(t.dialog_close),
                ),
              ),
              FushiSheetAction.other(
                child: adaptiveDialogAction(
                  context: context,
                  onPressed: importing || _exporting
                      ? null
                      : () => _enterReplaceSubtitleMode(existing),
                  child: Text(t.audio_panel_pick_new_subtitle),
                ),
              ),
              FushiSheetAction.other(
                child: adaptiveDialogAction(
                  context: context,
                  isDestructiveAction: true,
                  onPressed: importing || _exporting ? null : _removeAudiobook,
                  child: Text(t.audiobook_delete),
                ),
              ),
            ],
    );
  }

  Widget _buildAttachedView(Audiobook ab) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final String audioLabel =
        (ab.audioPaths != null && ab.audioPaths!.isNotEmpty)
        ? t.srt_import_files_selected(n: ab.audioPaths!.length)
        : (ab.audioRoot ?? '');
    return FutureBuilder<AudiobookHealth>(
      future: _healthFuture,
      builder: (context, snapshot) {
        final AudiobookHealth health =
            snapshot.data ?? AudiobookHealth.fromAudiobook(ab);
        final Widget? healthRow = _buildHealthRow(health);
        final bool canReMatch = _canReMatch(ab, health);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ImportPickTileGrid(
              groupTitle: t.import_group_files,
              children: [
                ImportPickTile(
                  tone: ImportTone.rose,
                  title: (ab.audioPaths != null && ab.audioPaths!.isNotEmpty)
                      ? t.srt_import_pick_audio_files
                      : t.srt_import_pick_audio_dir,
                  subtitle: audioLabel,
                  icon: (ab.audioPaths != null && ab.audioPaths!.isNotEmpty)
                      ? FushiIcons.audio
                      : FushiIcons.folderOpen,
                ),
                ImportPickTile(
                  tone: ImportTone.rose,
                  title: t.audiobook_pick_alignment,
                  subtitle: ab.alignmentPath,
                  icon: FushiIcons.subtitles,
                ),
              ],
            ),
            // 已存的列表就是播放顺序（原样画，不再排）。
            if ((ab.audioPaths?.length ?? 0) > 1) ...[
              SizedBox(height: tokens.spacing.gap),
              AudiobookFileOrderSection(paths: ab.audioPaths!),
            ],
            if (healthRow != null) ...[
              SizedBox(height: tokens.spacing.gap),
              healthRow,
            ],
            if (canReMatch) ...[
              SizedBox(height: tokens.spacing.rowVertical),
              Align(
                alignment: Alignment.centerLeft,
                child: FushiFilledButton.tonalIcon(
                  onPressed: importing ? null : () => _openReMatchSheet(ab),
                  icon: const FushiIcon(FushiIcons.settings, size: 18),
                  label: Text(t.rematch_adjust_window),
                ),
              ),
            ],
            SizedBox(height: tokens.spacing.gap),
            _buildExportSection(),
          ],
        );
      },
    );
  }

  /// 「导出有声书」：整本导出成带章节 / 封面 / 字幕的 M4B。任何已附加的有声书都能
  /// 导出（不只 TTS 制作的），所以出口放在这里，离开制作页后也找得到。
  Widget _buildExportSection() {
    final double inset = FushiDesignTokens.of(context).spacing.rowHorizontal;
    return AdaptiveSettingsSection(
      key: const ValueKey<String>('audiobook-attached-export'),
      children: <Widget>[
        AdaptiveSettingsRow(
          key: const ValueKey<String>('audiobook-attached-export-run'),
          icon: FushiIcons.download,
          showIcon: true,
          title: t.audiobook_studio_export,
          subtitle: _exporting
              ? t.audiobook_studio_export_running
              : t.audiobook_studio_export_hint,
          onTap: _exporting || importing ? null : () => unawaited(_export()),
        ),
        if (_exporting)
          Padding(
            key: const ValueKey<String>('audiobook-attached-export-progress'),
            padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
            child: FushiLinearProgressIndicator(value: _exportProgress),
          ),
      ],
    );
  }

  Future<void> _export() async {
    if (_exporting) return;
    try {
      await runAudiobookM4bExport(
        database: widget.repo.database,
        bookKey: widget.bookKey,
        onStart: () {
          if (!mounted) return;
          setState(() {
            _exporting = true;
            _exportProgress = null;
          });
        },
        onProgress: (double progress) {
          if (mounted) setState(() => _exportProgress = progress);
        },
      );
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportProgress = null;
        });
      }
    }
  }

  /// 只有挂了 ttu book 且 alignmentFormat 属于 matcher 管线（有声书字幕格式）
  /// 才显示重跑入口。SMIL/JSON 走信任文件锚点，与 searchWindow 无关。
  /// unrun 状态也允许重跑 — 历史脏记录的书借此给它跑一次。
  bool _canReMatch(Audiobook ab, AudiobookHealth health) {
    if (!_hasEpub) return false;
    if (!SubtitleRematch.isEligible(ab)) return false;
    switch (health.kind) {
      case HealthKind.partial:
      case HealthKind.failed:
      case HealthKind.unrun:
      case HealthKind.ok: // 让用户也能收紧窗口搏一个更高的匹配率
        return true;
      case HealthKind.running:
      case HealthKind.notApplicable:
        return false;
    }
  }

  /// 已附加有声书时展示匹配状态。notApplicable / unrun → 不渲染（无信息可看）。
  /// reason 来自 matcher（如 "123/140 cues matched"），直接展示给用户。
  Widget? _buildHealthRow(AudiobookHealth health) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    IconData icon;
    Color color;
    String label;
    // pct 为 null 时多半是历史脏记录（见 AudiobookHealth.fromAudiobook 的 clamp
    // 注释）——显示 "?" 而非 0%，避免用绿色对勾配一个假的 0%。
    final String pctStr = health.ratePct?.toString() ?? '?';
    final String? reason = health.reason;
    final String tail = (reason == null || reason.isEmpty) ? '' : ' · $reason';
    // 状态色走共享 [fushiStatusColor]（MD3 与主色协调的绿 / 橙 / error；Apple
    // 系统绿 / 橙 / 红）：旧实现借 tertiary / secondary 表达「成功 / 部分」，
    // 在 Apple 色板里 tertiary 是橙、secondary 是强调色，语义全错位。
    final FushiCardTone tone;
    switch (health.kind) {
      case HealthKind.ok:
        icon = FushiIcons.success;
        color = fushiStatusColor(context, FushiStatusTone.success);
        tone = FushiCardTone.primary;
        label = t.audiobook_rematch_health_label(pct: '$pctStr%', detail: tail);
      case HealthKind.partial:
        icon = FushiIcons.warning;
        color = fushiStatusColor(context, FushiStatusTone.warning);
        tone = FushiCardTone.tertiary;
        label = t.audiobook_rematch_health_label(pct: '$pctStr%', detail: tail);
      case HealthKind.failed:
        icon = FushiIcons.error;
        color = fushiStatusColor(context, FushiStatusTone.error);
        tone = FushiCardTone.error;
        label = t.audiobook_rematch_health_label(pct: '$pctStr%', detail: tail);
      case HealthKind.running:
      case HealthKind.unrun:
      case HealthKind.notApplicable:
        return null;
    }
    // M3E tonal 状态色块：底色走饱和 container（成功 primary / 部分 tertiary /
    // 失败 error），图标保留语义状态色，匹配率用等宽大号数字突出。
    final FushiTypography type = context.fushiType;
    // 色块上的字跟卡片配对前景（fushiType 自带页面前景，HBK-AUDIT-022）。
    final Color? onCard = fushiCardToneColors(context, tone)?.onContainer;
    return FushiCard(
      tone: tone,
      padding: EdgeInsets.symmetric(
        horizontal: tokens.spacing.card,
        vertical: tokens.spacing.rowVertical,
      ),
      child: Row(
        children: [
          FushiIcon(icon, size: 22, color: color),
          SizedBox(width: tokens.spacing.gap),
          Text(
            '$pctStr%',
            style: type.titleLargeEmphasized.tabular.copyWith(color: onCard),
          ),
          SizedBox(width: tokens.spacing.gap),
          Expanded(
            child: Text(
              label,
              style: type.bodyMedium.copyWith(color: onCard),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildImportForm() {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    int step = 0;
    // 导入对话框统一（2026-11）：音频主色块（有声书色反色，也是拖放落点）
    // → 对齐文件小色块 → 引用原文件开关 → 匹配选项分段卡 → 进度卡；首屏错峰进场。
    Widget stagger(Widget child) =>
        FushiStaggeredEntrance(index: step++, child: child);
    return FushiEntranceScope(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          stagger(_audioSourceRow()),
          if ((_audioPaths?.length ?? 0) > 1) ...[
            SizedBox(height: tokens.spacing.gap),
            stagger(AudiobookFileOrderSection(paths: _audioPaths!)),
          ],
          if (!widget.audioOnly) ...[
            SizedBox(height: tokens.spacing.gap * 1.5),
            stagger(
              ImportPickTileGrid(
                groupTitle: t.import_format_group_subtitles,
                children: [_alignmentRow()],
              ),
            ),
          ],
          if (isDesktopPlatform) ...[
            SizedBox(height: tokens.spacing.gap),
            stagger(
              AdaptiveSettingsSection(
                children: [
                  AdaptiveSettingsSwitchRow(
                    title: t.audiobook_reference_original,
                    subtitle: t.audiobook_reference_original_desc,
                    icon: FushiIcons.link,
                    value: _referenceOriginal,
                    onChanged: importing ? null : _setReferenceOriginal,
                  ),
                ],
              ),
            ),
          ],
          if (!widget.audioOnly && _willRunMatcher) ...[
            SizedBox(height: tokens.spacing.rowVertical),
            stagger(
              ImportMatchOptionsCard(
                sliders: [
                  SubtitleRematchWindowSlider(
                    value: _searchWindow,
                    onChanged: (v) => setState(() => _searchWindow = v),
                    onAutoTap: _canAutoProbe ? _handleAutoProbe : null,
                    autoBusy: _autoProbing,
                  ),
                  SubtitleRematchThresholdSlider(
                    value: _similarityThreshold,
                    onChanged: (v) => setState(() => _similarityThreshold = v),
                  ),
                ],
              ),
            ),
          ],
          if (importing) ...[
            SizedBox(height: tokens.spacing.card),
            ImportProgressCard(progress: progress, message: progressMsg),
          ],
        ],
      ),
    );
  }

  /// 音频来源行：标签 + [选文件] 按钮。
  ///
  /// TODO-1031：只保留「选文件」入口，删掉旧的「选目录」按钮。旧目录模式
  /// 会把用户指向的整个文件夹里所有音频一股脑塞进同一本书，
  /// 用户抱怨「导入文件夹书籍把一系列音频全弄进一本」即此。
  /// 真正的多段章节有声书（一本书 N 个章节音频）仍可通过「选文件」多选精确选中，
  /// 由用户明确挑文件而非盲目吞整个目录 —— 多段有声书语义完好保留。
  Widget _audioSourceRow() {
    return ImportPickBlock(
      groupTitle: t.import_format_group_audio,
      tone: ImportTone.rose,
      icon: FushiIcons.audio,
      title: _hasAudioSource
          ? _audioSourceLabel
          : t.srt_import_pick_audio_files,
      subtitle: _hasAudioSource ? t.srt_import_pick_audio_files : null,
      dropHint: t.book_import_drop_hint,
      enabled: !importing,
      selected: _hasAudioSource,
      onTap: _pickAudioFiles,
      onClear: () => setState(() {
        _audioPaths = null;
        _audioDir = null;
      }),
    );
  }

  /// 对齐文件行：标签 + [选文件] 按钮。
  Widget _alignmentRow() {
    // 转录回填的显示名固定是结果名（见 _transcribeAlignmentFromAudio）。
    final bool transcribed =
        _alignmentPath != null &&
        _alignmentName == t.audiobook_transcribe_result_name;
    return ImportPickTile(
      tone: ImportTone.rose,
      droppable: true,
      enabled: !importing,
      title: t.audiobook_pick_alignment,
      subtitle: _alignmentPath == null
          ? null
          : _alignmentName ?? p.basename(_alignmentPath!),
      icon: FushiIcons.subtitles,
      selected: _alignmentPath != null,
      // 点格子本身 = 选文件；转录是下方常显的带字动作。
      onTap: _pickAlignment,
      onClear: () => setState(() {
        _alignmentPath = null;
        _alignmentName = null;
        _probedCues = null;
        _probedCuesSourcePath = null;
      }),
      below: !isAsrSupported
          ? null
          : ImportTileActions(
              colors: ImportPickTile.colorsOf(context, ImportTone.rose),
              // 转录要先有音频：不藏按钮，置灰并写出原因。
              note: (_audioPaths?.isEmpty ?? true)
                  ? t.audiobook_transcribe_needs_audio
                  : null,
              actions: <ImportTileAction>[
                ImportTileAction(
                  icon: FushiIcons.voice,
                  label: t.import_subtitle_source_transcribe,
                  selected: transcribed,
                  enabled: !importing && (_audioPaths?.isNotEmpty ?? false),
                  onTap: _transcribeAlignmentFromAudio,
                ),
              ],
            ),
    );
  }

  /// 点对齐文件行：本机能转录且已选音频时先问来源（选文件 / 转录），否则直进选择器。
  Future<void> _onAlignmentRowTap() async {
    if (importing) return;
    if (!shouldOfferSubtitleSourceChooser(
      asrSupported: isAsrSupported,
      hasAudio: _audioPaths?.isNotEmpty ?? false,
    )) {
      await _pickAlignment();
      return;
    }
    final SubtitleSourceChoice? choice = await showSubtitleSourceChooser(
      context: context,
    );
    if (choice == null || !mounted) return;
    switch (choice) {
      case SubtitleSourceChoice.pickFile:
        await _pickAlignment();
      case SubtitleSourceChoice.transcribe:
        await _transcribeAlignmentFromAudio();
    }
  }

  /// 没有对齐文件时用设备端语音模型从已选音频生成一份 SRT 回填；后续导入路径
  /// 与用户自带 SRT 相同（持久化 → 解析 → 匹配 → 落库）。
  Future<void> _transcribeAlignmentFromAudio() async {
    final List<String>? audio = _audioPaths;
    if (audio == null || audio.isEmpty) {
      FushiToast.show(
        msg: t.audiobook_transcribe_needs_audio,
        severity: ToastSeverity.warning,
      );
      return;
    }
    // 语言初值跟随书本身的语言（导入时从 OPF 回填的 `epub_books.language`）；
    // 认不出（如中文书、没写语言）再退回上次选择。
    final EpubBookRow? book = await widget.repo.database.getEpubBook(
      widget.bookKey,
    );
    if (!mounted) return;
    final String? srtPath = await showAsrTranscribeSheet(
      tone: ImportTone.rose,
      context: context,
      audioPaths: List<String>.of(audio),
      languageHint: asrLanguageHintFromBookLanguage(book?.language),
    );
    if (srtPath == null || !mounted) return;
    setState(() {
      _alignmentPath = srtPath;
      _alignmentName = t.audiobook_transcribe_result_name;
      _probedCues = null;
      _probedCuesSourcePath = null;
      // ASR 文本有听写差，匹配阈值按实测放宽（用户仍可在滑条上改）。
      _similarityThreshold = kAsrSuggestedSimilarityThreshold;
    });
  }

  // ── 文件/目录选择 ────────────────────────────────────────────────────────────

  Future<void> _pickAudioFiles() async {
    if (_pickerActive) return;
    _pickerActive = true;
    try {
      final AppModel appModel = ProviderScope.containerOf(
        context,
        listen: false,
      ).read(appProvider);
      final List<String> paths = await pickRealFilePaths(
        context: context,
        appModel: appModel,
        allowedExtensions: AudiobookStorage.audioExtensionsNoDot,
      );
      if (!mounted) return;

      if (paths.isNotEmpty) {
        setState(() {
          _audioPaths = orderAudiobookFiles(paths);
          _audioDir = null;
        });
      }
    } finally {
      _pickerActive = false;
    }
  }

  /// 有声书字幕格式（matcher 管线）+ smil / json 锚点格式。
  static const Set<String> _alignmentExtensions = <String>{
    ...kAudiobookSubtitleExtensions,
    'smil',
    'json',
  };

  Future<void> _pickAlignment() async {
    if (_pickerActive) return;
    _pickerActive = true;
    try {
      // 对齐字幕 / SMIL / JSON 导入时即被解析跑 matcher 当场消费，不以绝对路径长期引用，
      // 故维持系统文件选择器（board 1360）：用户熟悉，且能触达 Downloads / 云盘 / 最近文件。
      final String? path = await pickSystemFilePath(
        context: context,
        allowedExtensions: _alignmentExtensions,
      );
      if (path == null || !mounted) return;
      final String ext = p.extension(path).toLowerCase().replaceFirst('.', '');
      if (!_alignmentExtensions.contains(ext)) {
        FushiToast.show(
          msg: t.import_unsupported_file_format(ext: '.$ext'),
          severity: ToastSeverity.error,
        );
        return;
      }
      setState(() {
        _alignmentPath = path;
        _alignmentName = p.basename(path);
        _probedCues = null;
        _probedCuesSourcePath = null;
      });
    } finally {
      _pickerActive = false;
    }
  }

  /// 「自动匹配」按钮：probe 当前 alignment 对本书 ttu sections 在多档 window
  /// 下的命中率，挑最高的一档回写到 slider。cues / sections 缓存避免同一次
  /// 对话反复点击时重复 IO。
  Future<void> _handleAutoProbe() async {
    if (!_canAutoProbe || _alignmentPath == null) return;
    setState(() => _autoProbing = true);
    try {
      _probedSections ??= await _loadSectionsForProbe();
      if (_probedCues == null || _probedCuesSourcePath != _alignmentPath) {
        _probedCues = await _parseCuesForProbe();
        _probedCuesSourcePath = _alignmentPath;
      }
      final int? best = await SubtitleRematch.runAutoProbe(
        sections: _probedSections ?? const <EpubSection>[],
        cues: _probedCues ?? const <AudioCue>[],
      );
      if (best != null && mounted) {
        setState(() => _searchWindow = best);
      }
    } finally {
      if (mounted) setState(() => _autoProbing = false);
    }
  }

  Future<List<EpubSection>> _loadSectionsForProbe() async {
    if (!_hasEpub) {
      return const <EpubSection>[];
    }
    try {
      // 按书的 format 取正文：EPUB 逐章、PDF 逐页文本层（PDF 行的 extractDir 里
      // 只有 document.pdf，不能当 EPUB 目录解析）。
      return await loadBookTextSections(widget.repo.database, widget.bookKey);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AudiobookImport.loadSections', e, stack);
      debugPrint('[fushi-audiobook] probe loadSections failed: $e');
      return const <EpubSection>[];
    }
  }

  /// 只 parse 不落库 —— 导入尚未 commit，不能污染 Isar。正式导入走 _parseCues。
  Future<List<AudioCue>> _parseCuesForProbe() async {
    final String? path = _alignmentPath;
    if (path == null) return const <AudioCue>[];
    final String ext = path.split('.').last.toLowerCase();
    // probe 口径与 matcher 管线一致：只认有声书字幕格式；其余（smil/json/未知
    // 扩展名）返回空（公共函数 default 落 SRT，故必须先用 supportedFormats 门控）。
    if (!SubtitleRematch.supportedFormats.contains(ext)) {
      return const <AudioCue>[];
    }
    try {
      return await parseCuesForFormat(File(path), widget.bookKey, 0);
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AudiobookImport.parseCues', e, stack);
      debugPrint('[fushi-audiobook] probe parseCues failed: $e');
      return const <AudioCue>[];
    }
  }

  // ── 导入 ─────────────────────────────────────────────────────────────────────

  Future<void> _doImport() async {
    if (!_hasAudioSource || (!widget.audioOnly && _alignmentPath == null)) {
      // 选了音频但缺对齐文件（走到这里 [_hasAudioSource] 为真就必然是这种情形）：
      // 交给点对齐文件行的同一条路，它自己按本机能否转录分流成「字幕来源」选择或
      // 文件选择器；拿到对齐文件后接着导入。一句泛泛的「导入失败」是死胡同——
      // 转录入口只是行尾一枚无字图标，用户根本找不到（BUG-2266）。
      // 「导入失败」只留给真的什么都没选（[_hasAudioSource] 为假，含 audioOnly）。
      if (_hasAudioSource) {
        await _onAlignmentRowTap();
        if (!mounted || _alignmentPath == null) return;
        return _doImport();
      }
      FushiToast.show(
        msg: t.audiobook_import_error,
        severity: ToastSeverity.error,
      );
      return;
    }

    setState(() => importing = true);
    reportProgress(0, '');

    int grandTotal = 0;
    try {
      String? persistedAlignment;
      ({AudiobookHealth health, List<AudioCue> cues})? parsed;

      final Directory persistDir = await _ensurePersistDir();

      if (!widget.audioOnly && _alignmentPath != null) {
        final String ext = _alignmentPath!.split('.').last.toLowerCase();
        // HBK-AUDIT-068: re-validate the extension against the supported set
        // at import time. A path reaching here via a non-picker route (e.g.
        // an existing book's persisted alignment) might carry an extension
        // that never went through the picker's allow-list, and force-routing
        // it through the json parser would only surface as a generic decode
        // error. Bail early with a format-specific message instead.
        if (!_alignmentExtensions.contains(ext)) {
          if (mounted) {
            FushiToast.show(
              msg: t.import_unsupported_file_format(ext: '.$ext'),
              severity: ToastSeverity.error,
            );
          }
          return;
        }
        // After validation every ext is a supported format that _parseCues
        // routes 1:1 to its parser (smil/json via the else/json branches).
        final String format = ext;

        reportProgress(0.05, t.import_step_persisting);
        // HBK-AUDIT-068: keep the persisted path in a local instead of
        // mutating the stateful _alignmentPath, so a retry after a failure
        // re-reads the user-picked source rather than a stale persisted copy.
        persistedAlignment = await AudiobookStorage.persistFileWithProgress(
          contentSink: ManagedLedgerContentSink(widget.repo.database),
          File(_alignmentPath!),
          persistDir,
        );

        reportProgress(0.1, t.import_step_parsing);
        parsed = await _parseCues(
          format: format,
          alignmentFilePath: persistedAlignment,
        );
      }

      reportProgress(0.5, t.import_step_persisting);

      // 收集需要复制的音频文件（file mode：用户经「选文件」明确挑选的列表）。
      // 复制到持久化目录——Android 11+ scoped storage 下，SAF 临时授权的路径
      // 后续可能无法访问。
      //
      // TODO-1031：旧的目录模式（指向一个文件夹后扫描其下全部音频）已删除——它是
      // 用户抱怨「导入文件夹书籍把一系列音频全弄进一本」的根因。新导入只走用户
      // 明确多选的音频文件列表；多段章节有声书由用户显式多选章节文件表达，语义
      // 完好。legacy audioRoot 记录仍可在只读视图 / 换字幕模式回显，但不再作为
      // 新导入的输入源。
      final List<File> audioCopyFiles = <File>[];
      if (_audioPaths != null && _audioPaths!.isNotEmpty) {
        audioCopyFiles.addAll(_audioPaths!.map(File.new));
      }

      // TODO-935 ①A：引用模式（仅桌面）下不复制音频，直接存原始绝对路径
      // （仿 VideoBooks 的 `videoPath: Value(only.path)`）。读取/删除按路径是否在
      // 持久根之外派生「引用 vs 已复制」，无需额外标记列。
      final bool referenceAudio = _referenceOriginal && isDesktopPlatform;
      // 持久目录的音频只有这一个写入原语：把目录同步成恰好这一组源文件。
      // 「先清目录再逐个复制」那种两步写法是 BUG-1678 的形状——源文件本身可能
      // 就在目录里（换字幕模式回填的正是已持久化路径），先清就把源删了。
      String copyingName = '';
      final List<String> persistedPaths = await AudiobookStorage.syncAudioFiles(
        contentSink: ManagedLedgerContentSink(widget.repo.database),
        persistDir,
        audioCopyFiles.map((File f) => f.path).toList(),
        copy: !referenceAudio,
        onFile: (String name) => copyingName = name,
        onProgress: (int copiedBytes, int totalBytes) {
          grandTotal = totalBytes;
          final double ratio = totalBytes > 0 ? copiedBytes / totalBytes : 0.0;
          reportProgress(
            0.5 + ratio * 0.3,
            t.import_step_copying_file(name: copyingName),
          );
        },
        // 写库是同步的 commit：新文件落位之后、旧音频删除之前跑，抛错则磁盘原样
        // 撤回（BUG-4810 的契约；#3722 c13 遗留——这里以前不带 commit，旧音频在
        // 写库前就删了，写库失败时库里还指着已删的文件）。
        commit: (List<String> landed) async {
          reportProgress(0.8, t.import_step_saving);
          await commitAudiobookImportRow(
            repo: widget.repo,
            bookKey: widget.bookKey,
            alignmentPath: persistedAlignment,
            audioPaths: landed,
          );
        },
      );

      // TODO-1288：EPUB-backed 有声书导入必须补写一条配对 srt_books 行，否则互联
      // host 的 hasAudiobook 判据（local_library_host_service
      // ._srtBackedAudiobookKeys 要求 audiobooks + srt_books 两表齐备）认不出这本
      // 书 → 对端下载后显示成普通书、且 exportAudiobook 抛 StateError → 音频永不
      // 同步。book_import_dialog / audiobook_alignment_service / v29 backfill 三处
      // 均已补写，唯本对话框（给已有 EPUB 书加/换音频）遗漏，v29 之后的新导入不再
      // 被一次性 backfill 覆盖。与它们共用同一稳定派生 uid（srtbook_epub_<bookKey>）
      // 保持幂等。判据 = epub_books 存在（等价 v29 backfill 的 audiobooks JOIN
      // epub_books）；standalone（无 EPUB backing）与 audioOnly（SrtBook 已存在）
      // 天然豁免。非 audioOnly 路径在 line 637 已门控 alignment 非空，故
      // persistedAlignment 此处必非 null。
      if (!widget.audioOnly && persistedAlignment != null) {
        final EpubBookRow? epubRow = await widget.repo.database.getEpubBook(
          widget.bookKey,
        );
        if (epubRow != null) {
          await writeEpubBackedSrtBook(
            db: widget.repo.database,
            bookKey: widget.bookKey,
            title: epubRow.title,
            author: epubRow.author,
            srtPath: persistedAlignment,
            audioPaths: persistedPaths,
          );
        }
      }
      AudiobookHealth? health;
      CueFileSplitFailed? cuesNotSplit;
      if (parsed != null) {
        // TODO-811 / BUG-4279: single-timeline subtitles (srt/vtt/ass/ssa/lrc) put
        // every cue on file 0; with several audio files the shared engine helper
        // (same one the server, discovery and book imports use) probes the file
        // durations and rebinds each cue to its real file + local time.
        // BUG-5957: when a file's duration can't be read the cues stay on file 0;
        // the health is downgraded and the toast says so instead of "success".
        List<AudioCue> cues = parsed.cues;
        health = parsed.health;
        if (persistedAlignment != null) {
          final CueFileSplitOutcome split =
              await splitSingleTimelineCuesAcrossAudioFiles(
                cues: cues,
                subtitlePath: persistedAlignment,
                audioPaths: persistedPaths,
              );
          switch (split) {
            case CueFileSplitNotNeeded(cues: final List<AudioCue> kept):
              cues = kept;
            case CueFileSplitDone(cues: final List<AudioCue> placed):
              cues = placed;
            case CueFileSplitFailed(cues: final List<AudioCue> kept):
              cues = kept;
              cuesNotSplit = split;
          }
          health = healthWithCueFileSplit(health, split);
        }
        await widget.repo.saveCues(bookKey: widget.bookKey, cues: cues);
        await widget.repo.writeHealth(bookKey: widget.bookKey, health: health);
      }
      reportProgress(1, t.import_step_done);

      if (mounted) {
        final String? tail = health != null
            ? summarizeAudiobookHealth(health)
            : null;
        final String msg = tail == null
            ? t.audiobook_import_success
            : '${t.audiobook_import_success} · $tail';
        if (cuesNotSplit != null) {
          FushiToast.show(
            msg: '$msg\n${summarizeCuesNotSplit(cuesNotSplit)}',
            toastLength: Toast.LENGTH_LONG,
            severity: ToastSeverity.warning,
          );
        } else {
          FushiToast.show(msg: msg, severity: ToastSeverity.success);
        }
        closeOwnRoute(context, true); // true = reload player
      }
    } on FileSystemException catch (e, stack) {
      ErrorLogService.instance.log('AudiobookImport.doImport', e, stack);
      debugPrint('AudiobookImportDialog import error (FS): $e');
      if (mounted) {
        final bool diskFull =
            e.osError?.errorCode == 28 ||
            e.message.toLowerCase().contains('no space');
        if (diskFull) {
          FushiToast.show(
            msg: t.audiobook_import_error_disk_full(
              size: _formatBytes(grandTotal),
            ),
            toastLength: Toast.LENGTH_LONG,
            severity: ToastSeverity.error,
          );
        } else {
          FushiToast.show(
            msg: t.audiobook_import_error_copy_failed(name: e.path ?? ''),
            severity: ToastSeverity.error,
          );
        }
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AudiobookImport.doImport', e, stack);
      debugPrint('AudiobookImportDialog import error: $e');
      if (mounted) {
        FushiToast.show(
          msg: t.audiobook_import_error,
          severity: ToastSeverity.error,
        );
      }
    } finally {
      if (mounted) {
        setState(() => importing = false);
      }
    }
  }

  /// 已附加书的重跑匹配入口：委托给 [SasayakiRematch.promptAndRun]，跑完
  /// health 走 Hive overlay（不 put Audiobook，避免二次 put 把 matchRatePct
  /// 字节写坏）。
  Future<void> _openReMatchSheet(Audiobook ab) async {
    if (!_hasEpub) {
      FushiToast.show(
        msg: t.reader_not_bound_cannot_rematch,
        severity: ToastSeverity.error,
      );
      return;
    }
    await SubtitleRematch.promptAndRun(
      context: context,
      ab: ab,
      repo: widget.repo,
      extractDir: widget.extractDir!,
      onRunningChanged: (running) {
        if (mounted) setState(() => importing = running);
      },
    );
    // 跑完无论成败都刷一次，让 healthRow 重新读 overlay。
    if (mounted) setState(() {});
  }

  /// 对 SRT/LRC/VTT/ASS 四格式：若本书已挂 ttu，跑 [EpubCueMatcher] 把命中
  /// cue 的 section/charStart/charEnd 编码写回 [AudioCue.textFragmentId]。
  /// 失败不中断导入（cues 仍按原样落库，少的只是跨章定位能力）。
  ///
  /// 返回值是本次匹配的健康度：matcher 跑起来 → fromRatePct；没 ttu 绑定 →
  /// notApplicable；reader 失败 / cues 为空 → failed。调用方据此写回
  /// [Audiobook.healthKindRaw] 等字段。
  Future<AudiobookHealth> _matchCuesToTtu(List<AudioCue> cues) async {
    if (!_hasEpub) {
      return AudiobookHealth.notApplicable(
        reason:
            'no book bound — subtitle playback works, but no '
            'cross-chapter highlight',
      );
    }
    if (cues.isEmpty) {
      return AudiobookHealth.failed(reason: 'parser returned 0 cues');
    }
    try {
      reportProgress(0.2, t.import_step_reading_idb);
      // 自动匹配探测已经解析出章节的话直接复用，否则后台 isolate 解析。探测
      // 失败时记忆的是空列表（`_loadSectionsForProbe` 吞异常回空），不能拿它
      // 短路导入——那会把一次瞬时读失败变成「EPUB has 0 chapters」。
      final List<EpubSection>? probed = _probedSections;
      final List<EpubSection> sections = probed != null && probed.isNotEmpty
          ? probed
          : await loadBookTextSections(widget.repo.database, widget.bookKey);
      if (sections.isEmpty) {
        return AudiobookHealth.failed(reason: 'EPUB has 0 chapters');
      }
      reportProgress(0.3, t.import_step_matching);
      // 匹配器放 isolate 跑，主线程不能被大书的 bigram 扫描挤出 ANR。
      final String? alignment = _alignmentPath;
      final bool hasTokenTiming =
          alignment != null && await attachAsrCueTokenTiming(cues, alignment);
      MatchResult result = await EpubCueMatcher.matchInIsolate(
        sections: sections,
        cues: cues,
        searchWindow: _searchWindow,
        similarityThreshold: _similarityThreshold,
      );
      // 重切 / 换正文 / 编码匹配结果 / 写对齐版 SRT：与 alignAndPersistAudiobook
      // 同一处收尾；就地换掉调用方持有的列表内容。
      final ({List<AudioCue> cues, MatchResult result}) finalized =
          await finalizeAlignedCues(
            sections: sections,
            cues: cues,
            result: result,
            subtitlePath: alignment ?? '',
            hasTokenTiming: hasTokenTiming,
          );
      if (!identical(finalized.cues, cues)) {
        cues
          ..clear()
          ..addAll(finalized.cues);
      }
      result = finalized.result;
      final int pct = (result.matchRate * 100).round();
      return AudiobookHealth.fromRatePct(
        ratePct: pct,
        reason:
            '${result.matchedCues}/${result.totalCues} cues matched '
            '(window=$_searchWindow threshold=$_similarityThreshold)',
      );
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log('AudiobookImport.epubCueMatcher', e, stack);
      debugPrint('EpubCueMatcher failed: $e');
      return AudiobookHealth.failed(reason: 'matcher threw: $e');
    }
  }

  static const int _maxCuesPerFile = 50000;

  /// 解析字幕文件并运行 matcher（如适用）。返回 cues 和 health，
  /// 但 **不写入数据库**——调用方在 saveAudiobook 之后再 saveCues，
  /// 避免中途失败留下孤立 cue。
  // HBK-AUDIT-068: parse from an explicit file path passed by the caller
  // instead of reading the mutable _alignmentPath field, so the persisted
  // copy is threaded as data rather than via shared state.
  Future<({AudiobookHealth health, List<AudioCue> cues})> _parseCues({
    required String format,
    required String alignmentFilePath,
  }) async {
    final File alignFile = File(alignmentFilePath);

    List<AudioCue> cues;
    bool useFragmentHealth = false;
    String formatLabel = format;

    if (kAudiobookSubtitleExtensions.contains(format)) {
      // 四个字幕分支收敛到公共 parseCuesForFormat：按文件扩展名分派，与原
      // 显式分支逐字节等价（持久化副本保留原 basename/扩展名，见
      // AudiobookStorage.persistFileWithProgress 的碰撞改名逻辑）。
      cues = await parseCuesForFormat(alignFile, widget.bookKey, 0);
    } else if (format == 'json') {
      cues = await JsonAlignmentParser.parse(
        jsonFile: alignFile,
        bookKey: widget.bookKey,
      );
      useFragmentHealth = true;
    } else {
      final String fileName = p.basename(alignmentFilePath);
      final String chapterHref = fileName.replaceAll(
        RegExp(r'\.smil$', caseSensitive: false),
        '.xhtml',
      );
      cues = await SmilParser.parse(
        smilFile: alignFile,
        bookKey: widget.bookKey,
        chapterHref: chapterHref,
      );
      useFragmentHealth = true;
      formatLabel = 'smil';
    }

    if (cues.length > _maxCuesPerFile) {
      debugPrint(
        '[AudiobookImport] cue count ${cues.length} exceeds limit '
        '$_maxCuesPerFile, truncating',
      );
      cues = cues.sublist(0, _maxCuesPerFile);
    }

    final AudiobookHealth health = useFragmentHealth
        ? _healthFromFragmentIntegrity(cues, formatLabel: formatLabel)
        : await _matchCuesToTtu(cues);
    return (health: health, cues: cues);
  }

  /// SMIL/JSON 的静态健康度：基于 cue 自带的 textFragmentId 完整度。
  ///
  /// SMIL fragment 形如 `#sN`，JSON 是 CSS selector。非空即视为"有定位能力"。
  /// PR8 落地后 JSON 还会追加一次 DOM 命中率复核，此处先给兜底值。
  AudiobookHealth _healthFromFragmentIntegrity(
    List<AudioCue> cues, {
    required String formatLabel,
  }) {
    if (cues.isEmpty) {
      return AudiobookHealth.failed(
        reason: '$formatLabel parser returned 0 cues',
      );
    }
    int intact = 0;
    for (final AudioCue c in cues) {
      if (c.textFragmentId.isNotEmpty) {
        intact++;
      }
    }
    final int pct = (intact * 100 / cues.length).round();
    return AudiobookHealth.fromRatePct(
      ratePct: pct,
      reason: '$intact/${cues.length} cues have fragment id',
    );
  }

  void _enterReplaceSubtitleMode(Audiobook ab) {
    setState(() {
      _patchingAudio = true;
      _alignmentPath = ab.alignmentPath;
      _alignmentName = p.basename(ab.alignmentPath);
      if (ab.audioPaths != null && ab.audioPaths!.isNotEmpty) {
        _audioPaths = List<String>.from(ab.audioPaths!);
      } else if (ab.audioRoot != null && ab.audioRoot!.isNotEmpty) {
        _audioDir = ab.audioRoot;
      }
    });
  }

  Future<void> _removeAudiobook() async {
    final NavigatorState outerNavigator = Navigator.of(
      context,
      rootNavigator: true,
    );
    final bool removed = await confirmAndRemoveAudiobook(
      context: context,
      repo: widget.repo,
      bookKey: widget.bookKey,
      message: t.audiobook_delete_confirm,
    );
    if (removed && mounted) {
      outerNavigator.pop(false); // false = no audiobook
    }
  }

  Future<Directory> _ensurePersistDir() =>
      AudiobookStorage.ensurePersistDir(widget.bookKey);

  static String _formatBytes(int bytes) => FushiByteFormat.bytes(bytes);
}

/// 确认后把 [bookKey] 这本书的有声书整个删掉（只删有声书、保留书）。
///
/// 有声书工作台里的「删除有声书」与书架有声书卡菜单的「移除有声书」共用这一个实现：
/// 都走 [AudiobookRepository.deleteAudiobookIdentity]（按 `bk:<bookKey>` 身份，名下的
/// 配对行与 cue 一起走），不会因为入口不同而删出不同范围；「同时删除本地文件」勾选框也按
/// 同一身份的删前快照判（[AudiobookRepository.identityHasLocalFiles]），不由调用方挑某一行
/// 的音频列表传进来。返回是否真的删了（取消 / 失败为 false）。
Future<bool> confirmAndRemoveAudiobook({
  required BuildContext context,
  required AudiobookRepository repo,
  required String bookKey,
  required String message,
}) async {
  final AppModel appModel = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(appProvider);
  // 显式登记、且落在 app 持久目录之外的音频才是用户原件；带 audioRoot 的旧目录
  // 模式行（列表来自目录扫描）与「导入时复制进来」的副本都没有可安全删除的清单，
  // 不摆勾选框（identityHasLocalFiles 逐行带 fromFolderScan 判）。
  final bool hasLocalFiles = await repo.identityHasLocalFiles(
    audiobookIdForBook(bookKey),
  );
  if (!context.mounted) return false;
  final DeleteDecision? decision = await showDeleteScopeConfirm(
    context,
    title: t.dialog_delete,
    message: message,
    disclosure: buildDeletionDisclosure(
      target: DeletionDisclosureTarget.attachedAudiobook,
    ),
    db: repo.database,
    localFilesSubtitle: hasLocalFiles ? t.delete_local_files_audio_desc : null,
  );
  if (decision == null) return false;

  try {
    if (decision.deleteLocalFiles) {
      // 先停止引用再销毁实体：正在播的就是这本时，句柄不放掉删除必然失败。
      await appModel.audiobookHost.audiobookSession.stopIfPlayingAny(<String>[
        bookKey,
      ]);
    }
    final LocalFileDeleteReport report = await repo.deleteAudiobookIdentity(
      audiobookIdForBook(bookKey),
      propagateDeletion: decision.scope == DeleteScope.syncEverywhere,
      deleteLocalFiles: decision.deleteLocalFiles,
    );
    reportLocalFileDeleteFailures(
      report,
      source: 'AudiobookImport.deleteLocalFiles',
    );
    debugPrint('AudiobookImport: removeAudiobook done');
    return true;
  } catch (e, st) {
    ErrorLogService.instance.log('AudiobookImport.deleteAudiobook', e, st);
    debugPrint('AudiobookImport: removeAudiobook failed: $e\n$st');
    FushiToast.show(
      msg: t.audiobook_import_error,
      severity: ToastSeverity.error,
    );
    return false;
  }
}

@visibleForTesting
class AudiobookImportDialogFrame extends StatelessWidget {
  const AudiobookImportDialogFrame({
    required this.title,
    required this.content,
    required this.actions,
    super.key,
  });

  final String title;
  final Widget content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return ImportDialogFrame(
      title: title,
      body: content,
      actions: actions,
      tone: ImportTone.rose,
    );
  }
}

@visibleForTesting
class AudiobookRemoveConfirmationDialog extends StatelessWidget {
  const AudiobookRemoveConfirmationDialog({required this.onConfirm, super.key});

  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);

    return FushiDialogFrame(
      maxWidth: 420,
      maxHeightFactor: 0.72,
      child: FushiModalSheetFrame(
        title: t.dialog_delete,
        leadingIcon: FushiIcons.delete,
        bodyPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          0,
          tokens.spacing.card,
          tokens.spacing.gap,
        ),
        footerPadding: EdgeInsets.fromLTRB(
          tokens.spacing.card,
          tokens.spacing.gap,
          tokens.spacing.card,
          tokens.spacing.card,
        ),
        body: Text(t.audiobook_delete_confirm, style: tokens.type.listSubtitle),
        footer: Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            adaptiveDialogAction(
              context: context,
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(t.dialog_cancel),
            ),
            adaptiveDialogAction(
              context: context,
              isDestructiveAction: true,
              onPressed: onConfirm,
              child: Text(t.audiobook_delete),
            ),
          ],
        ),
      ),
    );
  }
}

/// 附加 / 换有声书时的写库段：行 + 对齐字幕两列 + 音频两列，一个事务。作为
/// [AudiobookStorage.syncAudioFiles] 的 `commit` 跑——抛错时整段回滚，磁盘上的
/// 新文件撤回、旧音频挪回原名，库与目录都停在换之前。
///
/// 一次只说一件事。repository 里没有「写一整行 Audiobook」的入口，所以「只换字幕」
/// 根本无从清空 audioPaths/audioRoot（BUG-1678 的机制 B）。[audioPaths] 为空 = 本次
/// 没换音频（换字幕路径）：不调 replaceAudio 就是「保持不变」。[alignmentPath] 为
/// null = 没换字幕（audioOnly）。
Future<void> commitAudiobookImportRow({
  required AudiobookRepository repo,
  required String bookKey,
  required String? alignmentPath,
  required List<String> audioPaths,
}) => repo.database.transaction(() async {
  await repo.ensureAudiobook(bookKey);
  if (alignmentPath != null) {
    final String ext = alignmentPath.split('.').last.toLowerCase();
    // 手抄成 smil/srt/lrc/vtt/ass 时漏了 ssa：换成 .ssa 字幕会被记成 json 格式。
    const Set<String> cueFormats = <String>{
      'smil',
      ...kAudiobookSubtitleExtensions,
    };
    await repo.replaceAlignment(
      bookKey: bookKey,
      format: cueFormats.contains(ext) ? ext : 'json',
      path: rootRegistry.toStored(alignmentPath),
    );
  }
  if (audioPaths.isNotEmpty) {
    await repo.replaceAudio(bookKey: bookKey, audioPaths: audioPaths);
  }
});
