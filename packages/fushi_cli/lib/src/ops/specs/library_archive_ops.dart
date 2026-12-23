/// 视频「删除文件，保留记录与封面」（归档）与取消归档的操作声明（用户 2026-12-17）。实现在
/// app `fushi/lib/src/ops/ctl_library_archive_routes.dart`（`bind`，与视频页删除确认框
/// 「只删文件」、合集菜单「删除文件，保留记录」、详情页「取消归档」同一组方法），CLI 命令
/// `library archive` / `library unarchive` 在 `commands/library_commands.dart`，都引用这里的
/// 同一个对象。
///
/// 归档删的是用户磁盘上的原件，撤销不了，所以先确认；取消归档只清标记、不碰文件，可撤销
/// （撤销 = 把清掉的标记按原时刻放回，期间文件又回来了的不放）。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class LibraryArchiveOps {
  /// 路由根（与 `library` 命令组的其余路由同根）。
  static const String root = '/api/admin/library';

  static const OpParam keys = OpParam.stringList(
    'keys',
    description:
        'Video entries, as `video:<bookUid>` keys from `library ls`. Give keys, '
        'collections, or both.',
  );

  static const OpParam collections = OpParam.stringList(
    'collections',
    description:
        'Video collection ids (see `collection ls`): every video in the '
        'collection is included; the collection itself is kept.',
  );

  static const OpParam syncArchive = OpParam.boolean(
    'sync',
    description:
        'Also sync the archived mark to the other devices (default: this '
        'device only). Only the mark is synced: devices that still have the '
        'file keep showing and playing it, and no files are deleted there. '
        'Entries that were already archived get their mark synced too.',
  );

  static const OpParam syncUnarchive = OpParam.boolean(
    'sync',
    description:
        'Also clear the archived mark on the other devices (default: this '
        'device only).',
  );

  /// 删原件、留记录：用户磁盘上的文件删了就回不来。
  static const OpSpec archive = OpSpec(
    id: 'library.video.archive',
    method: 'POST',
    pattern: '$root/archive',
    summary:
        'Delete the video files on this device but keep the entries as a '
        'keepsake ("delete files, keep record"): cover, metadata, watch '
        'history, statistics and collection membership stay, and the entries '
        'are marked archived (shown as Archived, not as missing; rescans and '
        'cleanups leave them alone). Subtitle files next to the videos are '
        'deleted too; files still used by another entry are kept and that '
        'entry is not archived. For Blu-ray / DVD folders only the video '
        'streams are deleted (BDMV/STREAM m2ts and ssif, VIDEO_TS VOB); the '
        'other disc files and any CDs, scans or subtitles next to the disc '
        'stay. A disc image (.iso) is deleted as a whole. Titles of one disc '
        'share its streams, so a disc is archived only when every entry on it '
        'that is not archived yet is given (extras too, which are not in the '
        'disc collection). Entries the music library still uses (tracks '
        'imported from the disc, or a file or episode bound as a music video) '
        'are not touched either. `inUse` lists every entry left alone this way '
        'and what uses it. '
        'Remote streams cannot be archived. The files cannot be restored.',
    risk: OpRisk.irreversible,
    deletes: true,
    params: <OpParam>[keys, collections, syncArchive],
  );

  /// 只清标记，不碰文件。
  static const OpSpec unarchive = OpSpec(
    id: 'library.video.unarchive',
    method: 'POST',
    pattern: '$root/unarchive',
    summary:
        'Clear the archived mark of video entries. Files are not touched: an '
        'entry whose file is still gone shows as missing again. (Importing or '
        'rescanning the file clears the mark by itself.) Undo marks them '
        'archived again.',
    risk: OpRisk.write,
    params: <OpParam>[keys, collections, syncUnarchive],
  );
}
