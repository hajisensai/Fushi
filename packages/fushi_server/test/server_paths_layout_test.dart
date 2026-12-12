import 'dart:io';

import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// D1 / 第 3 批 D2-server：`ServerPaths` 的子目录由区域登记表（[kServerStorageAreas]）派生，
/// 两个宿主共有的子系统落点与 app 相同（v182 的旧落点由宿主步骤 `d2/layout_server` 搬过来，
/// 见 `server_layout_step_test.dart`）。这里把现在的磁盘布局原样钉住。
void main() {
  const String root = '/srv/fushi';
  final ServerPaths paths = ServerPaths(root);

  test('登记表构造得出来', () {
    expect(kServerStorageAreas.areas, isNotEmpty);
  });

  test('布局与 app 同形', () {
    expect(paths.syncData.path, p.join(root, 'support'));
    expect(paths.mangaOcrJobs.path, p.join(root, 'support', 'manga_ocr_jobs'));
    expect(paths.hostJobs.path, p.join(root, 'support', 'host_jobs'));
    expect(
      paths.dictionaryResources.path,
      p.join(root, 'documents', 'dictionaryResources'),
    );
    expect(paths.logs.path, p.join(root, 'logs'));
    expect(
      paths.interconnectProfiles.path,
      p.join(root, 'support', 'interconnect_profiles'),
    );
    expect(
      paths.torrentResume.path,
      p.join(root, 'documents', 'anime_downloads', 'resume'),
    );
    expect(
      paths.downloads.path,
      p.join(root, 'documents', 'anime_downloads', 'content'),
    );
    expect(
      paths.localAudioLibraries.path,
      p.join(root, 'support', 'local_audio'),
    );
    expect(paths.appCache.path, p.join(root, 'cache'));
  });

  test('ensureLayout 建的目录集合', () async {
    final Directory tmp = await Directory.systemTemp.createTemp('srv_layout');
    addTearDown(() => tmp.delete(recursive: true));
    final ServerPaths real = ServerPaths(tmp.path);
    await real.ensureLayout();
    final Set<String> created = <String>{
      for (final FileSystemEntity e in tmp.listSync(recursive: true))
        if (e is Directory) p.relative(e.path, from: tmp.path),
    };
    expect(created, <String>{
      'documents',
      'support',
      'tmp',
      'cache',
      p.join('support', 'host_jobs'),
      p.join('documents', 'dictionaryResources'),
      'logs',
    });
  });

  test('引擎共用区域在服务端与 app 同形', () async {
    expect(
      (await paths.videoCoversDirectory()).path,
      p.join(root, 'documents', 'video_covers'),
    );
    expect(
      (await paths.pickedVideoCopiesDirectory()).path,
      p.join(root, 'support', 'imported_videos'),
    );
  });
}
