// 「旧路径所在的存储在线」的共用判据（搬家判据与按内容认身份都调它）。
//
// 钉子：卷根按挂载容器取到卷那一层——安卓 SD 卡 `/storage/<卷号>` 没装上时 `/` 照样在，
// 只看 `/` 会把「盘不在」当成「文件不在、盘在线」，把旧行改指走。
import 'dart:io';

import 'package:fushi_engine/media/video/intake/video_storage_presence.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('videoStorageVolumeRoot', () {
    test('Windows 盘符与 UNC 共享取盘根', () {
      expect(videoStorageVolumeRoot(r'D:\Anime\ep01.mkv'), r'D:\');
      expect(videoStorageVolumeRoot('E:/Anime/ep01.mkv'), 'E:/');
      expect(
        videoStorageVolumeRoot(r'\\nas\media\Anime\ep01.mkv'),
        r'\\nas\media',
      );
    });

    test('安卓可插拔存储取到卷号那一层', () {
      expect(
        videoStorageVolumeRoot('/storage/1A2B-3C4D/Movies/ep01.mkv'),
        '/storage/1A2B-3C4D',
      );
      expect(
        videoStorageVolumeRoot('/storage/emulated/0/Movies/ep01.mkv'),
        '/storage/emulated/0',
      );
      expect(
        videoStorageVolumeRoot('/mnt/media_rw/1A2B-3C4D/ep01.mkv'),
        '/mnt/media_rw/1A2B-3C4D',
      );
    });

    test('macOS / Linux 的挂载容器', () {
      expect(
        videoStorageVolumeRoot('/Volumes/Backup/Anime/ep01.mkv'),
        '/Volumes/Backup',
      );
      expect(
        videoStorageVolumeRoot('/media/alice/USB/Anime/ep01.mkv'),
        '/media/alice/USB',
      );
      expect(
        videoStorageVolumeRoot('/run/media/alice/USB/ep01.mkv'),
        '/run/media/alice/USB',
      );
      expect(videoStorageVolumeRoot('/mnt/nas/ep01.mkv'), '/mnt/nas');
    });

    test('不在挂载容器下取 /，相对路径判不出', () {
      expect(videoStorageVolumeRoot('/home/alice/ep01.mkv'), '/');
      expect(videoStorageVolumeRoot('/data/user/0/app/ep01.mkv'), '/');
      expect(videoStorageVolumeRoot('Anime/ep01.mkv'), isNull);
      expect(videoStorageVolumeRoot('ep01.mkv'), isNull);
    });
  });

  group('videoRowFilePresence', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('fushi-storage-presence-');
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test('文件在 / 不在而盘在线 / 判不出存储', () async {
      final File present = File(p.join(temp.path, 'ep01.mkv'))
        ..writeAsBytesSync(<int>[1, 2, 3]);
      expect(
        await videoRowFilePresence(present.path),
        VideoRowFilePresence.present,
      );
      expect(
        await videoRowFilePresence(p.join(temp.path, 'gone', 'ep02.mkv')),
        VideoRowFilePresence.missing,
      );
      expect(
        await videoRowFilePresence('relative/ep03.mkv'),
        VideoRowFilePresence.storageOffline,
      );
    });

    test('卷根不在：按存储不在线处理，不当成文件没了', () async {
      expect(
        await videoRowFilePresence('/storage/FUSHI-0FF1/Movies/ep01.mkv'),
        VideoRowFilePresence.storageOffline,
      );
    });
  });
}
