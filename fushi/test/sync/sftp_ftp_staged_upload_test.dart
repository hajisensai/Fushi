// BUG-6811（issue #5721）：SFTP / FTP 直接往最终名写，中途断线留下的半个文件按名字判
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
import 'package:fushi/src/media/source_library/source_file_system.dart';
import 'package:fushi/src/sync/cloud_book_content_names.dart';
import 'package:fushi/src/sync/cloud_dictionaries.dart';
import 'package:fushi/src/sync/ftp_connection.dart';
import 'package:fushi/src/sync/ftp_sync_backend.dart';
import 'package:fushi/src/sync/obfuscating_sync_backend.dart';
import 'package:fushi/src/sync/sftp_sync_backend.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_file_ref.dart';
import 'package:fushi/src/sync/sync_manager.dart';
import 'package:fushi/src/sync/sync_obfuscator.dart';
import 'package:fushi/src/sync/sync_orchestrator.dart';
import 'package:fushi/src/sync/sync_remote_listing.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_truncated_package.dart';
import 'package:ftpconnect/ftpconnect.dart'
    show FTPConnect, FTPConnectException, FTPEntry;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/models/local_audio_db_entry.dart';
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/manga_sync_package.dart';
import 'package:fushi_engine/sync/sync_root_folder.dart';
import 'package:fushi_engine/sync/ttu_models.dart';
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart';
import 'package:path/path.dart' as p;

import 'local_audio_db_fixture.dart';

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

  /// 改名成功的改前 / 改后路径，按先后。
  final List<String> renamedFrom = <String>[];
  final List<String> published = <String>[];

  bool rename(String from, String to) {
    if (refuseRename || (refuseOverwrite && files.containsKey(to))) {
      return false;
    }
    final List<int>? content = files.remove(from);
    if (content == null) return false;
    files[to] = content;
    renamedFrom.add(from);
    published.add(to);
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
    if (!remote.dirs.contains(p.posix.dirname(abs))) {
      throw SftpStatusError(SftpStatusCode.noSuchFile, 'No such file');
    }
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
    if (!remote.dirs.contains(p.posix.dirname(_abs(path)))) {
      throw SftpStatusError(SftpStatusCode.noSuchFile, 'No such file');
    }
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
  Future<List<SftpName>> listdir(String path) async {
    if (!remote.dirs.contains(_abs(path))) {
      throw SftpStatusError(SftpStatusCode.noSuchFile, 'No such file');
    }
    return <SftpName>[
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
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemorySftpFile implements SftpFile {
  _MemorySftpFile(this.remote, this.path);

  final _Remote remote;
  final String path;

  @override
  Stream<Uint8List> read({
    int? length,
    int offset = 0,
    void Function(int bytesRead)? onProgress,
    int chunkSize = 16 * 1024,
    int maxPendingRequests = 64,
  }) async* {
    final List<int> content = remote.files[path]!;
    yield Uint8List.fromList(
      content.sublist(
        offset,
        length == null ? content.length : offset + length,
      ),
    );
  }

  @override
  Future<void> writeBytes(
    Uint8List data, {
    int offset = 0,
    int chunkSize = 32 * 1024,
    int maxPendingRequests = 64,
  }) async {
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

enum _Retrieve {
  normal,
  unsupported,
  ignoreOffset,
  short,
  aborted,
  abortThenComplete,
  stall,
}

/// 只会用到的那几条命令的 FTP 服务端（被动模式）。给了 [tls] 就是隐式 FTPS：控制连接是
/// TLS，数据连接在答应了 `PROT P` 之后也是。登录后是协议默认的 ASCII 模式：
/// 收发都改写换行（行尾 CRLF 存成 LF、取的时候再换回来），与 Unix 上的真实服务器一致。
class _FtpServer {
  _FtpServer(this.remote, this._control, {this.tls}) {
    _control.listen((Socket raw) async {
      raw.done.ignore();
      final SecurityContext? context = tls;
      await _serve(
        context == null ? raw : await SecureSocket.secureServer(raw, context),
      );
    });
  }

  final _Remote remote;
  final ServerSocket _control;
  final SecurityContext? tls;

  /// 对 `PROT P` 的应答。
  bool acceptProtection = true;

  /// 上了 TLS 的数据连接数。
  int protectedTransfers = 0;
  _Retrieve retrieve = _Retrieve.normal;
  final List<int> rest = <int>[];
  final List<(String, int)> sent = <(String, int)>[];
  int sessions = 0;

  static Future<_FtpServer> start(
    _Remote remote, {
    SecurityContext? tls,
  }) async => _FtpServer(
    remote,
    await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    tls: tls,
  );

  int get port => _control.port;

  Future<void> close() => _control.close();

  Future<void> _serve(Socket socket) async {
    sessions++;
    socket.done.ignore(); // 客户端可能随时断开。
    void reply(String line) => socket.write('$line\r\n');
    String cwd = '/';
    String renameFrom = '';
    bool ascii = true;
    int restart = 0;
    ServerSocket? passive;
    bool protected = false;
    String abs(String path) => p.posix.normalize(p.posix.join(cwd, path));

    // 与真实服务器同序：先接受 TCP、应答 150，再在数据连接上握手。
    Future<Socket> openData() async {
      final Socket data = await passive!.first;
      data.done.ignore();
      reply('150 go');
      if (!protected) return data;
      protectedTransfers++;
      final Socket secured = await SecureSocket.secureServer(data, tls);
      secured.done.ignore();
      return secured;
    }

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
        if (cmd != 'RETR') restart = 0;
        switch (cmd) {
          case 'PBSZ':
            reply('200 ok');
          case 'PROT':
            protected = acceptProtection;
            reply(protected ? '200 private' : '536 not supported');
          case 'USER':
            reply('331 password');
          case 'PASS':
            reply('230 ok');
          case 'TYPE':
            ascii = arg.toUpperCase() == 'A';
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
            if (remote.dirs.contains(p.posix.dirname(abs(arg)))) {
              remote.dirs.add(abs(arg));
              reply('257 created');
            } else {
              reply('550 no such directory');
            }
          case 'RMD':
            reply(remote.dirs.remove(abs(arg)) ? '250 ok' : '550 no');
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
            await passive?.close();
            passive = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
            reply(
              '227 ok (127,0,0,1,${passive.port >> 8},${passive.port & 255})',
            );
          case 'STOR':
            final Socket data = await openData();
            reply(await _receive(data, abs(arg), ascii: ascii));
          case 'REST':
            rest.add(int.parse(arg));
            if (retrieve == _Retrieve.unsupported) {
              reply('502 not implemented');
            } else {
              if (retrieve != _Retrieve.ignoreOffset) restart = int.parse(arg);
              reply('350 restart accepted');
            }
          case 'RETR':
            final List<int>? content = remote.files[abs(arg)];
            if (content == null) {
              reply('550 no');
              break;
            }
            final Socket data = await openData();
            if (retrieve == _Retrieve.stall) {
              await data.drain<void>();
              data.destroy();
              reply('426 aborted');
              break;
            }
            final int stop =
                content.length - (retrieve == _Retrieve.short ? 1 : 0);
            final List<int> bytes = content.sublist(restart, stop);
            restart = 0;
            sent.add((abs(arg), bytes.length));
            data.add(ascii ? _toNetworkLines(bytes) : bytes);
            await data.close();
            // 既覆盖先后到达的应答，也覆盖小文件的 150/226 一起到达。
            if (sent.length.isOdd) {
              await Future<void>.delayed(const Duration(milliseconds: 400));
            }
            reply(switch (retrieve) {
              _Retrieve.aborted => '426 aborted',
              _Retrieve.abortThenComplete =>
                '426 aborted\r\n226 abort complete',
              _ => '226 done',
            });
          case 'MLSD':
            final Socket data = await openData();
            for (final String d in remote.dirsIn(cwd)) {
              data.write('type=dir; $d\r\n');
            }
            for (final String f in remote.namesIn(cwd)) {
              final int size = remote.files[p.posix.join(cwd, f)]!.length;
              data.write('type=file;size=$size; $f\r\n');
            }
            await data.close();
            reply('226 done');
          case 'QUIT':
            reply('221 bye');
          default:
            reply('502 not implemented');
        }
      }
    } on SocketException {
      // 客户端断开。
    } finally {
      await passive?.close();
      socket.destroy();
    }
  }

  static List<int> _toNetworkLines(List<int> content) => <int>[
    for (final int b in content) ...b == 10 ? const <int>[13, 10] : <int>[b],
  ];

  static List<int> _toUnixLines(List<int> content) => <int>[
    for (int i = 0; i < content.length; i++)
      if (content[i] != 13 || i + 1 == content.length || content[i + 1] != 10)
        content[i],
  ];

  Future<String> _receive(
    Socket data,
    String path, {
    required bool ascii,
  }) async {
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
    if (ascii) remote.files[path] = _toUnixLines(content);
    if (remote.loseTailBytes > 0) {
      content.length = content.length - remote.loseTailBytes;
    }
    return '226 done';
  }
}

// ── 用例 ──────────────────────────────────────────────────────────────

/// 固定大小的完整 ZIP，便于控制尾段从哪里开始。
Uint8List _zip(int length) {
  final ArchiveFile file = ArchiveFile('x', length, Uint8List(length))
    ..compress = false;
  return Uint8List.fromList(ZipEncoder().encode(Archive()..addFile(file))!);
}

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
            // 夹着 CRLF：传输模式不对的话这里会被改写。
            List<int>.generate(
              3 << 20,
              (int i) => switch (i % 1000) {
                0 => 13,
                1 => 10,
                _ => (i * 7) % 251,
              },
            ),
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
        // 断线的上传也已经放开源文件：还占着的话 Windows 上这里删不掉。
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

      if (protocol == 'FTP') {
        Future<bool> truncated(String path, {int? storedBytes, int? listed}) =>
            isTruncatedRemotePackage(
              ObfuscatingSyncBackend(backend),
              assetId: path,
              remoteBytes: listed ?? remote.files[path]!.length,
              storedBytes: storedBytes,
            );

        test('BUG-6477：拒绝 REST 时不取整包、不判压缩包残缺、不缓存；无压缩包保留大小判据', () async {
          const String path = '$folder/旧 辞書.hibikidict';
          final Uint8List good = _zip(4096);
          remote.files[path] = good;
          ftp!.retrieve = _Retrieve.unsupported;
          expect(await truncated(path), isFalse);
          expect(ftp!.sent, isEmpty);
          expect(ftp!.rest, <int>[good.length - kSyncAssetTailProbeBytes]);
          const String book = '$folder/音声.fushiaudio';
          remote.files[book] = List<int>.filled(3000, 0x50);
          expect(await truncated(book, storedBytes: 9000), isTrue);
          ftp!.retrieve = _Retrieve.normal;
          expect(await truncated(path), isFalse);
          expect(ftp!.sent, <(String, int)>[(path, kSyncAssetTailProbeBytes)]);
          expect(remote.files[path], same(good));
        });

        for (final _Retrieve mode in <_Retrieve>[
          _Retrieve.ignoreOffset,
          _Retrieve.short,
          _Retrieve.aborted,
          _Retrieve.abortThenComplete,
        ]) {
          test('BUG-6477：${mode.name} 不把读失败判成残包，下一次能重连检查', () async {
            final String path = '$folder/${mode.name}.fushidict';
            final Uint8List good = _zip(4096);
            remote.files[path] = good;
            ftp!.retrieve = mode;
            await expectLater(truncated(path), throwsRetryable);
            expect(remote.files[path], same(good));
            ftp!.retrieve = _Retrieve.normal;
            expect(await truncated(path), isFalse);
            expect(ftp!.sessions, 2);
            expect(ftp!.sent, hasLength(2));
          });
        }

        test('BUG-6477：连续读明文、混淆与跨魔数的完整 ZIP，按尾段长度验字节，复用控制连接', () async {
          expect(plainAssetRangeReaderOf(backend), isNull);
          final Uint8List small = _zip(1);
          final Uint8List splitHeader = SyncObfuscator.obfuscateBytes(
            _zip(kSyncAssetTailProbeBytes - (small.length - 1) - 4),
          );
          expect(splitHeader, hasLength(kSyncAssetTailProbeBytes + 4));
          for (final Uint8List good in <Uint8List>[
            _zip(4096),
            SyncObfuscator.obfuscateBytes(_zip(4100)),
            splitHeader,
            small,
          ]) {
            final String path = '$folder/辞書 ${good.length}.fushidict';
            remote.files[path] = good;
            final int count = ftp!.sent.length;
            expect(await truncated(path), isFalse);
            expect(await truncated(path), isFalse);
            expect(ftp!.sent, hasLength(count + 1));
            expect(ftp!.sent.last, (
              path,
              good == small ? small.length : kSyncAssetTailProbeBytes,
            ));
          }
          expect(ftp!.rest, hasLength(3));
          expect(ftp!.sessions, 1);
        });

        test('BUG-6477：列举零字节要以 SIZE 确认，文件大小变化不能误判', () async {
          const String path = '$folder/size.fushidict';
          remote.files[path] = _zip(1);
          await expectLater(truncated(path, listed: 0), throwsRetryable);
          remote.files[path] = _zip(9000);
          await expectLater(
            truncated(path, listed: 3000, storedBytes: 9000),
            throwsRetryable,
          );
          remote.files[path] = <int>[];
          expect(await truncated(path), isTrue);
        });

        test('BUG-6477：清掉账号缓存后重验同名同长文件，末尾仅缺一个字节也要修复', () async {
          const String path = '$folder/same.fushidict';
          final Uint8List first = _zip(4096);
          remote.files[path] = first;
          expect(await truncated(path), isFalse);
          backend.clearCache();
          remote.files[path] = _zip(4097).sublist(0, first.length);
          expect(await truncated(path), isTrue);
          expect(ftp!.sessions, 1);
        });

        test('BUG-6477：数据连接停滞时按 FTP 超时断开', () async {
          remote.files['/stalled'] = _zip(4096);
          ftp!.retrieve = _Retrieve.stall;
          final connection = await connectFtp(
            host: '127.0.0.1',
            port: ftp!.port,
            username: null,
            password: null,
            useTls: false,
            timeoutSeconds: 1,
          );
          try {
            await expectLater(
              connection.client.downloadTail(
                'stalled',
                offset: 1,
                length: remote.files['/stalled']!.length - 1,
              ),
              throwsA(isA<TimeoutException>()),
            );
          } finally {
            await connection.client.disconnect();
          }
        });
      }

      test('BUG-2169：书文件夹 / 同步根在别处被删掉，下次同步重建，登录目录不受影响', () async {
        await db.insertEpubBook(
          EpubBooksCompanion.insert(
            bookKey: '書',
            title: '書',
            epubPath: '/fake/book.epub',
            extractDir: rootRegistry.toStored('/fake/book'),
            chapterCount: 1,
            chaptersJson: '[]',
            importedAt: 1,
          ),
        );
        Future<SyncBookResult> sync() async =>
            SyncManager(db: db, backend: backend).syncBook(
              book: (await db.getAllEpubBooks()).single,
              syncStats: false,
              statsSyncMode: StatisticsSyncMode.merge,
              syncAudioBook: false,
            );
        remote.files['/home.txt'] = <int>[1];
        expect((await sync()).error, isNull);
        for (final String gone in <String>[folder, '/$kSyncRootFolderName']) {
          remote.dirs.removeWhere((String d) => d.startsWith(gone));
          backend.clearCache(); // 重启 app：只剩磁盘上的旧定位符。
          expect((await sync()).error, isNull);
          expect(remote.dirs, contains(folder));
        }
        expect(remote.files.keys, <String>['/home.txt']);
      });

      test('BUG-2169：文件夹已不存在时读写都报「不存在」，不落到登录目录', () async {
        remote.dirs.remove(folder);
        remote.files['/home.txt'] = <int>[1];
        final Matcher missing = throwsA(isA<SyncNotFoundError>());
        await expectLater(backend.listSyncFiles(folderId), missing);
        await expectLater(upload(), missing);
        await expectLater(
          backend.putJsonAsset(folderId, 'a.json', <String, Object?>{}),
          missing,
        );
        await expectLater(
          backend.downloadContentFile(
            fileId: '$folderId/home.txt',
            destination: File(p.join(temp.path, 'out')),
          ),
          missing,
        );
        await backend.deleteAsset(folderId, isFolder: true); // 幂等。
        expect(remote.files.keys, <String>['/home.txt']);
      });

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

      test('上次换文件时断线留下的旧文件，下次传成功就清掉', () async {
        remote.refuseOverwrite = false;
        await upload();
        final String staged = p.posix.basename(remote.renamedFrom.single);
        final String leftover =
            '$folder/${staged.replaceFirst('.part', '.old')}';
        remote.files[leftover] = <int>[1, 2, 3];
        await upload();
        expect(remote.files.keys, <String>['$folder/書.manga.zip']);
      });

      test('换进度文件：新的没传上去时旧的还在；同名重写不会删掉刚传的', () async {
        TtuProgress progress(double at) => TtuProgress(
          dataId: 1,
          exploredCharCount: 10,
          progress: at,
          lastBookmarkModified: 1000,
        );
        Future<void> update(String? fileId, TtuProgress value) =>
            backend.updateProgressFile(
              folderId: folderId,
              fileId: fileId,
              progress: value,
            );
        Future<String?> remoteId() async =>
            (await backend.listSyncFiles(folderId)).progress?.id;

        await update(null, progress(0.25));
        final String old = (await remoteId())!;
        final String oldPath = p.posix.join('/', old);
        remote.dropAfterBytes = 3;
        await expectLater(update(old, progress(0.5)), throwsRetryable);
        expect(remote.files, contains(oldPath));

        await update(old, progress(0.5));
        expect(remote.files, isNot(contains(oldPath)));
        expect(remote.files, hasLength(1));

        await update(await remoteId(), progress(0.5));
        expect(remote.files, hasLength(1));
      });

      test('旧版本留下的残缺有声书包 / 本地音频库 / 词典：同步时按原名重传，完整的不再传', () async {
        remote.refuseOverwrite = false;
        const String title = '書';
        final File track = File(p.join(temp.path, 'track.mp3'))
          ..writeAsBytesSync(List<int>.generate(9000, (int i) => i * 31 % 251));
        final File srt = File(p.join(temp.path, 'a.srt'))
          ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nx\n');
        await db.insertEpubBook(
          EpubBooksCompanion.insert(
            bookKey: title,
            title: title,
            epubPath: '',
            extractDir: null,
            chapterCount: 1,
            chaptersJson: '[]',
            importedAt: 1,
          ),
        );
        await db.upsertAudiobook(
          AudiobooksCompanion.insert(
            bookKey: title,
            audioPathsJson: Value<List<StoredPath>?>(
              rootRegistry.toStoredAll(<String>[track.path]),
            ),
            alignmentFormat: 'srt',
            alignmentPath: rootRegistry.toStored(srt.path),
          ),
        );
        await db.upsertSrtBook(
          SrtBooksCompanion.insert(
            uid: 'srtbook_epub_$title',
            title: title,
            srtPath: rootRegistry.toStored(srt.path),
            importedAt: 1,
            bookKey: const Value<String>(title),
          ),
        );
        final Directory dicts = Directory(p.join(temp.path, 'dicts'));
        final Directory dict = Directory(p.join(dicts.path, 'JMdict'))
          ..createSync(recursive: true);
        for (final String f in <String>[
          'index.json',
          'blobs.bin',
          'key.index',
        ]) {
          File(p.join(dict.path, f)).writeAsStringSync('{}');
        }
        await db.upsertDictionaryMeta(
          DictionaryMetadataCompanion.insert(
            name: 'JMdict',
            formatKey: 'yomichan',
            order: 0,
            type: const Value<String>('term'),
            metadataJson: const Value<String>('{}'),
            hiddenLanguagesJson: const Value<String>('[]'),
            collapsedLanguagesJson: const Value<String>('[]'),
          ),
        );
        final File audioDb = writeLocalAudioDbFixture(
          p.join(temp.path, 'lib.db'),
          mark: 'lib',
        );
        final Directory scratch = Directory(p.join(temp.path, 'scratch'))
          ..createSync();
        final SyncOrchestrator orchestrator = SyncOrchestrator(
          db: db,
          backend: backend,
          dictionaryResourceRoot: dicts,
          audioDatabaseRoot: scratch,
          tempDir: scratch,
          enabled: const <SyncToggle>{},
          localAudioEntries: <LocalAudioDbEntry>[
            LocalAudioDbEntry(path: audioDb.path, displayName: 'lib'),
          ],
        );

        const String root = '/$kSyncRootFolderName';
        const String audiobookPath = '$folder/$kLegacySyncAudiobookAssetName';
        const String dictPath =
            '$root/$kSyncDictionaryNamespace/JMdict.hibikidict';
        const String localAudioPath =
            '$root/$kSyncLocalAudioNamespace/lib.fushiaudiolib';
        remote.dirs.addAll(<String>[
          p.posix.dirname(dictPath),
          p.posix.dirname(localAudioPath),
        ]);
        for (final String path in <String>[
          audiobookPath,
          dictPath,
          localAudioPath,
        ]) {
          remote.files[path] = List<int>.filled(3000, 0x50);
        }

        Future<List<String>> round() async {
          remote.published.clear();
          final SyncRunReport report = SyncRunReport();
          final SyncFileTrio seen = await backend.listSyncFiles(folderId);
          await orchestrator.syncAudiobookPackages(
            await backend.findOrCreateRootFolder(),
            report,
            bookFolderNames: BookFolderListingObservations()
              ..record(folderId, seen.fileNames!, sizes: seen.fileSizes),
          );
          await orchestrator.syncDictionaries(
            report,
            direction: SyncAssetDirection.upload,
          );
          await orchestrator.syncLocalAudioSources(
            report,
            direction: SyncAssetDirection.upload,
          );
          expect(report.errors, isEmpty);
          return <String>[
            for (final String path in remote.published)
              if (!path.endsWith('.fushiaudioid')) path,
          ];
        }

        // BUG-6477：压缩词典也必须在首轮修复，第二轮不重传。
        final List<String> repaired = <String>[
          audiobookPath,
          dictPath,
          localAudioPath,
        ];
        final List<String> published = await round();
        expect(remote.files[dictPath]!.every((int b) => b == 0x50), isFalse);
        // 重传的词典包旁边跟一份它的版次旁注（ZHr8nhs8vF），其余只有那三个包。
        bool isMarker(String path) =>
            path.endsWith(kDictionaryEditionMarkerSuffix);
        expect(published.where(isMarker), hasLength(1));
        expect(published.where((String path) => !isMarker(path)), repaired);
        if (ftp != null) {
          expect(ftp!.rest, contains(3000 - kSyncAssetTailProbeBytes));
          expect(ftp!.sent, contains((dictPath, kSyncAssetTailProbeBytes)));
        }
        for (final String path in repaired) {
          expect(
            ZipDecoder().decodeBytes(remote.files[path]!).files,
            isNotEmpty,
          );
        }
        final List<int> healed = remote.files[dictPath]!;
        final Archive dictionary = ZipDecoder().decodeBytes(
          healed,
          verify: true,
        );
        expect(dictionary.findFile('manifest.json'), isNotNull);
        for (final String name in <String>[
          'index.json',
          'blobs.bin',
          'key.index',
        ]) {
          expect(
            dictionary.findFile('resources/$name')!.content,
            File(p.join(dict.path, name)).readAsBytesSync(),
          );
        }
        expect(await round(), isEmpty);
        expect(remote.files[dictPath], same(healed));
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

  for (final bool protect in <bool>[true, false]) {
    test('FTPS：PROT P ${protect ? '答应' : '被拒'}时，列目录、上传、下载、读尾段'
        '走同一种数据连接', () async {
      final ({String certificatePem, String privateKeyPem}) cert =
          FushiSelfSignedCertGenerator.generate(
            commonName: 'ftps',
            sanIpAddresses: <String>['127.0.0.1'],
          );
      final _Remote remote = _Remote();
      final _FtpServer server = await _FtpServer.start(
        remote,
        tls: SecurityContext()
          ..useCertificateChainBytes(cert.certificatePem.codeUnits)
          ..usePrivateKeyBytes(cert.privateKeyPem.codeUnits),
      );
      addTearDown(server.close);
      server.acceptProtection = protect;
      final Directory temp = Directory.systemTemp.createTempSync('fushi_ftps');
      addTearDown(() => temp.deleteSync(recursive: true));
      final List<int> bytes = List<int>.generate(200000, (int i) => i % 251);
      final File source = File(p.join(temp.path, 'src'))
        ..writeAsBytesSync(bytes);
      final File copy = File(p.join(temp.path, 'copy'));

      final connection = await connectFtp(
        host: '127.0.0.1',
        port: server.port,
        username: 'u',
        password: 'p',
        useTls: true,
        timeoutSeconds: 10,
      );
      addTearDown(connection.client.disconnect);
      expect(
        await connection.client.uploadFile(source, sRemoteName: 'a'),
        isTrue,
      );
      expect(remote.files['/a'], bytes);
      expect(
        (await connection.client.listDirectoryContent()).map(
          (FTPEntry e) => e.name,
        ),
        <String>['a'],
      );
      expect(await connection.client.downloadFile('a', copy), isTrue);
      expect(copy.readAsBytesSync(), bytes);
      expect(
        await connection.client.downloadTail(
          'a',
          offset: bytes.length - 1000,
          length: 1000,
        ),
        bytes.sublist(bytes.length - 1000),
      );
      expect(server.protectedTransfers, protect ? 4 : 0);
    });
  }

  // BUG-7009：控制连接的应答读取。连接一律用默认的 30 秒超时，等于用例自己的上限：
  // 哪一步还要靠等超时才往下走，用例就过不去。
  group('FTP 控制连接的应答', () {
    /// 起一个按 [answer] 回话的服务端并连上；[answer] 直接写原始字节，怎么分包由它定。
    Future<FTPConnect> connectTo(
      Future<void> Function(Socket control, String command) answer,
    ) async {
      final ServerSocket server = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(server.close);
      server.listen((Socket control) async {
        control.done.ignore();
        control.setOption(SocketOption.tcpNoDelay, true);
        control.write('220-hello\r\n220-226 not a reply yet\r\n220 ready\r\n');
        await for (final String line
            in control
                .cast<List<int>>()
                .transform(utf8.decoder)
                .transform(const LineSplitter())) {
          final String command = line.split(' ').first;
          switch (command) {
            case 'USER':
              control.write('331 password\r\n');
            case 'PASS':
              control.write('230 ok\r\n');
            case 'TYPE':
              control.write('200 ok\r\n');
            case 'PWD':
              control.write('257 "/home"\r\n');
            case 'QUIT':
              control.write('221 bye\r\n');
            default:
              await answer(control, command);
          }
        }
      });
      final FTPConnect client = (await connectFtp(
        host: '127.0.0.1',
        port: server.port,
        username: 'u',
        password: 'p',
        useTls: false,
      )).client;
      addTearDown(client.disconnect);
      return client;
    }

    test('应答一到就往下走，不按固定间隔轮询', () async {
      final FTPConnect client = await connectTo(
        (Socket control, String command) async => control.write('213 5\r\n'),
      );
      // 每条命令固定等 300 毫秒的话，这里要一分钟。
      for (int i = 0; i < 200; i++) {
        expect(await client.sizeFile('a'), 5);
      }
    });

    for (final bool together in <bool>[true, false]) {
      test('150 与 226 ${together ? '一次' : '紧接着分两次'}到达是两条应答，之后不错位', () async {
        ServerSocket? passive;
        final FTPConnect client = await connectTo((
          Socket control,
          String command,
        ) async {
          switch (command) {
            case 'SIZE':
              // 一条应答拆在两个包里。
              control.write('21');
              await control.flush();
              await Future<void>.delayed(const Duration(milliseconds: 20));
              control.write('3 5\r\n');
            case 'PASV':
              passive = await ServerSocket.bind(
                InternetAddress.loopbackIPv4,
                0,
              );
              final int port = passive!.port;
              control.write(
                '227 ok (127,0,0,1,${port >> 8},${port & 255})\r\n',
              );
            case 'RETR':
              final Socket data = await passive!.first;
              data.write('hello');
              await data.close();
              if (together) {
                control.write('150 go\r\n226 done\r\n');
              } else {
                control.write('150 go\r\n');
                await control.flush();
                control.write('226 done\r\n');
              }
          }
        });
        final Directory temp = Directory.systemTemp.createTempSync('ftp_reply');
        addTearDown(() => temp.deleteSync(recursive: true));
        final File copy = File(p.join(temp.path, 'copy'));
        for (int i = 0; i < 5; i++) {
          expect(await client.downloadFile('a', copy), isTrue);
          expect(copy.readAsStringSync(), 'hello');
          expect(await client.currentDirectory(), '/home');
        }
      });
    }

    test('服务器断开时立刻报错，不等到超时', () async {
      final FTPConnect client = await connectTo(
        (Socket control, String command) async => control.destroy(),
      );
      await expectLater(
        client.sendCustomCommand('NOOP'),
        throwsA(isA<FTPConnectException>()),
      );
    });
  });

  test('FTP 来源库：取下来的文件与服务器上逐字节一致', () async {
    const String path = '/本/書.epub';
    final List<int> content = List<int>.generate(
      5000,
      (int i) => i % 10 == 0 ? 10 : i % 251,
    );
    final _Remote remote = _Remote()
      ..dirs.add('/本')
      ..files[path] = content;
    final _FtpServer server = await _FtpServer.start(remote);
    addTearDown(server.close);
    final Directory temp = Directory.systemTemp.createTempSync('fushi_ftp_src');
    addTearDown(() => temp.deleteSync(recursive: true));
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    addTearDown(db.close);
    final NetworkSourceFileSystem fs = NetworkSourceFileSystem(
      NetworkSourceConfig(
        transport: 'ftp',
        host: '127.0.0.1',
        port: server.port,
        username: '',
      ),
      db: db,
    );
    addTearDown(fs.close);

    final String local = await fs.copyToLocal(path, temp.path);
    expect(File(local).readAsBytesSync(), content);
  });
}
