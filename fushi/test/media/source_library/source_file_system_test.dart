// tests-for-changes: fushi/lib/src/media/source_library/**
// TODO-817 M1a / TODO-1274 SourceFileSystem 测试：
//  ① LocalSourceFileSystem 在临时目录建 epub/mp4/srt → listFiles 返回正确 entries
//     （isDirectory 正确 + recursive 行为）
//  ② listSiblingNames 找同目录同名 sidecar 候选
//  ③ readText 读回内容
//  ④ NetworkSourceFileSystem / NetworkSourceConfig 构造正确（isLocal false、
//     isSftp 路由、凭据注入）；真实 SFTP/FTP I/O 需要服务器，由扫描器路由测试覆盖。
//  ⑤ 命名守卫（命名统一 §1-F / Phase 3.2）：来源库域（media/source_library/）与
//     UI 媒体源 abstract class MediaSource（media/media_source.dart + media/sources/）
//     是两个无关体系——本域不得声明 MediaSource* 前缀类型，旧歧义目录
//     media/source/、media/source_types/ 不得复活

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/source_library/source_file_system.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:path/path.dart' as p;

FushiDatabase _testDb() {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  return db;
}

void main() {
  group('LocalSourceFileSystem', () {
    late Directory tmp;
    const LocalSourceFileSystem fs = LocalSourceFileSystem();

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('m1a_local_fs_');
    });

    tearDown(() async {
      if (await tmp.exists()) {
        await tmp.delete(recursive: true);
      }
    });

    test('isLocal 恒 true', () {
      expect(fs.isLocal, isTrue);
    });

    test('listFiles 返回文件 + 子目录条目（非递归），isDirectory 正确', () async {
      await File(p.join(tmp.path, 'book.epub')).writeAsString('epub-bytes');
      await File(p.join(tmp.path, 'book.mp4')).writeAsString('mp4-bytes');
      await File(p.join(tmp.path, 'book.srt')).writeAsString('srt-bytes');
      final Directory sub = Directory(p.join(tmp.path, 'season1'));
      await sub.create();
      await File(p.join(sub.path, 'ep1.mp4')).writeAsString('ep1-bytes');

      final List<SourceFileEntry> entries = await fs.listFiles(tmp.path);

      final Map<String, SourceFileEntry> byName = <String, SourceFileEntry>{
        for (final SourceFileEntry e in entries) e.name: e,
      };

      // 非递归：直接子项 = 3 文件 + 1 目录，不含 sub 内的 ep1.mp4。
      expect(byName.keys.toSet(), <String>{
        'book.epub',
        'book.mp4',
        'book.srt',
        'season1',
      });
      expect(byName['book.epub']!.isDirectory, isFalse);
      expect(byName['book.mp4']!.isDirectory, isFalse);
      expect(byName['book.srt']!.isDirectory, isFalse);
      expect(byName['season1']!.isDirectory, isTrue);

      // 本地传输不逐文件 stat：sizeBytes 一律 null（扫描链路无消费方；递归枚举
      // 几万文件的树时每文件一次 length() 是纯浪费）。目录条目同样 null。
      expect(byName['book.epub']!.sizeBytes, isNull);
      expect(byName['season1']!.sizeBytes, isNull);

      // path 是完整绝对路径。
      expect(byName['book.epub']!.path, equals(p.join(tmp.path, 'book.epub')));
    });

    test('listFiles recursive=true 深度遍历只回文件', () async {
      await File(p.join(tmp.path, 'top.epub')).writeAsString('x');
      final Directory sub = Directory(p.join(tmp.path, 'season1'));
      await sub.create();
      await File(p.join(sub.path, 'ep1.mp4')).writeAsString('y');

      final List<SourceFileEntry> entries = await fs.listFiles(
        tmp.path,
        recursive: true,
      );
      final Set<String> names = entries
          .map((SourceFileEntry e) => e.name)
          .toSet();

      // 递归模式只回文件（含后代），不单列目录条目。
      expect(names, <String>{'top.epub', 'ep1.mp4'});
      expect(entries.every((SourceFileEntry e) => !e.isDirectory), isTrue);
    });

    // 契约反转（Tz04dfBf2f）：以前回空列表，扫描根读不到（iOS 沙盒外未授权路径、
    // 盘没挂上）时来源被记成「0 个媒体、无错误」。现在必须抛，由扫描器落 lastScanError。
    test('listFiles 不存在 / 读不到的目录抛 FileSystemException（带路径）', () async {
      final String missing = p.join(tmp.path, 'nope');
      await expectLater(
        fs.listFiles(missing),
        throwsA(
          isA<FileSystemException>().having(
            (FileSystemException e) => e.path,
            'path',
            missing,
          ),
        ),
      );
    });

    test('listSiblingNames 返回同目录所有文件 basename（含自身，供 sidecar 匹配）', () async {
      final String main = p.join(tmp.path, 'book.epub');
      await File(main).writeAsString('x');
      await File(p.join(tmp.path, 'book.srt')).writeAsString('x');
      await File(p.join(tmp.path, 'book 01.mp3')).writeAsString('x');
      await File(p.join(tmp.path, 'other.txt')).writeAsString('x');

      final List<String> names = await fs.listSiblingNames(main);
      expect(names.toSet(), <String>{
        'book.epub',
        'book.srt',
        'book 01.mp3',
        'other.txt',
      });
    });

    test('listSiblingNames 目录不可读返回空列表（不抛）', () async {
      final List<String> names = await fs.listSiblingNames(
        p.join(tmp.path, 'gone', 'book.epub'),
      );
      expect(names, isEmpty);
    });

    test('readText 读回写入的内容', () async {
      final String path = p.join(tmp.path, 'sub.srt');
      const String content = '1\n00:00:01,000 --> 00:00:02,000\nこんにちは\n';
      await File(path).writeAsString(content);

      expect(await fs.readText(path), equals(content));
    });

    test('copyToLocal 本地传输原样返回原路径（不复制）', () async {
      final String path = p.join(tmp.path, 'book.epub');
      await File(path).writeAsString('x');
      expect(await fs.copyToLocal(path, tmp.path), equals(path));
    });
  });

  group('NetworkSourceConfig / NetworkSourceFileSystem 构造', () {
    test('NetworkSourceConfig 字段 + isSftp 路由', () {
      const NetworkSourceConfig sftp = NetworkSourceConfig(
        transport: 'sftp',
        host: 'ssh.example.com',
        port: 2222,
        username: 'reader',
        privateKey: '-----BEGIN KEY-----',
      );
      expect(sftp.isSftp, isTrue);
      expect(sftp.host, 'ssh.example.com');
      expect(sftp.port, 2222);
      expect(sftp.username, 'reader');
      expect(sftp.privateKey, '-----BEGIN KEY-----');
      expect(sftp.useTls, isFalse);

      const NetworkSourceConfig ftp = NetworkSourceConfig(
        transport: 'ftp',
        host: 'ftp.example.com',
        port: 21,
        username: 'u',
        password: 'p',
        useTls: true,
      );
      expect(ftp.isSftp, isFalse);
      expect(ftp.useTls, isTrue);
    });

    test('NetworkSourceFileSystem.isLocal 恒 false（不连接即可判定）', () {
      final NetworkSourceFileSystem fs = NetworkSourceFileSystem(
        const NetworkSourceConfig(
          transport: 'sftp',
          host: 'h',
          port: 22,
          username: 'u',
          password: 'p',
        ),
        db: _testDb(),
      );
      expect(fs.isLocal, isFalse);
      expect(fs.config.isSftp, isTrue);
    });

    test(
      'NetworkSourceConfig webdav：isWebDav true、isSftp false（URL 承载 host/port）',
      () {
        const NetworkSourceConfig dav = NetworkSourceConfig(
          transport: 'webdav',
          host: '',
          port: 443,
          username: 'reader',
          password: 'pw',
        );
        expect(dav.isWebDav, isTrue);
        expect(dav.isSftp, isFalse);
        expect(dav.username, 'reader');
        expect(dav.password, 'pw');

        final NetworkSourceFileSystem fs = NetworkSourceFileSystem(
          dav,
          db: _testDb(),
        );
        expect(fs.isLocal, isFalse);
        expect(fs.config.isWebDav, isTrue);
      },
    );
  });

  group('命名守卫', () {
    test(
      'LocalSourceFileSystem / NetworkSourceFileSystem 都是 SourceFileSystem',
      () {
        const SourceFileSystem local = LocalSourceFileSystem();
        final SourceFileSystem network = NetworkSourceFileSystem(
          const NetworkSourceConfig(
            transport: 'ftp',
            host: 'h',
            port: 21,
            username: 'u',
            password: 'p',
          ),
          db: _testDb(),
        );
        expect(local, isA<SourceFileSystem>());
        expect(network, isA<SourceFileSystem>());
      },
    );

    test('源文件用 SourceFileSystem 命名，不与既有 MediaSource 撞名', () {
      final File src = File(
        p.join(
          Directory.current.path,
          '..',
          'packages',
          'fushi_engine',
          'lib',
          'media',
          'library_scan',
          'source_file_system.dart',
        ),
      );
      final String text = src.readAsStringSync();
      expect(
        text.contains('abstract class SourceFileSystem'),
        isTrue,
        reason: '接口必须命名为 SourceFileSystem',
      );
      // 守 MediaSource 撞名：匹配「行首的类声明」（多行模式），用单词边界排除
      // MediaSourceRow / 注释里的引用（注释行以 // 开头，不会命中行首 class）。
      final RegExp mediaSourceDecl = RegExp(
        r'^(abstract )?class MediaSource',
        multiLine: true,
      );
      expect(
        mediaSourceDecl.hasMatch(text),
        isFalse,
        reason: '不得在本文件声明 MediaSource 类（已存在于 media_source.dart）',
      );
    });

    // 命名统一 §1-F / Phase 3.2 防回潮守卫：
    // 「来源库」域（media/source_library/，TODO-817 扫描根）与 jidoujisho 血统的
    // UI 媒体源体系（media/media_source.dart 的 abstract class MediaSource +
    // media/sources/ 各实现）只差一个词却语义无关。历史上来源库曾住在
    // media/source/（与 media/sources/ 只差一个 s）且类名带 MediaSource 前缀
    // （MediaSourceScanner / MediaSourceCredentialStore），已整体改名。此守卫钉死
    // 新格局，防止旧目录复活或来源库域再次出现 MediaSource* 前缀类型。
    test('防回潮：旧歧义目录不复活，source_library 域不得声明 MediaSource* 类型', () {
      final String mediaDir = p.join(
        Directory.current.path,
        'lib',
        'src',
        'media',
      );
      expect(
        Directory(p.join(mediaDir, 'source')).existsSync(),
        isFalse,
        reason:
            '来源库已改名 media/source_library/，禁止再建与 media/sources/ '
            '只差一个 s 的 media/source/ 目录',
      );
      expect(
        Directory(p.join(mediaDir, 'source_types')).existsSync(),
        isFalse,
        reason: 'source_types/ 单文件目录已并入 media/sources/，禁止复活',
      );

      // source_library/ 域内禁止声明任何 MediaSource* 前缀类型（class/mixin/enum/
      // typedef/extension type）。MediaSourceRow 只能来自 fushi_core 的 drift
      // 生成层（DB 契约），消费侧一律用 SourceLibraryRow 别名。
      final RegExp forbiddenDecl = RegExp(
        r'^(?:abstract |base |final |sealed |interface )*'
        r'(?:class|mixin|enum|typedef|extension type) +MediaSource',
        multiLine: true,
      );
      final Directory sourceLibrary = Directory(
        p.join(mediaDir, 'source_library'),
      );
      expect(
        sourceLibrary.existsSync(),
        isTrue,
        reason: '来源库域目录 media/source_library/ 必须存在',
      );
      for (final FileSystemEntity entity in sourceLibrary.listSync(
        recursive: true,
      )) {
        if (entity is! File || !entity.path.endsWith('.dart')) {
          continue;
        }
        expect(
          forbiddenDecl.hasMatch(entity.readAsStringSync()),
          isFalse,
          reason:
              '来源库域不得声明 MediaSource* 前缀类型（与 UI 媒体源撞名）：'
              '${entity.path}',
        );
      }
    });
  });
}
