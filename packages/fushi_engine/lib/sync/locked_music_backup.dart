import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart' show SrsKdf;
import 'package:fushi_srs/fushi_srs.dart'
    show SrsCore, SrsCoreException, SrsKernelOp;
import 'package:path/path.dart' as p;

/// 独立本地文件备份。只在导出前读一次锁定根；不打包主库、插件、凭据。
///
/// 格式：魔数（`FMBACK` + 两位版本号）、16 字节盐的 hex、若干长度前缀密文帧。帧号与版本
/// 绑定 AAD，加密的 `[相对路径, 长度]` 后接固定分块，空数组是必需的终止帧。
/// - v1（`FMBACK01`，只读）：相对路径是原文，只有各平台都合法的名字才写得进去。
/// - v2（`FMBACK02`）：相对路径逐段编码（[encodeSegment]），任何平台的名字都能写；
///   解出来时由 [LockedMusicBackupNames] 按目标目录能接受什么还原或改名。
abstract final class LockedMusicBackup {
  /// 备份口令的最短长度（去掉首尾空白后的码点数）。
  static const int minPassphraseLength = 12;

  /// 口令够不够长：去掉首尾空白后按码点（Unicode 标量）计，与对话框共用这一处判据。
  static bool acceptsPassphrase(String passphrase) =>
      passphrase.trim().runes.length >= minPassphraseLength;

  /// 写一份备份。链接（目录内的软链接 / 目录联接）和管道之类的特殊文件不进包，个数在
  /// 回执里：跟着链接走会把锁定目录以外的内容带进备份。
  static Future<LockedMusicBackupReport> create({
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
    return _run<LockedMusicBackupReport>(
      passphrase,
      (SrsCore core) => _write(core, roots, archivePath, passphrase),
    );
  }

  /// 解到 [parentDirectory] 下新建的目录并回它的路径；失败不留残件。包本身的问题抛
  /// [LockedMusicBackupException]，读写失败抛 [FileSystemException]。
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

  static const String _family = 'FMBACK';
  static const int _version = 2;
  static const int _block = 1024 * 1024;

  static final RegExp _unsafeChar = RegExp(r'[\\:\x00-\x1f<>|"?*]');
  static final RegExp _reservedName = RegExp(
    r'^(con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]) *(\.|$)',
    caseSensitive: false,
  );
  static final RegExp _trailing = RegExp(r'[. ]+$');

  static LockedMusicBackupReport _write(
    SrsCore core,
    List<String> roots,
    String path,
    String passphrase,
  ) {
    final File archive = File(path);
    final ({List<({File file, String name})> files, int skipped}) content =
        _collect(
          roots,
          p.join(archive.parent.resolveSymbolicLinksSync(), p.basename(path)),
        );
    if (content.files.isEmpty) {
      throw const LockedMusicBackupException(LockedMusicBackupFailure.noFiles);
    }
    archive.createSync(exclusive: true);
    try {
      final RandomAccessFile out = archive.openSync(mode: FileMode.writeOnly);
      try {
        final String salt = SrsKdf.fresh().saltHex;
        final _Frames frames = _Frames(core, out, passphrase, salt, _version);
        out.writeStringSync('${_family}0$_version$salt');
        for (final ({File file, String name}) entry in content.files) {
          final RandomAccessFile input = entry.file.openSync();
          try {
            final int length = input.lengthSync();
            frames.write(utf8.encode(jsonEncode(<Object>[entry.name, length])));
            for (int offset = 0; offset < length; offset += _block) {
              final int size = (length - offset).clamp(1, _block);
              final Uint8List bytes = input.readSync(size);
              if (bytes.length != size) throw _changed(entry.file);
              frames.write(bytes);
            }
            if (input.lengthSync() != length) throw _changed(entry.file);
          } finally {
            input.closeSync();
          }
        }
        frames.write(utf8.encode('[]'));
        out.flushSync();
        return LockedMusicBackupReport(
          files: content.files.length,
          skipped: content.skipped,
        );
      } finally {
        out.closeSync();
      }
    } catch (_) {
      archive.deleteSync();
      rethrow;
    }
  }

  static LockedMusicBackupException _changed(File file) =>
      LockedMusicBackupException(
        LockedMusicBackupFailure.sourceChanged,
        path: file.path,
      );

  /// 锁定目录下要进包的文件与包内名；[archive] 是备份自己的真实路径，不许落在锁定目录里。
  static ({List<({File file, String name})> files, int skipped}) _collect(
    List<String> roots,
    String archive,
  ) {
    final List<({File file, String name})> files =
        <({File file, String name})>[];
    int skipped = 0;
    for (final (int i, String root) in roots.indexed) {
      // 锁定目录自己可以是链接（用户选的就是它）；里面的链接不跟。
      final String real = Directory(root).resolveSymbolicLinksSync();
      if (p.isWithin(real, archive)) throw const FormatException();
      for (final FileSystemEntity entity in Directory(
        real,
      ).listSync(recursive: true, followLinks: false)) {
        if (entity is Directory) continue;
        if (entity is! File ||
            FileSystemEntity.typeSync(entity.path, followLinks: false) !=
                FileSystemEntityType.file ||
            !p.isWithin(real, entity.resolveSymbolicLinksSync())) {
          skipped++;
          continue;
        }
        final String name = <String>[
          '${i + 1}',
          ...p.split(p.relative(entity.path, from: real)).map(encodeSegment),
        ].join('/');
        try {
          validatedParts(name);
        } on FormatException {
          // 各段已编码成合法名，剩下只会是总长 / 层数超限。
          throw LockedMusicBackupException(
            LockedMusicBackupFailure.pathTooLong,
            path: entity.path,
          );
        }
        files.add((file: entity, name: name));
      }
    }
    return (files: files, skipped: skipped);
  }

  /// 把一段文件名编码成各平台都合法、且能原样还原的写法：`%`、Windows 不许的字符、
  /// 末尾的点和空格、保留设备名的首字母写成 `%XX`（都是 ASCII）。其余字符（含 Unicode
  /// 规范化形式）原样保留。
  static String encodeSegment(String segment) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains('\x00')) {
      throw const FormatException();
    }
    final int tail = segment.replaceFirst(_trailing, '').length;
    final bool reserved = _reservedName.hasMatch(segment);
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < segment.length; i++) {
      final String char = segment[i];
      if (char == '%' ||
          i >= tail ||
          (i == 0 && reserved) ||
          _unsafeChar.hasMatch(char)) {
        out.write(
          '%${char.codeUnitAt(0).toRadixString(16).toUpperCase().padLeft(2, '0')}',
        );
      } else {
        out.write(char);
      }
    }
    return out.toString();
  }

  /// [encodeSegment] 的逆。只认它写得出来的那一种写法：`%2F`、`%2E%2E`、多余 / 残缺的转义
  /// 一律 [FormatException]，藏不进路径分隔符或上级目录。
  static String decodeSegment(String encoded) {
    final String decoded = encoded.replaceAllMapped(
      RegExp('%([0-9A-F]{2})'),
      (Match m) => String.fromCharCode(int.parse(m[1]!, radix: 16)),
    );
    if (encodeSegment(decoded) != encoded) throw const FormatException();
    return decoded;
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
          _unsafeChar.hasMatch(part) ||
          _reservedName.hasMatch(part)) {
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
    try {
      return _unpack(core, input, parent, password);
    } on FormatException {
      throw const LockedMusicBackupException(LockedMusicBackupFailure.corrupt);
    } finally {
      input.closeSync();
    }
  }

  /// 文件头的版本号。不是这一族的文件、版本比本机认得的新，各报各的。
  static int _readVersion(RandomAccessFile input) {
    final String magic = latin1.decode(input.readSync(_family.length + 2));
    final int? version =
        magic.startsWith(_family) && magic.length == _family.length + 2
        ? int.tryParse(magic.substring(_family.length))
        : null;
    if (version == null || version < 1) {
      throw LockedMusicBackupException(
        magic.isNotEmpty && '${_family}0'.startsWith(magic)
            ? LockedMusicBackupFailure.truncated
            : LockedMusicBackupFailure.unrecognized,
      );
    }
    if (version > _version) {
      throw const LockedMusicBackupException(
        LockedMusicBackupFailure.newerFormat,
      );
    }
    return version;
  }

  static String _unpack(
    SrsCore core,
    RandomAccessFile input,
    String parent,
    String password,
  ) {
    final int version = _readVersion(input);
    final String salt = ascii.decode(_exact(input, 32));
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(salt)) {
      throw const FormatException();
    }
    final _Frames frames = _Frames(core, input, password, salt, version);
    Directory? dest;
    LockedMusicBackupNames? names;
    try {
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
        final List<String> stored = validatedParts(header.first! as String);
        final int size = header.last! as int;
        if (size < 0) throw const FormatException();
        // 头是认证过的，剩下的字节还不够正文长：文件尾巴没了。
        if (size > input.lengthSync() - input.positionSync()) {
          throw const LockedMusicBackupException(
            LockedMusicBackupFailure.truncated,
          );
        }
        final Directory root = dest ??= Directory(
          Directory(parent).resolveSymbolicLinksSync(),
        ).createTempSync('media-');
        final List<String> parts = (names ??= LockedMusicBackupNames.probe(
          root,
        )).place(version == 1 ? stored : stored.map(decodeSegment).toList());
        final File file = File(p.joinAll(<String>[root.path, ...parts]));
        if (!p.isWithin(root.path, file.path)) throw const FormatException();
        if (_exceedsPathLimit(file.path)) {
          throw LockedMusicBackupException(
            LockedMusicBackupFailure.pathTooLong,
            path: p.joinAll(parts),
          );
        }
        file.parent.createSync(recursive: true);
        if (!p.isWithin(root.path, file.parent.resolveSymbolicLinksSync())) {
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
    }
  }

  /// 整条路径超过系统上限（Windows 32767 个 UTF-16 单元，Apple 1024 字节，其余 4096 字节，
  /// 都含结尾的空字符）。单段的上限由 [LockedMusicBackupNames] 截短，不会走到这里。
  static bool _exceedsPathLimit(String path) => Platform.isWindows
      ? path.length >= 32767
      : utf8.encode(path).length >=
            (Platform.isMacOS || Platform.isIOS ? 1024 : 4096);
}

/// 备份写完的回执。
final class LockedMusicBackupReport {
  const LockedMusicBackupReport({required this.files, required this.skipped});

  /// 写进备份的文件数。
  final int files;

  /// 没进备份的链接与特殊文件数。
  final int skipped;
}

/// 解包时每一段落到什么名字：目标目录收得下原名就用原名，收不下才改。
///
/// 重名由**目标文件系统自己**判（[taken]：这个名字已经有东西了），不猜平台：大小写不分
/// （Windows、macOS 缺省）、NFC / NFD 当同一个名字（macOS）、改名后撞到一起，都在这里加
/// `_2`、`_3`…。目标目录是解包新建的，里面已有的只可能是本次解出来的。
final class LockedMusicBackupNames {
  LockedMusicBackupNames({
    required this.strict,
    required this.byteLimited,
    required this.taken,
  });

  /// 试写 [root] 量出它收得下什么（FAT / exFAT 盘、Android 共享存储与 Windows 一样不收
  /// `?` `:`；多数 Linux 盘的 255 上限按 UTF-8 字节算）。
  factory LockedMusicBackupNames.probe(Directory root) {
    bool accepts(String name) {
      final File file = File(p.join(root.path, name));
      try {
        file.createSync(exclusive: true);
      } on FileSystemException {
        return false;
      }
      file.deleteSync();
      return true;
    }

    return LockedMusicBackupNames(
      // Windows 上 `a:b` 会建成数据流而不是报错，不试。
      strict: Platform.isWindows || !accepts('probe?:'),
      byteLimited: !accepts('音' * _limit),
      taken: (List<String> parts) =>
          FileSystemEntity.typeSync(
            p.joinAll(<String>[root.path, ...parts]),
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound,
    );
  }

  static const int _limit = 255;

  /// 只收 Windows 合法的名字。
  final bool strict;

  /// 单段 255 的上限按 UTF-8 字节算，否则按 UTF-16 单元算。
  final bool byteLimited;

  final bool Function(List<String> parts) taken;

  final Map<String, String> _directories = <String, String>{};
  final Set<String> _files = <String>{};

  /// [raw]（原名逐段）落到目标目录里的各段。同一个目录每次都回同一个名字；同一个文件出现
  /// 两次是坏包。
  List<String> place(List<String> raw) {
    final List<String> out = <String>[];
    String key = '';
    for (final (int i, String segment) in raw.indexed) {
      key = '$key/$segment';
      final bool isFile = i == raw.length - 1;
      if (isFile && !_files.add(key)) throw const FormatException();
      String? name = isFile ? null : _directories[key];
      if (name == null) {
        int copy = 1;
        do {
          name = _candidate(segment, copy++, isFile: isFile);
        } while (taken(<String>[...out, name]));
        if (!isFile) _directories[key] = name;
      }
      out.add(name);
    }
    return out;
  }

  int _size(String text) =>
      byteLimited ? utf8.encode(text).length : text.length;

  String _candidate(String segment, int copy, {required bool isFile}) {
    String stem = segment;
    if (strict) {
      stem = stem
          .replaceAll(LockedMusicBackup._unsafeChar, '_')
          .replaceFirst(LockedMusicBackup._trailing, '_');
      if (LockedMusicBackup._reservedName.hasMatch(stem)) stem = '_$stem';
    }
    String extension = isFile ? p.extension(stem) : '';
    if (_size(extension) > 32) extension = '';
    stem = stem.substring(0, stem.length - extension.length);
    final String tail = '${copy == 1 ? '' : '_$copy'}$extension';
    final List<int> runes = stem.runes.toList();
    bool cut = false;
    while (runes.length > 1 &&
        _size('${String.fromCharCodes(runes)}$tail') > _limit) {
      runes.removeLast();
      cut = true;
    }
    if (!cut) return '$stem$tail';
    stem = String.fromCharCodes(runes);
    if (strict) stem = stem.replaceFirst(LockedMusicBackup._trailing, '_');
    return '$stem$tail';
  }
}

/// 加密音乐备份里可预期的失败。读写失败抛 [FileSystemException]；两者都是 [Exception]，
/// 原生库加载失败是 `Error`，不归这里，照样往外抛。
final class LockedMusicBackupException implements Exception {
  const LockedMusicBackupException(this.failure, {this.path});

  final LockedMusicBackupFailure failure;

  /// 出问题的文件（[LockedMusicBackupFailure.pathTooLong] /
  /// [LockedMusicBackupFailure.sourceChanged]）。
  final String? path;

  @override
  String toString() =>
      'LockedMusicBackupException(${failure.name}${path == null ? '' : ': $path'})';
}

enum LockedMusicBackupFailure {
  /// 口令短于 [LockedMusicBackup.minPassphraseLength]。
  weakPassphrase,

  /// 没有上锁的本地音乐来源。
  noLockedFolders,

  /// 上锁的来源里一个文件都没有。
  noFiles,

  /// 路径太长或层数太多：写备份时装不进包，或解包时超过目标系统的上限。
  pathTooLong,

  /// 备份期间源文件变了。
  sourceChanged,

  /// 不是加密音乐备份。
  unrecognized,

  /// 备份格式比本机认得的新。
  newerFormat,

  /// 备份不完整（文件尾巴没了）。
  truncated,

  /// 第一帧解不开：口令不对，或包的开头坏了（认证加密分不出这两样）。
  wrongPassphrase,

  /// 包坏了：后面的帧认证不过，或内容不合格式。
  corrupt,
}

Uint8List _exact(RandomAccessFile file, int length) {
  final Uint8List value = file.readSync(length);
  if (value.length != length) {
    throw const LockedMusicBackupException(LockedMusicBackupFailure.truncated);
  }
  return value;
}

final class _Frames {
  _Frames(this.core, this.file, String password, String salt, this.version)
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
  final int version;
  int index = 0;

  Uint8List _apply(SrsKernelOp op, Uint8List bytes) {
    final String name = 'fushi-music-backup-v$version-$index';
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
    final Uint8List sealed = _exact(file, n);
    final bool first = index == 0;
    final Uint8List plain;
    try {
      plain = _apply(SrsKernelOp.open, sealed);
    } on SrsCoreException {
      throw LockedMusicBackupException(
        first
            ? LockedMusicBackupFailure.wrongPassphrase
            : LockedMusicBackupFailure.corrupt,
      );
    }
    if (plain.length > max) throw const FormatException();
    return plain;
  }
}
