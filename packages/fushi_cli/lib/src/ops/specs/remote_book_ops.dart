/// 远端书库（互联对端 / 云盘书库）里列书、下载一本的操作声明。实现在 app
/// `fushi/lib/src/ops/ctl_remote_book_routes.dart`，CLI 命令在
/// `commands/remote_book_commands.dart`（`peer book-ls` / `peer book-download`），都引用
/// 这里的同一个对象。
///
/// 来源不按「哪台对端」分：本机同一时刻只连一台互联对端，加上云备份的书库，最多两个，
/// 用来源 id 区分（`interconnect` / `cloud:<后端>`）。书 id 是来源给的下载身份，云盘的是
/// 文件夹路径、可能带斜杠，所以放参数里、不放路径段。
///
/// 进度 / 等待 / 取消走通用任务操作（`fushi_cli task get|cancel`），不另设。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class RemoteBookOps {
  /// 路由根。
  static const String root = '/api/admin/peers/books';

  static const OpParam source = OpParam.entityRef(
    'source',
    description:
        'Source id from peer.book.list (interconnect = the connected Fushi '
        'peer, cloud:<backend> = the cloud backup library). Default: every '
        'source, the peer first.',
  );

  static const OpSpec list = OpSpec(
    id: 'peer.book.list',
    method: 'GET',
    pattern: root,
    summary:
        'List the books of the connected Fushi peer and of the cloud backup '
        'library, with the id peer.book.download takes, whether each can be '
        'downloaded, and the local book key when this device already has it. '
        'A source that cannot be reached is reported with its error; the '
        'others are still listed.',
    params: <OpParam>[source],
  );

  static const OpParam book = OpParam.entityRef(
    'id',
    description: 'Book id from peer.book.list.',
    required: true,
  );

  static const OpSpec download = OpSpec(
    id: 'peer.book.download',
    method: 'POST',
    pattern: '$root/download',
    summary:
        'Download one book from the connected Fushi peer or the cloud backup '
        'library into the local library, together with its audiobook, tags, '
        'title and reading progress when the source has them. Refused when '
        'this device already has the book. Undo deletes the book it added, '
        'unless the book was read or changed afterwards. Returns a task id.',
    risk: OpRisk.write,
    longRunning: true,
    params: <OpParam>[book, source],
  );
}
