/// 命令写「用户指定的输出文件」（`-o` / `--out`，以及由输入推出来的同名产物）的唯一写法。
///
/// 两步：动手之前 [refuseCliOutputs]（已存在没给 `--force`、输出就是输入、不是普通文件、
/// 写不进去 → 报错退出），然后 [writeCliOutputs]（先写同目录的草稿，成功才换上去）。命令自己不直接往
/// 输出路径写，也不删它（BUG-6838）。
library;

import 'dart:io';
import 'dart:math';

import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_engine/media/system_junk_entries.dart'
    show outputDraftFileName;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show replaceFileAtomically;
import 'package:path/path.dart' as p;

/// [outputs] 现在能不能写：能写返回 null，否则报错并返回退出码。
///
/// - 与 [inputs] 里任何一个是同一个文件 → 64，给了 [force] 也一样；
/// - 是目录 / 设备 / 管道 → 64（换文件的写法会把它顶掉）；
/// - 名字太长、目录只读之类建不出文件 → 1；[sidecars]（[outputs] 里的附带产物）只提醒，
///   不为它放弃主要的那一份；
/// - 已存在（断掉的链接也算）且没给 [force] → 1。[forceFlag] 是报错里教用户加的开关名。
ExitCode? refuseCliOutputs(
  CommandIo io,
  List<String> outputs, {
  required bool force,
  String forceFlag = '--force',
  Iterable<String> inputs = const <String>[],
  Iterable<String> sidecars = const <String>[],
}) {
  for (final String output in outputs) {
    if (inputs.any((String input) => isSameExistingFile(input, output))) {
      return io.fail(
        kExitUsage,
        tr(
          '输出不能覆盖输入文件: $output',
          'The output must not overwrite the input file: $output',
        ),
      );
    }
    final FileSystemEntityType type = FileSystemEntity.typeSync(output);
    // 设备 / 套接字：Dart 归不了类时报 notFound，但 exists 是真。
    final bool special =
        type == FileSystemEntityType.notFound && File(output).existsSync();
    if (special ||
        type != FileSystemEntityType.notFound &&
            type != FileSystemEntityType.file) {
      return io.fail(
        kExitUsage,
        tr(
          '输出路径不是普通文件: $output',
          'The output path is not a regular file: $output',
        ),
      );
    }
  }
  for (final String output in outputs) {
    final FileSystemException? problem = _tryCreate(output);
    if (problem == null) continue;
    final String message = _cannotWrite(output, problem);
    if (!sidecars.contains(output)) return io.fail(kExitFailure, message);
    io.err.writeln(message);
  }
  if (force) return null;
  final List<String> existing = outputs.where(_occupied).toList();
  if (existing.isEmpty) return null;
  return io.fail(
    kExitFailure,
    tr(
      '已存在: ${existing.join('、')}（加 $forceFlag 覆盖）',
      'Already exists: ${existing.join(', ')} (add $forceFlag to overwrite)',
    ),
  );
}

/// 写 [outputs]：[produce] 往草稿（与 [outputs] 一一对应、同目录、同扩展名，扩展名很长时不带）里写，返回 null
/// 表示成功、非 null 是已经报过的失败；成功后才把草稿换到输出路径上。返回 null 表示全部落位。
///
/// 草稿是这里独占新建的，失败时只删它，原来的文件不动。[produce] 删掉某个草稿 = 这一项没有产物。
/// 产物做好之后换不上去（没给 [force] 而期间冒出了同名文件、名字建不出来、改名失败）时草稿
/// 留着并报出路径：可能是跑了很久的结果。冒出同名文件时全部不换；某一项写不进去不耽误其余的。
Future<ExitCode?> writeCliOutputs(
  CommandIo io,
  List<String> outputs, {
  required bool force,
  required Future<ExitCode?> Function(List<File> drafts) produce,
}) async {
  final List<String> targets = outputs.map(_linkTarget).toList();
  final List<File> drafts = <File>[];
  final List<String> claimed = <String>[];
  // 要留下的草稿 → 为什么没换上去。
  final Map<File, String> kept = <File, String>{};
  try {
    for (final String output in targets) {
      await File(output).parent.create(recursive: true);
      final File draft = _draftFor(output);
      await draft.create(exclusive: true);
      drafts.add(draft);
    }
    final ExitCode? failed = await produce(drafts);
    if (failed != null) return failed;
    final Map<File, String> ready = <File, String>{
      for (final (int i, File draft) in drafts.indexed)
        if (draft.existsSync()) draft: targets[i],
    };
    if (!force) {
      for (final MapEntry<File, String> e in ready.entries) {
        try {
          if (_claim(e.value)) {
            claimed.add(e.value);
            continue;
          }
        } on FileSystemException catch (x) {
          kept[e.key] = _cannotWrite(e.value, x);
          continue;
        }
        kept.addAll(ready);
        return io.fail(
          kExitFailure,
          tr(
            '生成期间出现了同名文件，没有覆盖: ${e.value}\n结果留在 ${_paths(ready.keys)}',
            'A file with this name appeared meanwhile and was not overwritten: ${e.value}\nThe result is kept in ${_paths(ready.keys)}',
          ),
        );
      }
    }
    final List<String> written = <String>[];
    for (final MapEntry<File, String> e in ready.entries) {
      if (kept.containsKey(e.key)) continue;
      try {
        await replaceFileAtomically(e.key, File(e.value));
        claimed.remove(e.value);
        written.add(e.value);
      } on FileSystemException catch (x) {
        kept[e.key] = _cannotWrite(e.value, x);
      }
    }
    if (kept.isEmpty) return null;
    return io.fail(
      kExitFailure,
      <String>[
        for (final MapEntry<File, String> e in kept.entries) ...<String>[
          e.value,
          tr('结果留在 ${e.key.path}', 'The result is kept in ${e.key.path}'),
        ],
        for (final String target in written)
          tr('已写入 $target', 'Written to $target'),
      ].join('\n'),
    );
  } finally {
    for (final String target in claimed) {
      _releasePlaceholder(File(target));
    }
    for (final File draft in drafts) {
      if (!kept.containsKey(draft) && draft.existsSync()) await draft.delete();
    }
  }
}

String _cannotWrite(String path, FileSystemException x) {
  final String reason = x.osError?.message ?? x.message;
  return tr('写不进 $path: $reason', 'Cannot write $path: $reason');
}

/// 试着在 [output] 的位置建个文件再删掉（已有文件时换个草稿名试目录）：建不出来返回原因。
/// 为此新建的上级目录也收回，免得命令后来没跑成却留下空目录。
FileSystemException? _tryCreate(String output) {
  final String target = _linkTarget(output);
  final File probe = _occupied(target) ? _draftFor(target) : File(target);
  final List<Directory> missing = <Directory>[];
  for (
    Directory d = probe.parent;
    !d.existsSync() && d.path != d.parent.path;
    d = d.parent
  ) {
    missing.add(d);
  }
  try {
    probe.parent.createSync(recursive: true);
    probe.createSync(exclusive: true);
    _releasePlaceholder(probe);
    return null;
  } on FileSystemException catch (x) {
    return x;
  } finally {
    for (final Directory d in missing) {
      try {
        if (d.existsSync()) d.deleteSync();
      } on FileSystemException {
        // 期间有人往里放了东西：留着。
      }
    }
  }
}

/// 删掉自己占位的空文件；已经被别人换成有内容的就不动。
void _releasePlaceholder(File placeholder) {
  if (placeholder.existsSync() && placeholder.lengthSync() == 0) {
    placeholder.deleteSync();
  }
}

/// [a] 与 [b] 是不是磁盘上同一个文件（大小写不敏感卷、符号链接、硬链接都算）；有一个不存在就不是。
///
/// `identicalSync` 不跟随末级链接，所以先各自解开。
bool isSameExistingFile(String a, String b) {
  try {
    return FileSystemEntity.identicalSync(
      File(a).resolveSymbolicLinksSync(),
      File(b).resolveSymbolicLinksSync(),
    );
  } on FileSystemException {
    return false;
  }
}

/// 断掉的链接也占着这个名字：`exists` 看不见它。
bool _occupied(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) !=
    FileSystemEntityType.notFound;

/// 独占建一个空文件占住 [target] 这个名字；已经有人占着返回 false。「先查再改名」之间有空档，
/// 另一个进程正好写进来就会被盖掉。
bool _claim(String target) {
  if (_occupied(target)) return false;
  try {
    File(target).createSync(exclusive: true);
    return true;
  } on FileSystemException {
    if (_occupied(target)) return false;
    rethrow;
  }
}

/// 输出是链接时换它指向的文件，不把链接本身换成普通文件；断掉的链接没有可换的，换它自己。
String _linkTarget(String output) {
  if (!FileSystemEntity.isLinkSync(output)) return output;
  try {
    return File(output).resolveSymbolicLinksSync();
  } on FileSystemException {
    return output;
  }
}

final Random _random = Random.secure();

File _draftFor(String output) => File(
  p.join(
    p.dirname(output),
    outputDraftFileName(
      output,
      tag: _random.nextInt(1 << 32).toRadixString(16),
    ),
  ),
);

String _paths(Iterable<File> files) =>
    files.map((File f) => f.path).join(tr('、', ', '));
