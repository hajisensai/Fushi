// BUG-6447（issue #5721）：SFTP / FTP 直接往最终名写，中途断线留下的半个文件按名字判
// 就成了「已上传」。这里让真实后端对着内存 SFTP 会话 / 本机真 FTP 服务端跑：断线、
// 覆盖、服务器少收字节，以及旧版本已经留下的残缺漫画包。
// dartssh2 的 SftpStatusError 不继承 Exception / Error。
// ignore_for_file: only_throw_errors

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/cloud_book_content_names.dart';
import 'package:fushi/src/sync/ftp_sync_backend.dart';
import 'package:fushi/src/sync/sftp_sync_backend.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart';
import 'package:fushi_engine/sync/sync_root_folder.dart';
import 'package:path/path.dart' as p;

/// 两种协议共用的远端：绝对路径 → 内容，外加故障开关。
class _Remote {
  final Map<String, List<int>> files = <String, List<int>>{};
  final Set<String> dirs = <String>{'/'};

  /// 下一次写入收到这么多字节后断线（一次性）。
  int? dropAfterBytes;

  /// 照常应答成功，但每个文件丢掉末尾这么多字节。
  int loseTailBytes = 0;

  /// 不允许改名到已存在的文件（OpenSSH 的 SFTP v3 / IIS）。
  bool refuseOverwrite = true;

  /// 完全不允许改名。
  bool refuseRename = false;

  bool rename(String from, String to) {
    if (refuseRename || (refuseOverwrite && files.containsKey(to))) {
      return false;
    }
    final List<int>? content = files.remove(from);
    if (content == null) return false;
    files[to] = content;
    return true;
  }

  List<String> namesIn(String dir) => <String>[
    for (final String path in files.keys)
      if (p.posix.dirname(path) == dir) p.posix.basename(path),
  ];

  Iterable<String> dirsIn(String dir) => dirs
      .where((String d) => d != '/' && p.posix.dirname(d) == dir)
      .map(p.posix.basename);
}

// ── SFTP ──────────────────────────────────────────────────────────────

class _MemorySftp implements SftpClient {
  _MemorySftp(this.remote);

  final _Remote remote;

  static String _abs(String path) => p.posix.normalize('/$path');

  @override
  Future<SftpFile> open(
    String path, {
    SftpFileOpenMode mode = SftpFileOpenMode.read,
  }) async {
    final String abs = _abs(path);
    if (mode.flag & SftpFileOpenMode.truncate.flag != 0) {
      remote.files[abs] = <int>[];
    } else if (!remote.files.containsKey(abs)) {
      throw SftpStatusError(SftpStatusCode.noSuchFile, 'No such file');
    }
    return _MemorySftpFile(remote, abs);
  }

  @override
  Future<SftpFileAttrs> stat(String path, {bool followLink = true}) async {
    final String abs = _abs(path);
    if (remote.dirs.contains(abs)) return _dirAttrs;
    final List<int>? content = remote.files[abs];
    if (content == null) {
      throw SftpStatusError(SftpStatusCode.noSuchFile, 'No such file');
    }
    return SftpFileAttrs(size: content.length);
  }

  static final SftpFileAttrs _dirAttrs = SftpFileAttrs(
    mode: const SftpFileMode.value(0x4000 | 0x1ff),
  );

  @override
  Future<void> mkdir(String path, [SftpFileAttrs? attrs]) async {
    remote.dirs.add(_abs(path));
  }

  @override
  Future<void> rename(String oldPath, String newPath) async {
    if (!remote.rename(_abs(oldPath), _abs(newPath))) {
      throw SftpStatusError(SftpStatusCode.failure, 'Failure');
    }
  }

  @override
  Future<void> remove(String path) async {
    if (remote.files.remove(_abs(path)) == null) {
      throw SftpStatusError(SftpStatusCode.noSuchFile, 'No such file');
    }
  }

  @override
  Future<List<SftpName>> listdir(String path) async => <SftpName>[
    for (final String d in remote.dirsIn(_abs(path)))
      SftpName(filename: d, longname: d, attr: _dirAttrs),
    for (final String f in remote.namesIn(_abs(path)))
      SftpName(
        filename: f,
        longname: f,
        attr: SftpFileAttrs(
          size: remote.files[p.posix.join(_abs(path), f)]!.length,
        ),
      ),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemorySftpFile implements SftpFile {
  _MemorySftpFile(this.remote, this.path);

  final _Remote remote;
  final String path;

  @override
  Future<void> writeBytes(Uint8List data, {int offset = 0}) async {
    final List<int> content = remote.files[path]!;
    final int? drop = remote.dropAfterBytes;
    if (drop != null && content.length + data.length > drop) {
      content.addAll(data.take(drop - content.length));
      remote.dropAfterBytes = null;
      throw SftpAbortError('Connection closed');
    }
    content.addAll(data);
  }

  @override
  Future<void> close() async {
    final List<int> content = remote.files[path]!;
    if (remote.loseTailBytes > 0) {
      content.length = content.length - remote.loseTailBytes;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// ── FTP ───────────────────────────────────────────────────────────────

/// 只会同步后端用到的那几条命令的 FTP 服务端（被动模式，明文）。
class _FtpServer {
  _FtpServer(this.remote, this._control) {
    _control.listen(_serve);
  }

  final _Remote remote;
  final ServerSocket _control;

  static Future<_FtpServer> start(_Remote remote) async => _FtpServer(
    remote,
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
  );

  int get port => _control.port;

  Future<void> close() => _control.close();

  Future<void> _serve(Socket socket) async {
    socket.done.ignore(); // 客户端可能随时断开。
    void reply(String line) => socket.write('$line\r\n');
    String cwd = '/';
    String renameFrom = '';
    ServerSocket? passive;
    String abs(String path) => p.posix.normalize(p.posix.join(cwd, path));

    reply('220 ready');
    try {
      await for (final String line
          in socket
              .cast<List<int>>()
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        final int space = line.indexOf(' ');
        final String cmd = (space < 0 ? line : line.substring(0, space))
            .toUpperCase();
        final String arg = space < 0 ? '' : line.substring(space + 1);
        switch (cmd) {
          case 'USER':
            reply('331 password');
          case 'PASS' || 'TYPE':
            reply('200 ok');
          case 'PWD':
            reply('257 "$cwd"');
          case 'CWD':
            if (remote.dirs.contains(abs(arg))) {
              cwd = abs(arg);
              reply('250 ok');
            } else {
              reply('550 no such directory');
            }
          case 'MKD':
            remote.dirs.add(abs(arg));
            reply('257 created');
          case 'SIZE':
            final List<int>? content = remote.files[abs(arg)];
            reply(content == null ? '550 no' : '213 ${content.length}');
          case 'DELE':
            reply(remote.files.remove(abs(arg)) == null ? '550 no' : '250 ok');
          case 'RNFR':
            renameFrom = abs(arg);
            reply(remote.files.containsKey(renameFrom) ? '350 go' : '550 no');
          case 'RNTO':
            reply(remote.rename(renameFrom, abs(arg)) ? '250 ok' : '553 no');
          case 'PASV':
            passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            reply(
              '227 ok (127,0,0,1,${passive.port >> 8},${passive.port & 255})',
            );
          case 'STOR':
            final Socket data = await passive!.first;
            reply('150 go');
            reply(await _receive(data, abs(arg)));
          case 'MLSD':
            final Socket data = await passive!.first;
            reply('150 go');
            for (final String d in remote.dirsIn(cwd)) {
              data.write('type=dir; $d\r\n');
            }
            for (final String f in remote.namesIn(cwd)) {
              final int size = remote.files[p.posix.join(cwd, f)]!.length;
              data.write('type=file;size=$size; $f\r\n');
            }
            await data.close();
            // 与 150 合并成一次读会让 ftpconnect 认错应答，真实服务器也是传完才回。
            await Future<void>.delayed(const Duration(milliseconds: 400));
            reply('226 done');
          case 'QUIT':
            reply('221 bye');
          default:
            reply('502 not implemented');
        }
      }
    } on SocketException {
      // 客户端断开。
    }
  }

  Future<String> _receive(Socket data, String path) async {
    data.done.ignore();
    final List<int> content = remote.files[path] = <int>[];
    final int? drop = remote.dropAfterBytes;
    await for (final List<int> chunk in data) {
      content.addAll(chunk);
      if (drop != null && content.length > drop) {
        content.length = drop;
        remote.dropAfterBytes = null;
        data.destroy();
        return '426 aborted';
      }
    }
    await data.close();
    if (remote.loseTailBytes > 0) {
      content.length = content.length - remote.loseTailBytes;
    }
    return '226 done';
  }
}

// ── 用例 ──────────────────────────────────────────────────────────────

/// 页图是随机字节的漫画：打包后大小基本等于页图总和。
Directory _mangaBookDir(Directory parent) {
  final Directory dir = Directory(p.join(parent.path, 'manga'))
    ..createSync(recursive: true);
  Directory(p.join(dir.path, 'images')).createSync();
  final List<Map<String, Object?>> pages = <Map<String, Object?>>[];
  for (int i = 0; i < 3; i++) {
    File(
      p.join(dir.path, 'images', 'p$i.jpg'),
    ).writeAsBytesSync(List<int>.generate(4000, (int b) => (b * 31 + i) % 251));
    pages.add(<String, Object?>{
      'url': 'images/p$i.jpg',
      'width': 800,
      'height': 1200,
      'blocks': <Object?>[],
    });
  }
  File(
    p.join(dir.path, kMangaPackageMarker),
  ).writeAsStringSync(jsonEncode(<String, Object?>{'pages': pages}));
  return dir;
}

void main() {
  for (final String protocol in <String>['SFTP', 'FTP']) {
    group(protocol, () {
      const String folder = '/$kSyncRootFolderName/書';
      late _Remote remote;
      late SyncBackend backend;
      late FushiDatabase db;
      late Directory temp;
      late File source;
      _FtpServer? ftp;

      setUp(() async {
        remote = _Remote()
          ..dirs.addAll(<String>['/$kSyncRootFolderName', folder]);
        db = FushiDatabase.forTesting(
          DatabaseConnection(NativeDatabase.memory()),
        );
        temp = Directory.systemTemp.createTempSync('fushi_staged_upload');
        source = File(p.join(temp.path, 'src'))
          ..writeAsBytesSync(
            List<int>.generate(3 << 20, (int i) => (i * 7) % 251),
          );
        if (protocol == 'SFTP') {
          final _MemorySftp sftp = _MemorySftp(remote);
          backend = SftpSyncBackend.withConnection(() async => sftp);
        } else {
          ftp = await _FtpServer.start(remote);
          final SyncRepository repo = SyncRepository(db);
          await repo.setFtpHost('127.0.0.1');
          await repo.setFtpPort(ftp!.port);
          await repo.setFtpUsername('u');
          await repo.setFtpPassword('p');
          backend = FtpSyncBackend.instance;
          expect(await backend.restoreAuth(repo), isTrue);
        }
      });

      tearDown(() async {
        if (backend is FtpSyncBackend) {
          await backend.signOut(repo: SyncRepository(db));
        }
        backend.clearCache();
        await ftp?.close();
        await db.close();
        temp.deleteSync(recursive: true);
      });

      // SFTP 的 id 相对登录目录，FTP 的是绝对路径。
      final String folderId = protocol == 'SFTP' ? folder.substring(1) : folder;

      Future<void> upload() => backend.uploadContentFile(
        folderId: folderId,
        fileName: '書.manga.zip',
        file: source,
      );

      final Matcher throwsRetryable = throwsA(
        isA<SyncBackendError>().having(
          (SyncBackendError e) => e.isRetryable,
          'isRetryable',
          isTrue,
        ),
      );

      test('传到一半断线：最终名下没有文件，列举不出残留，重传后完整', () async {
        remote.dropAfterBytes = 100000;
        await expectLater(upload(), throwsRetryable);

        expect(remote.files, isNot(contains('$folder/書.manga.zip')));
        expect((await backend.listSyncFiles(folderId)).fileNames, isEmpty);
        expect(await backend.listChildren(folderId), isEmpty);
        expect(await backend.findContentFile(folderId, '書.manga.zip'), isNull);

        await upload();
        expect(remote.files.keys, <String>[
          '$folder/書.manga.zip',
        ], reason: '重传写回同一个临时文件，服务器上不留残余');
        expect(remote.files.values.single, source.readAsBytesSync());
        expect((await backend.listSyncFiles(folderId)).fileSizes, <String, int>{
          '書.manga.zip': source.lengthSync(),
        });
      });

      test('服务器应答成功但少收了字节：报错，不改成最终名', () async {
        remote.loseTailBytes = 5;
        await expectLater(upload(), throwsRetryable);
        expect(remote.files, isEmpty);
      });

      test('覆盖已有文件：服务器不许改名到已存在的文件时也能换上', () async {
        const String name = 'videos.json';
        await backend.putJsonAsset(folderId, name, <String, int>{'v': 1});
        await backend.putJsonAsset(folderId, name, <String, int>{'v': 2});
        expect(remote.files.keys, <String>['$folder/$name']);
        expect(utf8.decode(remote.files['$folder/$name']!), '{"v":2}');
      });

      test('服务器拒绝改名：原文件原样保留', () async {
        remote.files['$folder/書.manga.zip'] = <int>[1, 2, 3];
        remote.refuseRename = true;
        await expectLater(upload(), throwsRetryable);
        expect(remote.files, <String, List<int>>{
          '$folder/書.manga.zip': <int>[1, 2, 3],
        });
      });

      test('旧版本留下的残缺漫画包：同步时重传成完整的；完整的不再传', () async {
        const String title = '書';
        await db.insertEpubBook(
          EpubBooksCompanion.insert(
            bookKey: title,
            title: title,
            epubPath: '',
            extractDir: rootRegistry.toStored(_mangaBookDir(temp).path),
            chapterCount: 1,
            chaptersJson: '[]',
            importedAt: 1,
            format: Value(BookFormat.manga.dbValue),
          ),
        );
        final EpubBookRow book = (await db.getAllEpubBooks()).single;
        final SyncManager manager = SyncManager(db: db, backend: backend);
        Future<void> syncBook() async {
          final SyncBookResult result = await manager.syncBook(
            book: book,
            syncStats: false,
            statsSyncMode: StatisticsSyncMode.merge,
            syncAudioBook: false,
            syncContent: true,
            syncMangaContent: true,
          );
          expect(result.error, isNull);
          expect(result.contentError, isNull);
        }

        final String path = '$folder/${cloudMangaContentFileName(title)}';
        remote.files[path] = List<int>.filled(5000, 0x50);
        await syncBook();
        final List<int> healed = remote.files[path]!;
        expect(
          ZipDecoder().decodeBytes(healed).files.map((ArchiveFile f) => f.name),
          contains(kMangaPackageMarker),
        );

        await syncBook();
        expect(remote.files[path], same(healed));
      });
    });
  }
}
