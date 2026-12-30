import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart'
    show copyFileToDisk, systemTempRootDirectory, runIsolateWithRoots;
import 'package:fushi_engine/platform/windows_posix_rename.dart';
import 'package:path/path.dart' as p;

/// 本 isolate 的临时文件名标签：`pid` 区分进程，随机数区分同一进程里的各个
/// isolate（顶层变量每个 isolate 各有一份，单靠计数器跨 isolate 会重名）。
final String _temporaryTag =
    '$pid-${Random.secure().nextInt(1 << 32).toRadixString(16)}';

/// 本 isolate 内的写入序号，与 [_temporaryTag] 合起来让每次写入的临时文件名唯一。
int _temporarySequence = 0;

/// 一次写入用的临时文件：与 [target] 同目录（rename 不跨卷），每次调用给出一个
/// 新名字，以 `.tmp` 结尾。
File temporaryFileForAtomicWrite(File target) =>
    File('${target.path}.$_temporaryTag-${_temporarySequence++}.tmp');

/// 原子写文本文件：先写同目录的临时文件（落盘 flush），再 rename **直接覆盖**
/// [target]。读者要么看到旧文件、要么看到完整的新文件。
///
/// **绝不先删 [target] 再 rename**：删除与 rename 之间目标完全不存在，进程崩在
/// 这个窗口里旧内容就丢了。`File.rename` 在 Windows 与 POSIX 上都能覆盖已存在的
/// 目标，那一步既危险又多余。
///
/// 临时文件每次写入一个唯一名（[temporaryFileForAtomicWrite]），不是
/// `<target>.tmp` 这种 per-target 固定名：同一 [target] 可以有并发写者（漫画
/// OCR 的整卷任务与页级会话各在自己的 isolate 里写同一页的缓存，取消后还在
/// 收尾的旧任务与新任务也会撞同一页）。固定名下两个写者共用一个临时文件，一个
/// 写到一半、另一个 rename，目标就成了半截 JSON；或者一个 rename 走了文件，
/// 另一个的 rename 找不到源而失败（BUG-4801）。唯一名下各写各的，后 rename 的
/// 覆盖先 rename 的，两份都是完整内容。
///
/// 「替换目标」这一步同一目标同一时刻只有一个写者在做（[_replaceTarget]）：
/// Windows 上两个 rename 同时替换同一个目标时，`MoveFileEx` 会让其中一个以
/// 「拒绝访问」失败（POSIX 的 rename 可以并发）。并发的写者因此排队替换、全部
/// 成功，最后替换的那份留在目标上。
///
/// Windows 上替换用 POSIX 语义的 rename（[renameReplacingWithPosixSemantics]）：
/// 经典替换（`File.rename` / `MoveFileEx`）在目标还有**任何**打开着的句柄时都
/// 「拒绝访问」，连 `existsSync` / `stat` 在内核里那一下短暂打开、杀软 / 索引器
/// 扫刚落盘的文件都算（BUG-5651）；POSIX 语义下带 `FILE_SHARE_DELETE` 的句柄不再
/// 挡替换，杀软按文件 ID 打开的句柄也不挡（BUG-6407）。文件系统不支持时（FAT /
/// exFAT、部分网络盘）退回经典替换。
///
/// 别人正把 [target] 打开着读（`dart:io` 打开文件不带 `FILE_SHARE_DELETE`）时，
/// 两种语义的 rename 都会失败。与写者并发的读者用
/// [readAtomicallyWrittenTextFile] / [readAtomicallyWrittenTextFileIfExists] 读，
/// 它们与这里的替换互斥；读者也不要在锁外先 `exists` 再读（退回经典替换的文件
/// 系统上那一下探测同样会让替换失败），不存在由 `...IfExists` 在锁里判。
///
/// 写入或 rename 失败时删掉本次的临时文件再把原错误抛出去（唯一名不会被下一次
/// 写入覆盖，不删就一直留在盘上）。抛出去的始终是写入 / rename 的那个错误：
/// 临时文件删不掉时留在盘上，不让清理的错误顶掉它。进程在写入中途被杀时也会
/// 留下一个 `.tmp`，它不会被当成目标读到。
///
/// 这是最底层的一层，只管「文本怎么落盘」；带业务合并语义的写入（例如书根
/// `manga.json` 的 PDF 文字层合并）在各自的上层做，不要塞进这里。
Future<void> writeTextFileAtomically(File target, String content) =>
    _writeAtomically(
      target,
      (File temporary) => temporary.writeAsString(content, flush: true),
    );

/// [writeTextFileAtomically] 的字节版：内容已经编好时用，省一次编码。
Future<void> writeBytesAtomically(File target, Uint8List content) =>
    _writeAtomically(
      target,
      (File temporary) => temporary.writeAsBytes(content, flush: true),
    );

/// 由 [write] 把内容写进临时文件（下载、流式写等不能整份进内存的），写完才换到 [target]
/// 上：[write] 抛错、进程中途被杀时 [target] 保持原样，不会是半截文件。
Future<void> writeFileAtomically(
  File target,
  Future<void> Function(File temporary) write,
) => _writeAtomically(target, write);

/// 把 [source] 拷成 [target]，与 [writeFileAtomically] 同一语义（跨卷搬大文件用）。
/// 换上之前内容已落盘，返回后调用方可以删 [source]。
Future<void> copyFileAtomically(File source, File target) => _writeAtomically(
  target,
  (File temporary) => copyFileToDisk(source, temporary.path),
);

Future<void> _writeAtomically(
  File target,
  Future<void> Function(File temporary) write,
) async {
  await target.parent.create(recursive: true);
  final File temporary = temporaryFileForAtomicWrite(target);
  try {
    await write(temporary);
    await _replaceTarget(temporary, target);
  } on Object {
    _discardTemporary(temporary);
    rethrow;
  }
}

/// 把已经写好的 [prepared]（与 [target] 同卷）原子换到 [target] 上，不经过「目标不
/// 存在」的状态。给二进制文件 / 一批文件先整体备好再逐个替换的调用方用；替换语义与
/// [writeTextFileAtomically] 完全相同。失败时抛出，[prepared] 留在原处由调用方处理。
Future<void> replaceFileAtomically(File prepared, File target) =>
    _replaceTarget(prepared, target);

/// [replaceFileAtomically] 的同步版，给本来就在后台 isolate 里同步跑的落盘用（逐条解压、
/// EPUB 插图表缓存）。
/// 不取写者 / 读者之间的锁：调用方保证 [target] 没有别的写者。会阻塞所在 isolate。
void replaceFileAtomicallySync(File prepared, File target) {
  if (Platform.isWindows &&
      target.existsSync() &&
      renameReplacingWithPosixSemantics(prepared.path, target.path)) {
    return;
  }
  prepared.renameSync(target.path);
}

/// 删掉一次失败写入留下的临时文件。
///
/// 删不掉就留着（Windows 上杀软 / 索引器正拿着刚写完的文件时会这样）：调用方要
/// 看到的是写入 / rename 为什么失败，这里再抛就把那个错误顶掉了。留下的文件以
/// `.tmp` 结尾，不会被当成目标读到。
void _discardTemporary(File temporary) {
  try {
    if (temporary.existsSync()) temporary.deleteSync();
  } on FileSystemException {
    // 见上：清理失败不改变这次写入的结局。
  }
}

/// 读一个由 [writeTextFileAtomically] 写的文本文件。
///
/// POSIX 上就是 `readAsString`。Windows 上 `dart:io` 打开文件不带
/// `FILE_SHARE_DELETE`，读者把 [target] 打开着的那一小段时间里，写者的 rename
/// 会以「拒绝访问」失败（BUG-4801）。所以读者在打开之前先取与写者同一个字节上的
/// **共享**锁（见 [_withWindowsTargetLock]）：写者拿着独占锁做 rename 时没有读者
/// 开着目标，读者之间互不排斥。
///
/// 与并发写者共用同一个目标的读者都要走这里（漫画 OCR 的逐页缓存）。不走这里
/// 直接 `readAsString` 的读者仍会让同一刻的写入失败。
///
/// [target] 不存在等读取错误原样抛出，调用方自己决定怎么处理；「不存在就当没有」
/// 用 [readAtomicallyWrittenTextFileIfExists]，别在锁外先 `exists`。
Future<String> readAtomicallyWrittenTextFile(File target) =>
    _readLocked<String>(target, target.readAsString);

/// [readAtomicallyWrittenTextFile] 的字节版。
Future<Uint8List> readAtomicallyWrittenBytes(File target) =>
    _readLocked<Uint8List>(target, target.readAsBytes);

/// [readAtomicallyWrittenBytes]，[target] 不存在时返回 null。
Future<Uint8List?> readAtomicallyWrittenBytesIfExists(File target) async {
  try {
    return await readAtomicallyWrittenBytes(target);
  } on PathNotFoundException {
    return null;
  }
}

Future<T> _readLocked<T>(File target, Future<T> Function() read) =>
    Platform.isWindows
    ? _withWindowsTargetLock<T>(target, FileLock.blockingShared, read)
    : read();

/// 与 [readAtomicallyWrittenTextFile] 相同，[target] 不存在时返回 null；给了
/// [maxBytes] 时文件比它大也返回 null（不读内容）。
///
/// 「在不在」「多大」都由锁里那次打开判定，不在锁外先 `exists` / `stat` /
/// `length`：那一下探测在 Windows 上会短暂打开目标，退回经典替换的文件系统上会让
/// 同一刻的替换「拒绝访问」（BUG-5651），而且探完到真读之间目标也可能变。
Future<String?> readAtomicallyWrittenTextFileIfExists(
  File target, {
  int? maxBytes,
}) async {
  try {
    return await _readLocked<String?>(
      target,
      () => _readTextAtMost(target, maxBytes),
    );
  } on PathNotFoundException {
    return null;
  }
}

/// 打开 [target] 一次：长度超过 [maxBytes] 返回 null，否则按 UTF-8 读出全部内容
/// （与 `File.readAsString` 同一解码）。
Future<String?> _readTextAtMost(File target, int? maxBytes) async {
  if (maxBytes == null) return target.readAsString();
  final RandomAccessFile file = await target.open();
  try {
    final int length = await file.length();
    if (length > maxBytes) return null;
    return utf8.decode(await file.read(length));
  } finally {
    await file.close();
  }
}

/// 把写好的 [temporary] rename 到 [target] 上。
///
/// POSIX 的 rename 原子、可并发，直接做。Windows 上用 POSIX 语义的替换
/// （[renameReplacingWithPosixSemantics]，目标上带 `FILE_SHARE_DELETE` 的句柄——
/// 元数据探测、杀软、索引器——不再挡它，BUG-5651）；文件系统不支持时退回经典
/// 替换。两种都挡不住不带 `FILE_SHARE_DELETE` 的读者，经典替换下并发替换同一个
/// 目标还会有一个「拒绝访问」（BUG-4801），所以同一目标的替换在
/// [_withWindowsTargetLock] 的独占锁里做，锁里只有 rename。
Future<void> _replaceTarget(File temporary, File target) {
  if (!Platform.isWindows) {
    return temporary.rename(target.path);
  }
  return _withWindowsTargetLock<void>(
    target,
    FileLock.blockingExclusive,
    () async {
      // 原生改名是同步调用，放到一次性的后台 isolate 里做：网络盘上一次改名可能
      // 要几十毫秒以上，不能卡住调用方的事件循环（app 的 UI isolate 也会写）。
      // 锁是 LockFileEx 字节锁、按句柄算，句柄留在本 isolate、锁一直拿着，
      // 改名在别的 isolate 里做不影响互斥。
      if (await _renameOffIsolate(temporary.path, target.path)) return;
      await temporary.rename(target.path);
    },
  );
}

/// 在一次性的后台 isolate 里做 [renameReplacingWithPosixSemantics]。顶层函数：
/// 发给 isolate 的闭包只捕获两个路径字符串。
Future<bool> _renameOffIsolate(String source, String target) =>
    runIsolateWithRoots<bool>(
      () => renameReplacingWithPosixSemantics(source, target),
      debugName: 'atomic-write-rename',
    );

/// Windows 上拿着 [target] 对应的锁做 [action]（写者 = 独占锁里 rename，读者 =
/// 共享锁里读）。
///
/// 写者与读者分散在不同的 isolate（整卷任务与页级会话）甚至不同进程里，Dart 层
/// 的队列够不着，只能用操作系统的锁：
///
/// - 锁是 [_windowsReplaceLockFile] 上按目标路径哈希出来的一个字节的区间锁
///   （`LockFileEx`，阻塞等待）。它按句柄算，同进程的不同 isolate、不同进程都
///   互斥；不同目标落在不同字节上互不相干（哈希撞上只是多排一次队）。
/// - 持有者崩溃或被杀时句柄随进程关闭，系统自动放锁，不会留下死锁；锁文件
///   始终是 0 字节、整个系统一份、放在系统临时目录里，目标所在的目录不多出
///   任何文件。
/// - 本 isolate 内同一个字节上的请求先在 [_windowsTargetQueues] 里排队（读者
///   也排）：交给 IO 线程去阻塞等锁的请求，等的一定是别的 isolate / 进程里的
///   持有者。不同目标各排各的，一个目标卡住（比如网络盘上的 rename 迟迟不
///   返回）不耽误别的目标。
/// - 同时在锁流程里的请求不超过 [kAtomicWriteMaxConcurrentLockSections] 个
///   （[_windowsLockSectionSlots]）：`dart:io` 每个 isolate 的 IO 服务口有限，
///   阻塞等锁的请求各占一个；占满之后持锁者自己的 rename / 解锁排在被占住的
///   口后面，就成了死锁。
///
/// 路径不同但指向同一个文件（junction / 符号链接 / 8.3 短名）的两个调用方算不到
/// 同一个字节上，互斥不了；同一份数据的读写者都从同一个根路径拼出目标，不会这样。
///
/// 锁文件由 [_openWindowsReplaceLockFile] 打开：它正被别人删掉的那一刻打不开，
/// 那里等删除过去再开（BUG-5620）。
///
/// 系统临时目录不存在或不可写时锁文件打不开，这里抛 [FileSystemException]：
/// Windows 上的原子写与配套的读都依赖 `%TEMP%` 可用（BUG-4801 备注）。
Future<T> _withWindowsTargetLock<T>(
  File target,
  FileLock mode,
  Future<T> Function() action,
) async {
  final int offset = replaceLockOffsetForTarget(target);
  final Future<void>? previous = _windowsTargetQueues[offset];
  final Completer<void> done = Completer<void>();
  final Future<void> tail = done.future;
  _windowsTargetQueues[offset] = tail;
  try {
    if (previous != null) await previous;
    await _windowsLockSectionSlots.acquire();
    try {
      final RandomAccessFile lock = await _openWindowsReplaceLockFile();
      try {
        await lock.lock(mode, offset, offset + 1);
        try {
          return await action();
        } finally {
          await lock.unlock(offset, offset + 1);
        }
      } finally {
        await lock.close();
      }
    } finally {
      _windowsLockSectionSlots.release();
    }
  } finally {
    if (identical(_windowsTargetQueues[offset], tail)) {
      _windowsTargetQueues.remove(offset);
    }
    done.complete();
  }
}

/// 本 isolate 内各目标（按锁字节偏移）排队的队尾，只在 Windows 上用，见
/// [_withWindowsTargetLock]。队尾只表示「前一个做完了」，前一个的成败由它自己的
/// 调用方拿到，不经这里传；一个偏移上没人排了就删掉这一项。
final Map<int, Future<void>> _windowsTargetQueues = <int, Future<void>>{};

/// 本 isolate 内同时处在锁流程里的请求数上限。`dart:io` 每个 isolate 最多 32 个
/// IO 服务口，留足余量给持锁者自己和别的文件操作。
const int kAtomicWriteMaxConcurrentLockSections = 8;

final _LockSectionSlots _windowsLockSectionSlots = _LockSectionSlots(
  kAtomicWriteMaxConcurrentLockSections,
);

/// 计数名额：先到先得，没有名额时按到达顺序等。
class _LockSectionSlots {
  _LockSectionSlots(this._free);

  int _free;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  Future<void> acquire() {
    if (_free > 0) {
      _free -= 1;
      return Future<void>.value();
    }
    final Completer<void> waiter = Completer<void>();
    _waiters.add(waiter);
    return waiter.future;
  }

  /// 有人在等就把名额直接交给队首，否则还回去。
  void release() {
    if (_waiters.isEmpty) {
      _free += 1;
    } else {
      _waiters.removeFirst().complete();
    }
  }
}

/// 打开 [_windowsReplaceLockFile]（不存在就建出来）。
///
/// 锁文件是整机共用的一个固定路径，放在系统临时目录里，随时可能被别的进程删掉
/// （临时目录清理工具；任何对它调 `DeleteFile` 的程序）。有人开着它的时候删不掉
/// ——`dart:io` 打开文件不带 `FILE_SHARE_DELETE`，删除方拿到「共享冲突」——所以
/// 锁不会被删成两份。但没人开着它的那一刻删除方得手，在它动手到收手之间来打开
/// 的人会失败（BUG-5620，本机四个进程循环开关、一个进程循环删，约 6% 的打开
/// 失败）：
///
/// - `ERROR_SHARING_VIOLATION`（32）：删除方为了删它开着一个带 `DELETE` 权限的
///   句柄，我们的打开不带 `FILE_SHARE_DELETE`，与它不相容；
/// - `ERROR_ACCESS_DENIED`（5）：删除方已经给文件打上删除标记、句柄还没关。
///   `DeleteFile` 的文档原话：文件在最后一个句柄关闭时才真正删除，在那之前对它
///   的 `CreateFile` 以 `ERROR_ACCESS_DENIED` 失败。
///
/// 这两种都是「这个名字正在被删」的过渡状态，删除方关句柄就结束，结束之后名字
/// 空出来、再开就是新建。系统不提供「等一个名字删完」的通知，等它过去的唯一办法
/// 是隔一会儿再开。这与后面阻塞等字节锁是同一件事——等别人把占着的东西放开
/// ——不是拿重试盖住一个会坏的操作：目标的临时文件早已写完，这里什么都还没做。
///
/// 同样的两个错误码也可能是长久的（`%TEMP%` 不可写、锁文件被设了拒绝访问的
/// ACL），从错误码上分不出来。所以只等 [kAtomicWriteLockFileOpenWaitLimit]，
/// 过了还打不开就把最后一次的错误原样抛出去；别的错误（目录不存在等）不等，
/// 立刻抛。
Future<RandomAccessFile> _openWindowsReplaceLockFile() async {
  final Stopwatch waited = Stopwatch()..start();
  Duration pause = const Duration(milliseconds: 1);
  while (true) {
    try {
      return await _windowsReplaceLockFile.open(mode: FileMode.append);
    } on FileSystemException catch (error) {
      if (!_isWindowsFileBeingDeleted(error) ||
          waited.elapsed >= kAtomicWriteLockFileOpenWaitLimit) {
        rethrow;
      }
    }
    await Future<void>.delayed(pause);
    if (pause < _kLockFileOpenMaxPause) pause *= 2;
  }
}

/// 打开失败是不是因为文件正在被别人删（见 [_openWindowsReplaceLockFile]）。
bool _isWindowsFileBeingDeleted(FileSystemException error) {
  final int? code = error.osError?.errorCode;
  return code == _kWindowsErrorAccessDenied ||
      code == _kWindowsErrorSharingViolation;
}

/// `ERROR_ACCESS_DENIED`。
const int _kWindowsErrorAccessDenied = 5;

/// `ERROR_SHARING_VIOLATION`。
const int _kWindowsErrorSharingViolation = 32;

/// 锁文件正在被删时最多等多久。删除方从动手到关句柄是连着的几个系统调用，正常
/// 是微秒级；留到秒级是给整机满载时被调度走的删除方，和跟着删除方一起开着它的
/// 杀软 / 索引器。
const Duration kAtomicWriteLockFileOpenWaitLimit = Duration(seconds: 5);

/// 两次打开之间的间隔从 1 毫秒起翻倍，到这个值为止。
const Duration _kLockFileOpenMaxPause = Duration(milliseconds: 64);

/// Windows 上读写互斥用的锁文件：操作系统临时目录（`%TEMP%`，按用户分）里固定的
/// 一个，内容永远为空（锁的是文件末尾之外的字节区间）。没人开着它时会被清理工具删掉，
/// 下次用到时重新建出来；正被删的那一刻怎么打开见 [_openWindowsReplaceLockFile]。
///
/// **落点是跨版本的互斥契约，不随专属临时根搬**：同一个用户同时开着的新旧版本进程
/// （升级途中没退的旧 fushi_server + 新 app）必须锁同一个文件，搬走的那一版与没搬的
/// 那一版之间互斥就失效了。它是 0 字节的锁，不是 Fushi 的临时数据，不进存储统计，
/// 旧残留清扫也不认它（不在登记表里）。
final File _windowsReplaceLockFile = File(
  p.join(systemTempRootDirectory().path, kAtomicWriteReplaceLockFileName),
);

/// [_windowsReplaceLockFile] 的文件名（冻结名）。
const String kAtomicWriteReplaceLockFileName = 'fushi-atomic-write.lock';

/// [target] 在锁文件上对应的字节偏移：规范化路径（Windows 上不分大小写）的
/// FNV-1a 32 位哈希。不用 `String.hashCode`——偏移要在不同进程、不同版本的
/// 运行时之间一致。
int replaceLockOffsetForTarget(File target) {
  int hash = 0x811c9dc5;
  for (final int byte in utf8.encode(p.canonicalize(target.path))) {
    hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
  }
  return hash;
}
