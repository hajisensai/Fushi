// 一块真的很小的盘，用来复现「写满」：FileSystemException 的 ENOSPC 只有真文件系统给得出来。
//
// 两种：tmpfs（快，可以限制文件数），和真 ext4（镜像文件 loop 挂载）。tmpfs 上新建目录不占空间，
// ext4 上要一个块：只在 tmpfs 上测过的「写满也能清」在真盘上一个都删不掉（BUG-6922）。
// 需要挂载权限（root 或免密 sudo），没有时用 [smallDiskSkip] / [ext4DiskSkip] 写明跳过。
import 'dart:io';
import 'dart:typed_data';

import '../../tool/disk/free_space.dart' show volumeAt;

/// Why there can be no [SmallDisk.memory] here, or false: for the `skip` of a
/// test on Linux.
final Object smallDiskSkip = _skip(
  (String at) => SmallDisk.memory(at, kib: 64),
);

/// The same for [SmallDisk.ext4].
final Object ext4DiskSkip = _skip((String at) => SmallDisk.ext4(at, mib: 8));

Object _skip(SmallDisk Function(String at) make) {
  final Directory at = Directory.systemTemp.createTempSync('fushi_small_disk_');
  try {
    make('${at.path}/disk').unmount();
    return false;
  } on ProcessException catch (e) {
    return 'needs to mount a disk, which this user may not: ${e.message}';
  } finally {
    at.deleteSync(recursive: true);
  }
}

/// Runs [command] with all it says going to the file [to], as a shell does it:
/// its exit code.
Future<int> runInto(
  String to,
  List<String> command, {
  Map<String, String> environment = const <String, String>{},
}) async => (await Process.run('sh', <String>[
  '-c',
  r'to=$1; shift; exec "$@" >> "$to" 2>&1',
  'run-into',
  to,
  ...command,
], environment: environment)).exitCode;

class SmallDisk {
  /// Mounts a tmpfs of [kib] KiB with room for [files] files (null: any number)
  /// at [path], which is made. [unmount] it before that is deleted.
  SmallDisk.memory(this.path, {required int kib, int? files}) {
    _mount(
      r'mount -t tmpfs -o "size=$2,uid=$(id -u),gid=$(id -g)$3" fushi-small "$1"',
      <String>['${kib}k', files == null ? '' : ',nr_inodes=$files'],
    );
  }

  /// The same with an ext4 of [mib] MiB in a file beside it, all of it this
  /// user's to fill.
  SmallDisk.ext4(this.path, {required int mib}) {
    final File image = File('$path.img')..parent.createSync(recursive: true);
    image.openSync(mode: FileMode.write)
      ..truncateSync(mib << 20)
      ..closeSync();
    _mount(
      r'mkfs.ext4 -q -F -b 4096 -m 0 -E "root_owner=$(id -u):$(id -g)" "$2" && '
      r'mount -o loop "$2" "$1"',
      <String>[image.path],
    );
  }

  final String path;

  void _mount(String script, List<String> args) {
    Directory(path).createSync(recursive: true);
    _run(script, args);
  }

  /// Writes until not one more block goes on it.
  void fill() {
    final Directory filler = Directory('$path/filler')..createSync();
    // What a file system had set aside for itself it gives back once all is
    // written, a block at a time: until it says that there is none. In a new
    // file each time: the last block may be one that a long one cannot have.
    for (int i = 0; i < 64; i++) {
      final RandomAccessFile f;
      try {
        f = File('${filler.path}/$i').openSync(mode: FileMode.write);
      } on FileSystemException {
        break;
      }
      for (final int size in <int>[1 << 16, 1 << 12]) {
        final Uint8List some = Uint8List(size)..fillRange(0, size, 7);
        try {
          while (true) {
            f.writeFromSync(some);
          }
        } on FileSystemException {
          // Full, by this measure.
        }
      }
      try {
        f.flushSync();
      } on FileSystemException {
        // As above.
      }
      f.closeSync();
      _run('sync -f "\$1"', const <String>[]);
      if (volumeAt(path)?.free == 0) return;
    }
  }

  void empty() => Directory('$path/filler').deleteSync(recursive: true);

  void readOnly() => _run(r'mount -o remount,ro "$1"', const <String>[]);

  void unmount() => _run(r'umount --lazy "$1"', const <String>[]);

  /// Runs [script] with [path] as `$1` and [args] after it.
  void _run(String script, List<String> args) {
    // `mount` itself as root; who this user is, is asked before that.
    final ProcessResult r = Process.runSync('sh', <String>[
      '-c',
      r'if [ "$(id -u)" != 0 ]; then '
          r'mount() { sudo -n mount "$@"; }; umount() { sudo -n umount "$@"; }; '
          'fi\n$script',
      'small-disk',
      path,
      ...args,
    ]);
    if (r.exitCode != 0) {
      throw ProcessException('sh', args, '${r.stderr}'.trim(), r.exitCode);
    }
  }
}
