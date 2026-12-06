// 反馈 HfXM-ECaE8：iOS 单个导入的视频过一阵变成「找不到文件」。
//
// 根因：视频导入 / 播放页「重新选择文件」用丢掉出处的 `pickRealFilePath`，把 iOS
// file_picker import 模式交回的 `NSTemporaryDirectory()` 临时副本（安卓降级时是 app
// cache 副本）原样写进 `VideoBooks.videoPath`；系统清 tmp 或词典导入调
// `FilePicker.clearTemporaryFiles()` 后路径失效。修复：持久化前经
// `adoptPickedVideoCopy` 把临时副本挪进 `<support>/imported_videos/<bookUid>/<n>/`。
//
// 拍板台 design-b3-d3-playlist-ledger：落点只能是选择器副本区域（由函数自己取），区域里
// 已有的副本只由受管文件账本回收，收编时一个都不删。
import 'dart:io';

import 'package:test/test.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/video_local_files.dart'
    show adoptPickedVideoCopy;
import 'package:path/path.dart' as p;

void main() {
  late Directory sandbox;
  late Directory pickerTmp;
  late Directory copiesRoot;
  late EnginePaths previousPaths;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('picked_video_adopt_');
    pickerTmp = await Directory(p.join(sandbox.path, 'tmp')).create();
    previousPaths = enginePaths;
    enginePaths = FixedEnginePaths(
      documents: Directory(p.join(sandbox.path, 'documents')),
      support: Directory(p.join(sandbox.path, 'support')),
      temp: Directory(p.join(sandbox.path, 'cache')),
    );
    copiesRoot = await enginePaths.pickedVideoCopiesDirectory();
  });

  tearDown(() async {
    enginePaths = previousPaths;
    if (await sandbox.exists()) await sandbox.delete(recursive: true);
  });

  Future<File> pickerCopy(String name, String content) async {
    final File f = File(p.join(pickerTmp.path, name));
    await f.writeAsString(content);
    return f;
  }

  test('选择器副本区域就是 <support>/imported_videos', () {
    expect(copiesRoot.path, p.join(sandbox.path, 'support', 'imported_videos'));
  });

  test('临时副本被挪进选择器副本区域：返回新路径、内容不变、原 tmp 副本已移走', () async {
    final File picked = await pickerCopy('E01.mkv', 'video-bytes');

    final String stored = await adoptPickedVideoCopy(
      pickedPath: picked.path,
      isRealPath: false,
      bookUid: 'video/E01',
    );

    expect(p.isWithin(copiesRoot.path, stored), isTrue);
    expect(p.basename(stored), 'E01.mkv');
    // bookUid 里的 `/` 不能变成额外的目录层级：<区域>/<uid>/<n>/<原名>。
    expect(p.dirname(p.dirname(p.dirname(stored))), copiesRoot.path);
    expect(await File(stored).readAsString(), 'video-bytes');
    expect(await picked.exists(), isFalse);
  });

  test('真实路径原样返回，不移动也不复制', () async {
    final File original = await pickerCopy('E02.mkv', 'original');

    final String stored = await adoptPickedVideoCopy(
      pickedPath: original.path,
      isRealPath: true,
      bookUid: 'video/E02',
    );

    expect(stored, original.path);
    expect(await original.exists(), isTrue);
    expect(await copiesRoot.exists(), isFalse);
  });

  test('同 bookUid 同名旧副本（重新选择文件）不被删、不被覆盖：新副本落到新序号目录', () async {
    final File first = await pickerCopy('E03.mkv', 'old');
    final String firstStored = await adoptPickedVideoCopy(
      pickedPath: first.path,
      isRealPath: false,
      bookUid: 'video/E03',
    );
    final File second = await pickerCopy('E03.mkv', 'new');

    final String secondStored = await adoptPickedVideoCopy(
      pickedPath: second.path,
      isRealPath: false,
      bookUid: 'video/E03',
    );

    expect(secondStored, isNot(firstStored));
    expect(p.basename(secondStored), 'E03.mkv');
    expect(await File(secondStored).readAsString(), 'new');
    // 旧副本留给账本：还被指着就保留，释放了才由回收器删。
    expect(await File(firstStored).readAsString(), 'old');
    expect(await second.exists(), isFalse);
  });

  test('同 bookUid 不同名的新副本落进新的序号目录，不进还装着旧副本的目录', () async {
    final File first = await pickerCopy('a.mp4', 'a');
    final String firstStored = await adoptPickedVideoCopy(
      pickedPath: first.path,
      isRealPath: false,
      bookUid: 'video/AB',
    );
    final File second = await pickerCopy('b.mp4', 'b');

    final String secondStored = await adoptPickedVideoCopy(
      pickedPath: second.path,
      isRealPath: false,
      bookUid: 'video/AB',
    );

    expect(p.basename(p.dirname(firstStored)), '0');
    expect(p.basename(p.dirname(secondStored)), '1');
    expect(await File(firstStored).readAsString(), 'a');
    expect(await File(secondStored).readAsString(), 'b');
  });

  test('rename 与删源都失败时只撤掉本次写入，在册旧副本还在', () async {
    final File first = await pickerCopy('a.mp4', 'a');
    final String firstStored = await adoptPickedVideoCopy(
      pickedPath: first.path,
      isRealPath: false,
      bookUid: 'video/LOCK',
    );
    final File second = await pickerCopy('b.mp4', 'b');
    // 让 rename 与删源都失败、copy（只读源）照样成功：Windows 上占着一个打开句柄
    // （不带 FILE_SHARE_DELETE），POSIX 上把源目录设成只读。
    RandomAccessFile? holder;
    if (Platform.isWindows) {
      holder = await second.open();
    } else {
      await Process.run('chmod', <String>['555', pickerTmp.path]);
    }
    try {
      await expectLater(
        adoptPickedVideoCopy(
          pickedPath: second.path,
          isRealPath: false,
          bookUid: 'video/LOCK',
        ),
        throwsA(isA<FileSystemException>()),
      );
    } finally {
      await holder?.close();
      if (!Platform.isWindows) {
        await Process.run('chmod', <String>['755', pickerTmp.path]);
      }
    }

    expect(await File(firstStored).readAsString(), 'a');
    expect(await second.exists(), isTrue);
    // 本次新建的 1/ 整个撤掉，不留两份。
    expect(
      await Directory(p.join(p.dirname(p.dirname(firstStored)), '1')).exists(),
      isFalse,
    );
  });

  test('已经在区域里的路径（失败重试）原样返回', () async {
    final File picked = await pickerCopy('E04.mkv', 'x');
    final String stored = await adoptPickedVideoCopy(
      pickedPath: picked.path,
      isRealPath: false,
      bookUid: 'video/E04',
    );

    expect(
      await adoptPickedVideoCopy(
        pickedPath: stored,
        isRealPath: false,
        bookUid: 'video/E04',
      ),
      stored,
    );
    expect(await File(stored).exists(), isTrue);
  });

  test('源码守卫：持久化 videoPath 的拾取点不得用丢出处的 pickRealFilePath', () {
    const List<String> persistingPickers = <String>[
      'lib/src/media/video/video_import_dialog.dart',
      'lib/src/pages/implementations/video_fushi_page.dart',
    ];
    final RegExp lossyCall = RegExp(r'\bpickRealFilePath\(');
    for (final String rel in persistingPickers) {
      final String src = File(rel).readAsStringSync();
      expect(
        lossyCall.hasMatch(src),
        isFalse,
        reason: '$rel 仍调 pickRealFilePath',
      );
      expect(
        src.contains('adoptPickedVideoCopy('),
        isTrue,
        reason: '$rel 落库前必须经 adoptPickedVideoCopy 处理临时副本',
      );
    }
  });
}
