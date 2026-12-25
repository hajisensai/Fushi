/// 卷空间：fushi_core 里「空间不足」这一类问题的唯一模块，两种判据放在一处。
///
/// **写之前查**（[ensureFreeSpace] / [NotEnoughSpaceException] / [kNotEnoughSpaceError]，探针由入口
/// [registerVolumeFreeBytes]）：
/// 写备份前的磁盘空间检查（自动备份第五期，docs/specs/2026-11-25-auto-backup-restore-points.md
/// 「Phase 5」）：app 的定时 / 操作前还原点、取回本机的副本，以及无头服务端的整机备份，动笔之前先估
/// 这次要写多少、和目标卷的可用空间比，不够就不开始（不写半截、不把盘写满）。
///
/// 平台实现只有一份：fushi_fsrs 的 `ffsrs_volume_free_bytes` / `ffsrs_volume_id`（与复习库压缩的空间检查共用
/// `free_bytes`）。本包不依赖 fushi_srs，所以由宿主在启动时 [registerVolumeFreeBytes]（app / 服务端都接
/// `FfiFsrsEngine.volumeFreeBytes` 与 `FfiFsrsEngine.volumeId`）；没登记、或平台取不到时一律当「不知道」，照常写（不因查不到空间而拒绝备份）。
///
/// **写失败后判**（[isOutOfSpaceError] / [dbVolumeIsOutOfSpace]）：
/// BUG-5076：开库失败时判断「主库所在卷是不是已经写满」。
///
/// 磁盘写满时 sqlite 报出来的码并不总是 `SQLITE_FULL`(13)：WAL 库开库要先扩
/// `-shm`（unix VFS 逐页写 1 字节，写不进去报 `SQLITE_IOERR_SHMSIZE`），读库时还可能
/// 报 `SQLITE_CORRUPT`(11)「database disk image is malformed」（用户反馈 AwX7bUtymI：
/// iPad 存储写满，日志里满屏 errno 28，`PRAGMA journal_mode=WAL` 报 code 11）。只看
/// sqlite 的结果码分不出「真坏了」和「写不进去」，所以终态分类要直接问卷本身：在库目录
/// 里真写一块 [kDbOpenMinFreeBytes] 字节的探测文件，写不进去且 OS 报的是空间不足，
/// 就是空间问题——此时绝不能把用户引去「恢复备份 / 清空数据」，也绝不能跑删侧车的
/// 恢复阶梯（快照会因同样的空间不足失败，删掉的 `-wal` 是已提交事务的唯一副本）。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// 开库探测要求卷上至少还能写下的字节数。SQLite 开一个 WAL 库要建 / 扩 `-shm`
/// （32 KiB 一档）、回放 `-wal`、可能还要检查点写主库页；1 MiB 足够覆盖开库本身，
/// 又小到在失败路径上探一次不成负担。
const int kDbOpenMinFreeBytes = 1 << 20;

/// 「空间不足」类 OS 错误码。POSIX（Linux / Android / macOS / iOS）的 `ENOSPC` 都是 28；
/// Windows 是 `ERROR_DISK_FULL`(112) 与 `ERROR_HANDLE_DISK_FULL`(39)。[windows] 省略时取本机。
List<int> outOfSpaceErrorCodes({bool? windows}) =>
    (windows ?? Platform.isWindows) ? const <int>[112, 39] : const <int>[28];

/// [error] 是不是本机的「空间不足」（[outOfSpaceErrorCodes]）。
bool isOutOfSpaceOsError(OSError? error) =>
    error != null && outOfSpaceErrorCodes().contains(error.errorCode);

/// [error] 本身（或它携带的 OS 错误）是不是「空间不足」。
bool isOutOfSpaceError(Object error) =>
    error is FileSystemException && isOutOfSpaceOsError(error.osError);

/// 仅供测试：替换 [dbVolumeIsOutOfSpace] 的真实探测（返回 true = 卷已写满）。
/// 测试里无法真把磁盘写满，用它模拟 ENOSPC 现场。生产代码从不设置它。
bool Function(String directory)? debugDbVolumeOutOfSpaceForTesting;

/// [directory] 所在卷是否已写满：在目录里写一块 [kDbOpenMinFreeBytes] 字节的探测文件，
/// 写失败且错误是空间不足才返回 true。别的失败（目录不存在、无权限、只读介质）不是
/// 空间问题，返回 false，交给调用方原有的分类。探测文件用完即删。
bool dbVolumeIsOutOfSpace(String directory) {
  final bool Function(String directory)? override =
      debugDbVolumeOutOfSpaceForTesting;
  if (override != null) return override(directory);
  if (!Directory(directory).existsSync()) return false;
  final File probe = File(
    p.join(directory, '.fushi-space-probe-$pid-${_probeSerial++}'),
  );
  try {
    final RandomAccessFile raf = probe.openSync(mode: FileMode.write);
    try {
      raf.writeFromSync(Uint8List(kDbOpenMinFreeBytes));
      raf.flushSync();
    } finally {
      raf.closeSync();
    }
    return false;
  } on FileSystemException catch (e) {
    return isOutOfSpaceOsError(e.osError);
  } finally {
    try {
      if (probe.existsSync()) probe.deleteSync();
    } on FileSystemException {
      // 探测文件删不掉不影响判定；它只占 [kDbOpenMinFreeBytes]，下次探测换新名字。
    }
  }
}

int _probeSerial = 0;

// ── 写之前查空间（自动备份第五期）──────────────────────────────────────────

/// 空间不够时记进状态 / 回给调用方的错误码。
const String kNotEnoughSpaceError = 'not_enough_space';

/// 估算之外留的余量（与复习库压缩 `MARGIN` 同为 64 MiB）：文件系统元数据、估算误差、别的程序同时在写。
const int kBackupSpaceMarginBytes = 64 << 20;

/// [path] 所在卷可用的字节数；不知道返回 null。
typedef VolumeFreeBytes = int? Function(String path);

/// [path] 所在卷的身份（同一个卷恒等、不同的卷不等）；不知道返回 null。
typedef VolumeIdProbe = int? Function(String path);

VolumeFreeBytes? _registered;
VolumeIdProbe? _registeredVolumeId;

/// 登记进程里的可用空间探针与卷身份探针（app / 服务端启动时）；null = 撤销（测试）。
void registerVolumeFreeBytes(
  VolumeFreeBytes? probe, {
  VolumeIdProbe? volumeId,
}) {
  _registered = probe;
  _registeredVolumeId = volumeId;
}

/// [path] 所在卷的身份：[probe] 优先，否则用登记的探针；都没有、探针抛错返回 null。
int? volumeIdOf(String path, {VolumeIdProbe? probe}) =>
    _volumeIdOf(path, probe ?? _registeredVolumeId);

int? _volumeIdOf(String path, VolumeIdProbe? probe) {
  if (probe == null) return null;
  try {
    return probe(path);
  } on Object {
    return null;
  }
}

/// [path] 所在卷的可用空间：[probe] 优先，否则用登记的探针；都没有、探针抛错或给负数返回 null。
int? volumeFreeBytes(String path, {VolumeFreeBytes? probe}) {
  final VolumeFreeBytes? f = probe ?? _registered;
  if (f == null) return null;
  try {
    final int? free = f(path);
    return free == null || free < 0 ? null : free;
  } on Object {
    return null;
  }
}

/// 一次写入在 [directory] 所在卷上要占的字节数。
class SpaceNeed {
  const SpaceNeed(this.directory, this.bytes);

  final String directory;
  final int bytes;
}

/// 空间不够：`toString` 就是错误码 [kNotEnoughSpaceError]（状态文件、提示文案、ctl 都按码认），细节在
/// [detail]（只进调试日志）。
class NotEnoughSpaceException implements Exception {
  const NotEnoughSpaceException({
    required this.directory,
    required this.neededBytes,
    required this.freeBytes,
  });

  /// 不够的那个卷上的一个目标目录。
  final String directory;

  /// 估算要写的字节数（含余量）。
  final int neededBytes;
  final int freeBytes;

  String get code => kNotEnoughSpaceError;

  String get detail =>
      'need about $neededBytes bytes in $directory, $freeBytes free';

  @override
  String toString() => kNotEnoughSpaceError;
}

/// [needs] 里每个目标卷的可用空间都够（估算 + [marginBytes]）才返回，否则抛 [NotEnoughSpaceException]。
///
/// 同一个卷上的几个目标（例如备份目录与 `tmp/`）要加在一起算，按**卷身份**分组（[VolumeIdProbe]，平台实现
/// `ffsrs_volume_id`：POSIX `st_dev`，Windows 卷根路径 + 卷序列号）；组内取最小的可用空间读数。只要有一个目标拿不到
/// 卷身份，就保守地把全部目标当作一个卷：需要量全加在一起，对比最小的那个读数（宁可多拒一次，也不少算）。
/// 不知道可用空间的目标跳过（照常写）。
///
/// [probe] 给了就只用参数里的两个探针（[volumeId] 没给 = 没有卷身份），否则用登记的那一对。
void ensureFreeSpace(
  Iterable<SpaceNeed> needs, {
  VolumeFreeBytes? probe,
  VolumeIdProbe? volumeId,
  int marginBytes = kBackupSpaceMarginBytes,
}) {
  final VolumeIdProbe? idProbe = probe == null
      ? (volumeId ?? _registeredVolumeId)
      : volumeId;
  final List<({SpaceNeed need, int free, int? volume})> known =
      <({SpaceNeed need, int free, int? volume})>[];
  for (final SpaceNeed need in needs) {
    final int? free = volumeFreeBytes(need.directory, probe: probe);
    if (free == null) continue;
    known.add((
      need: need,
      free: free,
      volume: _volumeIdOf(need.directory, idProbe),
    ));
  }
  if (known.isEmpty) return;
  final bool allIdentified = known.every(
    (({SpaceNeed need, int free, int? volume}) k) => k.volume != null,
  );
  final Map<int?, List<({SpaceNeed need, int free, int? volume})>> groups =
      <int?, List<({SpaceNeed need, int free, int? volume})>>{};
  for (final ({SpaceNeed need, int free, int? volume}) k in known) {
    (groups[allIdentified ? k.volume : null] ??=
            <({SpaceNeed need, int free, int? volume})>[])
        .add(k);
  }
  for (final List<({SpaceNeed need, int free, int? volume})> group
      in groups.values) {
    final ({SpaceNeed need, int free, int? volume}) tightest = group.reduce(
      (
        ({SpaceNeed need, int free, int? volume}) a,
        ({SpaceNeed need, int free, int? volume}) b,
      ) => b.free < a.free ? b : a,
    );
    final int needed =
        group.fold<int>(
          0,
          (int sum, ({SpaceNeed need, int free, int? volume}) k) =>
              sum + k.need.bytes,
        ) +
        marginBytes;
    if (tightest.free < needed) {
      throw NotEnoughSpaceException(
        directory: tightest.need.directory,
        neededBytes: needed,
        freeBytes: tightest.free,
      );
    }
  }
}

/// 文件大小；不存在 / 读不了为 0。
int fileBytesOrZero(String path) {
  try {
    return File(path).lengthSync();
  } on FileSystemException {
    return 0;
  }
}
