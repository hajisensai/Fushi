import 'package:flutter/widgets.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart'
    show PickedFilePath;
import 'package:fushi/src/media/video/iptv_playlist_import_dialog.dart';
import 'package:fushi/src/media/video/video_import_dialog.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';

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
