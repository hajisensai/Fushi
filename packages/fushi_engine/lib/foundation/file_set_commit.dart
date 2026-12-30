/// 几份必须互相对得上的文件一次换掉（字幕稿与它导出的 SRT / ASS、识别稿与它的记录、
/// 转录稿与逐字时间、演出稿与账本）。
///
/// 单个文件的原子写管不了「换完第一份、还没换第二份」时断电：留下的一半要么永远对不上，要么
/// 因为归属哈希没跟上而被当成用户改过。这里先把每份文件的新旧内容写进一份日志，再逐个替换，
/// 最后删日志；打开这组文件的地方先 [FileSetCommit.settle]，上次断在哪里就从哪里接着做完。
///
/// 日志只认内容，不认时间：某一份现在既不是旧内容也不是新内容（或已经被删掉），说明断电之后
/// 用户动过它，那一份跳过、不盖。所在的目录不在（盘没接上）或写不进去的那几份记在日志里欠着，
/// 下次再补。
///
/// **日志说了不算**：能写、能删哪些文件由调用方在构造时定死（[FileSetCommit.files] 与
/// [FileSetCommit.copies]），日志只能在这份名单里挑。有一条不在名单里、重复、或超过大小与条数
/// 上限，整份作废：删掉日志，一个文件都不动。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:fushi_core/entity_write_gate.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// 一份文件要换成什么。
class FileSetChange {
  const FileSetChange(this.path, this.bytes, {this.expected});

  FileSetChange.text(this.path, String content, {this.expected})
    : bytes = utf8.encode(content);

  final String path;

  /// 新内容；null = 删掉这份文件。
  final List<int>? bytes;

  /// 现在的内容要满足的条件（归属核对：不是自己写的就不盖）。不满足时整组都不写，抛
  /// [FileSetConflict]。文件不存在时不满足。
  final bool Function(Uint8List current)? expected;
}

/// 要换的某一份文件在动手之前（或替换到一半时）已经被别人改过；这一组什么都没写下。
class FileSetConflict implements Exception {
  const FileSetConflict(this.path);

  final String path;

  @override
  String toString() => 'FileSetConflict($path)';
}

/// 名字事先不知道的拷贝：某个目录里直接放着的、名字符合 [name] 的文件。只许就地换内容，不许
/// 新建或删除。
class FileSetCopies {
  const FileSetCopies({required this.directory, required this.name});

  /// 真的要核对时才问；null = 没有这样的目录。
  final Future<Directory?> Function() directory;

  /// 整个文件名（含扩展名）要匹配的样子。
  final RegExp name;

  /// [path] 是这样的拷贝时返回它的路径，否则 null。
  Future<String?> resolve(String path) async {
    final String file = p.basename(path);
    if (!name.hasMatch(file)) return null;
    final Directory? root = await directory();
    return root != null &&
            p.dirname(p.canonicalize(path)) == p.canonicalize(root.path)
        ? p.join(root.path, file)
        : null;
  }
}

/// 一组文件的提交口；同一份 [journal] 的提交与续做在进程内排成一队。
class FileSetCommit {
  FileSetCommit(this.journal, {required Iterable<String> files, this.copies})
    : files = <String, String>{
        for (final String path in files) p.canonicalize(path): path,
      };

  final File journal;

  /// 这一组可以换、可以删的文件（规整后的路径 → 调用方给的路径）。
  final Map<String, String> files;

  final FileSetCopies? copies;

  static final EntityWriteGate<String> _gate = EntityWriteGate<String>();

  static const int _version = 1;

  /// 一份日志最多记几份文件（含盘没接上而欠着的）。
  static const int _maxEntries = 32;

  /// 日志文件的大小上限。最长的转录稿连逐字时间的新旧两份也只有几十 MB。
  @visibleForTesting
  static int maxJournalBytes = 256 * 1024 * 1024;

  /// 测试模拟断电：每换一份文件之前调用。抛 [Error] 时不回滚，留下的就是断电那一刻的样子。
  @visibleForTesting
  static void Function(String path)? debugBeforeReplace;

  Future<T> _exclusive<T>(Future<T> Function() body) =>
      _gate.run(p.canonicalize(journal.path), body);

  /// 接着做完上次中断的提交；没有就什么都不做。正在进行的提交会先等它做完。
  Future<void> settle() => _exclusive(_settle);

  /// 把 [changes] 一起换掉。中途写失败：已经换掉的放回原样，原来的异常照抛。
  Future<void> commit(List<FileSetChange> changes) => _exclusive(() async {
    final List<_Entry> owed = await _settle();
    final List<_Entry> entries = <_Entry>[];
    for (final FileSetChange change in changes) {
      if (await _resolve(change.path) == null) {
        throw ArgumentError.value(change.path, 'path', 'not in this file set');
      }
      final Uint8List? before = await _read(change.path);
      if (change.expected case final bool Function(Uint8List) expected
          when before == null || !expected(before)) {
        throw FileSetConflict(change.path);
      }
      owed.removeWhere((_Entry e) => p.equals(e.path, change.path));
      final _Entry entry = _Entry(change.path, before, change.bytes);
      if (!_same(entry.before, entry.after)) entries.add(entry);
    }
    if (entries.isEmpty) return _save(owed);
    for (final _Entry entry in entries) {
      if (entry.after != null) {
        await File(entry.path).parent.create(recursive: true);
      }
    }
    if (entries.length == 1 && owed.isEmpty) {
      return _replace(entries.single);
    }
    await _save(<_Entry>[...owed, ...entries]);
    try {
      for (final _Entry entry in entries) {
        await _replace(entry);
      }
    } on Exception {
      // 放不回去时日志还在，下次打开照日志做完：无论如何不会停在一半。
      for (final _Entry entry in entries) {
        if (_same(await _read(entry.path), entry.after)) {
          await _write(entry.path, entry.before);
        }
      }
      await _save(owed);
      rethrow;
    }
    await _save(owed);
  });

  /// 返回这次仍补不上的那几份。
  Future<List<_Entry>> _settle() async {
    // 每次打开都要看一眼、几乎总是没有：同步 stat 一次就返回，不为它让出事件循环。
    if (!journal.existsSync()) return <_Entry>[];
    final List<_Entry> entries;
    try {
      if (await journal.length() > maxJournalBytes) {
        throw const FormatException('file set journal is too large');
      }
      entries = await _decode(await journal.readAsString());
    } on FormatException catch (error, stack) {
      // 日志是原子写下的，读不懂只可能是别的版本或别人写的；指到名单外的一定不是这里写的。
      engineLog.log('FileSetCommit.settle', error, stack);
      await journal.delete();
      return <_Entry>[];
    }
    final List<_Entry> owed = <_Entry>[];
    for (final _Entry entry in entries) {
      try {
        // 这里写下的都是普通文件；成了链接就是断电之后别人放的，不顺着它读写。
        if (await FileSystemEntity.isLink(entry.path)) continue;
        final Uint8List? now = await _read(entry.path);
        if (now == null && !await File(entry.path).parent.exists()) {
          owed.add(entry);
        } else if (!_same(now, entry.after) && _same(now, entry.before)) {
          await _replace(entry);
        }
      } on FileSystemException catch (error, stack) {
        engineLog.log('FileSetCommit.settle', error, stack);
        owed.add(entry);
      }
    }
    await _save(owed);
    return owed;
  }

  static Future<void> _replace(_Entry entry) async {
    debugBeforeReplace?.call(entry.path);
    if (!_same(await _read(entry.path), entry.before)) {
      throw FileSetConflict(entry.path);
    }
    await _write(entry.path, entry.after);
  }

  static Future<void> _write(String path, Uint8List? bytes) async {
    if (bytes != null) return writeBytesAtomically(File(path), bytes);
    final File file = File(path);
    if (await file.exists()) await file.delete();
  }

  static Future<Uint8List?> _read(String path) async {
    final File file = File(path);
    return await file.exists() ? file.readAsBytes() : null;
  }

  static bool _same(Uint8List? a, Uint8List? b) =>
      const ListEquality<int>().equals(a, b);

  /// 写日志；没有要记的就删掉。
  Future<void> _save(List<_Entry> entries) async {
    if (entries.isEmpty) {
      if (await journal.exists()) await journal.delete();
      return;
    }
    int size = 0;
    for (final _Entry e in entries) {
      size +=
          ((e.before?.length ?? 0) + (e.after?.length ?? 0)) * 4 ~/ 3 + 1024;
    }
    if (size > maxJournalBytes || entries.length > _maxEntries) {
      throw FileSystemException('file set is too large', journal.path);
    }
    final String root = journal.parent.path;
    await journal.parent.create(recursive: true);
    await writeTextFileAtomically(
      journal,
      jsonEncode(<String, Object?>{
        'version': _version,
        'files': <Object?>[
          for (final _Entry e in entries)
            <String, Object?>{
              // 同目录下的记相对路径：数据目录整个搬走之后还对得上。
              'path': p.isWithin(root, e.path)
                  ? p.relative(e.path, from: root)
                  : e.path,
              if (e.before case final Uint8List b) 'before': base64Encode(b),
              if (e.after case final Uint8List b) 'after': base64Encode(b),
            },
        ],
      }),
    );
  }

  /// [path] 在名单里时返回调用方给的那个写法，否则 null。
  Future<String?> _resolve(String path) async =>
      files[p.canonicalize(path)] ?? await copies?.resolve(path);

  Future<List<_Entry>> _decode(String text) async {
    final Object? raw = jsonDecode(text);
    if (raw is! Map || raw['version'] != _version) {
      throw const FormatException('not a file set journal');
    }
    final Object? listed = raw['files'];
    if (listed is! List || listed.length > _maxEntries) {
      throw const FormatException('not a file set journal');
    }
    Uint8List? bytes(Object? value) => switch (value) {
      null => null,
      final String text => base64Decode(text),
      _ => throw const FormatException('bad file set journal entry'),
    };
    final Map<String, _Entry> entries = <String, _Entry>{};
    for (final Object? file in listed) {
      if (file is! Map || file['path'] is! String) {
        throw const FormatException('bad file set journal entry');
      }
      final String path = file['path']! as String;
      final String? target = await _resolve(
        p.isAbsolute(path) ? path : p.join(journal.parent.path, path),
      );
      final Uint8List? before = bytes(file['before']);
      final Uint8List? after = bytes(file['after']);
      if (target == null ||
          entries.containsKey(p.canonicalize(target)) ||
          (!files.containsKey(p.canonicalize(target)) &&
              (before == null || after == null))) {
        throw FormatException('file set journal names a foreign file', path);
      }
      entries[p.canonicalize(target)] = _Entry(target, before, after);
    }
    return entries.values.toList();
  }
}

class _Entry {
  _Entry(this.path, this.before, List<int>? after)
    : after = after == null ? null : Uint8List.fromList(after);

  final String path;

  /// 旧内容；null = 原来没有这份文件。
  final Uint8List? before;

  /// 新内容；null = 删掉。
  final Uint8List? after;
}
