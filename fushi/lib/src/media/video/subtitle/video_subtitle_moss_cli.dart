/// 「模型 › 视频字幕」里 MOSS 运行库与模型那一行（`models.video_subtitle.moss_files`）在
/// 控制通道上的入口：`fushi_cli config run models.video_subtitle.moss_files
/// [--arg op=status|download|delete]`（delete 需 `--yes`）。
///
/// 与设置行同一个 [VideoSubtitleMossPort]：状态 = `status` + `diskBytes`，下载 = 全应用
/// 模型资产登记表上的同一个单飞安装（设置行离开再回来接回的也是它），删除 = `delete`。
/// 下载是长任务：起跑即返回 `started`，进度再跑一次 `op=status` 看。
library;

import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart'
    show MossBackendPreference;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';

import 'package:fushi/src/media/video/subtitle/video_subtitle_model_ports.dart';

const String _statusHint =
    'config run models.video_subtitle.moss_files --arg op=status 查看进度';

Map<String, Object?> _progressJson(ModelAssetProgress p) => <String, Object?>{
  'receivedBytes': p.receivedBytes,
  'totalBytes': p.totalBytes,
  'fraction': p.fraction,
  'currentItem': p.currentItem,
  if (p.cancelling) 'cancelling': true,
};

/// 当前状态：就绪 / 还缺多少 / 本机用不了的原因 / 盘上占用 / 下载进度 / 上次失败原因。
Future<Map<String, Object?>> videoSubtitleMossStatusForCli(
  VideoSubtitleMossPort port,
  MossBackendPreference backend,
) async {
  final VideoSubtitleMossState state = await port.status(backend);
  final ModelAssetProgress? progress = port.progress();
  final String? lastError = port.lastError();
  return <String, Object?>{
    'backend': backend.name,
    'ready': state.ready,
    'totalBytes': state.totalBytes,
    'remainingBytes': state.remainingBytes,
    'diskBytes': await port.diskBytes(),
    if (state.unavailableReason != null) 'unavailable': state.unavailableReason,
    'downloading': progress != null,
    if (progress != null) 'progress': _progressJson(progress),
    if (lastError != null) 'lastError': lastError,
  };
}

/// 一次 MOSS 操作（见库注释）。[op] 缺省 = status。
Future<Map<String, Object?>> videoSubtitleMossForCli(
  VideoSubtitleMossPort port,
  MossBackendPreference backend,
  String? op,
) async {
  switch ((op ?? 'status').trim()) {
    case 'status' || '':
      return videoSubtitleMossStatusForCli(port, backend);
    case 'download':
      final VideoSubtitleMossState state = await port.status(backend);
      if (state.unavailableReason != null) {
        throw StateError('本机用不了 MOSS（${state.unavailableReason}），没有可下载的');
      }
      if (state.ready) {
        return <String, Object?>{'ready': true, 'started': false};
      }
      final bool started = port.start(backend);
      return <String, Object?>{
        'started': started,
        if (!started) 'alreadyRunning': true,
        'remainingBytes': state.remainingBytes,
        'hint': _statusHint,
      };
    case 'delete':
      if (port.progress() != null) {
        throw StateError('MOSS 正在下载，等下完或在 app 里取消后再删');
      }
      final int freed = await port.delete();
      return <String, Object?>{
        'deleted': true,
        'freedBytes': freed,
        ...await videoSubtitleMossStatusForCli(port, backend),
      };
    default:
      throw ArgumentError('op 取 status / download / delete，收到「$op」');
  }
}
