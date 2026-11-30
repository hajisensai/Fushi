/// `<support>/asr_jobs`（[EngineStorageArea.asrJobs]）下的任务树布局，由**写它的管线**
/// 声明（架构重构 D1：所有者枚举自己的条目）。
///
/// 以前存储页的扫描器自己抄了一份「哪些子目录是任务根、任务根里哪个目录装着已登记
/// 产物」（`kSubtitleJobRootNames` / `kSubtitleJobOutputDirNames`），管线一改布局它就
/// 悄悄算错。现在每条管线用一个 [AsrJobTree] 声明自己的任务根，取目录和枚举条目都
/// 从这同一个值出发：
///
/// - 视频字幕管线：`kVideoSubtitleJobTree`（`video_subtitle_pipeline.dart`）；
/// - 音乐字幕：app 的 `kMusicSubtitleJobTree`（`music_asr_subtitle_sink.dart`）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// `asr_jobs` 下的一棵任务树。
class AsrJobTree {
  const AsrJobTree({required this.name, this.registeredOutputDirName});

  /// `asr_jobs` 下的目录名。
  final String name;

  /// 任务根里装着**已登记产物**的目录名（库行 / 歌词库指着里面的文件，裸删会留下
  /// 悬空引用，所以它下面的条目不可从存储页删）。null = 这棵树没有这种目录。
  final String? registeredOutputDirName;

  /// 这棵树在 [asrJobsRoot] 下的绝对路径。
  String rootUnder(String asrJobsRoot) => p.join(asrJobsRoot, name);

  /// 已登记产物目录的绝对路径；这棵树没有时抛 [StateError]（编程错误）。
  String registeredOutputRootUnder(String asrJobsRoot) {
    final String? dirName = registeredOutputDirName;
    if (dirName == null) {
      throw StateError('asr job tree $name has no registered output dir');
    }
    return p.join(rootUnder(asrJobsRoot), dirName);
  }
}

/// [listAsrJobEntriesSync] 的一条：`asr_jobs` 下一个该单独列出来的东西。
class AsrJobEntry {
  const AsrJobEntry({
    required this.path,
    required this.label,
    required this.isFile,
    required this.registeredOutput,
  });

  final String path;

  /// 给人看的名字（任务目录名是哈希，取任务记着的媒体文件名）。
  final String label;

  final bool isFile;

  /// true = 已登记产物（不可从存储页删）；false = 任务缓存 / 中间文件（可删，重跑即得）。
  final bool registeredOutput;
}

/// 列出 [asrJobsRoot] 下该单独成条的东西（同步；调用方放后台 isolate）。
///
/// - [trees] 里的任务根展开一层：每个任务目录一条，名字取任务 `state.json` 记的媒体
///   文件名，非默认语言的任务带语言后缀；已登记产物目录再展开一层，每条标
///   [AsrJobEntry.registeredOutput]；
/// - 其余直接子项（上游转录任务、共用缓存文件）各一条。
///
/// 每个文件恰好落在一条里：条目之和 == 整树之和。
List<AsrJobEntry> listAsrJobEntriesSync(
  String asrJobsRoot,
  List<AsrJobTree> trees,
) {
  final Map<String, AsrJobTree> treeByName = <String, AsrJobTree>{
    for (final AsrJobTree tree in trees) tree.name: tree,
  };
  final List<AsrJobEntry> out = <AsrJobEntry>[];
  void add(FileSystemEntity e, String label, {required bool registered}) =>
      out.add(
        AsrJobEntry(
          path: e.path,
          label: label,
          isFile: e is File,
          registeredOutput: registered,
        ),
      );
  for (final FileSystemEntity child in _listOrEmpty(asrJobsRoot)) {
    final String name = p.basename(child.path);
    final AsrJobTree? tree = child is Directory ? treeByName[name] : null;
    if (tree == null) {
      add(child, name, registered: false);
      continue;
    }
    for (final FileSystemEntity job in _listOrEmpty(child.path)) {
      final String jobName = p.basename(job.path);
      if (job is Directory && jobName == tree.registeredOutputDirName) {
        for (final FileSystemEntity output in _listOrEmpty(job.path)) {
          add(
            output,
            '$name/$jobName/${_outputLabel(output)}',
            registered: true,
          );
        }
        continue;
      }
      add(job, '$name/${_jobLabel(job)}', registered: false);
    }
  }
  return out;
}

List<FileSystemEntity> _listOrEmpty(String dir) {
  try {
    return Directory(dir).listSync(followLinks: false);
  } on FileSystemException {
    // 不存在 / 并发删除 / 无权限：这一层没有条目。
    return const <FileSystemEntity>[];
  }
}

/// 任务目录的显示名：`state.json` 的 `videoPath` 文件名；任务目录名带语言后缀
/// （`<哈希>.<语言>`）时附上。读不到就用目录名。
String _jobLabel(FileSystemEntity job) {
  final String name = p.basename(job.path);
  if (job is! Directory) return name;
  String? media;
  try {
    final Object? state = jsonDecode(
      File(p.join(job.path, 'state.json')).readAsStringSync(),
    );
    if (state is Map && state['videoPath'] is String) {
      media = p.basename(state['videoPath'] as String);
    }
  } on FileSystemException {
    media = null;
  } on FormatException {
    media = null;
  }
  if (media == null || media.isEmpty) return name;
  final int dot = name.indexOf('.');
  return dot < 0 ? media : '$media (${name.substring(dot + 1)})';
}

/// 产物目录的显示名：里面第一个字幕文件名（目录名是哈希）；空目录用目录名。
String _outputLabel(FileSystemEntity output) {
  final String name = p.basename(output.path);
  if (output is! Directory) return name;
  final List<String> files = <String>[
    for (final FileSystemEntity e in _listOrEmpty(output.path))
      if (e is File) p.basename(e.path),
  ]..sort();
  return files.isEmpty ? name : files.first;
}
