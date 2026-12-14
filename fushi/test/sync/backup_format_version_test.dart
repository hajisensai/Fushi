import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi_core/fushi_core.dart';

/// 备份格式显式版本（第 3 批 D2-backup，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §4.1）：清单的 `formatVersion`、
/// 格式 1 才有的源设备内容根、格式 2 的随包散文件、读到更新格式时的拒绝。
void main() {
  BackupMeta newMeta({
    Map<String, String> externalFiles = const <String, String>{},
  }) => BackupMeta(
    appVersion: '4.0.0',
    schemaVersion: kFushiDbSchemaVersion,
    createdAt: DateTime.utc(2026, 12, 3),
    bookCount: 1,
    statsCount: 0,
    externalFiles: externalFiles,
  );

  Map<String, dynamic> legacyJson(Map<String, dynamic> extra) =>
      <String, dynamic>{
        'appVersion': '3.4.2',
        'schemaVersion': 182,
        'createdAt': DateTime.utc(2026, 11).toIso8601String(),
        ...extra,
      };

  group('format 2（本版写出）', () {
    test('清单写 formatVersion 与 externalFiles，不写源设备内容根', () {
      final Map<String, dynamic> json = newMeta(
        externalFiles: <String, String>{
          r'fushi-ext:D:\Clips\a.mp4': 'videos/v1/1-a.mp4',
        },
      ).toJson();
      expect(json['formatVersion'], kBackupFormatVersion);
      expect(json['externalFiles'], <String, String>{
        r'fushi-ext:D:\Clips\a.mp4': 'videos/v1/1-a.mp4',
      });
      for (final String legacy in <String>[
        'booksRoot',
        'audiobooksRoot',
        'fontsRoot',
        'localAudioRoot',
        'gameCoversRoot',
        'videoFiles',
      ]) {
        expect(json.containsKey(legacy), isFalse, reason: legacy);
      }
      final BackupMeta back = BackupMeta.fromJson(json);
      expect(back.formatVersion, kBackupFormatVersion);
      expect(back.externalFiles, <String, String>{
        r'fushi-ext:D:\Clips\a.mp4': 'videos/v1/1-a.mp4',
      });
      expect(back.packedVideoFileCount, 1);
    });

    test('格式 2 的包里出现格式 1 的字段按缺失处理，不拿它们拼根', () {
      final BackupMeta meta = BackupMeta.fromJson(<String, dynamic>{
        ...newMeta().toJson(),
        'booksRoot': '/src/docs/fushi_books',
        'videoFiles': <String, String>{'/src/a.mp4': 'v/1-a.mp4'},
      });
      expect(meta.booksRoot, isNull);
      expect(meta.videoFiles, isEmpty);
      expect(meta.sourceRoots.roots, isEmpty);
    });

    test('格式 2 的包内库已是逻辑路径：sourceRoots 为空表', () {
      expect(newMeta().sourceRoots.roots, isEmpty);
    });
  });

  group('format 1（v182 及以前，清单没有 formatVersion）', () {
    test('缺省为 1，内容根与 videoFiles 照读', () {
      final BackupMeta meta = BackupMeta.fromJson(
        legacyJson(<String, dynamic>{
          'booksRoot': '/src/docs/fushi_books',
          'videoFiles': <String, String>{'/src/a.mp4': 'v1/1-a.mp4'},
          // 格式 1 的包里不该有 externalFiles：不认。
          'externalFiles': <String, String>{'fushi-ext:/x': 'videos/x'},
        }),
      );
      expect(meta.formatVersion, 1);
      expect(meta.booksRoot, '/src/docs/fushi_books');
      expect(meta.videoFiles, <String, String>{'/src/a.mp4': 'v1/1-a.mp4'});
      expect(meta.externalFiles, isEmpty);
      expect(meta.packedVideoFileCount, 1);
      // 写回仍是格式 1 的形态（夹具用）。
      expect(meta.toJson().containsKey('formatVersion'), isFalse);
      expect(meta.toJson()['booksRoot'], '/src/docs/fushi_books');
    });

    test('documents 取任一 documents 子区域根的父目录（只勾了有声书的包也认得出）', () {
      final BackupMeta audioOnly = BackupMeta.fromJson(
        legacyJson(<String, dynamic>{
          'audiobooksRoot':
              '/data/user/0/app.fushi.reader/app_flutter/audiobooks',
        }),
      );
      expect(
        audioOnly.sourceRoots.pathOf(StorageRootId.documents),
        '/data/user/0/app.fushi.reader/app_flutter',
      );

      // 旧书库目录名（hoshi_books）同样只取父目录。
      final BackupMeta hoshi = BackupMeta.fromJson(
        legacyJson(<String, dynamic>{
          'booksRoot': '/docs/hoshi_books',
          'gameCoversRoot': '/docs/game_covers',
        }),
      );
      expect(hoshi.sourceRoots.pathOf(StorageRootId.documents), '/docs');
    });

    test('Windows 源设备的根按 Windows 形切，不跟本机平台走', () {
      final BackupMeta meta = BackupMeta.fromJson(
        legacyJson(<String, dynamic>{
          'booksRoot': r'C:\Users\fx\Documents\Fushi\fushi_books',
          'fontsRoot': r'C:\Users\fx\Documents\Fushi\custom_fonts',
          'localAudioRoot': r'C:\Users\fx\AppData\Roaming\fushi',
        }),
      );
      expect(
        meta.sourceRoots.pathOf(StorageRootId.documents),
        r'C:\Users\fx\Documents\Fushi',
      );
      expect(
        meta.sourceRoots.pathOf(StorageRootId.support),
        r'C:\Users\fx\AppData\Roaming\fushi',
      );
    });

    test('几个根给出的 documents 互相矛盾时不认 documents（落 fushi-ext:，无损）', () {
      final BackupMeta meta = BackupMeta.fromJson(
        legacyJson(<String, dynamic>{
          'booksRoot': '/a/fushi_books',
          'audiobooksRoot': '/b/audiobooks',
        }),
      );
      expect(meta.sourceRoots.pathOf(StorageRootId.documents), isNull);
    });

    test('没有任何根的旧包：空根表', () {
      expect(
        BackupMeta.fromJson(legacyJson(<String, dynamic>{})).sourceRoots.roots,
        isEmpty,
      );
    });
  });

  group('更新的格式显式拒绝', () {
    test('isFromNewerApp 认格式版本与 schema 两条', () {
      final BackupMeta newerFormat = BackupMeta.fromJson(<String, dynamic>{
        ...newMeta().toJson(),
        'formatVersion': kBackupFormatVersion + 1,
      });
      expect(newerFormat.isFromNewerApp(kFushiDbSchemaVersion), isTrue);
      expect(
        () => newerFormat.checkFormatSupported(),
        throwsA(isA<UnsupportedBackupFormatException>()),
      );

      final BackupMeta current = newMeta();
      expect(current.isFromNewerApp(kFushiDbSchemaVersion), isFalse);
      expect(current.isFromNewerApp(kFushiDbSchemaVersion - 1), isTrue);
      current.checkFormatSupported();
    });
  });

  test('ctl 备份元数据 wire 带 formatVersion（只增字段）', () {
    expect(backupMetaToWire(newMeta())['formatVersion'], kBackupFormatVersion);
    expect(
      backupMetaToWire(
        BackupMeta.fromJson(legacyJson(<String, dynamic>{})),
      )['formatVersion'],
      1,
    );
  });
}
