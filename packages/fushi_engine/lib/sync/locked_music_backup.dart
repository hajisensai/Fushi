import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart' show SrsKdf;
import 'package:fushi_srs/fushi_srs.dart' show SrsCore, SrsKernelOp;
import 'package:path/path.dart' as p;

/// 独立本地文件备份。只在导出前读一次锁定根；不打包主库、插件、凭据。
/// v1: 魔数、16 字节盐的 hex、若干长度前缀密文帧。帧号绑定 AAD，
/// 加密的 [相对路径, 长度] 后接固定分块，空数组是必需的终止帧。
abstract final class LockedMusicBackup {
  /// 备份口令的最短长度（去掉首尾空白后的码点数）。
  static const int minPassphraseLength = 12;

  /// 口令够不够长：去掉首尾空白后按码点（Unicode 标量）计，与对话框共用这一处判据。
  static bool acceptsPassphrase(String passphrase) =>
      passphrase.trim().runes.length >= minPassphraseLength;

  static Future<int> create({
    required FushiDatabase db,
    required String archivePath,
    required String passphrase,
  }) async {
    final List<String> roots = <String>[
      for (final MediaSourceRow row in await db.select(db.mediaSources).get())
        if (row.isMusicLocked && row.transport == 'local') row.rootPath,
    ];
    if (roots.isEmpty) {
      throw const LockedMusicBackupException(
        LockedMusicBackupFailure.noLockedFolders,
      );
    }
    return _run<int>(
      passphrase,
      (SrsCore core) => _write(core, roots, archivePath, passphrase),
    );
  }

  static Future<String> restore({
    required String archivePath,
    required String parentDirectory,
    required String passphrase,
  }) => _run<String>(
    passphrase,
    (SrsCore core) => _read(core, archivePath, parentDirectory, passphrase),
  );

  // 内核纯计算命令需要句柄；空白临时库建在本进程的临时会话目录里，与用户复习库完全分开。
  static Future<T> _run<T>(String password, T Function(SrsCore) op) async {
    if (!acceptsPassphrase(password)) {
      throw const LockedMusicBackupException(
        LockedMusicBackupFailure.weakPassphrase,
      );
    }
    final Directory scratch = await createScratchTemp('fmb-key-');
    final String keyStore = scratch.path;
    try {
      return await runIsolateWithRoots<T>(() async {
        final SrsCore core = await SrsCore.openInBackground(keyStore);
        try {
          return op(core);
        } finally {
          await core.close();
        }
      }, debugName: 'locked-music-backup');
    } finally {
      await scratch.delete(recursive: true);
    }
  }

  static const String _magic = 'FMBACK01';
  static const int _block = 1024 * 1024;

  static int _write(
    SrsCore core,
    List<String> roots,
    String path,
    String passphrase,
  ) {
    final File archive = File(path);
    final String resolved = p.join(
      archive.parent.resolveSymbolicLinksSync(),
      p.basename(path),
    );
    final List<String> dirs = <String>[];
    for (final String root in roots) {
      if (FileSystemEntity.typeSync(root, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FormatException();
      }
      final String real = Directory(root).resolveSymbolicLinksSync();
      if (p.isWithin(real, resolved)) throw const FormatException();
      dirs.add(real);
    }
    archive.createSync(exclusive: true);
    try {
      final RandomAccessFile out = archive.openSync(mode: FileMode.writeOnly);
      try {
        final String salt = SrsKdf.fresh().saltHex;
        final _Frames frames = _Frames(core, out, passphrase, salt);
        out.writeStringSync('$_magic$salt');
        int count = 0;
        for (int i = 0; i < dirs.length; i++) {
          final String root = dirs[i];
          for (final FileSystemEntity entity in Directory(
            root,
          ).listSync(recursive: true, followLinks: false)) {
            if (entity is Directory) continue;
            if (entity is! File ||
                FileSystemEntity.typeSync(entity.path, followLinks: false) !=
                    FileSystemEntityType.file ||
                !p.isWithin(root, entity.resolveSymbolicLinksSync())) {
              throw const FormatException();
            }
            final String name = <String>[
              (i + 1).toString(),
              ...p.split(p.relative(entity.path, from: root)),
            ].join('/');
            validatedParts(name);
            final RandomAccessFile input = entity.openSync();
            try {
              final int length = input.lengthSync();
              frames.write(utf8.encode(jsonEncode(<Object>[name, length])));
              for (int offset = 0; offset < length; offset += _block) {
                frames.write(_exact(input, (length - offset).clamp(1, _block)));
              }
              if (input.lengthSync() != length) throw const FormatException();
              count++;
            } finally {
              input.closeSync();
            }
          }
        }
        if (count == 0) {
          throw const LockedMusicBackupException(
            LockedMusicBackupFailure.noFiles,
          );
        }
        frames.write(utf8.encode('[]'));
        out.flushSync();
        return count;
      } finally {
        out.closeSync();
      }
    } catch (_) {
      archive.deleteSync();
      rethrow;
    }
  }

  static List<String> validatedParts(String name) {
    final List<String> parts = name.split('/');
    if (parts.length < 2 ||
        parts.length > 128 ||
        utf8.encode(name).length > 32000 ||
        !RegExp(r'^[1-9][0-9]*$').hasMatch(parts.first)) {
      throw const FormatException();
    }
    for (final String part in parts) {
      if (part.isEmpty ||
          part.endsWith('.') ||
          part.endsWith(' ') ||
          RegExp(r'[\\:\x00-\x1f<>|"?*]').hasMatch(part) ||
          RegExp(
            r'^(con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]) *(\.|$)',
            caseSensitive: false,
          ).hasMatch(part)) {
        throw const FormatException();
      }
    }
    return parts;
  }

  static String _read(
    SrsCore core,
    String path,
    String parent,
    String password,
  ) {
    final RandomAccessFile input = File(path).openSync();
    Directory? dest;
    try {
      if (ascii.decode(_exact(input, _magic.length)) != _magic) {
        throw const FormatException();
      }
      final String salt = ascii.decode(_exact(input, 32));
      if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(salt)) {
        throw const FormatException();
      }
      final _Frames frames = _Frames(core, input, password, salt);
      while (true) {
        final Object? header = jsonDecode(utf8.decode(frames.read(65536)));
        if (header is! List<Object?>) throw const FormatException();
        if (header.isEmpty) {
          if (dest == null || input.positionSync() != input.lengthSync()) {
            throw const FormatException();
          }
          return dest.path;
        }
        if (header.length != 2 || header[0] is! String || header[1] is! int) {
          throw const FormatException();
        }
        final List<String> parts = validatedParts(header.first! as String);
        final int size = header.last! as int;
        if (size < 0 || size > input.lengthSync() - input.positionSync()) {
          throw const FormatException();
        }
        dest ??= Directory(
          Directory(parent).resolveSymbolicLinksSync(),
        ).createTempSync('media-');
        final File file = File(p.joinAll(<String>[dest.path, ...parts]));
        if (!p.isWithin(dest.path, file.path)) throw const FormatException();
        file.parent.createSync(recursive: true);
        if (!p.isWithin(dest.path, file.parent.resolveSymbolicLinksSync())) {
          throw const FormatException();
        }
        file.createSync(exclusive: true);
        final RandomAccessFile out = file.openSync(mode: FileMode.writeOnly);
        try {
          for (int offset = 0; offset < size; offset += _block) {
            final int expected = (size - offset).clamp(1, _block);
            final Uint8List bytes = frames.read(expected);
            if (bytes.length != expected) throw const FormatException();
            out.writeFromSync(bytes);
          }
        } finally {
          out.closeSync();
        }
      }
    } catch (_) {
      dest?.deleteSync(recursive: true);
      rethrow;
    } finally {
      input.closeSync();
    }
  }
}

/// 加密音乐备份里可预期的业务失败。包内容不合法抛 [FormatException]、读写失败抛
/// [FileSystemException]、口令不对由内核报 `SrsCoreException`——都是 [Exception]；
/// 原生库加载失败是 `Error`，不归这里，照样往外抛。
final class LockedMusicBackupException implements Exception {
  const LockedMusicBackupException(this.failure);

  final LockedMusicBackupFailure failure;

  @override
  String toString() => 'LockedMusicBackupException(${failure.name})';
}

enum LockedMusicBackupFailure {
  /// 口令短于 [LockedMusicBackup.minPassphraseLength]。
  weakPassphrase,

  /// 没有上锁的本地音乐来源。
  noLockedFolders,

  /// 上锁的来源里一个文件都没有。
  noFiles,
}

Uint8List _exact(RandomAccessFile file, int length) {
  final Uint8List value = file.readSync(length);
  if (value.length != length) throw const FormatException();
  return value;
}

final class _Frames {
  _Frames(this.core, this.file, String password, String salt)
    : key =
          core.sync2(SrsKernelOp.deriveKey, <String, Object?>{
                'passphrase': password,
                'salt': salt,
                'm': 65536,
                't': 3,
                'p': 1,
              }).map['key']!
              as String;
  final SrsCore core;
  final RandomAccessFile file;
  final String key;
  int index = 0;

  Uint8List _apply(SrsKernelOp op, Uint8List bytes) {
    final String name = 'fushi-music-backup-v1-$index';
    index++;
    return core
        .sync2(
          op,
          <String, Object?>{'key': key, 'name': name},
          <Uint8List>[bytes],
        )
        .files
        .single
        .$2;
  }

  void write(Uint8List bytes) {
    final Uint8List sealed = _apply(SrsKernelOp.seal, bytes);
    file.writeFromSync(
      (ByteData(4)..setUint32(0, sealed.length)).buffer.asUint8List(),
    );
    file.writeFromSync(sealed);
  }

  Uint8List read(int max) {
    final int n = ByteData.sublistView(_exact(file, 4)).getUint32(0);
    if (n < 1 || n > max + 4096) throw const FormatException();
    final Uint8List plain = _apply(SrsKernelOp.open, _exact(file, n));
    if (plain.length > max) throw const FormatException();
    return plain;
  }
}
