import 'dart:io';
import 'dart:math';

import 'package:fushi_core/scratch_root.dart'
    show ProcessDirectoryLock, claimProcessDirectory, tryLockProcessDirectory;
import 'package:path/path.dart' as p;

/// 桌面 Mihon sidecar 一个 JVM 进程的 `java.io.tmpdir`：每次起 JVM 一个独占目录，
/// 进程退出就删；宿主被强杀时留下的目录由下一次起 JVM 时清扫（BUG-5046）。
///
/// 为什么由宿主持有：JVM 往临时目录写两类东西，而且自己收不掉——
/// - 随包 NanoHTTPD 2.3.1 的 `parseBody` 把每个超过 1 KB 的请求体落成 `NanoHTTPD-*`
///   临时文件并 mmap，Windows 上映射没释放时删不掉；以前桥调用的请求体都带整份 APK
///   base64，等于每次调用留一个文件、落在系统临时目录永不清理。现在 sidecar 按
///   Content-Length 直接读请求体、APK 按摘要每进程只传一次（manga-28，overlay 的
///   `BridgeRequests.kt` / `ExtensionApkStore.kt`），上传的 APK 也落在这个目录里；
/// - 扩展 jar 解在 `mextensionserver*` 目录，靠 JVM shutdown hook 删，而 Windows Job
///   Object / SIGKILL 结束进程时 hook 不跑。
///
/// 目录活着的判据是**目录本身**被宿主进程锁着（fushi_core [ProcessDirectoryLock]：
/// 锁绑在目录上、属于进程，进程一死内核放锁）。没有旁边的锁文件：以前「目录旁的
/// `<名字>.lock` 不在 = 孤儿目录」，第三方删掉锁文件（POSIX unlink 不受锁阻拦）就会让
/// 下一次清扫删掉正在跑的 JVM 的目录。新目录只以持锁状态出现在最终名字下
/// （[claimProcessDirectory]），同一个进程里另开句柄试锁也会撞上，不需要「本进程的名单」。
///
/// 交给 JVM 的是锁住目录里的工作子目录（[ProcessDirectoryLock.workDirectory]），不是
/// 锁住的目录本身：Windows 上锁句柄不共享删除，JVM 在锁住的目录里直接改名 / 移入文件会
/// 撞上它报共享冲突（BUG-6007）。
class MihonSidecarTempDir {
  MihonSidecarTempDir._(this._lock, this.directory);

  /// 交给 JVM 的 `-Djava.io.tmpdir`（锁住目录里的工作子目录）。
  final Directory directory;

  /// 锁住的目录本身（判活的身份）。
  String get lockedPath => _lock.lockedPath;
  final ProcessDirectoryLock _lock;
  bool _released = false;

  static const String _prefix = 'jvm-';

  /// 全部 JVM 临时目录的上级：`<数据目录>/sidecar-tmp`。
  static Directory rootOf(Directory runtimeDirectory) =>
      Directory(p.join(runtimeDirectory.path, 'sidecar-tmp'));

  /// 清掉持有者已不在的旧目录，再认领一个新目录（锁着出现）。
  static Future<MihonSidecarTempDir> create(Directory runtimeDirectory) async {
    final Directory root = rootOf(runtimeDirectory);
    await root.create(recursive: true);
    await sweepStale(root);
    while (true) {
      final String name =
          '$_prefix$pid-${DateTime.now().microsecondsSinceEpoch}-'
          '${Random.secure().nextInt(1 << 32)}';
      final ProcessDirectoryLock? lock = claimProcessDirectory(root.path, name);
      if (lock == null) continue;
      final Directory? work = lock.workDirectory();
      if (work != null) return MihonSidecarTempDir._(lock, work);
      // 刚认领的目录已经被第三方整个删掉（POSIX）：放锁，换个名字再认领。
      lock.release();
    }
  }

  /// JVM 已退出后调用：持着锁删目录、放锁。目录删不动（杀毒软件正扫着）时锁照样放掉，
  /// 它变成没人锁着的目录，下一次 [create] 的清扫会收掉。
  Future<void> release() async {
    if (_released) return;
    _released = true;
    try {
      _lock.deleteAndRelease();
    } on FileSystemException {
      // 留给下一次清扫（见上）。
    }
  }

  /// 收掉 [root] 下持有者已不在的 JVM 临时目录（含认领中途死掉留下的临时名）。还锁着
  /// 的（持有进程活着，本进程的也一样）、暂时删不动的都留着，下一次再看。旧布局留在目录
  /// 旁的 `<名字>.lock` 文件不再是判据，一并删掉。
  static Future<void> sweepStale(Directory root) async {
    await for (final FileSystemEntity entity in root.list(followLinks: false)) {
      if (!p.basename(entity.path).startsWith(_prefix)) continue;
      if (entity is Directory) {
        final ProcessDirectoryLock? lock = tryLockProcessDirectory(entity.path);
        if (lock == null) continue; // 还锁着，或刚被别的清扫方删掉。
        try {
          lock.deleteAndRelease();
        } on FileSystemException {
          // 被占用暂时删不动：下一次再看。
        }
      } else {
        try {
          await entity.delete();
        } on FileSystemException {
          // 不在了 / 删不动：下一次再看。
        }
      }
    }
  }
}
