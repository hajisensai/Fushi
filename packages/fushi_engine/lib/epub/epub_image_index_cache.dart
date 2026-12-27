import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show replaceFileAtomicallySync, temporaryFileForAtomicWrite;

/// 插图表的盘上缓存（BUG-3433）。
///
/// [EpubBook.images] 要把每一章 XHTML 整章解析一遍，长篇一次几百毫秒到秒级；歌词模式
/// 插图、阅读器插图册与书架插图库每次打开都要它。一本书导入后插图集合不变，所以算一次
/// 落盘，之后按章节文件指纹（大小 + 修改时间）判有效、直接读回。章节文件被换掉（在线小说
/// 占位页 → 正文）指纹随之变，自动重算。
///
/// 缓存放在 support 根下的独立目录，不放进书的解压目录：解压目录会被原样重打包成 .epub
/// 发给互联 / 云同步的对端、整树进备份，派生缓存不该混进书里。书挪了位置（换数据根）或
/// 缓存被清掉只是下次重算一次。删书时由 `EpubStorage.deleteBookDir` 经
/// [deleteEpubImageIndexCache] 一并删掉。
///
/// [EpubBook.images] 的扫描语义（字数口径、位置换算、`sharesLineWithText` 判据等）一旦
/// 改动，必须把 [kEpubImageIndexCacheVersion] 加一，否则旧缓存会继续顶替新结果。
///
/// 2：BUG-6206 起 `EpubImageRef.src` 是解码后的路径（[resolveImageHref] 在边界上解一次
/// `src` 里的转义），旧缓存里存的是未解码的原文。
const int kEpubImageIndexCacheVersion = 2;

/// 缓存目录里所有读 / 替换 / 删除共用的锁文件名（见 [_withCacheLock]）。
const String kEpubImageIndexLockFileName = '.lock';

/// [cacheDir] 里属于解压目录 [extractDir] 的插图表缓存文件（按规范化路径的 sha1 命名）。
File epubImageIndexCacheFile(Directory cacheDir, String extractDir) {
  final String key = sha1
      .convert(utf8.encode(p.canonicalize(extractDir)))
      .toString();
  return File(p.join(cacheDir.path, '$key.json'));
}

/// 生产路径：`<support>/epub_image_index/<sha1>.json`。读全局 [enginePaths]，只能在
/// 根 isolate 调用（后台 isolate 里装配点不在）。
///
/// 宿主没装配 [enginePaths]（纯 Dart 测试、只碰解压目录的调用方）时返回 null = 不缓存；
/// 装配了但取 support 根失败时经 [engineLog] 记下原因再返回 null（退回现算，不丢插图）。
Future<File?> epubImageIndexCacheFileFor(String extractDir) async {
  if (extractDir.isEmpty || enginePaths is UninstalledEnginePaths) return null;
  try {
    final Directory root = await enginePaths.supportRootDirectory();
    return epubImageIndexCacheFile(
      Directory(EngineStorageArea.epubImageIndex.pathUnder(root.path)),
      extractDir,
    );
  } on Object catch (error, stack) {
    engineLog.log('epubImageIndexCacheFileFor', error, stack);
    return null;
  }
}

/// 删掉解压目录 [extractDir] 对应的插图表缓存（删书时调用，见
/// `EpubStorage.deleteBookDir`）。缓存按解压目录路径命名，不删的话这份文件成孤儿，
/// 之后同一路径再导入别的书时只剩指纹一道防线。根 isolate 调用；失败经 [engineLog]
/// 记录、不向上抛——它是派生物，删书本身不能因它失败。
Future<void> deleteEpubImageIndexCache(String extractDir) async {
  final File? file = await epubImageIndexCacheFileFor(extractDir);
  if (file == null) return;
  try {
    // 后台 isolate 可能正开着它读；Windows 上开着的文件删不掉，与读者互斥。
    _withCacheLock(file, FileLock.blockingExclusive, file.deleteSync);
  } on PathNotFoundException {
    // 没有这本书的缓存（或整个缓存目录还没建）：没东西可删。
  } on Object catch (error, stack) {
    engineLog.log('deleteEpubImageIndexCache', error, stack);
  }
}

/// 写到一半的临时文件（[temporaryFileForAtomicWrite]）多久没动才算孤儿。正常一次写入是毫秒级；
/// 留足余量，免得清空时把别的 isolate 正在写的那份删掉。
const Duration kEpubImageIndexOrphanTmpAge = Duration(minutes: 10);

/// 缓存目录 [cacheDir] 的占用：缓存条目的个数与字节数。**不含锁文件**——它是缓存的
/// 互斥协议本身，不是一条缓存（见 [_withCacheDirLock]）。目录不存在 = 空。同步执行，
/// 供后台 isolate 调用。
({int count, int bytes}) measureEpubImageIndexCache(Directory indexDir) {
  // 量占用只经唯一的遍历实现（storage_tree_walk），这里只按条目判据筛。
  int count = 0;
  int bytes = 0;
  for (final StorageFileEntry file in treeFilesSync(indexDir.path)) {
    if (!_isCacheEntry(indexDir, file.path)) continue;
    count++;
    bytes += file.bytes;
  }
  return (count: count, bytes: bytes);
}

/// [clearEpubImageIndexCache] 的结果：删掉了几条、哪些没删掉（`路径: 原因`）。
class EpubImageIndexClearResult {
  const EpubImageIndexClearResult({
    required this.deleted,
    this.failures = const <String>[],
  });

  final int deleted;
  final List<String> failures;
}

/// 清空缓存目录 [cacheDir]——缓存所有者给存储页的删除原语。
///
/// 整个过程持目录的排他锁（[FileLock.blockingExclusive]）。Windows 上读者此刻手里没有
/// 开着的缓存文件，替换方也进不来，不会出现「开着的文件删不掉」；POSIX 上同进程的
/// isolate 不受这把锁约束，清空与读 / 写并行，靠文件系统语义保证正确
/// （见 [_withCacheDirLock]）。
/// **锁文件本身不删**：POSIX 上把它 unlink 掉，之后的写者拿到的是另一个 inode，与还握着
/// 旧锁的读者不再互斥。写到一半的临时文件只回收孤儿（[kEpubImageIndexOrphanTmpAge]）。
///
/// 删掉的只是派生缓存，下次读插图表时现算并写回。同步执行，供后台 isolate 调用。
EpubImageIndexClearResult clearEpubImageIndexCache(Directory indexDir) {
  if (!indexDir.existsSync()) {
    return const EpubImageIndexClearResult(deleted: 0);
  }
  return _withCacheDirLock(indexDir, FileLock.blockingExclusive, () {
    final DateTime orphanBefore = DateTime.now().subtract(
      kEpubImageIndexOrphanTmpAge,
    );
    int deleted = 0;
    final List<String> failures = <String>[];
    for (final File file in _cacheEntriesIn(indexDir)) {
      try {
        if (file.path.endsWith(_kTmpSuffix) &&
            file.statSync().modified.isAfter(orphanBefore)) {
          continue;
        }
        file.deleteSync();
        deleted++;
      } on FileSystemException catch (error) {
        failures.add('${file.path}: $error');
      }
    }
    return EpubImageIndexClearResult(deleted: deleted, failures: failures);
  });
}

const String _kTmpSuffix = '.tmp';

/// [cacheDir] 里属于缓存的文件：`<sha1>.json` 与写入用的临时文件。锁文件、以及目录里
/// 任何别的东西（不是本缓存写的）都不算。
List<File> _cacheEntriesIn(Directory indexDir) {
  if (!indexDir.existsSync()) return const <File>[];
  return <File>[
    for (final FileSystemEntity e in indexDir.listSync(followLinks: false))
      if (e is File && _isCacheEntry(indexDir, e.path)) e,
  ];
}

/// [path] 是 [indexDir] 里的一条缓存条目（直接子项、不是锁文件、`.json` 或临时文件）。
bool _isCacheEntry(Directory indexDir, String path) =>
    p.equals(p.dirname(path), indexDir.path) &&
    p.basename(path) != kEpubImageIndexLockFileName &&
    (path.endsWith('.json') || path.endsWith(_kTmpSuffix));

/// [book] 的章节文件指纹。任一章没有盘上文件（eager 章节：DB 回退、测试构造）时
/// 返回 null——无从判断是否过期，不缓存。
String? epubImageIndexFingerprint(EpubBook book) {
  final StringBuffer out = StringBuffer()
    ..write('v$kEpubImageIndexCacheVersion|')
    ..write(book.coverHref ?? '');
  for (final EpubChapter chapter in book.chapters) {
    final String? path = chapter.filePath;
    if (path == null) return null;
    final FileStat stat = FileStat.statSync(path);
    out
      ..write('|')
      ..write(chapter.href)
      ..write(':')
      ..write(stat.size)
      ..write(':')
      ..write(stat.modified.millisecondsSinceEpoch);
  }
  return out.toString();
}

/// 一次缓存读写里出的错。后台 isolate 没有装配 [engineLog]（那边写的是 stderr，等于
/// 丢掉），所以只把文字带回来，由根 isolate 经 [reportEpubImageIndexCacheFailures]
/// 记日志。只含字符串，跨 isolate 传递无顾虑。
class EpubImageIndexCacheFailure {
  const EpubImageIndexCacheFailure({
    required this.stage,
    required this.error,
    required this.stack,
  });

  /// `read` / `write` / `write.cleanup`。
  final String stage;
  final String error;
  final String stack;
}

/// [loadEpubImagesWithCache] 的结果：插图表 + 缓存读写失败（读失败已退回现算，写失败
/// 只是下次再算，都不影响 [images]，但必须让根 isolate 记下来）。
class EpubImageIndexLoad {
  const EpubImageIndexLoad({
    required this.images,
    this.failures = const <EpubImageIndexCacheFailure>[],
  });

  final List<EpubImageRef> images;
  final List<EpubImageIndexCacheFailure> failures;
}

/// 根 isolate 上把后台带回的缓存失败交给 [engineLog]。
void reportEpubImageIndexCacheFailures(
  String source,
  List<EpubImageIndexCacheFailure> failures,
) {
  for (final EpubImageIndexCacheFailure failure in failures) {
    engineLog.log(
      '$source.${failure.stage}',
      failure.error,
      failure.stack.isEmpty ? null : StackTrace.fromString(failure.stack),
    );
  }
}

/// 取 [book] 的插图表，优先读 [cacheFile]（指纹一致才用），否则扫描整本书并把结果写回
/// [cacheFile]。读到的结果经 [EpubBook.adoptImages] 回填，同一实例之后再读不重算。
///
/// 读写失败（权限、磁盘满、内容损坏）都退回现算，绝不因缓存出错丢插图；失败原因放进
/// [EpubImageIndexLoad.failures] 带回调用方记日志。同步执行，供后台 isolate 调用。
EpubImageIndexLoad loadEpubImagesWithCache(EpubBook book, File cacheFile) {
  if (book.hasImages) return EpubImageIndexLoad(images: book.images);
  final List<EpubImageIndexCacheFailure> failures =
      <EpubImageIndexCacheFailure>[];
  final String? fingerprint = epubImageIndexFingerprint(book);
  if (fingerprint != null) {
    final List<EpubImageRef>? cached = _readCache(
      cacheFile,
      fingerprint,
      failures,
    );
    if (cached != null) {
      book.adoptImages(cached);
      return EpubImageIndexLoad(images: book.images, failures: failures);
    }
  }
  final List<EpubImageRef> images = book.images;
  if (fingerprint != null) {
    _writeCache(cacheFile, fingerprint, images, failures);
  }
  return EpubImageIndexLoad(images: images, failures: failures);
}

List<EpubImageRef>? _readCache(
  File file,
  String fingerprint,
  List<EpubImageIndexCacheFailure> failures,
) {
  try {
    // 不存在 / 指纹不符是正常的未命中，不算失败。在不在也在锁里看，不在锁外先
    // `existsSync`：那一下探测在 Windows 上会短暂打开缓存文件，正撞上别人的替换时，退回
    // 经典替换的文件系统（exFAT 等）会让替换「拒绝访问」（BUG-6866）。
    final String? text;
    try {
      // 读整份内容时持共享锁：别的 isolate 此刻不能替换它（见 [_withCacheLock]）。
      text = _withCacheLock(
        file,
        FileLock.blockingShared,
        () => file.existsSync() ? file.readAsStringSync() : null,
      );
    } on PathNotFoundException {
      // 还没写过、删书、存储页清空缓存（POSIX 上同进程的 isolate 之间锁不互斥，见
      // [_withCacheLock]，清空会和读者并行）：都是未命中。
      return null;
    }
    if (text == null) return null;
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('cache root is not a JSON object');
    }
    if (decoded['fingerprint'] != fingerprint) return null;
    final Object? list = decoded['images'];
    if (list is! List<dynamic>) {
      throw const FormatException('cache "images" is not a JSON list');
    }
    return <EpubImageRef>[
      for (final dynamic entry in list)
        EpubImageRef.fromJson(entry as Map<String, dynamic>),
    ];
  } on Object catch (error, stack) {
    failures.add(
      EpubImageIndexCacheFailure(
        stage: 'read',
        error: '${file.path}: $error',
        stack: stack.toString(),
      ),
    );
    return null;
  }
}

/// 缓存目录 [cacheDir] 的锁文件。整个缓存目录一把锁：临界区只有读一份 JSON、一次
/// rename 或一次清空，书与书之间的争用可以忽略，也免得每本书多留一个锁文件、删书时
/// 还要管它。
File _lockFileIn(Directory indexDir) =>
    File(p.join(indexDir.path, kEpubImageIndexLockFileName));

/// 在缓存目录锁里执行 [body]：读者持共享锁（[FileLock.blockingShared]），替换 / 删除
/// 持排他锁（[FileLock.blockingExclusive]）。
///
/// 「临时文件 + rename」只保证读者看不到半截内容，不保证读与换不撞车：Windows 上
/// `dart:io` 打开文件不带 `FILE_SHARE_DELETE`，`renameSync` 走
/// `MoveFileExW(MOVEFILE_REPLACE_EXISTING)`——有读者开着目标时替换被拒（errno 5，
/// ERROR_ACCESS_DENIED），替换进行中读者去开目标又被拒（errno 32，
/// ERROR_SHARING_VIOLATION）。几个后台 isolate 同时打开同一本书时两种都会出现（BUG-3519）。
/// 这两种拒绝不是坏缓存，也不该当成未命中吞掉；正确做法是让读与换互斥。
///
/// 锁只管得住按协议来的读者。不经锁也会打开缓存文件的还有：`existsSync` / `stat`（存储页量
/// 占用）、杀软与索引器扫刚落盘的文件。它们都带 `FILE_SHARE_DELETE`，但经典替换仍会被
/// 「拒绝访问」（BUG-6866），所以替换走 [replaceFileAtomicallySync] 的 POSIX 语义改名。
///
/// Windows 的 `LockFileEx` 按句柄生效，同进程不同 isolate、不同进程之间都互斥。POSIX 上
/// `dart:io` 走 fcntl 锁，**同进程的 isolate 之间不互斥**（fcntl 锁归进程所有），所以
/// POSIX 上本缓存的正确性**不靠这把锁**，靠的是文件系统语义，三条都不需要互斥：
///
/// - 替换：rename 原子，开着旧文件的读者读完的是完整的旧内容；
/// - 删除 / 清空：unlink 不碍着开着的读者；读者在「看一眼存在」与「打开」之间被删，
///   按未命中处理（[_readCache] 接 [PathNotFoundException]）；
/// - 写：每次写用独立的临时文件名（[temporaryFileForAtomicWrite]），清空只回收孤儿临时文件
///   （[kEpubImageIndexOrphanTmpAge]）。
///
/// 也就是说锁只是 Windows 上「开着的文件不能被替换 / 删除」的解法；任何调用方都不能
/// 假设持锁期间别的 isolate 进不来。锁只围住读一次 / rename 一次，不嵌套，不会死锁。
T _withCacheLock<T>(File cacheFile, FileLock mode, T Function() body) =>
    _withCacheDirLock(cacheFile.parent, mode, body);

T _withCacheDirLock<T>(Directory indexDir, FileLock mode, T Function() body) {
  final RandomAccessFile lock = _lockFileIn(
    indexDir,
  ).openSync(mode: FileMode.append);
  try {
    lock.lockSync(mode);
    try {
      return body();
    } finally {
      lock.unlockSync();
    }
  } finally {
    lock.closeSync();
  }
}

/// 把插图表写进缓存。同一本书可能被几个后台 isolate 同时算（阅读器插图册、歌词模式、书架
/// 插图库、看兄弟卷），每次写用独立的临时文件，最后一次替换胜出——各家内容相同，谁赢都对。
/// 临时文件在锁外写完，锁里只做替换（见 [_withCacheLock]）。
void _writeCache(
  File file,
  String fingerprint,
  List<EpubImageRef> images,
  List<EpubImageIndexCacheFailure> failures,
) {
  final File tmp = temporaryFileForAtomicWrite(file);
  try {
    file.parent.createSync(recursive: true);
    tmp.writeAsStringSync(
      jsonEncode(<String, Object>{
        'fingerprint': fingerprint,
        'images': <Map<String, Object>>[
          for (final EpubImageRef ref in images) ref.toJson(),
        ],
      }),
      flush: true,
    );
    _withCacheLock(
      file,
      FileLock.blockingExclusive,
      () => replaceFileAtomicallySync(tmp, file),
    );
  } on Object catch (error, stack) {
    failures.add(
      EpubImageIndexCacheFailure(
        stage: 'write',
        error: '${file.path}: $error',
        stack: stack.toString(),
      ),
    );
    try {
      if (tmp.existsSync()) tmp.deleteSync();
    } on Object catch (cleanupError, cleanupStack) {
      failures.add(
        EpubImageIndexCacheFailure(
          stage: 'write.cleanup',
          error: '${tmp.path}: $cleanupError',
          stack: cleanupStack.toString(),
        ),
      );
    }
  }
}
