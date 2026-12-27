// TODO-1274 网络来源扫描测试（无需真实 SFTP/FTP/WebDAV 服务器）：
//  (1) buildNetworkFileSystem 路由：local → LocalSourceFileSystem；
//      sftp/ftp → NetworkSourceFileSystem，连接参数/凭据注入正确。
//  (2) 网络「视频」来源：FTP 记 lastScanError、不插入任何视频（读不了区间、
//      拖不了进度条）；SFTP 换进 `sftp://` 命名空间、WebDAV / AList 直接以 URL
//      按流媒体书**原地**入库——
//      videoPath=URL、sidecar 字幕 URL 进 streamSpecJson、标题百分号解码、
//      不抽封面、不建合集。
//  (3) 网络「书」来源：注入 fake fs，扫描时先 copyToLocal 下载远端 EPUB 再导入，
//      epub_books.sourceId 回填、mediaCount=1、无错误。
//  (4) 网络「漫画」来源：整卷镜像下载后经 MangaImporter 导入（sourceId 回填）；
//      重扫命中标题预检，零页图重下载。

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudiobookStorage;
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/media/audiobook/book_audiobook_pairing.dart'
    show BookAudiobookTranscribeResult;
import 'package:fushi/src/media/source_library/source_file_system.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:fushi/src/media/source_library/sftp_stream_source.dart'
    show sftpRemotePathOf;
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi/src/media/video/url_stream_video.dart'
    show StreamVideoSpec;
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/book_source_condition.dart'
    show loadBookSourceConditions;
import 'package:fushi/src/media/video/stream_video_launch.dart'
    show isStreamVideoBook;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

FushiDatabase _memDb() => FushiDatabase.forTesting(NativeDatabase.memory());

Uint8List _encodeArchive(List<ArchiveFile> files) {
  final Archive archive = Archive();
  for (final ArchiveFile f in files) {
    archive.addFile(f);
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

ArchiveFile _textFile(String name, String content) {
  final List<int> bytes = utf8.encode(content);
  return ArchiveFile(name, bytes.length, bytes);
}

const String _containerXml =
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<container version="1.0" '
    'xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
    '<rootfiles><rootfile full-path="OEBPS/content.opf" '
    'media-type="application/oebps-package+xml"/></rootfiles></container>';

String _contentOpf(String title) =>
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" '
    'unique-identifier="book-id">'
    '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
    '<dc:title>$title</dc:title></metadata>'
    '<manifest><item id="chapter" href="chapter.xhtml" '
    'media-type="application/xhtml+xml"/></manifest>'
    '<spine><itemref idref="chapter"/></spine></package>';

const String _chapterXhtml =
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>C</title></head>'
    '<body><p>Hello world.</p></body></html>';

void _writeEpub(String path, String title) {
  final Uint8List bytes = _encodeArchive(<ArchiveFile>[
    _textFile('META-INF/container.xml', _containerXml),
    _textFile('OEBPS/content.opf', _contentOpf(title)),
    _textFile('OEBPS/chapter.xhtml', _chapterXhtml),
  ]);
  File(path).writeAsBytesSync(bytes);
}

/// Fake network fs serving ONE remote EPUB from a real on-disk file. copyToLocal
/// "downloads" it by copying the bytes into the scanner's scratch temp dir.
class _FakeNetworkBookFs implements SourceFileSystem {
  _FakeNetworkBookFs({required this.localEpubPath, required this.remotePath});

  final String localEpubPath;
  final String remotePath; // e.g. /remote/novel.epub

  int copyToLocalCalls = 0;

  @override
  bool get isLocal => false;

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async => <SourceFileEntry>[
    SourceFileEntry(
      name: p.basename(remotePath),
      path: remotePath,
      isDirectory: false,
      sizeBytes: File(localEpubPath).lengthSync(),
    ),
  ];

  @override
  Future<List<String>> listSiblingNames(String filePath) async =>
      const <String>[];

  @override
  Future<String> readText(String filePath) async => throw UnimplementedError();

  @override
  Future<String> copyToLocal(String filePath, String destDir) async {
    copyToLocalCalls++;
    final String local = p.join(destDir, p.basename(remotePath));
    File(local).writeAsBytesSync(File(localEpubPath).readAsBytesSync());
    return local;
  }
}

/// 虚拟网络 fs：把「远端命名空间路径」（`/remote/...` 或百分号编码的
/// `https://...` href）映射到本地真文件。列目录 / 读文本 / 下载全部离线可测。
class _FakeVirtualNetworkFs implements SourceFileSystem {
  _FakeVirtualNetworkFs(this.files, {Map<String, String>? etags})
    : etags = etags ?? <String, String>{};

  /// virtualPath → 本地真文件路径。
  final Map<String, String> files;

  /// virtualPath → 列目录时报的 ETag（模拟 WebDAV `getetag`）；没有的条目不报。
  final Map<String, String> etags;

  int copyToLocalCalls = 0;

  /// 每次列目录的 `目录 + (递归 ? ' [r]' : '')`，按调用顺序。
  final List<String> listings = <String>[];

  @override
  bool get isLocal => false;

  /// 末段文件名，**不解码** —— 对齐真实实现：`NetworkSourceFileSystem` 的
  /// `name` 取自 WebDAV 的 `displayName`，那已经是 `Uri.decodeFull` 之后的值。
  /// 这个替身原先照着「路径是百分号编码的」这个错误前提又解了一次，于是把生产
  /// 侧的同款缺陷一起复刻进了测试，让相关断言全是假绿。
  static String _decodedName(String vpath) {
    return vpath.substring(vpath.lastIndexOf('/') + 1);
  }

  @override
  Future<List<SourceFileEntry>> listFiles(
    String dirPath, {
    bool recursive = false,
  }) async {
    listings.add(recursive ? '$dirPath [r]' : dirPath);
    final String prefix = dirPath.endsWith('/') ? dirPath : '$dirPath/';
    final List<SourceFileEntry> out = <SourceFileEntry>[];
    for (final String vpath in files.keys) {
      if (!vpath.startsWith(prefix)) continue;
      final String rest = vpath.substring(prefix.length);
      // 递归模式只回文件（对齐真实实现）；非递归只列一层。
      if (!recursive && rest.contains('/')) continue;
      out.add(
        SourceFileEntry(
          name: _decodedName(vpath),
          path: vpath,
          isDirectory: false,
          etag: etags[vpath],
        ),
      );
    }
    return out;
  }

  @override
  Future<List<String>> listSiblingNames(String filePath) async {
    final String dir = filePath.substring(0, filePath.lastIndexOf('/'));
    final List<SourceFileEntry> entries = await listFiles(dir);
    return entries.map((SourceFileEntry e) => e.name).toList();
  }

  @override
  Future<String> readText(String filePath) async =>
      File(files[filePath]!).readAsString();

  @override
  Future<String> copyToLocal(String filePath, String destDir) async {
    copyToLocalCalls++;
    final String local = p.join(destDir, _decodedName(filePath));
    File(local).writeAsBytesSync(File(files[filePath]!).readAsBytesSync());
    return local;
  }
}

FushiDatabase _routingDb() {
  final FushiDatabase db = _memDb();
  addTearDown(db.close);
  return db;
}

void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  group('buildNetworkFileSystem (routing, no IO)', () {
    test('local → LocalSourceFileSystem', () {
      final SourceFileSystem fs = SourceLibraryScanner.buildNetworkFileSystem(
        db: _routingDb(),
        transport: 'local',
        config: const <String, Object?>{},
      );
      expect(fs, isA<LocalSourceFileSystem>());
      expect(fs.isLocal, isTrue);
    });

    test('sftp → NetworkSourceFileSystem with injected params + secret', () {
      final SourceFileSystem fs = SourceLibraryScanner.buildNetworkFileSystem(
        db: _routingDb(),
        transport: 'sftp',
        config: const <String, Object?>{
          'host': 'ssh.example.com',
          'port': 2222,
          'username': 'reader',
        },
        password: 'pw',
        privateKey: '-----BEGIN KEY-----',
      );
      expect(fs, isA<NetworkSourceFileSystem>());
      final NetworkSourceConfig cfg = (fs as NetworkSourceFileSystem).config;
      expect(cfg.transport, 'sftp');
      expect(cfg.host, 'ssh.example.com');
      expect(cfg.port, 2222);
      expect(cfg.username, 'reader');
      expect(cfg.password, 'pw');
      expect(cfg.privateKey, '-----BEGIN KEY-----');
    });

    test('ftp default port 21 + useTls when host config omits port', () {
      final SourceFileSystem fs = SourceLibraryScanner.buildNetworkFileSystem(
        db: _routingDb(),
        transport: 'ftp',
        config: const <String, Object?>{
          'host': 'ftp.example.com',
          'username': 'u',
          'useTls': true,
        },
        password: 'p',
      );
      final NetworkSourceConfig cfg = (fs as NetworkSourceFileSystem).config;
      expect(cfg.port, 21);
      expect(cfg.useTls, isTrue);
    });

    test('sftp default port 22 when omitted; empty secret → null fields', () {
      final SourceFileSystem fs = SourceLibraryScanner.buildNetworkFileSystem(
        db: _routingDb(),
        transport: 'sftp',
        config: const <String, Object?>{'host': 'h', 'username': 'u'},
        password: '',
        privateKey: '',
      );
      final NetworkSourceConfig cfg = (fs as NetworkSourceFileSystem).config;
      expect(cfg.port, 22);
      expect(cfg.password, isNull);
      expect(cfg.privateKey, isNull);
    });

    test('webdav → NetworkSourceFileSystem，username 注入 + isWebDav 路由', () {
      // WebDAV 的 configJson 只存 username（URL 即 rootPath，另行传入 host/port 仅
      // 为字段对齐，NetworkSourceFileSystem 忽略）；密码经凭据存储注入。
      final SourceFileSystem fs = SourceLibraryScanner.buildNetworkFileSystem(
        db: _routingDb(),
        transport: 'webdav',
        config: const <String, Object?>{'username': 'reader'},
        password: 'pw',
      );
      expect(fs, isA<NetworkSourceFileSystem>());
      final NetworkSourceConfig cfg = (fs as NetworkSourceFileSystem).config;
      expect(cfg.transport, 'webdav');
      expect(cfg.isWebDav, isTrue);
      expect(cfg.username, 'reader');
      expect(cfg.password, 'pw');
    });
  });

  test('network VIDEO source over FTP is rejected (no range reads): '
      'scan records error, no video inserted', () async {
    final FushiDatabase db = _memDb();
    addTearDown(db.close);

    final int sid = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'Remote Vids',
        mediaKind: 'video',
        rootPath: '/remote/vids',
        transport: const Value('ftp'),
        configJson: Value(
          '{"host":"ftp.example.com","port":21,"username":"u","useTls":false}',
        ),
        createdAt: 1000,
      ),
    );
    final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

    // No credentials configured / no server contacted: the video guard throws
    // BEFORE any network I/O, so this is deterministic and offline.
    await SourceLibraryScanner(db, transcribeAudiobook: null).scan(source);

    final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
    // 开扫前被拒是运行期状态：抛 [SourceScanRejectedException]，由 `on Exception` 边界记账；
    // 不能是 Error（那会穿出扫描边界，而不是记成 lastScanError）。
    expect(
      after.lastScanError,
      startsWith('SourceScanRejectedException:'),
      reason: 'network video sources are unsupported and must record an error',
    );
    expect(
      await VideoBookRepository(db).listAll(),
      isEmpty,
      reason: 'no video may be imported from an unsupported network source',
    );
  });

  group('network BOOK source downloads then imports (fake fs)', () {
    late Directory tmp;
    late Directory pp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('todo1274_net_book_');
      pp = Directory.systemTemp.createTempSync('todo1274_net_pp_');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => pp.path,
      );
      EpubStorage.debugBaseDirectoryOverride = pp.path;
    });
    tearDown(() {
      EpubStorage.debugBaseDirectoryOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      for (final Directory d in <Directory>[tmp, pp]) {
        try {
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets('remote EPUB is copyToLocal-downloaded then imported', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // A real on-disk EPUB standing in for the remote file the fake fs serves.
      final String localEpub = p.join(tmp.path, 'novel.epub');
      _writeEpub(localEpub, 'RemoteNovel');
      final _FakeNetworkBookFs fs = _FakeNetworkBookFs(
        localEpubPath: localEpub,
        remotePath: '/remote/books/novel.epub',
      );

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote Books',
          mediaKind: 'book',
          rootPath: '/remote/books',
          transport: const Value('sftp'),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });

      // The remote EPUB was downloaded (copyToLocal invoked) before import.
      expect(
        fs.copyToLocalCalls,
        1,
        reason: 'network book scan must download the remote EPUB first',
      );

      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(1));
      expect(books.single.title, 'RemoteNovel');
      expect(
        books.single.sourceId,
        sid,
        reason: 'scanned remote book must be backfilled with its source id',
      );

      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.mediaCount, 1);
      expect(after.lastScanError, isNull);
    });

    // novel-6：网络来源重扫时每本已入库的书此前都先整本下载、再解析，最后因重名丢弃。
    // 来源扫描索引记下了「源相对路径 → 书」与列目录给的 ETag：ETag 不变就零下载。
    // ETag 变了（远端文件被换过）按拍板台 1DaVBFXQEIb 只标「原件已变更」、等用户手动
    // 「从原件刷新」——按来源路径认领原书，同样零下载（完整契约见
    // source_reference_changed_unavailable_test.dart「网络来源」一例）。
    testWidgets('novel-6 远端书：ETag 不变的重扫零下载，ETag 变了只标原件已变更、不下载', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String localEpub = p.join(tmp.path, 'novel.epub');
      _writeEpub(localEpub, 'IndexedRemoteNovel');
      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(
        <String, String>{'/remote/books/novel.epub': localEpub},
        etags: <String, String>{'/remote/books/novel.epub': '"v1"'},
      );
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote Books',
          mediaKind: 'book',
          rootPath: '/remote/books',
          transport: const Value('sftp'),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      Future<void> scan() => tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });

      await scan();
      expect(fs.copyToLocalCalls, 1);
      expect(await db.getAllEpubBooks(), hasLength(1));

      await scan();
      expect(fs.copyToLocalCalls, 1, reason: 'ETag 没变：已入库的书不再下载');
      expect(await db.getAllEpubBooks(), hasLength(1));
      expect((await db.getMediaSourceById(sid))!.lastScanError, isNull);

      fs.etags['/remote/books/novel.epub'] = '"v2"';
      SourceScanSummary? changed;
      await tester.runAsync(() async {
        changed = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });
      expect(changed!.sourceChangedBookCount, 1);
      expect(fs.copyToLocalCalls, 1, reason: 'ETag 变了：按来源路径认领原书，只标记不下载');
      expect(await db.getAllEpubBooks(), hasLength(1));

      await scan();
      expect(fs.copyToLocalCalls, 1, reason: '标着变更：后续重扫照旧零下载，等用户手动刷新');
    });
  });

  group(
    'network VIDEO source over WebDAV imports stream-in-place (fake fs)',
    () {
      testWidgets(
        'entry URLs become stream books with decoded titles; same-series '
        'episodes group into a collection; m3u8 manifest imports as a '
        'playlist of remote-URL episodes',
        (WidgetTester tester) async {
          final FushiDatabase db = _memDb();
          addTearDown(db.close);

          final Directory tmp = Directory.systemTemp.createTempSync(
            'net_webdav_video_',
          );
          addTearDown(() => tmp.deleteSync(recursive: true));
          // 占位本地字节：流播导入只该下载清单文本，不碰视频/字幕字节。
          final String dummy = p.join(tmp.path, 'dummy.bin');
          File(dummy).writeAsBytesSync(<int>[0]);
          final String manifest = p.join(tmp.path, 'best.m3u8');
          File(manifest).writeAsStringSync('#EXTM3U\nclip 1.mkv\nclip 2.mkv\n');

          const String root = 'https://dav.example.com/media';
          // fixture 必须是**真实实现会产出的形状**：WebDAV 的 PROPFIND href 在
          // webdav_ops.dart 里已 `Uri.decodeFull`，所以 SourceFileEntry.path 带的是
          // 字面空格/中文，不是 `%20`。此前这里喂的是编码路径 —— 那种输入真实代码
          // 一次都不会产生，于是「解码」相关的断言全是假绿。
          final _FakeVirtualNetworkFs fs =
              _FakeVirtualNetworkFs(<String, String>{
                '$root/Show A/Show A S01E01.mkv': dummy,
                '$root/Show A/Show A S01E01.srt': dummy,
                '$root/Show A/Show A S01E02.mkv': dummy,
                '$root/Lists/Best Of.m3u8': manifest,
              });

          final int sid = await db.insertMediaSource(
            MediaSourcesCompanion.insert(
              label: 'Remote WebDAV Vids',
              mediaKind: 'video',
              rootPath: root,
              transport: const Value('webdav'),
              createdAt: 1000,
            ),
          );
          final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

          await tester.runAsync(() async {
            await SourceLibraryScanner(
              db,
              transcribeAudiobook: null,
            ).scan(source, fs: fs);
          });

          final List<VideoBookRow> videos = await VideoBookRepository(
            db,
          ).listAll();
          // 2 部直扫单集 + 清单拆出的 2 集。
          expect(videos, hasLength(4));
          final VideoBookRow e01 = videos.singleWhere(
            (VideoBookRow v) =>
                rootRegistry.localPathOrEmpty(v.videoPath) ==
                '$root/Show A/Show A S01E01.mkv',
          );
          expect(
            e01.title,
            'Show A S01E01',
            reason: 'title 取条目路径末段即可——路径本就是解码态，不能再解一次',
          );
          expect(
            e01.coverPath,
            isNull,
            reason: 'no cover extraction for remote streams',
          );
          expect(e01.sourceId, sid);
          final StreamVideoSpec spec = StreamVideoSpec.fromStorageJson(
            e01.streamSpecJson,
          );
          expect(
            spec.subtitleUrl,
            '$root/Show A/Show A S01E01.srt',
            reason:
                'sidecar subtitle rides in streamSpecJson (played via the '
                'stream channel, not local cue parsing)',
          );
          expect(spec.subtitleFileName, 'Show A S01E01.srt');
          expect(
            fs.copyToLocalCalls,
            1,
            reason:
                'only the m3u8 manifest text is downloaded; video and '
                'subtitle bytes stream in place',
          );

          // 清单集：相对明文条目解析成编码后的远端 URL（可直接喂播放器）。
          final VideoBookRow clip1 = videos.singleWhere(
            (VideoBookRow v) =>
                rootRegistry.localPathOrEmpty(v.videoPath) ==
                '$root/Lists/clip%201.mkv',
          );
          expect(clip1.sourceId, sid);

          // 归组：同系列两集折叠成 'Show A' 合集（解码名）；清单成 'Best Of' 合集。
          final List<MediaCollectionRow> collections = await db
              .getAllMediaCollections();
          expect(
            collections.map((MediaCollectionRow c) => c.name).toSet(),
            <String>{'Show A', 'Best Of'},
            reason: '合集名取条目路径末段（路径已是解码态）',
          );

          final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
          expect(after.mediaCount, 3, reason: '2 部直扫视频 + 1 个清单合集');
          expect(after.lastScanError, isNull);
        },
      );
    },
  );

  group(
    'network VIDEO source over AList imports stream-in-place (fake fs)',
    () {
      test(
        'alist → NetworkSourceFileSystem carries baseUrl from configJson',
        () {
          final SourceFileSystem fs =
              SourceLibraryScanner.buildNetworkFileSystem(
                db: _routingDb(),
                transport: 'alist',
                config: const <String, Object?>{
                  'host': 'od.example.com',
                  'port': 443,
                  'username': '',
                  'baseUrl': 'https://od.example.com',
                },
              );
          final NetworkSourceFileSystem net = fs as NetworkSourceFileSystem;
          expect(net.config.isAList, isTrue);
          expect(net.config.baseUrl, 'https://od.example.com');
          expect(net.config.password, isNull, reason: '游客：无密码');
        },
      );

      testWidgets(
        'video gate admits alist; /d/ entry addresses become stream books '
        'with sidecar subtitles in streamSpecJson',
        (WidgetTester tester) async {
          final FushiDatabase db = _memDb();
          addTearDown(db.close);
          final Directory tmp = Directory.systemTemp.createTempSync(
            'net_alist_video_',
          );
          addTearDown(() => tmp.deleteSync(recursive: true));
          final String dummy = p.join(tmp.path, 'dummy.bin');
          File(dummy).writeAsBytesSync(<int>[0]);

          const String root = 'https://od.example.com/d/GD-3';
          final _FakeVirtualNetworkFs fs =
              _FakeVirtualNetworkFs(<String, String>{
                '$root/罗比哈奇 RobiHachi/#01 旅は道連れ.mkv': dummy,
                '$root/罗比哈奇 RobiHachi/#01 旅は道連れ.ass': dummy,
                '$root/罗比哈奇 RobiHachi/#02 タク.mkv': dummy,
              });
          final int sid = await db.insertMediaSource(
            MediaSourcesCompanion.insert(
              label: 'OD',
              mediaKind: 'video',
              rootPath: root,
              transport: const Value('alist'),
              configJson: Value(
                encodeSourceConfig(<String, Object?>{
                  'host': 'od.example.com',
                  'port': 443,
                  'username': '',
                  'useTls': false,
                  'baseUrl': 'https://od.example.com',
                }),
              ),
              createdAt: 1000,
            ),
          );
          final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

          await tester.runAsync(() async {
            await SourceLibraryScanner(
              db,
              transcribeAudiobook: null,
            ).scan(source, fs: fs);
          });

          final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
          expect(
            after.lastScanError,
            isNull,
            reason: 'alist 与 webdav 一样是可原地流播的网络视频来源',
          );
          final List<VideoBookRow> videos = await VideoBookRepository(
            db,
          ).listAll();
          expect(videos, hasLength(2));
          final VideoBookRow e01 = videos.singleWhere(
            (VideoBookRow v) =>
                rootRegistry.localPathOrEmpty(v.videoPath) ==
                '$root/罗比哈奇 RobiHachi/#01 旅は道連れ.mkv',
          );
          expect(e01.sourceId, sid);
          expect(e01.title, '#01 旅は道連れ');
          final StreamVideoSpec spec = StreamVideoSpec.fromStorageJson(
            e01.streamSpecJson,
          );
          expect(spec.subtitleUrl, '$root/罗比哈奇 RobiHachi/#01 旅は道連れ.ass');
          expect(fs.copyToLocalCalls, 0, reason: '视频与字幕字节都不下载');
        },
      );
    },
  );

  group('network MANGA source mirrors the volume then imports (fake fs)', () {
    late Directory tmp;
    late Directory pp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('net_manga_fixture_');
      pp = Directory.systemTemp.createTempSync('net_manga_pp_');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => pp.path,
      );
      EpubStorage.debugBaseDirectoryOverride = pp.path;
    });
    tearDown(() {
      EpubStorage.debugBaseDirectoryOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      for (final Directory d in <Directory>[tmp, pp]) {
        try {
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets('网络漫画索引模式不下载，首开仅缓存一卷，离线复用同一身份', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // 本地 fixture 站位远端卷：Vol1.mokuro + Vol1/ 两张页图。
      final String pageA = p.join(tmp.path, 'p001.jpg');
      final String pageB = p.join(tmp.path, 'p002.jpg');
      File(pageA).writeAsBytesSync(<int>[1, 2, 3]);
      File(pageB).writeAsBytesSync(<int>[4, 5, 6]);
      final String mokuroLocal = p.join(tmp.path, 'Vol1.mokuro');
      File(mokuroLocal).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': '0.2.0',
          'title': 'RemoteManga',
          'pages': <Object?>[
            <String, Object?>{
              'img_width': 800,
              'img_height': 1200,
              'img_path': 'Vol1/p001.jpg',
              'blocks': <Object?>[],
            },
            <String, Object?>{
              'img_width': 800,
              'img_height': 1200,
              'img_path': 'Vol1/p002.jpg',
              'blocks': <Object?>[],
            },
          ],
        }),
      );

      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
        '/remote/manga/Vol2.cbz': pageA,
        '/remote/manga/Vol1.mokuro': mokuroLocal,
        '/remote/manga/Vol1/p001.jpg': pageA,
        '/remote/manga/Vol1/p002.jpg': pageB,
      });

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote Manga',
          mediaKind: 'manga',
          rootPath: '/remote/manga',
          transport: const Value('sftp'),
          configJson: Value(configWithMangaIndex(null, true)),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        final SourceLibraryScanner scanner = SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        );
        await scanner.scan(source, fs: fs);
        expect(fs.copyToLocalCalls, 0);
        final List<EpubBookRow> books = await db.getAllEpubBooks();
        expect(books, hasLength(2));
        final EpubBookRow first = books.singleWhere(
          (EpubBookRow book) => book.title == 'Vol1',
        );
        await scanner.scan(source, fs: fs);
        expect(fs.copyToLocalCalls, 0);
        expect(await loadBookSourceConditions(db), isEmpty);
        await scanner.cacheMangaVolume(first, fs: fs);
        expect(fs.copyToLocalCalls, 2);
        final EpubBookRow cached = (await db.getEpubBook(first.bookKey))!;
        expect(cached.uid, first.uid);
        expect(cached.chapterCount, 2);
        final int listings = fs.listings.length;
        await scanner.cacheMangaVolume(cached, fs: fs);
        expect(fs.listings, hasLength(listings));
        await scanner.scan(source, fs: fs);
        expect(await db.getAllEpubBooks(), hasLength(2));
        expect(fs.copyToLocalCalls, 2);
      });
    });

    testWidgets('volume downloads page-by-page and imports with sourceId; '
        're-scan hits the title pre-check with zero page downloads', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // 本地 fixture 站位远端卷：Vol1.mokuro + Vol1/ 两张页图。
      final String pageA = p.join(tmp.path, 'p001.jpg');
      final String pageB = p.join(tmp.path, 'p002.jpg');
      File(pageA).writeAsBytesSync(<int>[1, 2, 3]);
      File(pageB).writeAsBytesSync(<int>[4, 5, 6]);
      final String mokuroLocal = p.join(tmp.path, 'Vol1.mokuro');
      File(mokuroLocal).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': '0.2.0',
          'title': 'RemoteManga',
          'pages': <Object?>[
            <String, Object?>{
              'img_width': 800,
              'img_height': 1200,
              'img_path': 'Vol1/p001.jpg',
              'blocks': <Object?>[],
            },
            <String, Object?>{
              'img_width': 800,
              'img_height': 1200,
              'img_path': 'Vol1/p002.jpg',
              'blocks': <Object?>[],
            },
          ],
        }),
      );

      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
        '/remote/manga/Vol1.mokuro': mokuroLocal,
        '/remote/manga/Vol1/p001.jpg': pageA,
        '/remote/manga/Vol1/p002.jpg': pageB,
      });

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote Manga',
          mediaKind: 'manga',
          rootPath: '/remote/manga',
          transport: const Value('sftp'),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });

      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(1));
      expect(books.single.title, 'RemoteManga');
      expect(books.single.format, 'manga');
      expect(books.single.sourceId, sid);
      expect(
        fs.copyToLocalCalls,
        2,
        reason: 'both pages are mirrored before import',
      );
      // gap-scanner-8：页图查找表取自扫描开始时已递归列出的整份清单，不再为这一卷
      // 把父目录整棵重新列一遍。
      expect(fs.listings, <String>['/remote/manga [r]']);

      SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.mediaCount, 1);
      expect(after.lastScanError, isNull);

      // 重扫：标题预检命中已入库卷，零页图重下载、不重复导入、不算错误。
      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(after, fs: fs);
      });
      expect(await db.getAllEpubBooks(), hasLength(1));
      expect(
        fs.copyToLocalCalls,
        2,
        reason: 're-scan must not re-download any page (title pre-check)',
      );
      after = (await db.getMediaSourceById(sid))!;
      expect(after.lastScanError, isNull);
    });

    testWidgets('gap-scanner-8 来源没开递归：清单里没有卷内页图，现场列卷的父目录', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String page = p.join(tmp.path, 'p001.jpg');
      File(page).writeAsBytesSync(<int>[1, 2, 3]);
      final String mokuroLocal = p.join(tmp.path, 'Flat.mokuro');
      File(mokuroLocal).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': '0.2.0',
          'title': 'FlatManga',
          'pages': <Object?>[
            <String, Object?>{
              'img_width': 800,
              'img_height': 1200,
              'img_path': 'Flat/p001.jpg',
              'blocks': <Object?>[],
            },
          ],
        }),
      );
      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
        '/remote/flat/Flat.mokuro': mokuroLocal,
        '/remote/flat/Flat/p001.jpg': page,
      });
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Flat Manga',
          mediaKind: 'manga',
          rootPath: '/remote/flat',
          transport: const Value('sftp'),
          recursive: const Value(false),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;
      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });
      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(after.lastScanError, isNull, reason: '实际值=${after.lastScanError}');
      expect(await db.getAllEpubBooks(), hasLength(1));
      expect(fs.copyToLocalCalls, 1);
      expect(fs.listings, <String>['/remote/flat', '/remote/flat [r]']);
    });

    testWidgets('远端判过「不是漫画」的 .zip：ETag 不变就不再下载，ETag 变了才重新下载重判', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Archive dict = Archive();
      for (final String name in <String>['index.json', 'term_bank_1.json']) {
        final List<int> bytes = utf8.encode(
          name == 'index.json' ? '{"title":"d"}' : '[]',
        );
        dict.addFile(ArchiveFile(name, bytes.length, bytes));
      }
      final String dictLocal = p.join(tmp.path, 'dict.zip');
      File(dictLocal).writeAsBytesSync(ZipEncoder().encode(dict)!);
      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(
        <String, String>{'/remote/manga/dict.zip': dictLocal},
        etags: <String, String>{'/remote/manga/dict.zip': '"v1"'},
      );
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote Manga',
          mediaKind: 'manga',
          rootPath: '/remote/manga',
          transport: const Value('webdav'),
          createdAt: 1000,
        ),
      );
      Future<void> scan() => tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan((await db.getMediaSourceById(sid))!, fs: fs);
      });

      await scan();
      expect(fs.copyToLocalCalls, 1, reason: '第一次要下载下来开包定性');
      expect(await db.getAllEpubBooks(), isEmpty);
      expect((await db.getMediaSourceById(sid))!.lastScanError, isNull);

      await scan();
      expect(fs.copyToLocalCalls, 1, reason: 'ETag 没变：负向结果命中，零下载');

      fs.etags['/remote/manga/dict.zip'] = '"v2"';
      await scan();
      expect(fs.copyToLocalCalls, 2, reason: 'ETag 变了 = 远端文件被换过，必须重判');
    });

    testWidgets('远端漫画：页图真名含 % / 空格 / 中文也能镜像成功（不再二次解码）', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // 回归 #908 审查发现的二次解码：SourceFileEntry.path 进扫描器时**已是解码
      // 态**（webdav_ops.dart 的 Uri.decodeFull）。此前扫描器又 Uri.decodeComponent
      // 一次，于是：
      //   ① 真名含 `%`（`50% off.jpg`）→ ArgumentError: Invalid URL encoding，
      //      而这里没有逐卷兜底，整个来源的扫描当场中止；
      //   ② 真名是 `p%20a.jpg` → 被解成 `p a.jpg`，与 img_path 查表键对不上，
      //      抛 `Missing manga page image`。
      // 断言的关键字面量：'50% off.jpg' / 'p%20a.jpg' / '第1話 表紙.jpg'。
      // 本地站位文件名与远端虚拟路径无关（假 fs 只做 虚拟路径→本地文件 映射）。
      final String pageA = p.join(tmp.path, 'odd_a.jpg');
      final String pageB = p.join(tmp.path, 'odd_b.jpg');
      final String pageC = p.join(tmp.path, 'odd_c.jpg');
      File(pageA).writeAsBytesSync(<int>[1]);
      File(pageB).writeAsBytesSync(<int>[2]);
      File(pageC).writeAsBytesSync(<int>[3]);
      final String mokuroLocal = p.join(tmp.path, 'Odd.mokuro');
      File(mokuroLocal).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': '0.2.0',
          'title': 'OddNames',
          'pages': <Object?>[
            for (final String rel in <String>[
              'Odd/50% off.jpg',
              'Odd/p%20a.jpg',
              'Odd/第1話 表紙.jpg',
            ])
              <String, Object?>{
                'img_width': 800,
                'img_height': 1200,
                'img_path': rel,
                'blocks': <Object?>[],
              },
          ],
        }),
      );

      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
        'https://dav.example.com/m/Odd.mokuro': mokuroLocal,
        'https://dav.example.com/m/Odd/50% off.jpg': pageA,
        'https://dav.example.com/m/Odd/p%20a.jpg': pageB,
        'https://dav.example.com/m/Odd/第1話 表紙.jpg': pageC,
      });

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Odd Names',
          mediaKind: 'manga',
          rootPath: 'https://dav.example.com/m',
          transport: const Value('webdav'),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });

      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(
        after.lastScanError,
        isNull,
        reason:
            '二次解码会在这里留下 ArgumentError / Missing manga page image；'
            '实际值=${after.lastScanError}',
      );
      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(1));
      expect(books.single.title, 'OddNames');
      expect(fs.copyToLocalCalls, 3, reason: '三张页图都要镜像成功');
    });

    testWidgets('远端漫画：卷子目录布局（img_path 是裸文件名）也能镜像并导入', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      // BUG-1830 的远端同源分身：mokuro 的另一种惯例是 img_path 只写裸文件名，
      // 页图躺在与 `.mokuro` 同名的子目录里。镜像阶段此前硬按「相对 .mokuro 同级」
      // 查表（键 `DLRAW.TO_00001.jpeg`），而远端真实相对路径是
      // `Vol1/DLRAW.TO_00001.jpeg`，于是整卷在查表阶段就 Missing manga page image。
      final String pageA = p.join(tmp.path, 'bare_a.jpg');
      final String pageB = p.join(tmp.path, 'bare_b.jpg');
      File(pageA).writeAsBytesSync(<int>[7, 7]);
      File(pageB).writeAsBytesSync(<int>[8, 8]);
      final String mokuroLocal = p.join(tmp.path, 'Vol1.mokuro');
      File(mokuroLocal).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': '0.2.0',
          'title': 'BareVolume',
          'pages': <Object?>[
            for (final String rel in <String>[
              'DLRAW.TO_00001.jpeg',
              'DLRAW.TO_00002.jpeg',
            ])
              <String, Object?>{
                'img_width': 800,
                'img_height': 1200,
                'img_path': rel,
                'blocks': <Object?>[],
              },
          ],
        }),
      );

      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
        '/remote/manga/Vol1.mokuro': mokuroLocal,
        '/remote/manga/Vol1/DLRAW.TO_00001.jpeg': pageA,
        '/remote/manga/Vol1/DLRAW.TO_00002.jpeg': pageB,
      });

      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Bare Manga',
          mediaKind: 'manga',
          rootPath: '/remote/manga',
          transport: const Value('sftp'),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });

      final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
      expect(
        after.lastScanError,
        isNull,
        reason:
            '硬编码同级会在这里留下 Missing manga page image；'
            '实际值=${after.lastScanError}',
      );
      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(1));
      expect(books.single.title, 'BareVolume');
      expect(books.single.format, 'manga');
      expect(fs.copyToLocalCalls, 2, reason: '两张页图都要镜像成功');
      // 落库产物与本地导入同构：裸 img_path → destRel 只加 images/ 前缀。
      expect(books.single.coverPath, 'images/DLRAW.TO_00001.jpeg');
      expect(
        File(
          p.join(
            rootRegistry.localPathOrEmpty(books.single.extractDir),
            'images',
            'DLRAW.TO_00001.jpeg',
          ),
        ).readAsBytesSync(),
        <int>[7, 7],
      );
    });
  });

  // 网络来源与本地同等待遇：纯页图卷目录（无 `.mokuro`、不是压缩包）此前只在本地
  // 扫描根里归卷，网络来源整批静默漏掉。现在走同一份 planMangaFolders（URL 路径
  // 语义），先按目录名做标题预检、未命中才把页图镜像到临时目录再导入。
  group('network MANGA source imports pure image-folder volumes (fake fs)', () {
    late Directory tmp;
    late Directory pp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('net_manga_folder_fixture_');
      pp = Directory.systemTemp.createTempSync('net_manga_folder_pp_');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => pp.path,
      );
      EpubStorage.debugBaseDirectoryOverride = pp.path;
    });
    tearDown(() {
      EpubStorage.debugBaseDirectoryOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      for (final Directory d in <Directory>[tmp, pp]) {
        try {
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    String png(String name, {int width = 20, int height = 40}) {
      final String path = p.join(tmp.path, name);
      File(path).writeAsBytesSync(
        img.encodePng(img.Image(width: width, height: height)),
      );
      return path;
    }

    testWidgets(
      'SFTP: each direct child image folder becomes one volume; OCR output '
      'and non-images are not downloaded; re-scan downloads nothing',
      (WidgetTester tester) async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);

        final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
          '/remote/manga/Vol1/001.png': png('a.png'),
          '/remote/manga/Vol1/chapter/002.png': png('b.png', width: 30),
          '/remote/manga/Vol1/manga_ocr_out/ocr.png': png('c.png'),
          '/remote/manga/Vol1/notes.txt': png('d.png'),
          // BUG-4831：macOS 资源叉与群晖缩略图目录，扩展名都是页图。
          '/remote/manga/Vol1/._001.png': png('f.png'),
          '/remote/manga/Vol1/@eaDir/001.png/SYNOPHOTO_THUMB_M.png': png(
            'g.png',
          ),
          '/remote/manga/Vol2/001.png': png('e.png'),
        });
        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'Remote Folders',
            mediaKind: 'manga',
            rootPath: '/remote/manga',
            transport: const Value('sftp'),
            createdAt: 1000,
          ),
        );
        SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await tester.runAsync(() async {
          await SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).scan(source, fs: fs);
        });

        source = (await db.getMediaSourceById(sid))!;
        expect(
          source.lastScanError,
          isNull,
          reason: '实际值=${source.lastScanError}',
        );
        expect(source.mediaCount, 2);
        final List<EpubBookRow> books = await db.getAllEpubBooks()
          ..sort((EpubBookRow a, EpubBookRow b) => a.title.compareTo(b.title));
        expect(books.map((EpubBookRow b) => b.title), <String>['Vol1', 'Vol2']);
        expect(
          books.every(
            (EpubBookRow b) =>
                BookFormat.parseOrEpub(b.format) == BookFormat.manga,
          ),
          isTrue,
        );
        expect(books.every((EpubBookRow b) => b.sourceId == sid), isTrue);
        expect(
          fs.copyToLocalCalls,
          3,
          reason: '只下三张页图：OCR 产物目录、非图片文件、._ 资源叉与 @eaDir 缩略图不下载',
        );
        // gap-scanner-8：两卷都从整份清单按前缀取页图，不再逐卷重列卷目录。
        expect(fs.listings, <String>['/remote/manga [r]']);
        // 子目录布局原样保留（与本地散图卷同构）：Vol1 两页都在。
        final Map<String, Object?> manifest =
            jsonDecode(
                  File(
                    p.join(
                      rootRegistry.localPathOrEmpty(books.first.extractDir),
                      'manga.json',
                    ),
                  ).readAsStringSync(),
                )
                as Map<String, Object?>;
        expect(manifest['pages'] as List<Object?>, hasLength(2));

        await tester.runAsync(() async {
          await SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).scan(source, fs: fs);
        });
        expect(await db.getAllEpubBooks(), hasLength(2));
        expect(fs.copyToLocalCalls, 3, reason: '重扫命中标题预检，零页图重下载');
        expect((await db.getMediaSourceById(sid))!.lastScanError, isNull);
      },
    );

    testWidgets(
      'WebDAV: https:// href root is planned with URL path semantics; '
      'root with images is itself one volume titled by the root folder',
      (WidgetTester tester) async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);

        final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
          'https://dav.example.com/m/第1巻 表紙/001.png': png('x.png'),
          'https://dav.example.com/m/第1巻 表紙/002.png': png('y.png'),
        });
        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'DAV Folders',
            mediaKind: 'manga',
            rootPath: 'https://dav.example.com/m',
            transport: const Value('webdav'),
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await tester.runAsync(() async {
          await SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).scan(source, fs: fs);
        });

        final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
        expect(
          after.lastScanError,
          isNull,
          reason: '宿主路径语义会把 https:// 拆坏；实际值=${after.lastScanError}',
        );
        final List<EpubBookRow> books = await db.getAllEpubBooks();
        expect(books, hasLength(1));
        expect(books.single.title, '第1巻 表紙');
        expect(fs.copyToLocalCalls, 2);
      },
    );
  });

  // 网络书籍来源：EPUB 旁的同名字幕 + 音频此前只在本地升级成有声书，网络来源一律
  // 当纯 EPUB。现在 sidecar 先下到临时盘，再走与本地同一个对齐落库 service。
  group('network BOOK source promotes sidecar srt + audio to audiobook', () {
    late Directory tmp;
    late Directory pp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('net_book_sidecar_fixture_');
      pp = Directory.systemTemp.createTempSync('net_book_sidecar_pp_');
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (MethodCall call) async => pp.path,
      );
      EpubStorage.debugBaseDirectoryOverride = pp.path;
    });
    tearDown(() {
      EpubStorage.debugBaseDirectoryOverride = null;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      for (final Directory d in <Directory>[tmp, pp]) {
        try {
          if (d.existsSync()) d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    testWidgets('first scan imports an audiobook; re-scan of the attached book '
        'downloads no sidecar again', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);

      final String epub = p.join(tmp.path, 'novel.epub');
      _writeEpub(epub, 'RemoteAudiobook');
      final String srt = p.join(tmp.path, 'novel.srt');
      File(
        srt,
      ).writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nHello world.\n');
      final String mp3 = p.join(tmp.path, 'novel.mp3');
      File(mp3).writeAsStringSync('fake-mp3-bytes');

      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
        '/remote/books/novel.epub': epub,
        '/remote/books/novel.srt': srt,
        '/remote/books/novel.mp3': mp3,
      });
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote Books',
          mediaKind: 'book',
          rootPath: '/remote/books',
          transport: const Value('sftp'),
          createdAt: 1000,
        ),
      );
      SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });

      source = (await db.getMediaSourceById(sid))!;
      expect(
        source.lastScanError,
        isNull,
        reason: '实际值=${source.lastScanError}',
      );
      final List<EpubBookRow> books = await db.getAllEpubBooks();
      expect(books, hasLength(1));
      final String bookKey = books.single.bookKey;
      final AudiobookRow? ab = await db.getAudiobookByBookKey(bookKey);
      expect(ab, isNotNull, reason: '网络来源的同名 srt + mp3 也要升级成有声书');
      expect(ab!.audioPathsJson, isNotNull);
      final List<String> audio = rootRegistry.localPathsOrEmpty(
        ab.audioPathsJson!,
      );
      expect(audio, hasLength(1));
      expect(
        File(audio.single).existsSync(),
        isTrue,
        reason: '音频必须落进书的持久目录，而不是指向已删除的临时文件',
      );
      expect(await db.getCuesForBook(bookKey), isNotEmpty);
      expect(await db.getSrtBookByBookKey(bookKey), isNotNull);
      expect(fs.copyToLocalCalls, 3, reason: 'epub + srt + mp3 各下一次');

      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });
      expect(await db.getAllEpubBooks(), hasLength(1));
      expect(
        fs.copyToLocalCalls,
        4,
        reason: '重扫只为同名去重再下一次 epub；已挂有声书的书不再下 sidecar',
      );
      expect((await db.getMediaSourceById(sid))!.lastScanError, isNull);
    });

    // 反馈 z398R0ndAw：分碟布局 `X/CD1/01.mp3` + `X/CD2/01.mp3` 同名。sidecar 此前
    // 平铺下进同一个临时目录，`copyToLocal` 按 basename 落盘，CD2 覆盖 CD1，两条
    // 音频路径指向同一个文件——落库后两轨内容一样，第一碟丢了。
    testWidgets('★ 分碟同名音轨各下到独立子目录，落库两轨内容不同', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      // 单时间轴 srt 配多个音频文件要按各文件实测时长把 cue 分到各文件；探不出时长如实报成
      // 部分失败（BUG-5829）。套件默认探测一律 0（= 探不出），这里两轨是假字节，按真实音频
      // 都有时长来装：本用例测的是分碟同名音轨下载不互相覆盖，不是探测失败的上报。
      final Future<int> Function(String path)? probeBefore =
          AudiobookStorage.audioDurationProbeMs;
      AudiobookStorage.audioDurationProbeMs = (String path) async => 60000;
      addTearDown(() => AudiobookStorage.audioDurationProbeMs = probeBefore);

      final String epub = p.join(tmp.path, 'X.epub');
      _writeEpub(epub, 'DiscNovel');
      final String srt = p.join(tmp.path, 'X.srt');
      File(
        srt,
      ).writeAsStringSync('1\n00:00:01,000 --> 00:00:02,000\nHello world.\n');
      final String cd1 = p.join(tmp.path, 'cd1.mp3');
      File(cd1).writeAsStringSync('disc-one');
      final String cd2 = p.join(tmp.path, 'cd2.mp3');
      File(cd2).writeAsStringSync('disc-two');

      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
        '/remote/books/X.epub': epub,
        '/remote/books/X/X.srt': srt,
        '/remote/books/X/CD1/01.mp3': cd1,
        '/remote/books/X/CD2/01.mp3': cd2,
      });
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote Books',
          mediaKind: 'book',
          rootPath: '/remote/books',
          transport: const Value('sftp'),
          createdAt: 1000,
        ),
      );
      final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      late SourceScanSummary summary;
      await tester.runAsync(() async {
        summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });
      expect(summary.error, isNull);
      expect(summary.attachedAudiobookCount, 1);
      final String bookKey = (await db.getAllEpubBooks()).single.bookKey;
      final AudiobookRow ab = (await db.getAudiobookByBookKey(bookKey))!;
      final List<String> audio = rootRegistry.localPathsOrEmpty(
        ab.audioPathsJson!,
      );
      expect(audio, hasLength(2));
      expect(audio.toSet(), hasLength(2), reason: '两条音频路径必须不同');
      expect(
        <String>[
          for (final String path in audio) File(path).readAsStringSync(),
        ],
        <String>['disc-one', 'disc-two'],
        reason: '按碟序落库，CD1 没被 CD2 覆盖',
      );
    });

    testWidgets('网络来源有音频没字幕：端口永不调用，计入缺字幕', (WidgetTester tester) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final String epub = p.join(tmp.path, 'Y.epub');
      _writeEpub(epub, 'NoSubNovel');
      final String mp3 = p.join(tmp.path, 'y.mp3');
      File(mp3).writeAsStringSync('audio');
      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
        '/remote/books/Y.epub': epub,
        '/remote/books/Y/01.mp3': mp3,
      });
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'Remote Books',
          mediaKind: 'book',
          rootPath: '/remote/books',
          transport: const Value('sftp'),
          createdAt: 1000,
        ),
      );
      int portCalls = 0;
      late SourceScanSummary summary;
      await tester.runAsync(() async {
        summary = await SourceLibraryScanner(
          db,
          transcribeAudiobook:
              ({
                required String bookKey,
                required List<String> audioPaths,
                required String title,
              }) async {
                portCalls++;
                return BookAudiobookTranscribeResult.queued;
              },
        ).scan((await db.getMediaSourceById(sid))!, fs: fs);
      });
      expect(portCalls, 0);
      expect(summary.audiobookMissingSubtitleCount, 1);
      expect(fs.copyToLocalCalls, 1, reason: '只下 epub，音频不下载');
    });
  });

  // 网络视频来源 SFTP 与 WebDAV / AList 同等待遇：条目换进 `sftp://` 命名空间按流媒体
  // 书原地入库（不下载视频 / 字幕字节），同名字幕进 streamSpecJson，作品照常归组，
  // m3u8 清单的相对条目解析成同一来源下的 `sftp://` 地址。
  group('network VIDEO source over SFTP imports stream-in-place (fake fs)', () {
    testWidgets(
      'entries become sftp:// stream books; sidecar subtitle rides in the '
      'spec; same-series episodes group; m3u8 entries stay in the source',
      (WidgetTester tester) async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);

        final Directory tmp = Directory.systemTemp.createTempSync(
          'net_sftp_video_',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));
        final String dummy = p.join(tmp.path, 'dummy.bin');
        File(dummy).writeAsBytesSync(<int>[0]);
        final String manifest = p.join(tmp.path, 'best.m3u8');
        File(
          manifest,
        ).writeAsStringSync('#EXTM3U\nclip 1.mkv\n../50% off.mkv\n');

        final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
          '/srv/video/Show A/Show A S01E01.mkv': dummy,
          '/srv/video/Show A/Show A S01E01.srt': dummy,
          '/srv/video/Show A/Show A S01E02.mkv': dummy,
          '/srv/video/Lists/Best Of.m3u8': manifest,
        });
        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'NAS',
            mediaKind: 'video',
            rootPath: '/srv/video',
            transport: const Value('sftp'),
            configJson: const Value(
              '{"host":"nas.local","port":2222,"username":"u"}',
            ),
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await tester.runAsync(() async {
          await SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).scan(source, fs: fs);
        });

        final SourceLibraryRow after = (await db.getMediaSourceById(sid))!;
        expect(
          after.lastScanError,
          isNull,
          reason: 'SFTP 视频来源不再被拒；实际值=${after.lastScanError}',
        );
        const String root = 'sftp://nas.local:2222/srv/video';
        final List<VideoBookRow> videos = await VideoBookRepository(
          db,
        ).listAll();
        expect(videos, hasLength(4), reason: '2 部直扫单集 + 清单拆出的 2 集');
        final VideoBookRow e01 = videos.singleWhere(
          (VideoBookRow v) =>
              rootRegistry.localPathOrEmpty(v.videoPath) ==
              '$root/Show A/Show A S01E01.mkv',
        );
        expect(e01.title, 'Show A S01E01');
        expect(e01.sourceId, sid);
        expect(e01.coverPath, isNull);
        expect(
          isStreamVideoBook(e01),
          isTrue,
          reason: '起播必须走 stream 通道（来源解析器换回环中继地址）',
        );
        final StreamVideoSpec spec = StreamVideoSpec.fromStorageJson(
          e01.streamSpecJson,
        );
        expect(spec.subtitleUrl, '$root/Show A/Show A S01E01.srt');
        expect(spec.subtitleFileName, 'Show A S01E01.srt');
        expect(fs.copyToLocalCalls, 1, reason: '只下载 m3u8 清单文本；视频与字幕字节原地流播');

        // 清单条目：相对路径按正斜杠解析、不编码、`..` 仍在来源内。
        expect(
          videos
              .map(
                (VideoBookRow v) => rootRegistry.resolveNullable(v.videoPath),
              )
              .toSet(),
          containsAll(<String>['$root/Lists/clip 1.mkv', '$root/50% off.mkv']),
        );

        final List<MediaCollectionRow> collections = await db
            .getAllMediaCollections();
        expect(
          collections.map((MediaCollectionRow c) => c.name).toSet(),
          <String>{'Show A', 'Best Of'},
        );
        expect(after.mediaCount, 3, reason: '2 部直扫视频 + 1 个清单合集');
      },
    );

    testWidgets('re-scan of an SFTP video source does not duplicate rows', (
      WidgetTester tester,
    ) async {
      final FushiDatabase db = _memDb();
      addTearDown(db.close);
      final Directory tmp = Directory.systemTemp.createTempSync(
        'net_sftp_video_rescan_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final String dummy = p.join(tmp.path, 'dummy.bin');
      File(dummy).writeAsBytesSync(<int>[0]);
      final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
        '/srv/video/Movie.mkv': dummy,
      });
      final int sid = await db.insertMediaSource(
        MediaSourcesCompanion.insert(
          label: 'NAS',
          mediaKind: 'video',
          rootPath: '/srv/video',
          transport: const Value('sftp'),
          configJson: const Value('{"host":"nas.local","username":"u"}'),
          createdAt: 1000,
        ),
      );
      SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });
      source = (await db.getMediaSourceById(sid))!;
      await tester.runAsync(() async {
        await SourceLibraryScanner(
          db,
          transcribeAudiobook: null,
        ).scan(source, fs: fs);
      });

      final List<VideoBookRow> videos = await VideoBookRepository(db).listAll();
      expect(
        videos.map(
          (VideoBookRow v) => rootRegistry.resolveNullable(v.videoPath),
        ),
        <String>['sftp://nas.local:22/srv/video/Movie.mkv'],
        reason: '端口缺省 22；重扫按路径去重，不生成 X (2)',
      );
      expect((await db.getMediaSourceById(sid))!.lastScanError, isNull);
    });

    // 相对根（登录目录下的 `Videos`）是书 / 漫画 SFTP 来源一直可用的写法；视频
    // 条目地址必须能还原回同一个相对路径，而不是被往返成绝对路径 `/Videos/…`。
    testWidgets(
      'relative SFTP root round-trips to the same relative remote path',
      (WidgetTester tester) async {
        final FushiDatabase db = _memDb();
        addTearDown(db.close);
        final Directory tmp = Directory.systemTemp.createTempSync(
          'net_sftp_video_relative_',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));
        final String dummy = p.join(tmp.path, 'dummy.bin');
        File(dummy).writeAsBytesSync(<int>[0]);
        final _FakeVirtualNetworkFs fs = _FakeVirtualNetworkFs(<String, String>{
          'Videos/Movie.mkv': dummy,
          'Videos/Movie.srt': dummy,
        });
        final int sid = await db.insertMediaSource(
          MediaSourcesCompanion.insert(
            label: 'NAS',
            mediaKind: 'video',
            rootPath: 'Videos',
            transport: const Value('sftp'),
            configJson: const Value('{"host":"nas.local","username":"u"}'),
            createdAt: 1000,
          ),
        );
        final SourceLibraryRow source = (await db.getMediaSourceById(sid))!;

        await tester.runAsync(() async {
          await SourceLibraryScanner(
            db,
            transcribeAudiobook: null,
          ).scan(source, fs: fs);
        });

        expect((await db.getMediaSourceById(sid))!.lastScanError, isNull);
        final VideoBookRow movie = (await VideoBookRepository(
          db,
        ).listAll()).single;
        const String urlRoot = 'sftp://nas.local:22';
        expect(
          rootRegistry.resolveNullable(movie.videoPath),
          '$urlRoot/~/Videos/Movie.mkv',
        );
        expect(
          sftpRemotePathOf(
            rootRegistry.localPathOrEmpty(movie.videoPath),
            urlRoot,
          ),
          'Videos/Movie.mkv',
          reason: '起播按这个路径读字节，必须仍是相对路径',
        );
        final StreamVideoSpec spec = StreamVideoSpec.fromStorageJson(
          movie.streamSpecJson,
        );
        expect(spec.subtitleUrl, '$urlRoot/~/Videos/Movie.srt');
        expect(
          sftpRemotePathOf(spec.subtitleUrl!, urlRoot),
          'Videos/Movie.srt',
        );
      },
    );
  });
}
