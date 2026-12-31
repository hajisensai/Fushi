/// 视频、音乐和有声书工作台共用的主字幕校对与导出。进入时固定一份单时间轴
/// 快照；播放页可以继续换轨、换集，不会把旧稿写到新的播放项上。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudioCue;
import 'package:fushi_engine/foundation/engine_paths.dart'
    show appScratchDirectory;
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_detection.dart'
    show inheritSpeechSubtitleFileOrigin;
import 'package:fushi_engine/media/video/subtitle/srt_writer.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show subtitleFormatForPath;
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart' show XFile;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_audiobook_export.dart'
    show prepareTtsAudiobookShareStagingDir;
import 'package:fushi/src/media/video/subtitle/subtitle_export_file.dart';
import 'package:fushi/src/storage/app_storage_areas.dart' show AppStorageArea;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart'
    show adaptivePageRoute;
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_search.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';

typedef SubtitleSavePicker =
    Future<String?> Function({
      required String fileName,
      required String? initialDirectory,
    });

/// 桌面走保存框，移动端沿用系统分享。传入源地址只预填，不能代替用户的确认。
/// [refuseTarget] 对选定的路径返回非 null = 不能写到那里，返回值就是给用户的原因。
Future<bool> saveSubtitleSrt({
  required String srt,
  required String fileName,
  required String? initialDirectory,
  BuildContext? context,
  SubtitleSavePicker? saveFilePicker,
  bool? desktop,
  String? Function(String path)? refuseTarget,
}) async {
  if (desktop ?? isDesktopPlatform) {
    final String? path = await (saveFilePicker == null
        ? FilePicker.platform.saveFile(
            dialogTitle: t.video_subtitle_studio_save_copy,
            fileName: fileName,
            initialDirectory: initialDirectory,
          )
        : saveFilePicker(
            fileName: fileName,
            initialDirectory: initialDirectory,
          ));
    if (path == null || path.trim().isEmpty) return false;
    if (context != null && !context.mounted) return false;
    final File target = File(p.extension(path).isEmpty ? '$path.srt' : path);
    if (p.extension(target.path).toLowerCase() != '.srt') {
      FushiToast.show(
        msg: t.video_subtitle_studio_bad_extension,
        severity: ToastSeverity.error,
      );
      return false;
    }
    final String? refused = refuseTarget?.call(target.path);
    if (refused != null) {
      FushiToast.show(msg: refused, severity: ToastSeverity.error);
      return false;
    }
    final bool saved = await writeSubtitleExport(
      target: target,
      srt: srt,
      confirm: (String path, String backup) async {
        if (context == null || !context.mounted) return false;
        return showFushiConfirmDialog(
          context: context,
          title: t.video_subtitle_studio_overwrite,
          message: t.video_subtitle_studio_overwrite_hint(
            path: path,
            backup: backup,
          ),
          destructive: true,
        );
      },
    );
    if (saved) FushiToast.show(msg: t.audiobook_transcribe_export_saved);
    return saved;
  }
  final Directory staging = await prepareTtsAudiobookShareStagingDir(
    appScratchDirectory(AppStorageArea.audiobookSubtitleShareStaging),
  );
  final String path = p.join(staging.path, p.basename(fileName));
  await File(path).writeAsString(srt, flush: true);
  await FushiShare.shareFiles(<XFile>[
    XFile(path, mimeType: 'application/x-subrip', name: fileName),
  ], subject: fileName);
  return true;
}

/// SRT 空行是块分隔符：正文去掉空行、保留其余换行。
String _srtBody(String text) => text
    .split(RegExp(r'\r\n?|\n'))
    .where((String line) => line.trim().isNotEmpty)
    .join('\n');

/// **纯函数**：播放器里这条字幕此刻的样子（含手改）整体平移 [shiftMs] 后的 SRT。平移后
/// 整句落在 0 之前的不写出（SRT 没有负时间轴），跨 0 的从 0 起。
String subtitleTimelineToSrt(
  Iterable<AudioCue> timeline, {
  required int shiftMs,
}) => writeSrtBlocks(<SrtBlock>[
  for (final AudioCue cue in timeline)
    if (!cue.isRenderOnly && cue.endMs + shiftMs > 0)
      (
        startMs: math.max(0, cue.startMs + shiftMs),
        endMs: cue.endMs + shiftMs,
        text: _srtBody(cue.text),
      ),
]);

Future<bool> openSubtitleExportEditor({
  required BuildContext context,
  required List<AudioCue> timeline,
  String? sourcePath,
  String? fileName,
}) async {
  final List<SrtBlock> lines = <SrtBlock>[
    for (final AudioCue cue in timeline)
      if (!cue.isRenderOnly && cue.text.trim().isNotEmpty)
        (startMs: cue.startMs, endMs: cue.endMs, text: cue.text),
  ];
  if (lines.isEmpty) {
    FushiToast.show(msg: t.video_subtitle_studio_no_primary);
    return false;
  }
  final String? local = sourcePath != null && p.isAbsolute(sourcePath)
      ? sourcePath
      : null;
  final String name =
      fileName ??
      (local == null
          ? 'subtitles.srt'
          : p.extension(local).toLowerCase() == '.srt'
          ? p.basename(local)
          : p.setExtension(p.basename(local), '.srt'));
  return await Navigator.of(context, rootNavigator: true).push<bool>(
        adaptivePageRoute<bool>(
          context: context,
          fullscreenDialog: true,
          builder: (_) => SubtitleExportEditor(
            lines: lines,
            save: (BuildContext context, String text) async {
              // 校对过的识别稿仍算识别来源；视频自己的路径不是字幕，没有来源可继承。
              await inheritSpeechSubtitleFileOrigin(
                sourcePath:
                    local != null && subtitleFormatForPath(local) != null
                    ? local
                    : null,
                derivedText: text,
              );
              if (!context.mounted) return false;
              return saveSubtitleSrt(
                context: context,
                srt: text,
                fileName: name,
                initialDirectory: local == null ? null : p.dirname(local),
              );
            },
          ),
        ),
      ) ??
      false;
}

/// 用行号关联编辑稿，不按文字或时间戳去重。同一时刻的多条字幕可分别校对。
class SubtitleExportEditor extends StatefulWidget {
  const SubtitleExportEditor({
    super.key,
    required this.lines,
    required this.save,
  });
  final List<SrtBlock> lines;
  final Future<bool> Function(BuildContext context, String text) save;

  @override
  State<SubtitleExportEditor> createState() => _SubtitleExportEditorState();
}

class _SubtitleExportEditorState extends State<SubtitleExportEditor> {
  final Map<int, String> _changes = <int, String>{};
  String _query = '';
  bool _saving = false;

  String _text(int i) => _changes[i] ?? widget.lines[i].text;

  Future<void> _edit(int i) async {
    final String? result = await showFushiTextInputDialog(
      context: context,
      title: t.video_subtitle_list_edit,
      icon: FushiIcons.edit,
      initialValue: _text(i),
      maxLines: 5,
      message: _changes.containsKey(i)
          ? t.video_subtitle_list_edit_original(text: widget.lines[i].text)
          : null,
    );
    if (result == null || !mounted) return;
    setState(() {
      if (result == widget.lines[i].text) {
        _changes.remove(i);
      } else {
        _changes[i] = result;
      }
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      // 过滤框只影响显示。整句清空 = 删除这一句（空块由 writeSrtBlocks 在写出边界统一剔除）。
      final String srt = writeSrtBlocks(<SrtBlock>[
        for (final (int i, SrtBlock cue) in widget.lines.indexed)
          (startMs: cue.startMs, endMs: cue.endMs, text: _srtBody(_text(i))),
      ]);
      final bool saved = await widget.save(context, srt);
      if (saved && mounted) Navigator.of(context).pop(true);
    } catch (e, stack) {
      ErrorLogService.instance.log('SubtitleExportEditor', e, stack);
      if (mounted) {
        FushiToast.show(
          msg: t.video_subtitle_list_edit_failed,
          severity: ToastSeverity.error,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _discard() async {
    if (_saving) return;
    final bool discard = await showFushiConfirmDialog(
      context: context,
      title: t.video_subtitle_studio_discard,
      destructive: true,
    );
    if (discard && mounted) Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    final List<int> visible = <int>[
      for (int i = 0; i < widget.lines.length; i++)
        if (_query.isEmpty || _text(i).toLowerCase().contains(_query)) i,
    ];
    return PopScope<bool>(
      canPop: !_saving && _changes.isEmpty,
      onPopInvokedWithResult: (bool didPop, bool? result) {
        if (!didPop) unawaited(_discard());
      },
      child: FushiPageScaffold(
        title: t.video_subtitle_studio_edit_export,
        actions: <Widget>[
          KeyedSubtree(
            key: const ValueKey<String>('subtitle-export-save'),
            child: FushiIconButton(
              icon: FushiIcons.save,
              tooltip: t.video_subtitle_studio_save_copy,
              enabled: !_saving,
              onTap: () => unawaited(_save()),
            ),
          ),
        ],
        headerBottom: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.all(12),
              child: FushiSearchBar(
                hintText: t.video_subtitle_list_search_hint,
                onQueryChanged: (String value) =>
                    setState(() => _query = value.trim().toLowerCase()),
              ),
            ),
            if (_saving) const FushiLinearProgressIndicator(),
          ],
        ),
        body: FushiEntranceScope(
          child: visible.isEmpty
              ? SafeArea(
                  child: Center(
                    child: Text(t.video_subtitle_list_search_empty),
                  ),
                )
              : ListView.builder(
                  itemCount: visible.length,
                  itemBuilder: fushiStaggeredItemBuilder((
                    BuildContext context,
                    int index,
                  ) {
                    final int i = visible[index];
                    return FushiPressScale(
                      child: FushiListTileControl(
                        key: ValueKey<String>('subtitle-export-line-$i'),
                        title: Text(_text(i)),
                        subtitle: Text(
                          formatSrtTimestamp(widget.lines[i].startMs),
                        ),
                        trailing: FushiIcon(
                          _changes.containsKey(i)
                              ? FushiIcons.check
                              : FushiIcons.edit,
                        ),
                        enabled: !_saving,
                        onTap: _saving ? null : () => unawaited(_edit(i)),
                      ),
                    );
                  }),
                ),
        ),
      ),
    );
  }
}
