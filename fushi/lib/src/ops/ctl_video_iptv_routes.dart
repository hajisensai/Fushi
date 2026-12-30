import 'dart:async';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/utils/net/bounded_read.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/video/iptv_import_undo.dart';
import 'package:fushi/src/media/video/iptv_playlist_import.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart' show redactCtlSecrets;
import 'package:fushi/src/ops/op_context.dart';

/// IPTV 频道列表导入的操作实现（声明见 [VideoIptvOps]）：读列表与入库都是导入对话框用的
/// 那两个函数（[loadIptvPlaylist] / [importLoadedIptvPlaylist]），只是清单里已没有的旧频道
/// 留着不删（[IptvMissingChannels.keep]）——删掉就连同进度和标签一起没了，撤销放不回来。
List<FushiOp> buildVideoIptvOps(OpContext context) => buildVideoIptvOpsFor(
  database: () => context.appModel.database,
  gates: context.gates,
);

/// 操作本体：依赖按回调注入（测试给真库与假 HTTP，不起 app）。
List<FushiOp> buildVideoIptvOpsFor({
  required FushiDatabase Function() database,
  required OpGates gates,
  http.Client? httpClient,
}) => <FushiOp>[
  VideoIptvOps.importList.bind(
    availability: gates.module(ModuleId.video, '视频模块已在设置里关闭（video）'),
    availabilityFor: gates.writes,
    handler: (OpArgs args) async {
      final LoadedIptvPlaylist playlist = await _load(args, httpClient);
      switch (playlist.kind) {
        case M3uPlaylistKind.hlsStream:
          throw const CtlFailure(
            422,
            'hls_stream',
            '这是单个 HLS 视频流，不是频道列表；请用 url.import（fushi_cli url import）导入',
          );
        case M3uPlaylistKind.empty:
          throw const CtlFailure(422, 'empty_playlist', '列表里没有可导入的频道');
        case M3uPlaylistKind.channelList:
          break;
      }
      final FushiDatabase db = database();
      final IptvPlaylistImportResult result = await importLoadedIptvPlaylist(
        db: db,
        repo: VideoBookRepository(db),
        playlist: playlist,
        missing: IptvMissingChannels.keep,
        onImported: args.undoReceipt?.data.addAll,
      );
      return <String, Object?>{
        'name': playlist.source.listName,
        'channels': result.channelCount,
        'added': result.addedChannelCount,
        'missing': result.missingChannelCount,
        'collectionIds': result.collectionIds,
      };
    },
    undo: opCustomUndo(
      ownedFields: const <String>{'channels', 'collections'},
      affectedFields: (Map<String, Object?> payload) => <String>{
        if (_nonEmpty(payload['channels'])) 'channels',
        if (_nonEmpty(payload['collections'])) 'collections',
      },
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{...?call.undoReceipt?.data},
      describe: (Map<String, Object?> payload) {
        final Object? channels = payload['channels'];
        return '新增 ${channels is Map ? channels.length : 0} 个频道';
      },
      restore: ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        final FushiDatabase db = database();
        final IptvImportRevert? reverted;
        try {
          reverted = await revertIptvImport(
            db: db,
            repo: VideoBookRepository(db),
            receipt: payload,
          );
        } on FormatException {
          return const OpUndoOutcome.failed('撤销载荷不完整');
        }
        if (reverted == null) {
          return const OpUndoOutcome.failed('视频刮削资料正在清理，稍后再试');
        }
        if (reverted.reverted == 0) {
          return const OpUndoOutcome.superseded('这次导入的频道之后都用过 / 改过或已不在，没有收回');
        }
        final int left = reverted.kept + reverted.gone;
        return left == 0
            ? const OpUndoOutcome.done()
            : OpUndoOutcome.partial(
                '收回 ${reverted.reverted} 个；之后用过 / 改过的 ${reverted.kept} 个保留，'
                '${reverted.gone} 个已不在',
              );
      }),
    ),
  ),
];

bool _nonEmpty(Object? value) => switch (value) {
  final Map<Object?, Object?> m => m.isNotEmpty,
  final List<Object?> l => l.isNotEmpty,
  _ => false,
};

/// 按参数读列表，读取失败翻成明确的错误码。
Future<LoadedIptvPlaylist> _load(OpArgs args, http.Client? client) async {
  final String? path = args.text(VideoIptvOps.path);
  final String? url = args.text(VideoIptvOps.url);
  if ((path == null) == (url == null)) {
    throw CtlFailure.badRequest(
      '${VideoIptvOps.path.name} / ${VideoIptvOps.url.name} 恰给一个',
    );
  }
  if (path != null) {
    if (!p.isAbsolute(path)) {
      throw CtlFailure.badRequest('${VideoIptvOps.path.name} 应为绝对路径，收到「$path」');
    }
    if (!File(path).existsSync()) throw CtlFailure.notFound('没有这个文件：$path');
  }
  try {
    return await loadIptvPlaylist(
      url: url,
      localPath: path == null ? null : p.normalize(path),
      httpClient: client,
    );
  } on BodyTooLargeException {
    throw const CtlFailure(
      422,
      'playlist_too_large',
      '列表超过 ${kIptvPlaylistMaxBytes ~/ (1024 * 1024)} MB 上限',
    );
  } on TimeoutException {
    throw CtlFailure(
      422,
      'playlist_unavailable',
      redactCtlSecrets('下载列表超时：$url'),
    );
  } on IOException catch (e) {
    throw CtlFailure(422, 'playlist_unavailable', redactCtlSecrets('读不到列表：$e'));
  } on http.ClientException catch (e) {
    throw CtlFailure(422, 'playlist_unavailable', redactCtlSecrets('读不到列表：$e'));
  }
}
