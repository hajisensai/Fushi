import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/cover_file_writer.dart'
    show CoverImageInvalidException;
import 'package:fushi_engine/media/video/metadata/video_scrape_operation_gate.dart'
    show VideoScrapeMaintenanceActiveError;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart';
import 'package:fushi_engine/media/video/video_member_file.dart'
    show videoPathFileExists;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/media_cover_service.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/media/video/cover_ui/video_frame_cover_picker.dart';
import 'package:fushi/src/media/video/video_cover_swap.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/op_context.dart';

/// 视频封面的操作实现（声明见 [VideoCoverOps]）：取帧与落盘是单集菜单「从视频画面选取封面」
/// 用的那一条（[grabVideoFrameAndApply] → `MediaCoverService.applyVideoCoverManual`）；
/// 要记撤销时经 [swapVideoCover] 先备份旧封面。
List<FushiOp> buildVideoCoverOps(OpContext context) => buildVideoCoverOpsFor(
  database: () => context.appModel.database,
  gates: context.gates,
  backupDirectory: () => Directory(
    p.join(
      context.appModel.thumbnailsDirectory.path,
      'undo_backups',
      'video_cover',
    ),
  ),
);

/// 操作本体：依赖按回调注入（测试给真库与假取帧，不起 app、不跑 ffmpeg）。
List<FushiOp> buildVideoCoverOpsFor({
  required FushiDatabase Function() database,
  required OpGates gates,
  required Directory Function() backupDirectory,
  VideoFrameDurationProbe probeDurationMs = probeVideoDurationMs,
  VideoFrameFileGrabber grabFrame = grabVideoFrameToFile,
}) => <FushiOp>[
  VideoCoverOps.frame.bind(
    availability: gates.module(ModuleId.video, '视频模块已在设置里关闭（video）'),
    availabilityFor: gates.writes,
    handler: (OpArgs args) async {
      final VideoBookRepository repo = VideoBookRepository(database());
      final String uid = args.requiredText(VideoCoverOps.uid);
      final int atMs = args.integer(VideoCoverOps.atMs)!;
      final VideoBookRow? row = await repo.getByBookUid(uid);
      // 上锁（未解锁）的视频与「没有」同样回答（[MediaVisibility]，与列库同一个口径）。
      if (row == null ||
          (await MediaVisibility.load(database())).hidesVideo(uid)) {
        throw CtlFailure.notFound('没有视频 $uid');
      }
      final String videoPath = rootRegistry.localPathOrEmpty(row.videoPath);
      if (videoPath.isEmpty || !isVideoFrameCoverPickableSource(videoPath)) {
        throw const CtlFailure(
          422,
          'not_local_video',
          '只有本机视频文件能取画面（流媒体、播放列表、蓝光分集不行）',
        );
      }
      if (!await videoPathFileExists(videoPath)) {
        throw CtlFailure.notFound('视频文件不在：$videoPath');
      }
      final int? durationMs = await probeDurationMs(videoPath);
      if (durationMs == null || durationMs <= 0) {
        throw const CtlFailure(422, 'duration_unknown', '读不出视频时长');
      }
      if (atMs >= durationMs) {
        throw CtlFailure.badRequest(
          '${VideoCoverOps.atMs.name} 超出视频时长（$atMs >= $durationMs 毫秒）',
        );
      }
      try {
        await grabVideoFrameAndApply<void>(
          videoPath: videoPath,
          atMs: atMs,
          grabFrame: grabFrame,
          apply: (String frame) async {
            final OpUndoReceipt? receipt = args.undoReceipt;
            if (receipt == null) {
              await MediaCoverService.applyVideoCoverManual(
                repo: repo,
                bookUid: uid,
                pickedPath: frame,
              );
              return;
            }
            receipt.data.addAll(
              await swapVideoCover(
                repo: repo,
                bookUid: uid,
                pickedPath: frame,
                backupDirectory: backupDirectory(),
              ),
            );
          },
        );
      } on VideoFrameGrabException {
        throw CtlFailure(422, 'frame_failed', '$atMs 毫秒处截不出画面');
      } on CoverImageInvalidException {
        throw CtlFailure(422, 'frame_failed', '$atMs 毫秒处截出的画面不完整');
      } on VideoScrapeMaintenanceActiveError catch (e) {
        throw CtlFailure.conflict('${e.message}，稍后再试');
      }
      return <String, Object?>{
        'uid': uid,
        'title': row.title,
        'atMs': atMs,
        'durationMs': durationMs,
      };
    },
    undo: opCustomUndo(
      ownedFields: const <String>{'cover'},
      payloadOf: (CtlCall call, Map<String, Object?> before, Object? result) =>
          <String, Object?>{...?call.undoReceipt?.data},
      describe: (Map<String, Object?> payload) => '${payload['bookUid']}',
      restore: ConditionalRestore((
        Map<String, Object?> payload,
        Set<String> fields,
      ) async {
        try {
          return switch (await revertVideoCoverSwap(
            repo: VideoBookRepository(database()),
            receipt: payload,
          )) {
            VideoCoverRevert.done => const OpUndoOutcome.done(),
            VideoCoverRevert.superseded => const OpUndoOutcome.superseded(
              '封面之后又换过，没有放回',
            ),
            VideoCoverRevert.backupMissing => const OpUndoOutcome.failed(
              '旧封面的备份已不在，没有放回',
            ),
          };
        } on FormatException {
          return const OpUndoOutcome.failed('撤销载荷不完整');
        } on VideoScrapeMaintenanceActiveError catch (e) {
          return OpUndoOutcome.failed('${e.message}，稍后再试');
        }
      }),
    ),
  ),
];
