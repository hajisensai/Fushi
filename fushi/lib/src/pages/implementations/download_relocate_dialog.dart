import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_inputs.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart';

/// 下载任务「改名 / 移动」对话框（TODO-1961-c+d）：上半是「把整个任务移到某个目录」，
/// 下半是逐文件改名。返回用户的选择（取消为 null），真正的改动由调用方交给
/// [VideoDownloadPipelineService.relocateJob]。
///
/// 刻意**不**做成两个入口：用户想的是「整理这个下载」，移动和改名是同一件事的两个
/// 面，放一个弹窗里他一眼能看到自己有哪些文件、现在在哪。
///
/// [savePath] 是后端报告的保存位置（只用来给用户看），[files] 是后端的种子文件列表
/// （改名要文件下标与当前种子内相对路径，只能从后端现问）。
Future<VideoDownloadJobRelocation?> showDownloadRelocateDialog({
  required BuildContext context,
  required String savePath,
  required List<TorrentFileEntry> files,
}) => showAppDialog<VideoDownloadJobRelocation>(
  context: context,
  builder: (BuildContext context) =>
      _DownloadRelocateDialog(savePath: savePath, files: files),
);

class _DownloadRelocateDialog extends StatefulWidget {
  const _DownloadRelocateDialog({required this.savePath, required this.files});

  final String savePath;
  final List<TorrentFileEntry> files;

  @override
  State<_DownloadRelocateDialog> createState() =>
      _DownloadRelocateDialogState();
}

class _DownloadRelocateDialogState extends State<_DownloadRelocateDialog> {
  /// 逐文件的改名输入框（key = 文件下标），初值 = 当前种子内相对路径。
  late final Map<int, TextEditingController> _controllers =
      <int, TextEditingController>{
        for (final TorrentFileEntry f in widget.files)
          f.index: TextEditingController(text: f.name),
      };

  @override
  void dispose() {
    for (final TextEditingController c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pickDestination() async {
    // 迁移目标目录长期承载下载文件，必须是真实路径（见 pickRealDirectoryPath）。
    final String? picked = await pickRealDirectoryPath(
      context: context,
      appModel: ProviderScope.containerOf(
        context,
        listen: false,
      ).read(appProvider),
      dialogTitle: t.download_task_relocate_pick_folder,
    );
    if (picked == null || picked.trim().isEmpty || !mounted) return;
    Navigator.pop(context, VideoDownloadJobMove(picked.trim()));
  }

  void _submitRename(TorrentFileEntry file) {
    final String next = _controllers[file.index]?.text.trim() ?? '';
    if (next.isEmpty) return;
    Navigator.pop(
      context,
      VideoDownloadJobRename(fileIndex: file.index, newRelativePath: next),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return FushiAlertDialog(
      // M3E：图标徽标（形状库饼干底），Apple 下退成单色图标。
      icon: const FushiIcon(FushiIcons.moveFile),
      title: Text(t.download_task_relocate),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // 为什么必须在 app 里改名，而不是去资源管理器 —— 说清楚，否则用户
              // 改完再来问「怎么做种断了」。
              Text(
                t.download_task_relocate_hint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                t.download_task_relocate_move_title,
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              Text(widget.savePath, style: theme.textTheme.bodySmall),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: FushiFilledButton.tonalIcon(
                  key: const ValueKey<String>('download-relocate-pick-folder'),
                  onPressed: _pickDestination,
                  icon: const FushiIcon(FushiIcons.folderOpen, size: 18),
                  label: Text(t.download_task_relocate_pick_folder),
                ),
              ),
              if (widget.files.isNotEmpty) ...<Widget>[
                const FushiDividerControl(height: 28),
                Text(
                  t.download_task_relocate_rename_title,
                  style: theme.textTheme.titleSmall,
                ),
                const SizedBox(height: 6),
                for (final TorrentFileEntry file in widget.files)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: FushiTextFieldControl(
                            key: ValueKey<String>(
                              'download-relocate-name-${file.index}',
                            ),
                            controller: _controllers[file.index],
                            decoration: const InputDecoration(
                              isDense: true,
                              border: FushiOutlinedFieldBorder(),
                            ),
                            onSubmitted: (_) => _submitRename(file),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FushiIconButton(
                          key: ValueKey<String>(
                            'download-relocate-rename-${file.index}',
                          ),
                          tooltip: t.download_task_relocate_rename_title,
                          icon: FushiIcons.rename,
                          size: 20,
                          onTap: () => _submitRename(file),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        FushiTextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t.dialog_cancel),
        ),
      ],
    );
  }
}
