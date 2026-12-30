/// 来源文件夹里「用户从库里移除了」的条目：列出与恢复（反馈 XuYRmdvJOi）。
///
/// 用户从库里移除、文件还留在来源文件夹的书 / 漫画 / 有声书 / 视频 / 游戏，扫描不再自动加
/// 回来；这两个操作与来源页「已移除的条目」是同一份数据。恢复只撤掉标记，条目在下一次扫描
/// 那个来源时加回来。
///
/// 挂在两个宿主上（[LibraryRemovedOpMount]），实现只有一份：engine
/// `packages/fushi_engine/lib/media/source_library/source_dismissal_ops.dart`。两个面路由同形，
/// 只有操作 id 不同（服务端目录一律带 `server.` 前缀）；参数对象共用。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class LibraryRemovedOps {
  static const String listPattern = '/api/admin/library/removed';
  static const String restorePattern = '/api/admin/library/removed/restore';

  static const OpParam listSource = OpParam.integer(
    'source',
    description:
        'Only this library source (its `source` id in the result). Omit for '
        'all sources.',
    min: 1,
  );

  static const OpParam restoreSource = OpParam.integer(
    'source',
    description: 'Library source id, as `source` in the removed-item list.',
    required: true,
    min: 1,
  );

  static const OpParam restoreEntries = OpParam.stringList(
    'entries',
    description:
        'What to restore: `entries` of the listed items. Give every entry of an '
        'item to restore it whole.',
    required: true,
  );

  static const List<OpParam> listParams = <OpParam>[listSource];
  static const List<OpParam> restoreParams = <OpParam>[
    restoreSource,
    restoreEntries,
  ];

  static const OpSpec list = OpSpec(
    id: 'library.removed.list',
    method: 'GET',
    pattern: listPattern,
    summary:
        'List items the user removed from the library whose files are still in '
        'a library source folder. Scans skip them until they are restored. '
        'Items in private sources are not listed, only counted.',
    params: listParams,
  );

  static const OpSpec restore = OpSpec(
    id: 'library.removed.restore',
    method: 'POST',
    pattern: restorePattern,
    summary:
        'Let scans add removed items back to the library. Only clears the '
        '"removed" mark: scan the source afterwards to import them. Reading '
        'progress and other records of the removed entry do not come back. '
        'Undo marks them removed again unless they were already re-imported.',
    risk: OpRisk.write,
    params: restoreParams,
  );
}

/// 无头服务端 admin 上的同一对操作。
abstract final class ServerLibraryRemovedOps {
  static const OpSpec list = OpSpec(
    id: 'server.library.removed.list',
    method: 'GET',
    pattern: LibraryRemovedOps.listPattern,
    summary:
        'List items deleted from the server library (here or from a paired '
        'device) whose files are still in a library root. Scans skip them '
        'until they are restored. Items in private sources are not listed, '
        'only counted.',
    params: LibraryRemovedOps.listParams,
  );

  static const OpSpec restore = OpSpec(
    id: 'server.library.removed.restore',
    method: 'POST',
    pattern: LibraryRemovedOps.restorePattern,
    summary:
        'Let server scans add removed items back to the library. Only clears '
        'the "removed" mark: run server.scan afterwards to import them. '
        'Reading progress of the removed entry does not come back. Undo marks '
        'them removed again unless they were already re-imported.',
    risk: OpRisk.write,
    params: LibraryRemovedOps.restoreParams,
  );
}

/// 一个挂载面上的声明。
final class LibraryRemovedOpMount {
  const LibraryRemovedOpMount._({required this.list, required this.restore});

  /// app 控制通道。
  static const LibraryRemovedOpMount app = LibraryRemovedOpMount._(
    list: LibraryRemovedOps.list,
    restore: LibraryRemovedOps.restore,
  );

  /// 无头服务端 admin。
  static const LibraryRemovedOpMount server = LibraryRemovedOpMount._(
    list: ServerLibraryRemovedOps.list,
    restore: ServerLibraryRemovedOps.restore,
  );

  final OpSpec list;
  final OpSpec restore;
}
