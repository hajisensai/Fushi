import 'dart:io';

import 'package:fushi_engine/asr/asr_job_tree.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `asr_jobs` 的任务树布局由管线自己声明（[AsrJobTree]）；存储页的所有者只调
/// [listAsrJobEntriesSync]，不再抄一份「哪些目录是任务根 / 产物目录」。
void main() {
  late Directory root;

  setUp(() => root = Directory.systemTemp.createTempSync('asr_job_tree_test'));
  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄延迟释放：留给系统临时目录清理。
    }
  });

  void write(String relative, String content) {
    final File f = File(p.join(root.path, relative));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content);
  }

  int treeBytes(String path) {
    final FileSystemEntityType type = FileSystemEntity.typeSync(path);
    if (type == FileSystemEntityType.file) return File(path).lengthSync();
    int sum = 0;
    for (final FileSystemEntity e in Directory(
      path,
    ).listSync(recursive: true, followLinks: false)) {
      if (e is File) sum += e.lengthSync();
    }
    return sum;
  }

  test('视频字幕管线的目录就是它声明的任务树', () {
    expect(kVideoSubtitleJobTree.name, 'video_subtitles');
    expect(kVideoSubtitleJobTree.registeredOutputDirName, 'disc_out');
    expect(
      kVideoSubtitleJobTree.registeredOutputRootUnder(root.path),
      p.join(root.path, 'video_subtitles', 'disc_out'),
    );
    expect(
      () => const AsrJobTree(name: 'x').registeredOutputRootUnder(root.path),
      throwsStateError,
    );
  });

  test('任务根展开到任务、已登记产物单列且标记；其余子项各一条；每个文件恰好一条', () {
    write('video_subtitles/aaa/drafts.json', 'xxxx');
    write('video_subtitles/aaa/state.json', '{"videoPath": "/v/ep01.mkv"}');
    write('video_subtitles/bbb.zh/state.json', '{"videoPath": "/v/ep02.mkv"}');
    write('video_subtitles/broken/state.json', '{not json');
    write('video_subtitles/disc_out/ccc/00001.ja.srt', 'srt');
    write('video_subtitles/disc_out/empty/.keep', '');
    write('music_subtitles/out/ddd/a.ja.srt', 'lyrics');
    write('music_subtitles/plugin_audio/x.m4a', 'audio');
    write('0f0f/transcript.srt', 'upstream');
    write('shared.bin', 'file');

    const AsrJobTree music = AsrJobTree(
      name: 'music_subtitles',
      registeredOutputDirName: 'out',
    );
    final List<AsrJobEntry> entries = listAsrJobEntriesSync(
      root.path,
      const <AsrJobTree>[kVideoSubtitleJobTree, music],
    );

    expect(
      <String, bool>{
        for (final AsrJobEntry e in entries) e.label: e.registeredOutput,
      },
      <String, bool>{
        'video_subtitles/ep01.mkv': false,
        'video_subtitles/ep02.mkv (zh)': false,
        // state.json 读不出来：退回目录名。
        'video_subtitles/broken': false,
        'video_subtitles/disc_out/00001.ja.srt': true,
        'video_subtitles/disc_out/.keep': true,
        'music_subtitles/out/a.ja.srt': true,
        'music_subtitles/plugin_audio': false,
        '0f0f': false,
        'shared.bin': false,
      },
    );
    expect(
      entries.singleWhere((AsrJobEntry e) => e.label == 'shared.bin').isFile,
      isTrue,
    );
    // 条目之和 == 整树之和：没有漏掉的文件，也没有被数两遍的。
    expect(
      entries.fold<int>(0, (int sum, AsrJobEntry e) => sum + treeBytes(e.path)),
      treeBytes(root.path),
    );
  });

  test('没声明的任务根不展开；每棵树只认自己声明的产物目录', () {
    write('video_subtitles/out/zzz/a.srt', 'x');
    write('music_subtitles/out/ddd/a.ja.srt', 'y');

    final List<AsrJobEntry> entries = listAsrJobEntriesSync(
      root.path,
      const <AsrJobTree>[kVideoSubtitleJobTree],
    );
    expect(
      <String, bool>{
        for (final AsrJobEntry e in entries) e.label: e.registeredOutput,
      },
      <String, bool>{
        // 视频树的产物目录是 disc_out，`out` 在它那里只是一个普通任务目录。
        'video_subtitles/out': false,
        'music_subtitles': false,
      },
    );
  });

  test('根不存在 = 没有条目', () {
    expect(
      listAsrJobEntriesSync(p.join(root.path, 'missing'), const <AsrJobTree>[
        kVideoSubtitleJobTree,
      ]),
      isEmpty,
    );
  });
}
