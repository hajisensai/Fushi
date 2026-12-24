/// 还原整机备份时换数据目录的那一段：一串带记录的搬移，进程内失败或中途被杀都能整串撤回。
///
/// 暂存目录 `<data_dir>/restore-staging/`（[ServerStorageArea.restoreStaging]）里有两样：
/// `data/` 是解出来的新数据，`journal.jsonl` 是记录——第一行是头，之后每次搬移**动手之前**
/// 落一行 `{from,to}`（相对暂存目录，数据目录挪了位置也认得），全部换完落一行 `{committed:true}`。
///
/// 撤回只认磁盘现状，不靠「做完了」的标记：落记录前先确认 `to` 不存在，所以 `to` 存在就是那一次
/// 搬移已经做完（改名是原子的；跨卷时先拷到 [_partSuffix]，见 [_copyAcross]）。跨卷搬走的原件改名留在
/// 旁边（[_trashSuffix]），[ServerRestoreSwap.commit] 之后才删：撤回只是把它改回来，不用再拷一遍，也
/// 不会因为哪里删不掉而卡住。从最后一条往回撤，撤完一条就把那一行截掉（截短不要新空间，盘满时也撤得了）：撤回自己中途被杀，
/// 下次接着撤剩下的——原位已经放回旧数据的那几条不能再看一遍，会被当成「搬移做完了」。
///
/// 自己的搬移从不会让 `from` 与 `to` 同时在。中断之后两边都在 = 别的程序（比如旧版服务端）已经在原位
/// 建了新东西：分不清该留哪份，一份都不删，报错让人处理。
///
/// 暂存目录里没有记录 = 不是本程序建的：不动它，还原直接拒绝。有记录却认不出（更新版本写的）同样不动，
/// 报错。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_core/storage/long_path_tree.dart' show listTreeSync;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;

const String _journalName = 'journal.jsonl';
const String _journalFormat = 'fushi_server_restore';

/// 跨卷搬移的中间名：`<目的>` 旁边还没拷完（或撤回时作废）的副本、`<来源>` 旁边已经拷走待删的原件。
const String _partSuffix = '.fushi-restore-part';
const String _trashSuffix = '.fushi-restore-trash';

/// [ServerRestoreSwap.isMountPoint] 试挪用的临时目录名。
const String _probeName = '.fushi-restore-probe';

/// 仅供测试：每次改名之前先叫它，抛错就当系统不让改（测试机上造不出第二个卷和挂载点）。
void Function(String from, String to)? debugBeforeServerRestoreRename;

Future<void> _rename(String from, String to) async {
  debugBeforeServerRestoreRename?.call(from, to);
  await _entity(from).rename(to);
}

/// [path] 自己（不跟链接）在不在。
bool _exists(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) !=
    FileSystemEntityType.notFound;

bool _isEmptyDirectory(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.directory &&
    Directory(path).listSync().isEmpty;

/// [path] 对应的实体；链接就是链接本身，不当成它指向的东西。
FileSystemEntity _entity(String path) =>
    switch (FileSystemEntity.typeSync(path, followLinks: false)) {
      FileSystemEntityType.directory => Directory(path),
      FileSystemEntityType.link => Link(path),
      _ => File(path),
    };

/// 进行中的一次还原。
class ServerRestoreSwap {
  ServerRestoreSwap._(this.dataDir, this.previousPath, this._journal);

  /// 建暂存目录并开始记录；旧数据挪进 `pre-restore/<stamp>/`（同一秒已有就加 `-2`、`-3`……）。
  static ServerRestoreSwap begin(String dataDir, String stamp) {
    final Directory staging = _staging(dataDir);
    // 空目录：上次收尾删完了内容、没来得及删它自己。
    if (_exists(staging.path) && !_isEmptyDirectory(staging.path)) {
      throw FileSystemException(
        tr('还原要用的位置已被占用', 'The location needed by the restore is taken'),
        staging.path,
      );
    }
    final String all = ServerStorageArea.preRestore.pathUnder(dataDir);
    String name = stamp;
    for (int i = 2; _exists(p.join(all, name)); i++) {
      name = '$stamp-$i';
    }
    staging.createSync(recursive: true);
    final ServerRestoreSwap swap = ServerRestoreSwap._(
      dataDir,
      p.join(all, name),
      File(p.join(staging.path, _journalName)),
    );
    swap._append(<String, Object?>{'format': _journalFormat, 'stamp': name});
    return swap;
  }

  final String dataDir;

  /// 旧数据挪到这里（第一次往里搬时才建）。
  final String previousPath;
  final File _journal;

  static Directory _staging(String dataDir) =>
      Directory(ServerStorageArea.restoreStaging.pathUnder(dataDir));

  String get stagingPath => _journal.parent.path;

  /// 解出来的新数据的根（与数据目录同布局）。
  String get stagedData => p.join(stagingPath, 'data');

  void _append(Map<String, Object?> line) {
    final RandomAccessFile out = _journal.openSync(
      mode: FileMode.writeOnlyAppend,
    );
    try {
      out
        ..writeStringSync('${jsonEncode(line)}\n')
        ..flushSync();
    } finally {
      out.closeSync();
    }
  }

  /// 把 [from] 搬到 [to]（都在数据目录里；[to] 必须还不存在）。
  Future<void> move(String from, String to) async {
    if (_exists(to)) {
      throw FileSystemException(tr('目标已存在', 'Target already exists'), to);
    }
    _append(<String, Object?>{'from': _relative(from), 'to': _relative(to)});
    await Directory(p.dirname(to)).create(recursive: true);
    try {
      await _rename(from, to);
    } on FileSystemException catch (e) {
      if (!_isCrossDevice(e)) rethrow;
      await _copyAcross(from, to);
    }
  }

  /// 把 [from] 拷一份到暂存里的 [to]，原件不动。不落记录：撤回时副本随暂存一起删。
  Future<void> copyIntoStaging(String from, String to) async {
    await Directory(p.dirname(to)).create(recursive: true);
    await _copy(from, to);
  }

  /// 真实目录 [path] 自己是不是挂载点：试着挪进旁边的临时目录再挪回来，挂载点挪不动。
  ///
  /// 要换个上级目录才试得出来：macOS 上挂载点在原来的上级目录里改名是改得了的。
  Future<bool> isMountPoint(String path) async {
    final int undone = _journal.lengthSync();
    final Directory probe = Directory(p.join(p.dirname(path), _probeName));
    final String to = p.join(probe.path, p.basename(path));
    if (_exists(to)) {
      throw FileSystemException(tr('目标已存在', 'Target already exists'), to);
    }
    // 照样落记录：挪走之后、挪回来之前被杀，由收尾挪回来。
    _append(<String, Object?>{'from': _relative(path), 'to': _relative(to)});
    try {
      await probe.create();
      await _rename(path, to);
      await _rename(to, path);
      return false;
    } on FileSystemException catch (e) {
      if (!_isCrossDevice(e) && !_isBusy(e)) rethrow;
      return true;
    } finally {
      if (!_exists(to)) {
        await _removeProbe(to);
        _truncate(undone);
      }
    }
  }

  String _relative(String path) =>
      p.split(p.relative(path, from: stagingPath)).join('/');

  /// 全部换完：从这一刻起不再撤回。
  void commit() => _append(<String, Object?>{'committed': true});

  /// [commit] 之后删掉跨卷搬走的原件、清掉暂存；清不干净不算还原失败，下次
  /// [recoverInterruptedServerRestore] 再清。删不掉的原件只记日志：副本早已就位。
  Future<void> cleanUp() async {
    for (final ({String from, String to, int offset}) op in _readOps()) {
      final String trash = '${op.from}$_trashSuffix';
      try {
        await _delete(trash);
      } on FileSystemException catch (e) {
        engineLog.logDiagnostic(
          'ServerRestoreSwap',
          'left over after the restore, delete it yourself: $trash ($e)',
        );
      }
    }
    try {
      await _discard();
    } on FileSystemException {
      // 见上。
    }
  }

  /// 撤回全部搬移，回到 [begin] 之前。自己失败时记录还在，下次 [recoverInterruptedServerRestore]
  /// 接着撤。
  Future<void> rollback() async {
    for (final ({String from, String to, int offset}) op
        in _readOps().reversed) {
      await _undo(op.from, op.to);
      _truncate(op.offset);
    }
    final Directory previous = Directory(previousPath);
    // 旧数据都搬回去了，只会剩下为它们建的空上级目录；还有别的就留着。
    if (previous.existsSync() &&
        !listTreeSync(
          previous.path,
        ).any((FileSystemEntity e) => e is! Directory)) {
      await previous.delete(recursive: true);
    }
    final Directory all = previous.parent;
    if (all.existsSync() && all.listSync().isEmpty) await all.delete();
    await _discard();
  }

  /// 记录最后删：先删它的话，剩下的暂存目录就认不出是谁的了。
  Future<void> _discard() async {
    await _delete(stagedData);
    await _journal.delete();
    if (_isEmptyDirectory(stagingPath)) await _delete(stagingPath);
  }

  /// 记录里的搬移，带那一行在文件里的起点。最后一行可能只写了一半（写到一半断电），那次搬移还没
  /// 动手，不算。
  List<({String from, String to, int offset})> _readOps() {
    final List<({String from, String to, int offset})> ops =
        <({String from, String to, int offset})>[];
    int offset = 0;
    for (final String line in _journal.readAsStringSync().split('\n')) {
      if (_tryDecode(line) case {
        'from': final String from,
        'to': final String to,
      }) {
        ops.add((from: _absolute(from), to: _absolute(to), offset: offset));
      }
      offset += utf8.encode(line).length + 1;
    }
    return ops;
  }

  void _truncate(int length) {
    final RandomAccessFile out = _journal.openSync(
      mode: FileMode.writeOnlyAppend,
    );
    try {
      out
        ..truncateSync(length)
        ..flushSync();
    } finally {
      out.closeSync();
    }
  }

  String _absolute(String relative) =>
      p.normalize(p.joinAll(<String>[stagingPath, ...relative.split('/')]));
}

Object? _tryDecode(String line) {
  try {
    return jsonDecode(line);
  } on FormatException {
    return null;
  }
}

/// 上一次还原没走完（进程被杀、断电、撤回时又出错）就收尾：没换完的整串撤回，已经换完的只清暂存。
/// 返回是否撤回了一次还原。调用方持有数据目录锁，且还没碰数据目录里的任何东西。
///
/// 撤不回去原样抛出（记录留着）：数据目录只换了一半，不能当正常数据目录打开。
Future<bool> recoverInterruptedServerRestore(String dataDir) async {
  final File journal = File(
    p.join(ServerRestoreSwap._staging(dataDir).path, _journalName),
  );
  if (!journal.existsSync()) return false;
  final List<Object?> lines = journal
      .readAsLinesSync()
      .map(_tryDecode)
      .toList();
  if (lines.length <= 1 && lines.firstOrNull == null) {
    // 头都没写完：暂存里还什么都没有。
    await journal.delete();
    return false;
  }
  if (lines.first case {
    'format': _journalFormat,
    'stamp': final String stamp,
  } when p.basename(stamp) == stamp) {
    final ServerRestoreSwap swap = ServerRestoreSwap._(
      dataDir,
      p.join(ServerStorageArea.preRestore.pathUnder(dataDir), stamp),
      journal,
    );
    if (lines.any((Object? l) => l is Map && l['committed'] == true)) {
      await swap.cleanUp();
      return false;
    }
    await swap.rollback();
    return true;
  }
  throw FileSystemException(
    tr('认不出还原记录', 'Unrecognized restore journal'),
    journal.path,
  );
}

/// 撤回一次 `from` → `to`；断在哪一步都能从头再来一遍。
Future<void> _undo(String from, String to) async {
  final String part = '$to$_partSuffix';
  final String trash = '$from$_trashSuffix';
  if (_exists(trash)) {
    // 跨卷：原件完整地留在旁边，改回名字就行，副本作废。
    if (_exists(from)) throw _conflict(from, trash);
    if (_exists(to)) {
      await _delete(part);
      await _rename(to, part);
    }
    await _rename(trash, from);
  } else if (_exists(to)) {
    if (_exists(from)) throw _conflict(from, to);
    await Directory(p.dirname(from)).create(recursive: true);
    await _rename(to, from);
  } // 否则没做，或者已经撤过。
  try {
    await _delete(part);
  } on FileSystemException {
    // 多出来的一份副本，删不掉不该挡住撤回。
  }
  await _removeProbe(to);
}

/// [to] 是 [ServerRestoreSwap.isMountPoint] 试挪的去处时，删掉空下来的临时目录。
Future<void> _removeProbe(String to) async {
  final Directory probe = Directory(p.dirname(to));
  if (p.basename(probe.path) == _probeName && _isEmptyDirectory(probe.path)) {
    await probe.delete();
  }
}

FileSystemException _conflict(String a, String b) => FileSystemException(
  tr(
    '上次还原中断后这两处都有内容，分不清该留哪份；把不要的那份移走再重试',
    'After the interrupted restore both locations have content; move the unwanted one away and retry',
  ),
  '$a | $b',
);

/// 跨卷搬移（数据目录里有链接到、或挂载着别的盘的子目录）：拷过去，移开原件，副本就位。任何一刻
/// 中断都有一份完整的，且 [from] 与 [to] 不会同时在（[_undo] 靠这个判）。原件这里不删，见库注释。
Future<void> _copyAcross(String from, String to) async {
  final String part = '$to$_partSuffix';
  await _delete(part);
  await _copy(from, part);
  await _rename(from, '$from$_trashSuffix');
  await _rename(part, to);
}

/// rename 失败是不是「不在同一文件系统」：POSIX `EXDEV`（18）、Windows `ERROR_NOT_SAME_DEVICE`（17）。
bool _isCrossDevice(FileSystemException e) =>
    e.osError?.errorCode == (Platform.isWindows ? 17 : 18);

/// `EBUSY`（16）：Linux 上挪一个挂载点报这个。
bool _isBusy(FileSystemException e) =>
    !Platform.isWindows && e.osError?.errorCode == 16;

Future<void> _copy(String from, String to) async {
  switch (_entity(from)) {
    case final Link link:
      await Link(to).create(await link.target());
    case final Directory dir:
      await Directory(to).create();
      await for (final FileSystemEntity e in dir.list(followLinks: false)) {
        await _copy(e.path, p.join(to, p.basename(e.path)));
      }
    case final File file:
      // copy 保留权限位；修改时间另外带过去（受管文件账本按它认文件）。落盘之后才会移走原件。
      final File copied = await file.copy(to);
      await copied.setLastModified(await file.lastModified());
      final RandomAccessFile out = await copied.open(
        mode: FileMode.writeOnlyAppend,
      );
      try {
        await out.flush();
      } finally {
        await out.close();
      }
  }
}

Future<void> _delete(String path) async {
  if (_exists(path)) await _entity(path).delete(recursive: true);
}
