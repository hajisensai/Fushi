// BUG-6492：私钥 / 凭据文件先收紧到 0600 再写内容，收紧失败不留可读的副本。
//
// 用 IOOverrides 看住每一次写文件：写下去的那一刻，盘上的文件必须已经是只给属主的。
@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_cli/fushi_cli.dart' show CtlEndpoint, writeCtlEndpoint;
import 'package:fushi_engine/sync/tls/fushi_tls_identity.dart';
import 'package:fushi_server/src/commands/media_server_commands.dart';
import 'package:fushi_server/src/commands/sync_commands.dart';
import 'package:fushi_server/src/leaderboard_store.dart';
import 'package:fushi_server/src/owner_only_file.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 一次写入：哪个文件、写之前它在盘上的权限位（不在 = null）。
typedef _Write = ({String path, int? modeBefore});

base class _Spy extends IOOverrides {
  _Spy(this.root, {this.dropCreate = false});

  /// 只看这个目录下的文件。
  final Directory root;

  /// 建空文件不真的建：随后的 chmod 必然失败（找不到文件）。
  final bool dropCreate;
  final List<_Write> writes = <_Write>[];

  @override
  File createFile(String path) => p.isWithin(root.path, path)
      ? _SpyFile(super.createFile(path), this)
      : super.createFile(path);
}

class _SpyFile implements File {
  _SpyFile(this._real, this._spy);

  final File _real;
  final _Spy _spy;

  @override
  String get path => _real.path;

  @override
  File get absolute => _real.absolute;

  @override
  Directory get parent => _real.parent;

  @override
  Future<bool> exists() => _real.exists();

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    if (!_spy.dropCreate) {
      await _real.create(recursive: recursive, exclusive: exclusive);
    }
    return this;
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _real.delete(recursive: recursive);

  @override
  Future<File> rename(String newPath) => _real.rename(newPath);

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _real.readAsString(encoding: encoding);

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) {
    final FileStat st = _real.statSync();
    _spy.writes.add((
      path: path,
      modeBefore: st.type == FileSystemEntityType.notFound
          ? null
          : st.mode & 0x1ff,
    ));
    return _real.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late Directory tmp;

  setUp(
    () async =>
        tmp = await Directory.systemTemp.createTemp('fushi_owner_only_'),
  );
  tearDown(() => tmp.delete(recursive: true));

  int modeOf(File f) => f.statSync().mode & 0x1ff;

  /// 各处落凭据的真实入口 → 它写出的凭据文件。
  final Map<String, Future<File> Function(Directory root)> writers =
      <String, Future<File> Function(Directory)>{
        '排行榜账户': (Directory root) async {
          final ServerLeaderboardStore s = ServerLeaderboardStore(
            supportRoot: root,
            profileId: 1,
          );
          await s.write(
            const ServerLeaderboardAccount(
              recoveryCode: 'FUSHI1-x',
              accountId: 'a',
            ),
          );
          expect((await s.read())!.recoveryCode, 'FUSHI1-x');
          return s.file;
        },
        '互联对端 token': (Directory root) async {
          final SyncPeerCredentialStore s = SyncPeerCredentialStore.under(root);
          await s.upsert(
            const SyncPeerCredential(url: 'https://h:1', token: 'secret'),
          );
          expect((await s.load()).single.token, 'secret');
          return s.file;
        },
        'Plex 凭据': (Directory root) async {
          final PlexCredentialStore s = PlexCredentialStore.under(root);
          await s.save(const PlexAccountCredential(clientIdentifier: 'c'));
          return s.file;
        },
        '本机控制通道 token': (Directory root) => writeCtlEndpoint(
          p.join(root.path, 'ctl'),
          const CtlEndpoint(port: 1, token: 'secret', pid: 7, startedAt: 0),
        ),
        '服务端 TLS 私钥': (Directory root) async {
          await FushiTlsIdentityStore(dataDir: root.path).regenerate();
          return File(p.join(root.path, 'sync-tls', 'identity-key.pem'));
        },
      };

  writers.forEach((String name, Future<File> Function(Directory) write) {
    test('$name：写内容时文件已经是 0600，落盘后也是，不留临时文件', () async {
      final _Spy spy = _Spy(tmp);
      final File file = await IOOverrides.runWithIOOverrides(
        () => write(tmp),
        spy,
      );
      final List<_Write> secret = <_Write>[
        for (final _Write w in spy.writes)
          if (w.path.startsWith(file.path)) w,
      ];
      expect(secret, isNotEmpty);
      for (final _Write w in secret) {
        expect(w.modeBefore, 0x180, reason: w.path); // 0600
      }
      expect(modeOf(File(file.path)), 0x180);
      expect(
        file.parent.listSync().where(
          (FileSystemEntity e) => e.path.endsWith('.tmp'),
        ),
        isEmpty,
      );
    });
  });

  test('收紧失败：报错、一个字节都没写、不留临时文件，原文件不动', () async {
    final File target = File(p.join(tmp.path, 'key.json'))
      ..writeAsStringSync('old');
    final _Spy spy = _Spy(tmp, dropCreate: true);
    await expectLater(
      IOOverrides.runWithIOOverrides(
        () => writeOwnerOnlyFile(File(target.path), 'new secret'),
        spy,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(spy.writes, isEmpty);
    expect(target.readAsStringSync(), 'old');
    expect(tmp.listSync(), hasLength(1));
  });

  test('上次留下的临时文件（宽权限 / 指向别处的链接）不接着写', () async {
    final File target = File(p.join(tmp.path, 'key.json'));
    final File elsewhere = File(p.join(tmp.path, 'elsewhere'))
      ..writeAsStringSync('not ours');
    Link('${target.path}.tmp').createSync(elsewhere.path);
    await writeOwnerOnlyFile(target, 'secret');
    expect(elsewhere.readAsStringSync(), 'not ours');
    expect(target.readAsStringSync(), 'secret');
    expect(FileSystemEntity.isLinkSync(target.path), isFalse);
    expect(modeOf(target), 0x180);

    File('${target.path}.tmp').writeAsStringSync('leftover');
    await writeOwnerOnlyFile(target, 'secret 2');
    expect(target.readAsStringSync(), 'secret 2');
    expect(modeOf(target), 0x180);
  });

  test('同一个文件并发写：都成功，最后一次为准，权限始终是 0600', () async {
    final File target = File(p.join(tmp.path, 'key.json'));
    await Future.wait(<Future<void>>[
      for (int i = 0; i < 20; i++) writeOwnerOnlyFile(target, 'secret $i'),
    ]);
    expect(target.readAsStringSync(), 'secret 19');
    expect(modeOf(target), 0x180);
    expect(tmp.listSync(), hasLength(1));
  });
}
