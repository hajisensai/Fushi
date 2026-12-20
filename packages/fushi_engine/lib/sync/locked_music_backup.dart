import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart' show SrsKdf;
import 'package:fushi_srs/fushi_srs.dart' show SrsCore, SrsKernelOp;
import 'package:path/path.dart' as p;

/// 独立本地文件备份。只在导出前读一次锁定根；不打包主库、插件、凭据。
/// v1 (`FMBACK01`): 魔数、16 字节盐的 hex、若干长度前缀密文帧。帧号绑定 AAD，
/// 加密的 [相对路径, 长度] 后接固定分块，空数组是必需的终止帧。
/// v2 (`FMBACK02`): 相对路径的每一段做可逆百分号编码（归档内恒满足 [validatedParts]），
/// 恢复时按目标平台还原原名（POSIX）或确定性映射为 Windows 安全名（Windows）。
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
    final LockedMusicBackupReport report = await createWithReport(
      db: db,
      archivePath: archivePath,
      passphrase: passphrase,
    );
    return report.fileCount;
  }

  static Future<LockedMusicBackupReport> createWithReport({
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

  static Future<String> restore({
    required String archivePath,
    required String parentDirectory,
    required String passphrase,
    bool? forWindows,
  }) => _run<String>(
    passphrase,
    (SrsCore core) => _read(
      core,
      archivePath,
      parentDirectory,
      passphrase,
      forWindows: forWindows ?? Platform.isWindows,
    ),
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

  static const String _magicV1 = 'FMBACK01';
  static const String _magicV2 = 'FMBACK02';
  static const int _block = 1024 * 1024;

  static final RegExp _windowsUnsafeChar = RegExp(r'[\\:\x00-\x1f<>|"?*]');
  static final RegExp _windowsReservedName = RegExp(
    r'^(con|prn|aux|nul|com[0-9¹²³]|lpt[0-9¹²³]) *(\.|$)',
    caseSensitive: false,
  );
  static final RegExp _trailingDotsOrSpaces = RegExp(r'[. ]+$');

  static String _percentHex(int byte) =>
      '%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}';

  static int? _hexNibble(int codeUnit) {
    if (codeUnit >= 0x30 && codeUnit <= 0x39) return codeUnit - 0x30;
    if (codeUnit >= 0x41 && codeUnit <= 0x46) return codeUnit - 0x41 + 10;
    if (codeUnit >= 0x61 && codeUnit <= 0x66) return codeUnit - 0x61 + 10;
    return null;
  }

  /// 可逆地编码单段归档路径：转义 `%`、Windows 禁用字符、末尾 `.`/` ` 以及 Windows 保留设备名
  /// 首字符，保证编码结果在任何 OS 上都通过 [validatedParts] 且可由 [decodeArchiveSegment]
  /// 无损还原。
  static String encodeArchiveSegment(String segment) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains('\x00')) {
      throw const FormatException();
    }
    int trailingStart = segment.length;
    while (trailingStart > 0) {
      final int cu = segment.codeUnitAt(trailingStart - 1);
      if (cu != 0x2E && cu != 0x20) break;
      trailingStart--;
    }
    final StringBuffer out = StringBuffer();
    for (int i = 0; i < segment.length; i++) {
      final int cu = segment.codeUnitAt(i);
      final String ch = segment[i];
      if (cu == 0x25 || i >= trailingStart || _windowsUnsafeChar.hasMatch(ch)) {
        out.write(_percentHex(cu));
      } else {
        out.write(ch);
      }
    }
    String encoded = out.toString();
    if (_windowsReservedName.hasMatch(encoded)) {
      encoded = '${_percentHex(encoded.codeUnitAt(0))}${encoded.substring(1)}';
    }
    return encoded;
  }

  /// 还原 [encodeArchiveSegment] 编码的归档段；拒绝畸形转义、路径穿越（`.` / `..`）、`/` 与 NUL。
  static String decodeArchiveSegment(String segment) {
    if (segment.isEmpty) throw const FormatException();
    final StringBuffer out = StringBuffer();
    final List<int> pendingBytes = <int>[];
    void flushBytes() {
      if (pendingBytes.isEmpty) return;
      out.write(utf8.decode(pendingBytes));
      pendingBytes.clear();
    }

    int i = 0;
    while (i < segment.length) {
      final int cu = segment.codeUnitAt(i);
      if (cu == 0x25) {
        if (i + 2 >= segment.length) throw const FormatException();
        final int? hi = _hexNibble(segment.codeUnitAt(i + 1));
        final int? lo = _hexNibble(segment.codeUnitAt(i + 2));
        if (hi == null || lo == null) throw const FormatException();
        pendingBytes.add((hi << 4) | lo);
        i += 3;
      } else {
        flushBytes();
        out.writeCharCode(cu);
        i++;
      }
    }
    flushBytes();
    final String decoded = out.toString();
    if (decoded.isEmpty ||
        decoded == '.' ||
        decoded == '..' ||
        decoded.contains('/') ||
        decoded.contains('\x00')) {
      throw const FormatException();
    }
    return decoded;
  }

  /// 把已校验过的原路径段确定性映射为 Windows 安全文件名（保留扩展名）。
  static String sanitizeWindowsSegment(String segment) {
    if (segment.isEmpty ||
        segment == '.' ||
        segment == '..' ||
        segment.contains('/') ||
        segment.contains('\x00')) {
      throw const FormatException();
    }
    String out = segment.replaceAll(_windowsUnsafeChar, '_');
    out = out.replaceFirst(_trailingDotsOrSpaces, '_');
    if (_windowsReservedName.hasMatch(out)) {
      out = '_$out';
    }
    if (out.isEmpty || out == '.' || out == '..') return '_';
    return out;
  }

  /// 校验锁定目录根并收集要归档的常规文件条目（跳过目录内符号链接并记入 `skippedLinks`；
  /// 锁定根自身允许是目录符号链接；遇到 FIFO / socket 等非常规实体抛
  /// [LockedMusicBackupFailure.unsupportedFile]）。
  static ({
    List<({File file, String archiveName})> entries,
    List<String> skippedLinks,
  })
  collectBackupEntries(List<String> roots, {required String archivePath}) {
    final File archive = File(archivePath);
    final String resolved = p.join(
      archive.parent.resolveSymbolicLinksSync(),
      p.basename(archivePath),
    );
    final List<String> dirs = <String>[];
    for (final String root in roots) {
      final String real;
      try {
        real = Directory(root).resolveSymbolicLinksSync();
      } on FileSystemException {
        throw const FormatException();
      }
      if (FileSystemEntity.typeSync(real, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const FormatException();
      }
      if (p.equals(real, resolved) || p.isWithin(real, resolved)) {
        throw const FormatException();
      }
      dirs.add(real);
    }
    final List<({File file, String archiveName})> entries =
        <({File file, String archiveName})>[];
    final List<String> skippedLinks = <String>[];
    for (int i = 0; i < dirs.length; i++) {
      final String root = dirs[i];
      for (final FileSystemEntity entity in Directory(
        root,
      ).listSync(recursive: true, followLinks: false)) {
        final FileSystemEntityType entityType = FileSystemEntity.typeSync(
          entity.path,
          followLinks: false,
        );
        if (entityType == FileSystemEntityType.directory) continue;
        final String relPath = p.relative(entity.path, from: root);
        if (entity is Link || entityType == FileSystemEntityType.link) {
          skippedLinks.add(relPath);
          continue;
        }
        if (entity is! File || entityType != FileSystemEntityType.file) {
          throw LockedMusicBackupException(
            LockedMusicBackupFailure.unsupportedFile,
            path: relPath,
          );
        }
        if (!p.isWithin(root, entity.resolveSymbolicLinksSync())) {
          skippedLinks.add(relPath);
          continue;
        }
        final List<String> rawSegments = p.split(relPath);
        final String name = <String>[
          (i + 1).toString(),
          for (final String segment in rawSegments)
            encodeArchiveSegment(segment),
        ].join('/');
        validatedParts(name);
        entries.add((file: entity, archiveName: name));
      }
    }
    return (
      entries: entries,
      skippedLinks: List<String>.unmodifiable(skippedLinks),
    );
  }

  static LockedMusicBackupReport _write(
    SrsCore core,
    List<String> roots,
    String path,
    String passphrase,
  ) {
    final ({
      List<({File file, String archiveName})> entries,
      List<String> skippedLinks,
    })
    collected = collectBackupEntries(roots, archivePath: path);
    final File archive = File(path);
    archive.createSync(exclusive: true);
    try {
      final RandomAccessFile out = archive.openSync(mode: FileMode.writeOnly);
      try {
        final String salt = SrsKdf.fresh().saltHex;
        final _Frames frames = _Frames(core, out, passphrase, salt, version: 2);
        out.writeStringSync('$_magicV2$salt');
        int count = 0;
        for (final ({File file, String archiveName}) entry
            in collected.entries) {
          final RandomAccessFile input = entry.file.openSync();
          try {
            final int length = input.lengthSync();
            frames.write(
              utf8.encode(jsonEncode(<Object>[entry.archiveName, length])),
            );
            for (int offset = 0; offset < length; offset += _block) {
              frames.write(_exact(input, (length - offset).clamp(1, _block)));
            }
            if (input.lengthSync() != length) throw const FormatException();
            count++;
          } finally {
            input.closeSync();
          }
        }
        if (count == 0) {
          throw const LockedMusicBackupException(
            LockedMusicBackupFailure.noFiles,
          );
        }
        frames.write(utf8.encode('[]'));
        out.flushSync();
        return LockedMusicBackupReport(
          fileCount: count,
          skippedLinks: collected.skippedLinks,
        );
      } finally {
        out.closeSync();
      }
    } catch (_) {
      if (archive.existsSync()) archive.deleteSync();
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
          _windowsUnsafeChar.hasMatch(part) ||
          _windowsReservedName.hasMatch(part)) {
        throw const FormatException();
      }
    }
    return parts;
  }

  static String _read(
    SrsCore core,
    String path,
    String parent,
    String password, {
    required bool forWindows,
  }) {
    final RandomAccessFile input = File(path).openSync();
    Directory? dest;
    try {
      final String magic = ascii.decode(_exact(input, _magicV1.length));
      final int version = switch (magic) {
        _magicV1 => 1,
        _magicV2 => 2,
        _ => throw const FormatException(),
      };
      final String salt = ascii.decode(_exact(input, 32));
      if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(salt)) {
        throw const FormatException();
      }
      final _Frames frames = _Frames(
        core,
        input,
        password,
        salt,
        version: version,
      );
      final LockedMusicBackupRestorePathMapper pathMapper =
          LockedMusicBackupRestorePathMapper(forWindows: forWindows);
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
        final List<String> validated = validatedParts(header.first! as String);
        final List<String> parts = version == 1
            ? validated
            : pathMapper.mapParts(<String>[
                validated.first,
                for (int j = 1; j < validated.length; j++)
                  decodeArchiveSegment(validated[j]),
              ]);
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

/// 备份写入结果：成功写入的文件数与跳过的符号链接相对路径。
final class LockedMusicBackupReport {
  const LockedMusicBackupReport({
    required this.fileCount,
    this.skippedLinks = const <String>[],
  });

  final int fileCount;
  final List<String> skippedLinks;

  int get skippedLinkCount => skippedLinks.length;
}

/// 恢复阶段的路径物化器：POSIX 下无损还原解码后的原段；Windows 下把非法字符 / 尾点 /
/// 保留设备名确定性映射为安全段，目录按逻辑身份记忆映射、同目录碰撞自动带后缀消歧。
final class LockedMusicBackupRestorePathMapper {
  LockedMusicBackupRestorePathMapper({required this.forWindows});

  final bool forWindows;
  final Set<String> _seenRawPaths = <String>{};
  final Map<String, Map<String, String>> _dirMapByParent =
      <String, Map<String, String>>{};
  final Map<String, Set<String>> _usedByParent = <String, Set<String>>{};

  String _key(String segment) => forWindows ? segment.toLowerCase() : segment;

  List<String> mapParts(List<String> decodedParts) {
    if (decodedParts.length < 2 ||
        decodedParts.length > 128 ||
        !RegExp(r'^[1-9][0-9]*$').hasMatch(decodedParts.first)) {
      throw const FormatException();
    }
    for (int i = 1; i < decodedParts.length; i++) {
      final String seg = decodedParts[i];
      if (seg.isEmpty ||
          seg == '.' ||
          seg == '..' ||
          seg.contains('/') ||
          seg.contains('\x00')) {
        throw const FormatException();
      }
    }
    if (!_seenRawPaths.add(decodedParts.join('/'))) {
      throw const FormatException();
    }
    final List<String> out = <String>[decodedParts.first];
    String parentKey = decodedParts.first;
    for (int i = 1; i < decodedParts.length - 1; i++) {
      final String rawDir = decodedParts[i];
      final Map<String, String> dirMap = _dirMapByParent.putIfAbsent(
        parentKey,
        () => <String, String>{},
      );
      final String? existing = dirMap[rawDir];
      final String mapped;
      if (existing != null) {
        mapped = existing;
      } else {
        final Set<String> used = _usedByParent.putIfAbsent(
          parentKey,
          () => <String>{},
        );
        final String base = forWindows
            ? LockedMusicBackup.sanitizeWindowsSegment(rawDir)
            : rawDir;
        mapped = forWindows ? _disambiguate(base, used, isFile: false) : base;
        dirMap[rawDir] = mapped;
        used.add(_key(mapped));
      }
      out.add(mapped);
      parentKey = '$parentKey/$mapped';
    }
    final String rawFile = decodedParts.last;
    final Set<String> used = _usedByParent.putIfAbsent(
      parentKey,
      () => <String>{},
    );
    final String baseFile = forWindows
        ? LockedMusicBackup.sanitizeWindowsSegment(rawFile)
        : rawFile;
    final String mappedFile = forWindows
        ? _disambiguate(baseFile, used, isFile: true)
        : baseFile;
    used.add(_key(mappedFile));
    out.add(mappedFile);
    if (forWindows) {
      LockedMusicBackup.validatedParts(out.join('/'));
    }
    return out;
  }

  String _disambiguate(
    String candidate,
    Set<String> used, {
    required bool isFile,
  }) {
    if (!used.contains(_key(candidate))) return candidate;
    final int dot = isFile ? candidate.lastIndexOf('.') : -1;
    final String stem = dot > 0 && dot < candidate.length - 1
        ? candidate.substring(0, dot)
        : candidate;
    final String ext = dot > 0 && dot < candidate.length - 1
        ? candidate.substring(dot)
        : '';
    int suffix = 2;
    while (true) {
      final String next = '${stem}_$suffix$ext';
      if (!used.contains(_key(next))) return next;
      suffix++;
    }
  }
}

/// 加密音乐备份里可预期的业务失败。包内容不合法抛 [FormatException]、读写失败抛
/// [FileSystemException]、口令不对由内核报 `SrsCoreException`——都是 [Exception]；
/// 原生库加载失败是 `Error`，不归这里，照样往外抛。
final class LockedMusicBackupException implements Exception {
  const LockedMusicBackupException(this.failure, {this.path});

  final LockedMusicBackupFailure failure;

  /// [LockedMusicBackupFailure.unsupportedFile] 时触发失败的相对路径。
  final String? path;

  @override
  String toString() => path == null
      ? 'LockedMusicBackupException(${failure.name})'
      : 'LockedMusicBackupException(${failure.name}, path: $path)';
}

enum LockedMusicBackupFailure {
  /// 口令短于 [LockedMusicBackup.minPassphraseLength]。
  weakPassphrase,

  /// 没有上锁的本地音乐来源。
  noLockedFolders,

  /// 上锁的来源里一个文件都没有。
  noFiles,

  /// 上锁目录里存在无法归档的非常规文件（如 FIFO / socket）。
  unsupportedFile,
}

Uint8List _exact(RandomAccessFile file, int length) {
  final Uint8List value = file.readSync(length);
  if (value.length != length) throw const FormatException();
  return value;
}

final class _Frames {
  _Frames(
    this.core,
    this.file,
    String password,
    String salt, {
    required this.version,
  }) : key =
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
    final Uint8List plain = _apply(SrsKernelOp.open, _exact(file, n));
    if (plain.length > max) throw const FormatException();
    return plain;
  }
}
