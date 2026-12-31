import 'dart:async';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/utils/net/bounded_read.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/iptv_import_undo.dart';
import 'package:fushi/src/media/video/iptv_playlist_import.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart' show redactCtlSecrets;
import 'package:fushi/src/ops/op_context.dart';

/// IPTV 频道列表导入的操作实现（声明见 [VideoIptvOps]）：读列表与入库都是导入对话框用的
/// 那两个函数（[loadIptvPlaylist] / [importLoadedIptvPlaylist]），清单里已没有的旧频道同样
/// 拿掉；不同的是要先表态（[VideoIptvOps.removeMissing]），并且撤销能把它们放回来。
List<FushiOp> buildVideoIptvOps(OpContext context) => buildVideoIptvOpsFor(
  database: () => context.appModel.database,
  gates: context.gates,
  backupDirectory: () => Directory(
    p.join(
      context.appModel.thumbnailsDirectory.path,
      'undo_backups',
      'video_iptv',
    ),
  ),
);

/// 操作本体：依赖按回调注入（测试给真库与假 HTTP，不起 app）。
List<FushiOp> buildVideoIptvOpsFor({
  required FushiDatabase Function() database,
  required OpGates gates,
  required Directory Function() backupDirectory,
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
      final MediaVisibility visibility = await MediaVisibility.load(db);
      final OpUndoReceipt? receipt = args.undoReceipt;
      final IptvPlaylistImportResult result = await importLoadedIptvPlaylist(
        db: db,
        repo: VideoBookRepository(db),
        playlist: playlist,
        confirmRemoval: args.boolean(VideoIptvOps.removeMissing) == true
            ? null
            : (IptvRemoval removal) =>
                  throw _needsConfirmation(removal, visibility),
        undoSink: receipt == null
            ? null
            : IptvImportUndoSink(
                onImported: receipt.data.addAll,
                onRemoved: (RowUndoLog log, List<VideoBookRow> deleted) async {
                  receipt.data['removed'] = await backUpIptvRemoval(
                    log: log,
                    deleted: deleted,
                    directory: backupDirectory(),
                  );
                },
              ),
      );
      return <String, Object?>{
        'name': playlist.source.listName,
        'channels': result.channelCount,
        'added': result.addedChannelCount,
        'removed': result.deletedChannelCount,
        'collectionIds': result.collectionIds,
      };
    },
    undo: opCustomUndo(
      ownedFields: const <String>{'channels', 'collections', 'removed'},
      affectedFields: (Map<String, Object?> payload) => <String>{
        if (_nonEmpty(payload['channels'])) 'channels',
        if (_nonEmpty(payload['collections'])) 'collections',
        if (_nonEmpty(payload['removed'])) 'removed',
      },
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{...?call.undoReceipt?.data},
      describe: (Map<String, Object?> payload) {
        final Object? channels = payload['channels'];
        final Object? removed = payload['removed'];
        final Object? gone = removed is Map ? removed['channels'] : null;
        return '新增 ${channels is Map ? channels.length : 0} 个频道'
            '${gone is int && gone > 0 ? '，删除 $gone 个' : ''}';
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
        } on IptvRemovalBackupMissing {
          return const OpUndoOutcome.failed('旧频道的备份已不在，没有撤销');
        }
        if (reverted == null) {
          return const OpUndoOutcome.failed('视频刮削资料正在清理，稍后再试');
        }
        if (reverted.reverted == 0 && !reverted.restoredAnything) {
          return const OpUndoOutcome.superseded('这次导入的频道之后都用过 / 改过或已不在，没有收回');
        }
        final int left = reverted.kept + reverted.gone + reverted.notRestored;
        return left == 0
            ? const OpUndoOutcome.done()
            : OpUndoOutcome.partial(
                '收回 ${reverted.reverted} 个；之后用过 / 改过的 ${reverted.kept} 个保留，'
                '${reverted.gone} 个已不在'
                '${reverted.restored > 0 ? '；放回旧频道 ${reverted.restored} 个' : ''}'
                '${reverted.notRestored > 0 ? '；旧频道有 ${reverted.notRestored} 条记录之后又变过，没有放回' : ''}',
              );
      }),
    ),
  ),
];

/// 有旧频道 / 合集要拿掉而调用方没表态：说清要删什么，什么都没写。上锁的只计数、不点名。
CtlFailure _needsConfirmation(IptvRemoval removal, MediaVisibility visibility) {
  String part(int count, String noun, List<String> names) {
    if (names.isEmpty) return '$count 个$noun';
    final String shown = names.take(10).map((String n) => '「$n」').join('、');
    return '$count 个$noun（$shown${count > names.take(10).length ? ' 等' : ''}）';
  }

  final List<String> parts = <String>[
    if (removal.channels.isNotEmpty)
      part(removal.channels.length, '旧频道', <String>[
        for (final VideoBookRow r in removal.channels)
          if (!visibility.hidesVideo(r.bookUid)) r.title,
      ]),
    if (removal.collections.isNotEmpty)
      part(removal.collections.length, '旧合集', <String>[
        for (final MediaCollectionRow c in removal.collections)
          if (!visibility.hidesCollection(c.id)) c.name,
      ]),
  ];
  return CtlFailure(
    409,
    'confirm_required',
    '列表里已经没有 ${parts.join('和 ')}，继续导入会把它们连同标签一起删除；'
        '这次什么都没改。确认请带 ${VideoIptvOps.removeMissing.name}=true（CLI 加 --yes）',
  );
}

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
