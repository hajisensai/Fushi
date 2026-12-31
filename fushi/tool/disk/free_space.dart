// How much can still be written, and how much should always be left.
//
// By bytes, never by percentage: a cloud session's root says it is 252 GB, 75 %
// used, while 18 GB can be written (the rest is not its own); on a 4 TB disk
// 5 % free is 200 GB.
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart';

const int kGiB = 1 << 30;

/// A file system: what is deleted on one makes no room on another.
class DiskVolume {
  const DiskVolume({
    required this.id,
    required this.at,
    required this.free,
    required this.total,
    this.freeFiles,
    this.totalFiles,
  });

  /// The same for every path on it.
  final String id;

  /// Where it is mounted, for people.
  final String at;

  /// The bytes this user can still write, and all it has; null when the system
  /// does not say.
  final int? free;
  final int? total;

  /// The files that can still be made, and all there can be; null where there is
  /// no such limit (Windows, macOS, btrfs), or it is not said.
  final int? freeFiles;
  final int? totalFiles;

  /// What there is left, for people: the files where they run out first.
  String get left => <String>[
    if (free != null) sizeText(free!),
    if (freeFiles != null && freeFiles! < (free ?? 0) ~/ kFileBytes)
      'only $freeFiles files',
  ].join(' and ');
}

/// What a file of a build or a test takes on the average, about: how many can
/// still be made is asked for in the proportion of the bytes to this.
const int kFileBytes = 64 << 10;

/// Whether [e] says that nothing more can be written: ENOSPC (no more files
/// either) and EDQUOT; ERROR_HANDLE_DISK_FULL, _DISK_FULL and
/// _DISK_QUOTA_EXCEEDED.
bool isDiskFull(Object e) =>
    e is FileSystemException &&
    (Platform.isWindows
            ? const <int>{39, 112, 1295}
            : <int>{28, Platform.isMacOS ? 69 : 122})
        .contains(e.osError?.errorCode);

/// The one [path] is on (it need not exist yet), as it is now, or null when the
/// system does not say.
DiskVolume? volumeAt(String path) {
  String dir = path;
  while (!FileSystemEntity.isDirectorySync(dir)) {
    final String up = Directory(dir).parent.path;
    if (up == dir) return null;
    dir = up;
  }
  return Platform.isWindows ? _windows(dir) : _posix(dir);
}

/// The free bytes this user can still write where [path] is.
int? freeBytesAt(String path) => volumeAt(path)?.free;

DiskVolume? _posix(String dir) {
  String? df(String what) {
    final ProcessResult r = Process.runSync('df', <String>[what, dir]);
    return r.exitCode == 0 ? '${r.stdout}' : null;
  }

  try {
    final String? bytes = df('-Pk');
    return bytes == null
        ? null
        // macOS makes files as long as there are bytes.
        : parseDf(bytes, files: Platform.isLinux ? df('-Pi') : null);
  } on ProcessException {
    return null;
  }
}

/// The last line of `df -Pk <one path>`:
/// `<filesystem, spaces and all> <blocks> <used> <available> <n>% <mount>`.
/// [files]: of `df -Pi`, the same in files. Some have made-up ones (0, or more
/// free than there are): no limit.
DiskVolume? parseDf(String out, {String? files}) {
  final DiskVolume? f = files == null ? null : parseDf(files);
  final int? freeFiles = f == null ? null : f.free! ~/ 1024;
  final int? totalFiles = f == null ? null : f.total! ~/ 1024;
  final bool limited =
      freeFiles != null &&
      totalFiles! > 0 &&
      freeFiles >= 0 &&
      freeFiles <= totalFiles;
  final RegExpMatch? m = RegExp(
    r'^(.*?)\s+(\d+)\s+\d+\s+(-?\d+)\s+\d+%\s+(.+)$',
  ).firstMatch(out.trim().split('\n').last);
  if (m == null) return null;
  final String device = m[1]!;
  final String mount = m[4]!;
  return DiskVolume(
    // A device mounted twice is one disk; `tmpfs` and `overlay` are only what
    // kind it is.
    id: device.contains('/') || device.contains(':')
        ? device
        : '$device@$mount',
    at: mount,
    free: int.parse(m[3]!) * 1024,
    total: int.parse(m[2]!) * 1024,
    freeFiles: limited ? freeFiles : null,
    totalFiles: limited ? totalFiles : null,
  );
}

typedef _SpaceNative =
    Int32 Function(
      Pointer<Utf16>,
      Pointer<Uint64>,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );
typedef _Space =
    int Function(
      Pointer<Utf16>,
      Pointer<Uint64>,
      Pointer<Uint64>,
      Pointer<Uint64>,
    );
typedef _NameNative = Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32);
typedef _Name = int Function(Pointer<Utf16>, Pointer<Utf16>, int);

DiskVolume? _windows(String dir) {
  final DynamicLibrary kernel = DynamicLibrary.open('kernel32.dll');
  final _Space space = kernel.lookupFunction<_SpaceNative, _Space>(
    'GetDiskFreeSpaceExW',
  );
  String? name(String function, String of) {
    final Pointer<Utf16> from = of.toNativeUtf16();
    final Pointer<Uint16> to = calloc<Uint16>(1024);
    try {
      return kernel.lookupFunction<_NameNative, _Name>(function)(
                from,
                to.cast<Utf16>(),
                1024,
              ) ==
              0
          ? null
          : to.cast<Utf16>().toDartString();
    } finally {
      calloc
        ..free(from)
        ..free(to);
    }
  }

  // `C:\`, or the directory a volume is mounted in.
  final String? at = name('GetVolumePathNameW', dir);
  if (at == null) return null;
  final Pointer<Utf16> path = dir.toNativeUtf16();
  final Pointer<Uint64> out = calloc<Uint64>(2);
  try {
    final bool said = space(path, out, out + 1, nullptr) != 0;
    return DiskVolume(
      // Its GUID; a drive made by `subst` or on the network has none.
      id: name('GetVolumeNameForVolumeMountPointW', at) ?? at.toUpperCase(),
      at: at,
      free: said ? out[0] : null,
      total: said ? out[1] : null,
    );
  } finally {
    calloc
      ..free(path)
      ..free(out);
  }
}

/// How much is to be left.
class DiskLevels {
  const DiskLevels({
    this.low = 10 * kGiB,
    this.target = 16 * kGiB,
    this.floor = 3 * kGiB,
    this.buildFloor = 6 * kGiB,
  });

  /// `FUSHI_DISK_LOW_GB`, `FUSHI_DISK_TARGET_GB`, `FUSHI_DISK_FLOOR_GB`,
  /// `FUSHI_DISK_BUILD_FLOOR_GB`.
  factory DiskLevels.of(Map<String, String> env) {
    const DiskLevels d = DiskLevels();
    int gb(String name, int otherwise) {
      final num? n = num.tryParse(env[name] ?? '');
      return n == null || n < 0 ? otherwise : (n * kGiB).round();
    }

    final int low = gb('FUSHI_DISK_LOW_GB', d.low);
    final int target = gb('FUSHI_DISK_TARGET_GB', d.target);
    return DiskLevels(
      low: low,
      target: target < low ? low : target,
      floor: gb('FUSHI_DISK_FLOOR_GB', d.floor),
      buildFloor: gb('FUSHI_DISK_BUILD_FLOOR_GB', d.buildFloor),
    );
  }

  /// For a disk of [total] bytes: a small one (a `/tmp` in memory) could never
  /// have the usual amounts free.
  DiskLevels on(int? total) => total == null
      ? this
      : DiskLevels(
          low: math.min(low, total ~/ 2),
          target: math.min(target, total ~/ 4 * 3),
          floor: math.min(floor, total ~/ 8),
          buildFloor: math.min(buildFloor, total ~/ 4),
        );

  /// Whether [v] has less left than [level] of these, in bytes or in files.
  bool lacks(DiskVolume v, int Function(DiskLevels levels) level) =>
      (v.free != null && v.free! < level(on(v.total))) ||
      (v.freeFiles != null && v.freeFiles! < level(_files.on(v.totalFiles)));

  /// The files that go with them.
  DiskLevels get _files => DiskLevels(
    low: low ~/ kFileBytes,
    target: target ~/ kFileBytes,
    floor: floor ~/ kFileBytes,
    buildFloor: buildFloor ~/ kFileBytes,
  );

  /// Less free than this: what is not in use is deleted too, the longest
  /// unused first, until [target] is free.
  final int low;
  final int target;

  /// Less free than this after that: no new heavy run starts. A test of the
  /// app writes about 1 GB (its kernel, assets and native libraries),
  final int floor;

  /// a build of it, or of the native libraries, several.
  final int buildFloor;
}

/// `12.3 GB`, `45 MB`.
String sizeText(int bytes) => bytes >= kGiB
    ? '${(bytes / kGiB).toStringAsFixed(1)} GB'
    : '${(bytes / (1 << 20)).round()} MB';
