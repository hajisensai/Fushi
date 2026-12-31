import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi/src/sync/ssh_connection.dart';
import 'package:fushi/src/sync/ssh_host_key_prompt.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';

/// 来源扫描的有声书摘要：新挂上几本、排了几本转录、几本有音频没字幕（书来源里配上
/// 音频的书、有声书文件夹里只有音频的书）、几本因音频归属不清被跳过。所有由用户亲手
/// 发起的扫描（来源页重扫 / 添加文件夹 / 仅此一次导入 / 详情页重扫）共用；各项都只在扫描
/// 真的报了数时才有，种类不产生这些数（视频 / 漫画 / 音乐 / 游戏）就是全零，全为零时
/// 不打扰。
void showAudiobookScanSummary(SourceScanSummary summary) {
  final List<String> lines = <String>[
    if (summary.attachedAudiobookCount > 0)
      t.media_source_audiobook_attached(n: summary.attachedAudiobookCount),
    if (summary.audiobookTranscribeQueuedCount > 0)
      t.media_source_audiobook_transcribe_queued(
        n: summary.audiobookTranscribeQueuedCount,
      ),
    if (summary.audiobookMissingSubtitleCount > 0)
      t.media_source_audiobook_missing_subtitle(
        n: summary.audiobookMissingSubtitleCount,
      ),
    if (summary.ambiguousAudiobookBookPaths.isNotEmpty)
      t.media_source_audiobook_ambiguous(
        n: summary.ambiguousAudiobookBookPaths.length,
      ),
  ];
  if (lines.isEmpty) return;
  final bool needsAttention =
      summary.audiobookMissingSubtitleCount > 0 ||
      summary.ambiguousAudiobookBookPaths.isNotEmpty;
  FushiToast.show(
    msg: lines.join('\n'),
    severity: needsAttention ? ToastSeverity.warning : ToastSeverity.info,
  );
}

/// 用户亲手发起的扫描失败后：SFTP 来源的主机密钥变了时扫描已拒绝连接，当场问要不要
/// 改信。返回 true = 用户改信了，调用方该重扫一次。
Future<bool> offerTrustChangedSourceHost(
  BuildContext context, {
  required FushiDatabase db,
  required SourceLibraryRow source,
}) async {
  if (source.transport != 'sftp') return false;
  final SourceConfig config = decodeSourceConfig(source.configJson);
  final SshHostKeyChangedException? change = refusedSshHostKey(
    config.string('host') ?? '',
    config.integer('port') ?? 22,
  );
  if (change == null || !context.mounted) return false;
  return confirmTrustSshHostKey(context: context, db: db, change: change);
}
