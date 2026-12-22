import 'dart:async' show unawaited;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/media/video/m3u8_playlist.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/drag_drop/drop_classification.dart'
    show kDragPlaylistExtensions;
import 'package:fushi/src/utils/components/glass/fushi_apple_sheet_header.dart';
import 'package:fushi/src/utils/own_route_exit.dart';
import 'package:fushi/src/media/import/import_dialog_blocks.dart';
import 'package:fushi/src/media/import/import_dialog_frame.dart';
import 'package:fushi/src/media/import/import_surface_spec.dart';
import 'package:fushi/src/media/import/import_flow_mixin.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/video/iptv_playlist_import.dart';
import 'package:fushi/src/media/video/url_stream_video.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';

/// [IptvPlaylistImportDialog] 关窗时交回的结果。
sealed class IptvPlaylistImportOutcome {
  const IptvPlaylistImportOutcome();
}

/// 频道列表已入库。
class IptvPlaylistImported extends IptvPlaylistImportOutcome {
  const IptvPlaylistImported(this.result);

  final IptvPlaylistImportResult result;
}

/// 填进来的其实是一条 HLS 流（media / master playlist）：不拆频道，交给调用方
/// 按单个视频导入（远端 = 流链接导入，本地 = 视频文件导入）。
class IptvPlaylistIsHlsStream extends IptvPlaylistImportOutcome {
  const IptvPlaylistIsHlsStream({this.url, this.localFile});

  final String? url;

  /// 本地清单文件连同出处（移动端选择器交来的是临时副本，导入视频时要收进持久目录）。
  final PickedFilePath? localFile;
}

/// 「导入 M3U / IPTV 频道列表」的完整流程（视频库「导入」页与 IPTV 页共用）。填进来的
/// 若其实是一条 HLS 流，转交 [VideoImportDialog] 按单个视频 / 流链接导入。
///
/// 返回库里有没有多出条目。
Future<bool> runIptvPlaylistImport(
  BuildContext context,
  VideoBookRepository repo,
) async {
  final IptvPlaylistImportOutcome? outcome =
      await showAppDialog<IptvPlaylistImportOutcome>(
        context: context,
        builder: (_) => IptvPlaylistImportDialog(repo: repo),
      );
  if (outcome == null) return false;
  switch (outcome) {
    case IptvPlaylistImported():
      return true;
    case IptvPlaylistIsHlsStream(
      :final String? url,
      :final PickedFilePath? localFile,
    ):
      if (!context.mounted) return false;
      final String? bookUid = await showAppDialog<String>(
        context: context,
        builder: (_) => VideoImportDialog(
          repo: repo,
          initialStreamUrl: url,
          initialVideo: localFile,
        ),
      );
      return bookUid != null;
  }
}

/// 「导入 IPTV / M3U 频道列表」对话框：填列表 URL 或选本地 `.m3u` / `.m3u8`。
///
/// 频道列表按 [importIptvChannels] 拆成流条目 + playlist 合集入库（与拖入 m3u
/// 清单同一存储形状）；HLS 流清单不拆，交回 [IptvPlaylistIsHlsStream]。
class IptvPlaylistImportDialog extends StatefulWidget {
  const IptvPlaylistImportDialog({required this.repo, super.key});

  final VideoBookRepository repo;

  @override
  State<IptvPlaylistImportDialog> createState() =>
      _IptvPlaylistImportDialogState();
}

class _IptvPlaylistImportDialogState extends State<IptvPlaylistImportDialog>
    with ImportFlowMixin<IptvPlaylistImportDialog> {
  final TextEditingController _urlController = TextEditingController();
  PickedFilePath? _localFile;

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  bool get _urlValid => isPlayableStreamUrl(_urlController.text);

  bool get _canImport => !importing && (_urlValid || _localFile != null);

  Future<void> _pickFile() async {
    final PickedFilePath? picked = await pickSystemFilePathDetailed(
      context: context,
      // IPTV 频道清单与视频清单同是 M3U 格式：扩展名取同一份（引擎 kPlaylistManifestExtensions）。
      allowedExtensions: kDragPlaylistExtensions,
    );
    if (picked == null || !mounted) return;
    setState(() => _localFile = picked);
  }

  Future<void> _doImport() async {
    if (!_canImport) return;
    final String url = _urlController.text.trim();
    final PickedFilePath? localFile = _urlValid ? null : _localFile;
    final AppModel appModel = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(appProvider);
    await runImport(
      logTag: 'IptvPlaylistImportDialog.import',
      action: () async {
        final IptvPlaylistSource source = localFile != null
            ? await readLocalIptvPlaylist(localFile.path)
            : await fetchRemoteIptvPlaylist(url);
        // 与导入同一基址判：远端列表里被解析层拒收的本地条目不算频道。
        switch (classifyM3uPlaylist(source.content, baseDir: source.baseDir)) {
          case M3uPlaylistKind.hlsStream:
            if (!mounted) return;
            closeOwnRoute(
              context,
              IptvPlaylistIsHlsStream(url: source.url, localFile: localFile),
            );
            return;
          case M3uPlaylistKind.empty:
            if (mounted) {
              FushiToast.show(
                msg: t.video_iptv_list_empty,
                severity: ToastSeverity.warning,
              );
            }
            return;
          case M3uPlaylistKind.channelList:
            break;
        }
        final List<M3uChannel> channels = parseM3uChannels(
          content: source.content,
          baseDir: source.baseDir,
        );
        final IptvPlaylistImportResult result = await importIptvChannels(
          db: appModel.database,
          repo: widget.repo,
          source: source,
          channels: channels,
        );
        final String? firstUid = result.firstBookUid;
        if (firstUid != null) {
          await widget.repo.recordVideoImportActivity(
            bookUid: firstUid,
            title: source.listName,
          );
        }
        // 台标封面是 best-effort 的后台增强：几百个频道逐个下载不该挡住关窗。
        // 同一列表再导入时取消上一路还没跑完的台标任务（beginIptvLogoJob）。
        unawaited(
          applyIptvChannelLogos(
            repo: widget.repo,
            source: source,
            channels: channels,
            cancelToken: beginIptvLogoJob(source.sourceKey),
          ).catchError((Object e) {
            debugPrint('[iptv-import] channel logos failed: $e');
            return 0;
          }),
        );
        if (!mounted) return;
        FushiToast.show(
          msg: t.video_iptv_imported(count: result.channelCount),
          severity: ToastSeverity.success,
        );
        closeOwnRoute(context, IptvPlaylistImported(result));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    // 导入进行中禁止返回键 / 点遮罩 / Esc 关闭（HBK-AUDIT-037，见 buildImportPopGuard）。
    return buildImportPopGuard(
      child: ImportDialogFrame(
        tone: ImportTone.rose,
        title: t.video_iptv_import_title,
        // 两种来源二选一：本地 m3u 文件（选择行，已选可清除）或播放列表 URL
        // （M3E 填充式字段）；与其它导入对话框同一套选择行 / 字段节奏。
        body: FushiEntranceScope(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              FushiStaggeredEntrance(
                index: 0,
                child: ImportPickBlock(
                  groupTitle: t.import_group_local_file,
                  tone: importMethodTone(
                    ImportMethodKind.iptv,
                    ImportTone.cyan,
                  ),
                  icon: FushiIcons.file,
                  title: _localFile == null
                      ? t.video_iptv_pick_file
                      : p.basename(_localFile!.path),
                  subtitle: _localFile == null ? null : t.video_iptv_pick_file,
                  selected: _localFile != null,
                  enabled: !importing,
                  onTap: _pickFile,
                  onClear: () => setState(() => _localFile = null),
                ),
              ),
              SizedBox(height: tokens.spacing.card),
              FushiStaggeredEntrance(
                index: 1,
                child: ImportSectionBlock(
                  tone: ImportTone.rose,
                  groupTitle: t.import_group_web_address,
                  children: <Widget>[
                    FushiTextField(
                      controller: _urlController,
                      enabled: !importing,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      labelText: t.video_iptv_url_field,
                      hintText: 'https://.../playlist.m3u',
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) {
                        if (_canImport) _doImport();
                      },
                    ),
                    FushiInlineNotice(
                      message: t.video_iptv_import_hint,
                      icon: FushiIcons.info,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          FushiSheetAction.cancel(
            child: FushiTextButton(
              onPressed: importing ? null : () => Navigator.pop(context),
              child: Text(t.dialog_cancel),
            ),
          ),
          buildImportAction(
            context,
            onImport: () {
              if (_canImport) _doImport();
            },
          ),
        ],
      ),
    );
  }
}
