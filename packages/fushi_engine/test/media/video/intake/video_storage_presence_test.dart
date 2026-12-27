// 「旧路径所在的存储在线」的共用判据（搬家判据与按内容认身份都调它）。
//
// 钉子：卷根按挂载容器取到卷那一层——安卓 SD 卡 `/storage/<卷号>` 没装上时 `/` 照样在，
// 只看 `/` 会把「盘不在」当成「文件不在、盘在线」，把旧行改指走。
import 'dart:io';

import 'package:fushi_engine/media/video/intake/video_storage_presence.dart';
import 'package:fushi_engine/media/source_library/library_prune_guard.dart'
    show directoriesBetween;
import 'package:fushi_engine/media/video/video_archive_sync.dart'
    show videoOriginalStorage;
import 'package:fushi_engine/media/video/media_path_probe.dart'
    show mediaVolumeKeyOf;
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

    test('BUG-6847 Windows 扩展长度路径取它自己的盘根 / 共享根，不是半个前缀', () {
      expect(
        videoStorageVolumeRoot(r'\\?\D:\Anime\ep01.mkv'),
        r'\\?\D:\',
        reason: r'`\\?\D:` 不是目录，拿它问在不在线恒为不在线',
      );
      expect(
        videoStorageVolumeRoot(r'\\?\UNC\nas\media\Anime\ep01.mkv'),
        r'\\?\UNC\nas\media\',
      );
      expect(
        videoStorageVolumeRoot(r'\\?\unc\nas\media\ep01.mkv'),
        r'\\?\unc\nas\media\',
      );
      expect(
        videoStorageVolumeRoot(r'\\?\Volume{1a2b}\ep01.mkv'),
        r'\\?\Volume{1a2b}\',
      );
      expect(videoStorageVolumeRoot(r'\\?\UNC\nas'), isNull);
    });

    test('BUG-6847 扩展长度路径：盘在线时文件不在 = 真没了', () async {
      final Directory temp = await Directory.systemTemp.createTemp(
        'fushi-ext-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final String extended = '\\\\?\\${temp.absolute.path}';
      expect(
        await videoStorageVolumeOnline(videoStorageVolumeRoot(extended)!),
        isTrue,
      );
      expect(
        await videoRowFilePresence('$extended\\gone.mkv'),
        VideoRowFilePresence.missing,
      );
    }, testOn: 'windows');

    test('BUG-6847 扩展长度路径：归档判据从上级目录走到盘根就停', () {
      for (final (String path, List<String> between)
          in <(String, List<String>)>[
            (
              r'\\?\D:\Anime\S1\a.mkv',
              <String>[r'\\?\D:\Anime\S1', r'\\?\D:\Anime'],
            ),
            (r'\\?\UNC\nas\media\S1\a.mkv', <String>[r'\\?\UNC\nas\media\S1']),
          ]) {
        expect(
          directoriesBetween(path, videoStorageVolumeRoot(path)!).toList(),
          between,
        );
        expect(videoOriginalStorage(path)?.root, videoStorageVolumeRoot(path));
      }
    }, testOn: 'windows');

    test('BUG-6847 媒体探测的卷键：扩展长度写法与普通写法是同一块盘', () {
      expect(
        mediaVolumeKeyOf(r'\\?\D:\Anime\a.mkv'),
        mediaVolumeKeyOf(r'D:\b.mkv'),
      );
      expect(
        mediaVolumeKeyOf(r'\\?\UNC\Nas\Media\a.mkv'),
        mediaVolumeKeyOf(r'\\nas\media\b.mkv'),
      );
      expect(
        mediaVolumeKeyOf(r'\\?\UNC\nas\media\a.mkv'),
        isNot(mediaVolumeKeyOf(r'\\?\UNC\other\media\a.mkv')),
        reason: '一台机器卡住不能把别的机器一起熔断',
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

    test('文件直接放在容器那一层：卷根退到文件所在目录，不取到文件自身', () {
      expect(videoStorageVolumeRoot('/media/data/ep01.mkv'), '/media/data');
      expect(videoStorageVolumeRoot('/media/alice/ep01.mkv'), '/media/alice');
      expect(
        videoStorageVolumeRoot('/run/media/alice/ep01.mkv'),
        '/run/media/alice',
      );
      expect(videoStorageVolumeRoot('/mnt/ep01.mkv'), '/mnt');
      expect(videoStorageVolumeRoot('/Volumes/ep01.mkv'), '/Volumes');
      expect(videoStorageVolumeRoot('/storage/ep01.mkv'), '/storage');
      expect(
        videoStorageVolumeRoot('/storage/emulated/ep01.mkv'),
        '/storage/emulated',
      );
      expect(videoStorageVolumeRoot('/storage/ABCD/ep01.mkv'), '/storage/ABCD');
    });

    test('卷根一定是路径的真祖先（每个挂载容器下各深度）', () {
      const List<String> containers = <String>[
        '/storage/emulated',
        '/storage',
        '/mnt/media_rw',
        '/mnt',
        '/Volumes',
        '/run/media/alice',
        '/media/alice',
        '/home/alice',
      ];
      for (final String container in containers) {
        for (int depth = 1; depth <= 3; depth++) {
          final String path = p.posix.joinAll(<String>[
            container,
            for (int i = 1; i < depth; i++) 'd$i',
            'ep01.mkv',
          ]);
          final String? root = videoStorageVolumeRoot(path);
          expect(root, isNotNull, reason: path);
          expect(
            p.posix.isWithin(root!, path),
            isTrue,
            reason: '$path -> $root',
          );
        }
      }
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
