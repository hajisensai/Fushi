/// 「导出有声书包」设置分组：导出行 + 进度条 + 取消行。制作台与「已附加有声书」对话框共用。
/// 任务在进程级任务表里跑，离开页面不停，回来接上进度。
///
/// 外观全部走公共组件，由它们按设计系统分流；进度与取消行走 [FushiStaggeredEntrance] 入场。
library;

import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/tts/package/audiobook_package.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart' show XFile;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/package/audiobook_package_export.dart';
import 'package:fushi/src/media/audiobook/package/audiobook_package_page.dart';
import 'package:fushi/src/media/audiobook/tts/irodori_voice_packs.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/package/media_package_io.dart';
import 'package:fushi/src/media/package/media_package_page_parts.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/storage/app_storage_areas.dart' show AppStorageArea;
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/settings_shared.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/platform_utils.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';

/// 键以 [keyPrefix] 起头：分组 `<prefix>`、导出行 `<prefix>-run`、进度 `<prefix>-progress`、
/// 取消行 `<prefix>-cancel`。
class AudiobookPackageExportSection extends StatefulWidget {
  const AudiobookPackageExportSection({
    super.key,
    required this.bookKey,
    required this.keyPrefix,
    this.enabled = true,
  });

  final String bookKey;
  final String keyPrefix;

  /// 为 false 时导出行不可点（正在制作 / 导入）。
  final bool enabled;

  @override
  State<AudiobookPackageExportSection> createState() =>
      _AudiobookPackageExportSectionState();
}

class _AudiobookPackageExportSectionState
    extends State<AudiobookPackageExportSection>
    with StateResourceScope<AudiobookPackageExportSection> {
  static const String _taskSlot = 'task';

  final MangaAudioPackageTasks _tasks = MangaAudioPackageTasks.instance;
  MangaAudioPackageTask? _task;
  bool _starting = false;

  bool get _running => _starting || (_task != null && !_task!.isTerminal);

  @override
  void initState() {
    super.initState();
    // 上次打开时起的导出还在跑：接上它的进度。
    _watch(_tasks.exportingVolume(widget.bookKey));
  }

  void _watch(MangaAudioPackageTask? task) {
    _task = task;
    listenTo(task, _onTask, slot: _taskSlot);
  }

  void _onTask() {
    if (mounted) setState(() {});
  }

  void _failed(String? code) => FushiToast.show(
    msg: audiobookPackageErrorText(code),
    severity: ToastSeverity.error,
  );

  Future<void> _export() async {
    final ProviderContainer container = ProviderScope.containerOf(
      context,
      listen: false,
    );
    setState(() => _starting = true);
    final MangaAudioPackageTask? task;
    try {
      task = await _start(
        container.read(appProvider),
        TtsServices.of(container.read(preferencesRepositoryProvider)),
      );
    } on MediaPackageException catch (e) {
      _failed(e.code);
      return;
    } finally {
      if (mounted) setState(() => _starting = false);
    }
    if (task == null) return;
    if (mounted) setState(() => _watch(task));
    await task.whenDone;
    if (task.status == MangaAudioPackageTaskStatus.failed) {
      _failed(task.errorCode);
    } else if (task.status == MangaAudioPackageTaskStatus.done) {
      if (isDesktopPlatform) {
        FushiToast.show(
          msg: t.audiobook_studio_export_done(path: task.path),
          severity: ToastSeverity.success,
        );
      } else {
        await FushiShare.shareFiles(<XFile>[
          XFile(task.path, name: p.basename(task.path)),
        ], subject: p.basename(task.path));
      }
    }
  }

  /// 判能不能导、选目标文件、起任务；用户没选文件返回 null。
  Future<MangaAudioPackageTask?> _start(AppModel app, TtsServices tts) async {
    final AudiobookPackageExportPlan plan = await planAudiobookPackageExport(
      app,
      widget.bookKey,
      busy: (String bookKey) => audiobookPackageBusy(
        bookKey,
        renderQueue: ttsRenderQueueFor(app),
        packages: _tasks,
      ),
    );
    final String fileName = audiobookPackageFileName(plan.book.title);
    String? out;
    if (isDesktopPlatform) {
      out = await FilePicker.platform.saveFile(
        dialogTitle: t.audiobook_package_export,
        fileName: fileName,
      );
      if (out == null || out.trim().isEmpty) return null;
      if (!out.toLowerCase().endsWith(kAudiobookPackageExtension)) {
        out = '$out$kAudiobookPackageExtension';
      }
    } else {
      out = p.join(
        (await mediaPackageShareStagingDir(
          AppStorageArea.audiobookPackageShareTemp,
          _tasks,
        )).path,
        fileName,
      );
    }
    return startAudiobookPackageExport(
      app,
      plan,
      tasks: _tasks,
      rules: tts.textRules,
      voices: ttsProductionPresets(tts, app),
      outputPath: out,
      appLabel: mediaPackageAppLabel(app),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double inset = FushiDesignTokens.of(context).spacing.rowHorizontal;
    final String prefix = widget.keyPrefix;
    final MangaAudioPackageTask? task = _task;
    final bool writing = task != null && !task.isTerminal;
    return MediaPackageSection(
      key: ValueKey<String>(prefix),
      children: <Widget>[
        AdaptiveSettingsRow(
          key: ValueKey<String>('$prefix-run'),
          icon: FushiIcons.save,
          showIcon: true,
          title: t.audiobook_package_export,
          subtitle: writing
              ? t.audiobook_studio_export_running
              : t.audiobook_package_export_hint,
          subtitleMaxLines: 3,
          onTap: _running || !widget.enabled
              ? null
              : () => unawaited(_export()),
        ),
        if (writing) ...<Widget>[
          FushiStaggeredEntrance(
            key: ValueKey<String>('$prefix-progress'),
            index: 0,
            child: Padding(
              padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
              child: FushiLinearProgressIndicator(value: task.progress),
            ),
          ),
          FushiStaggeredEntrance(
            index: 1,
            child: AdaptiveSettingsRow(
              key: ValueKey<String>('$prefix-cancel'),
              icon: FushiIcons.stop,
              showIcon: true,
              title: t.audiobook_studio_cancel,
              onTap: task.cancelToken.isCancelled
                  ? null
                  : () => setState(() => _tasks.cancel(task)),
            ),
          ),
        ],
      ],
    );
  }
}
