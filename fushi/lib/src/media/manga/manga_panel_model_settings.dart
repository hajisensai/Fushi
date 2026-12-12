import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi/src/media/manga/manga_panel_model_service.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi_engine/media/manga/panel_model_manifest.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart'
    show ModelAssetCancelled;
import 'package:fushi_engine/utils/net/download_failure.dart';

class MangaPanelModelSettings extends StatefulWidget {
  const MangaPanelModelSettings({super.key});

  @override
  State<MangaPanelModelSettings> createState() =>
      _MangaPanelModelSettingsState();
}

class _MangaPanelModelSettingsState extends State<MangaPanelModelSettings>
    with StateResourceScope<MangaPanelModelSettings> {
  MangaPanelModelStatus? _status;
  int _received = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    // 下载归进程（`modelAssets`）不归页面：回到设置页时接回进行中的那次。
    final Stream<int>? running = attachMangaPanelModelDownload();
    if (running != null) {
      _busy = true;
      _listen(running);
    }
  }

  @override
  void dispose() {
    // 只摘监听：离开设置页下载照跑（要停用「取消」）。
    // （订阅经 ownSubscription 登记，随 super.dispose 取消。）
    super.dispose();
  }

  Future<void> _refresh() async {
    final MangaPanelModelStatus status = await mangaPanelModelStatus();
    if (mounted) setState(() => _status = status);
  }

  void _downloadModel() {
    if (_busy) return;
    setState(() {
      _busy = true;
      _received = 0;
    });
    _listen(downloadMangaPanelModel());
  }

  void _listen(Stream<int> progress) {
    ownSubscription(
      progress.listen(
        (int value) {
          if (mounted) setState(() => _received = value);
        },
        onError: (Object error) {
          if (!mounted) return;
          setState(() => _busy = false);
          // 用户点的「取消」：不当失败提示。
          if (error is ModelAssetCancelled) return;
          final ScaffoldMessengerState messenger = ScaffoldMessenger.of(
            context,
          );
          messenger.showSnackBar(
            FushiSnackBar(
              content: Text(
                t.manga_panel_model_download_failed(
                  error: describeDownloadFailure(error),
                ),
              ),
            ),
          );
        },
        onDone: () async {
          if (!mounted) return;
          setState(() => _busy = false);
          await _refresh();
        },
      ),
      slot: #download,
    );
  }

  Future<void> _deleteModel() async {
    final FileStatus status = await _modelFileStatus();
    if (!status.exists) return;
    await status.file.delete();
    if (mounted) await _refresh();
  }

  Future<FileStatus> _modelFileStatus() async {
    final file = await mangaPanelModelFile();
    return FileStatus(file, await file.exists());
  }

  @override
  Widget build(BuildContext context) {
    final MangaPanelModelStatus? status = _status;
    final bool verified = status?.available ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        FushiListItem(
          // 裸 ListTile 会被 MD3 守卫（m3e_design_system_static_test）判违规：
          // 普通页面 chrome 一律走共享组件，本仓把 ListTile 整体收口到了它。
          title: Text(t.settings_manga_panel_model_title),
          subtitle: Text(
            _busy
                ? t.manga_panel_model_downloading_bytes(bytes: '$_received')
                : status?.error ??
                      (verified
                          ? t.manga_panel_model_ready
                          : t.manga_panel_model_missing),
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (verified)
                FushiIconButtonControl(
                  tooltip: t.manga_panel_model_delete,
                  onPressed: _busy ? null : _deleteModel,
                  icon: const FushiIcon(Icons.delete_outline),
                ),
              if (_busy)
                FushiTextButton(
                  onPressed: () => unawaited(cancelMangaPanelModelDownload()),
                  child: Text(t.dialog_cancel),
                ),
              FushiFilledButton(
                onPressed: _busy || verified ? null : _downloadModel,
                child: Text(
                  _busy
                      ? t.manga_panel_model_downloading
                      : t.manga_panel_model_download,
                ),
              ),
            ],
          ),
        ),
        if (_busy)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FushiLinearProgressIndicator(
              value:
                  kMangaPanelModelBytes == null || kMangaPanelModelBytes! <= 0
                  ? null
                  : (_received / kMangaPanelModelBytes!).clamp(0.0, 1.0),
            ),
          ),
      ],
    );
  }
}

class FileStatus {
  const FileStatus(this.file, this.exists);
  final File file;
  final bool exists;
}
