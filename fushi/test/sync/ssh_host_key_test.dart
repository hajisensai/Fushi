// BUG-6813（issue #5735）：SFTP 同步与 SFTP 媒体来源接受任何主机密钥。这里对着真握手的
// SSH 服务端（test/helpers/fake_ssh_server.dart）钉住：首次信任并记下；之后换了密钥就在
// 送出密码之前拒绝；只有用户确认才改信新的。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/source_library/source_file_system.dart';
import 'package:fushi/src/sync/manual_sync_ui.dart';
import 'package:fushi/src/sync/settings_sync.dart';
import 'package:fushi/src/sync/sftp_sync_backend.dart';
import 'package:fushi/src/sync/ssh_connection.dart';
import 'package:fushi/src/sync/ssh_host_key_prompt.dart';
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_round_abort.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/fake_ssh_server.dart';

void main() {
  late FushiDatabase db;

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
  });

  group('真握手', () {
    late FakeSshServer server;

    setUp(() async {
      server = await FakeSshServer.start();
      addTearDown(server.close);
    });

    Future<String> testConnection() => SftpSyncBackend.instance.testConnection(
      db: db,
      host: '127.0.0.1',
      port: server.port,
      username: 'u',
      password: 'secret',
    );

    Future<String?> stored() => trustedSshHostKey(db, '127.0.0.1', server.port);

    test('首次连接记下指纹，之后同一把密钥照常连上', () async {
      final String first = await testConnection();
      expect(first, matches(RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$')));
      expect(await stored(), first);
      expect(await testConnection(), first);
      expect(server.passwords, <String>['secret', 'secret']);
    });

    test('密钥变了：不送密码就拒绝，记录不变；用户改信后才能连', () async {
      final String original = await testConnection();
      server
        ..passwords.clear()
        ..rotateHostKey();

      late SshHostKeyChangedException change;
      try {
        await testConnection();
        fail('must refuse the new host key');
      } on SshHostKeyChangedException catch (e) {
        change = e;
      }
      expect(change.trusted, original);
      expect(change.offered, isNot(original));
      expect(server.passwords, isEmpty);
      expect(await stored(), original);
      expect(refusedSshHostKey('127.0.0.1', server.port), same(change));

      await trustSshHostKey(db, change.host, change.port, change.offered);
      expect(refusedSshHostKey('127.0.0.1', server.port), isNull);
      expect(await testConnection(), change.offered);
    });

    test('同步后端：换了密钥时后台操作抛 hostKeyChanged，中止本轮且不登出', () async {
      final SyncRepository repo = SyncRepository(db);
      await repo.setSftpHost('127.0.0.1');
      await repo.setSftpPort(server.port);
      await repo.setSftpUsername('u');
      await repo.setSftpPassword('secret');
      final SftpSyncBackend backend = SftpSyncBackend.instance;
      addTearDown(() => backend.signOut(repo: repo));
      await testConnection();
      server
        ..passwords.clear()
        ..rotateHostKey();

      expect(await backend.restoreAuth(repo), isTrue);
      late SyncAuthError error;
      try {
        await backend.listBooks('fushi-data');
        fail('must refuse the new host key');
      } on SyncAuthError catch (e) {
        error = e;
      }
      expect(error.kind, SyncAuthFailureKind.hostKeyChanged);
      expect(server.passwords, isEmpty);
      expect(syncErrorAbortsRound(error), isTrue);
      expect(shouldSignOutOnAuthError(error), isFalse);
      expect(friendlySyncErrorDetail(error), t.sync_err_host_key_changed);
    });

    test('媒体来源：与同步共用同一份信任记录', () async {
      await testConnection();
      server
        ..passwords.clear()
        ..rotateHostKey();
      final NetworkSourceFileSystem fs = NetworkSourceFileSystem(
        NetworkSourceConfig(
          transport: 'sftp',
          host: '127.0.0.1',
          port: server.port,
          username: 'u',
          password: 'secret',
        ),
        db: db,
      );
      addTearDown(fs.close);
      await expectLater(
        fs.listFiles('/books'),
        throwsA(isA<SshHostKeyChangedException>()),
      );
      expect(server.passwords, isEmpty);
    });
  });

  test('信任记录只留在本机，不随设置同步走', () {
    expect(
      PortableSettingsPolicy.isPortable('${kSshKnownHostPrefPrefix}nas:22'),
      isFalse,
    );
  });

  group('重新信任', () {
    const SshHostKeyChangedException change = SshHostKeyChangedException(
      host: 'nas',
      port: 22,
      trusted: 'SHA256:old',
      offered: 'SHA256:new',
    );

    Future<Object?> run(WidgetTester tester, String button) async {
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (BuildContext c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      final Future<Object?> result = withSshHostKeyPrompt<Object?>(
        context: context,
        db: db,
        run: () async {
          if (await trustedSshHostKey(db, 'nas', 22) == change.offered) {
            return 'connected';
          }
          throw change;
        },
      ).then<Object?>((Object? v) => v, onError: (Object e) => e);
      await tester.pumpAndSettle();
      expect(find.textContaining('SHA256:old'), findsOneWidget);
      expect(find.textContaining('SHA256:new'), findsOneWidget);
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('确认：记下新指纹并重试', (WidgetTester tester) async {
      expect(await run(tester, t.sync_host_key_trust), 'connected');
      expect(await trustedSshHostKey(db, 'nas', 22), 'SHA256:new');
    });

    testWidgets('取消：不改信，原样抛出', (WidgetTester tester) async {
      expect(await run(tester, t.dialog_cancel), same(change));
      expect(await trustedSshHostKey(db, 'nas', 22), isNull);
    });
  });
}
