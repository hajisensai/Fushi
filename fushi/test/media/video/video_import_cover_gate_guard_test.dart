import '../../helpers/dart_decl_ast.dart';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/source_guard.dart';

/// 按顺序在「掩注释 + 折叠空白」后的语料上找各步：`dart format` tall style
/// 会把实参折到下一行（如 `markAutoFrameAfterWrite(` 换行 `candidateUid,`），
/// 钉的是调用顺序而不是换行位置；折行带出的尾逗号（`,)`）同样归一掉。
/// 注释里的同名文字不算数。
void _expectOrdered(String source, List<String> markers) {
  final String code = compactCode(source).replaceAll(',)', ')');
  int previous = -1;
  for (final String rawMarker in markers) {
    final String marker = rawMarker
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(',)', ')');
    final int current = code.indexOf(marker, previous + 1);
    expect(
      current,
      greaterThan(previous),
      reason: 'expected marker after previous step: $marker',
    );
    previous = current;
  }
}

void main() {
  late String dialogSource;
  late String mainSource;
  late String externalIngestSource;

  setUpAll(() {
    dialogSource = File(
      'lib/src/media/video/video_import_dialog.dart',
    ).readAsStringSync();
    mainSource = File('lib/app_main.dart').readAsStringSync();
    externalIngestSource = File(
      'lib/src/media/video/external_video_ingest.dart',
    ).readAsStringSync();
  });

  test('视频导入自动封面统一保持 operation -> mutation 锁顺序', () {
    final String gate = DartSource(
      dialogSource,
    ).bodyCode('_runVideoImportCoverMutation');
    _expectOrdered(gate, <String>[
      'VideoScrapeOperationGate.tryEnterOperation()',
      'VideoCoverMutationGate.runExclusive<T>',
      'action(true)',
      'lease.release()',
    ]);
    expect(gate, contains('if (lease == null) return action(false)'));

    final String admission = DartSource(
      dialogSource,
    ).bodyCode('_admitAutoFrameCoverWrite');
    expect(admission, contains('allowsAutoFrameWrite(bookUid)'));
    final String commit = DartSource(
      dialogSource,
    ).bodyCode('_commitAutoFrameCoverWrite');
    expect(commit, contains('markAutoFrameAfterWrite(bookUid)'));
  });

  test('播放列表、单视频与流媒体把发布和指针提交留在统一临界区', () {
    final String playlist = DartSource(
      dialogSource,
    ).bodyCode('_importPlaylistFromPath');
    _expectOrdered(playlist, <String>[
      '_runVideoImportCoverMutation(',
      'admitSplitPlaylist(',
      '_admitAutoFrameCoverWrite(',
      'extractPlaylistCover(',
      'updateCover(',
      '_commitAutoFrameCoverWrite(',
    ]);

    final String local = DartSource(dialogSource).bodyCode('_doImport');
    _expectOrdered(local, <String>[
      '_runVideoImportCoverMutation(',
      'admitLocalFiles(',
      // 单文件按内容认身份：同一路径 / 同一份内容再导入复用已有行，不建重复行；
      // 选择器临时副本交给入库原语按最终 uid 收进持久目录。
      'identity: const VideoContentIdentity()',
      'transientCopy:',
      '_admitAutoFrameCoverWrite(',
      'extractVideoCover(',
      '_commitAutoFrameCoverWrite(',
    ]);

    // 流媒体导入的落库本体在门面 StreamVideoUrlImporter.importUrl（对话框与控制通道
    // 共用）；对话框的 _importStreamUrl 只经门面动手。
    final String stream = DartSource(dialogSource).bodyCode('importUrl');
    _expectOrdered(stream, <String>[
      '_runVideoImportCoverMutation(',
      'admitRemoteReferences(',
      // URL 的身份就是 streamVideoBookUid（与网页视频站 / 选集同一身份）：同一视频再导入
      // 复用已有条目。
      'VideoUidIdentity(streamVideoBookUid(url))',
      '_admitAutoFrameCoverWrite(',
      '_resolveYoutubeImportCover(',
      '_commitAutoFrameCoverWrite(',
    ]);
    expect(stream, contains('downloadCover: coverMetaStore != null'));
    final String dialogStream = DartSource(
      dialogSource,
    ).bodyCode('_importStreamUrl');
    expect(
      compactCode(dialogStream),
      contains('StreamVideoUrlImporter(widget.repo).importUrl('),
    );
    expect(dialogStream, isNot(contains('admitRemoteReferences(')));
  });

  test('YouTube 受保护或 maintenance 路径只取标题、不派生封面文件', () {
    final String youtube = DartSource(
      dialogSource,
    ).bodyCode('_resolveYoutubeImportCover');
    _expectOrdered(youtube, <String>[
      'resolveYoutubeMetadata(url)',
      'if (!downloadCover) return null',
      'AppPaths.videoCoversDirectory()',
      'downloadVideoCoverToPath(',
    ]);
  });

  test('系统外部打开的新视频也原子提交自动封面', () {
    // 入库逻辑在 external_video_ingest.dart（app 外打开与音乐库本地 MV 共用）。
    final String gate = DartSource(
      externalIngestSource,
    ).bodyCode('runExternalVideoCoverMutation');
    _expectOrdered(gate, <String>[
      'VideoScrapeOperationGate.tryEnterOperation()',
      'VideoCoverMutationGate.runExclusive<T>',
      'action(true)',
      'lease.release()',
    ]);
    expect(gate, contains('if (lease == null) return action(false)'));

    final String openExternal = DartSource(
      mainSource,
    ).bodyCode('_openExternalVideo');
    expect(openExternal, contains('_ingestExternalVideo(videoPath)'));
    expect(
      DartSource(mainSource).bodyCode('_ingestExternalVideo'),
      contains('upsertExternalVideoBook(repo, videoPath)'),
    );
    final String upsert = DartSource(
      externalIngestSource,
    ).bodyCode('upsertExternalVideoBook');
    _expectOrdered(upsert, <String>[
      'runExternalVideoCoverMutation(',
      'admitLocalFiles(',
      'allowsAutoFrameWrite(bookUid)',
      'extractVideoCover(',
      'markAutoFrameAfterWrite(bookUid)',
    ]);
  });
}
