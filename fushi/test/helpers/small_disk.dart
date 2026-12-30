// 一块真的很小的盘（tmpfs），用来复现「写满」：FileSystemException 的 ENOSPC 只有真文件系统
// 给得出来。只有 Linux 上有挂载权限（root 或免密 sudo）才行，别处用 [smallDiskSkip] 写明跳过。
import 'dart:io';

/// Why there can be no [SmallDisk] here, or false: for the `skip` of a test.
final Object smallDiskSkip = _skip();

Object _skip() {
  if (!Platform.isLinux) return 'needs a tmpfs of its own: Linux only';
  final Directory at = Directory.systemTemp.createTempSync('fushi_small_disk_');
  try {
    SmallDisk(at.path, kib: 64).unmount();
    return false;
  } on ProcessException catch (e) {
    return 'needs to mount a tmpfs, which this user may not: ${e.message}';
  } finally {
    at.deleteSync();
  }
}

class SmallDisk {
  /// Mounts [kib] KiB with room for [files] files (null: any number) at [path],
  /// an empty directory. [unmount] it before that is deleted.
  SmallDisk(this.path, {required int kib, int? files}) {
    _run('mount', <String>[
      '-t', 'tmpfs', '-o', //
      'size=${kib}k,uid=${_id('-u')},gid=${_id('-g')}'
          '${files == null ? '' : ',nr_inodes=$files'}',
      'fushi-small-disk', path,
    ]);
  }

  final String path;

  File get _filler => File('$path/filler');

  /// Writes until nothing more goes on it but [leave] bytes.
  void fill({int leave = 0}) {
    final RandomAccessFile f = _filler.openSync(mode: FileMode.write);
    try {
      for (final int size in <int>[1 << 16, 1 << 12]) {
        final List<int> some = List<int>.filled(size, 7);
        try {
          while (true) {
            f.writeFromSync(some);
          }
        } on FileSystemException {
          // Full, by this measure.
        }
      }
      if (leave > 0) f.truncateSync(f.lengthSync() - leave);
    } finally {
      f.closeSync();
    }
  }

  void empty() => _filler.deleteSync();

  void readOnly() => _run('mount', <String>['-o', 'remount,ro', path]);

  void unmount() => _run('umount', <String>['--lazy', path]);

  static String _id(String what) =>
      '${Process.runSync('id', <String>[what]).stdout}'.trim();

  static void _run(String command, List<String> args) {
    final List<String> all = <String>[
      if (_id('-u') != '0') ...<String>['sudo', '-n'],
      command,
      ...args,
    ];
    final ProcessResult r = Process.runSync(all.first, all.sublist(1));
    if (r.exitCode != 0) {
      throw ProcessException(command, args, '${r.stderr}'.trim(), r.exitCode);
    }
  }
}
