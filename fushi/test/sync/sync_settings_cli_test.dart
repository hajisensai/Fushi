import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_settings_body_items.dart' show CtlBodyPage;
import 'package:fushi/src/ops/settings_index.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/sync/auto_backup/auto_backup_settings.dart';
import 'package:fushi/src/sync/backup_service.dart' show BackupCategory;
import 'package:fushi/src/sync/dropbox_sync_backend.dart';
import 'package:fushi/src/sync/sync_baseline_scope.dart'
    show signOutSyncBackend;
import 'package:fushi/src/sync/sync_backend.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/pump_real_until.dart';
import '../helpers/test_platform_services.dart';

/// 云备份页那几行自绘行的控制通道入口（BUG-6161）：同步方式、WebDAV / FTP / SFTP
/// 凭据与测试连接、云盘账号、自动备份的时间 / 内容 / 落点 / 云端与服务器副本。
/// 直接调行上声明的 cliValue / cliAction——与 `config get|set|run` 走的是同一个闭包。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('fushi_sync_cli');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => tmp.path,
    );
  });
  tearDownAll(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });
  setUp(resetSyncSettingsStateForTest);

  late SettingsContext settings;
  late SyncRepository repo;
  late AppModel appModel;

  /// [body] 非空时把它（拿着树里的 [settings]）画进页面，测开着的设置行。
  Future<void> boot(
    WidgetTester tester, {
    Future<void> Function()? seed,
    Widget Function(SettingsContext settings)? body,
  }) async {
    final FushiDatabase db = FushiDatabase.forTesting(
      DatabaseConnection(NativeDatabase.memory()),
    );
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    repo = SyncRepository(db);
    appModel = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: tmp)
      ..wireDatabaseForTesting(db);
    addTearDown(db.close);
    // 间隔关掉：改自动备份设置后 AppModel 会立刻查一次到期，测试里不该真跑备份。
    await appModel.setAutoBackupSettings(
      const AutoBackupSettings(interval: AutoBackupInterval.off),
    );
    if (seed != null) await tester.runAsync(seed);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[appProvider.overrideWith((Ref ref) => appModel)],
        child: MaterialApp(
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? _) {
              settings = SettingsContext(
                context: context,
                ref: ref,
                readerSource: ReaderFushiSource.instance,
                refresh: () {},
              );
              return body == null
                  ? const SizedBox.shrink()
                  : Scaffold(
                      body: SingleChildScrollView(child: body(settings)),
                    );
            },
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }

  SettingsItem item(String id) {
    SettingsItem? found;
    void walk(SettingsDestination page, int depth) {
      for (final SettingsSection section in page.sections) {
        for (final SettingsItem it in section.items) {
          if (it.id == id) found = it;
          final SettingsDestination Function()? sub = it.subPage;
          if (sub != null && depth < 3) walk(sub(), depth + 1);
        }
      }
    }

    walk(buildSyncBackupDestination(), 0);
    return found ?? (throw StateError('没有设置行 $id'));
  }

  Future<Map<String, Object?>> run(String id, Map<String, String> args) async =>
      (await item(id).cliAction!.run!(settings, args))! as Map<String, Object?>;

  testWidgets('WebDAV：给了哪些字段改哪些，密码不回显；test=true 走同一条测试连接', (
    WidgetTester tester,
  ) async {
    await boot(tester);
    await tester.runAsync(() async {
      final Map<String, Object?> saved = await run(
        'sync.webdav_config',
        <String, String>{
          'url': 'https://nas.local/dav',
          'username': ' alice ',
          'password': 'pw',
        },
      );
      expect(await repo.getWebDavUrl(), 'https://nas.local/dav');
      expect(await repo.getWebDavUsername(), 'alice');
      expect(await repo.getWebDavPassword(), 'pw');
      expect(saved['saved'], isTrue);
      expect(saved['password_set'], isTrue);
      expect(saved.containsKey('password'), isFalse);

      final Map<String, Object?> shown = await run(
        'sync.webdav_config',
        <String, String>{'username': ''},
      );
      expect(await repo.getWebDavUsername(), isNull);
      expect(await repo.getWebDavPassword(), 'pw', reason: '没给的字段不动');
      expect(shown['url'], 'https://nas.local/dav');

      await run('sync.webdav_config', <String, String>{'url': ''});
      final Map<String, Object?> tested = await run(
        'sync.webdav_config',
        <String, String>{'test': 'true'},
      );
      expect(tested['saved'], isFalse);
      expect((tested['test']! as Map<String, Object?>)['ok'], isFalse);
    });
  });

  testWidgets('FTP / SFTP：端口必须是整数，TLS 与私钥照存', (WidgetTester tester) async {
    await boot(tester);
    await tester.runAsync(() async {
      await expectLater(
        run('sync.ftp_config', <String, String>{'port': 'abc'}),
        throwsArgumentError,
      );
      final Map<String, Object?> ftp = await run(
        'sync.ftp_config',
        <String, String>{
          'host': 'ftp.example.com',
          'port': '2121',
          'tls': 'true',
        },
      );
      expect(await repo.getFtpHost(), 'ftp.example.com');
      expect(await repo.getFtpPort(), 2121);
      expect(await repo.isFtpTlsEnabled(), isTrue);
      expect(ftp['port'], 2121);
      expect(ftp['tls'], isTrue);

      await run('sync.sftp_config', <String, String>{
        'host': 'ssh.example.com',
        'private_key': 'KEY',
      });
      expect(await repo.getSftpHost(), 'ssh.example.com');
      expect(await repo.getSftpPrivateKey(), 'KEY');
      expect(await repo.getSftpPort(), 22);
    });
  });

  testWidgets('凭据参数标了 secret，地址参数在凭据分组里', (WidgetTester tester) async {
    await boot(tester);
    for (final (String id, Set<String> secrets) in <(String, Set<String>)>[
      ('sync.webdav_config', <String>{'password'}),
      ('sync.ftp_config', <String>{'password'}),
      ('sync.sftp_config', <String>{'password', 'private_key'}),
    ]) {
      final SettingsCliAction cli = item(id).cliAction!;
      expect(cli.offPageRunnable, isTrue, reason: id);
      expect(<String>{
        for (final SettingsCliParam p in cli.params)
          if (p.secret) p.name,
      }, secrets);
    }
  });

  testWidgets('同步方式：按后端名写入，与选择器同一条切换路径', (WidgetTester tester) async {
    await boot(tester);
    final SettingsCliValue cli = item('sync.mode').cliValue!;
    await tester.runAsync(() async {
      await repo.setFtpTlsEnabled(true);
      await cli.write(settings, 'ftp');
      expect(await repo.getBackendType(), SyncBackendType.ftp);
      expect(cli.read(settings), 'ftp');
      await cli.write(settings, 'web_dav');
      expect(await repo.getBackendType(), SyncBackendType.webDav);
      expect(await repo.isFtpTlsEnabled(), isFalse, reason: '离开 FTP 清 TLS');
      await expectLater(cli.write(settings, 'nope'), throwsArgumentError);
    });
    expect(cli.options!(settings), contains('webDav'));
  });

  testWidgets('云盘账号：op 不认识报 400，登录指路回界面', (WidgetTester tester) async {
    await boot(tester);
    await tester.runAsync(() async {
      await expectLater(
        run('sync.account_status', <String, String>{'op': 'bogus'}),
        throwsArgumentError,
      );
      await expectLater(
        run('sync.account_status', <String, String>{'op': 'sign_in'}),
        throwsStateError,
      );
    });
  });

  testWidgets('自动备份：时间 / 内容 / 落点读写', (WidgetTester tester) async {
    await boot(tester);
    final SettingsCliValue time = item('sync.auto_backup.time').cliValue!;
    final SettingsCliValue contents = item(
      'sync.auto_backup.contents',
    ).cliValue!;
    final SettingsCliValue folder = item('sync.auto_backup.folder').cliValue!;
    await tester.runAsync(() async {
      await time.write(settings, '3:30');
      expect(appModel.autoBackup.settings.preferredMinuteOfDay, 210);
      expect(time.read(settings), '03:30');
      await time.write(settings, 'any');
      expect(appModel.autoBackup.settings.preferredMinuteOfDay, isNull);
      expect(time.read(settings), 'any');
      await expectLater(time.write(settings, '24:00'), throwsFormatException);

      await contents.write(settings, 'books, fonts');
      expect(appModel.autoBackup.settings.categories, <BackupCategory>{
        BackupCategory.books,
        BackupCategory.fonts,
      });
      expect(contents.read(settings), 'books,fonts');
      await contents.write(settings, 'none');
      expect(appModel.autoBackup.settings.categories, isEmpty);
      await expectLater(
        contents.write(settings, 'books,nope'),
        throwsArgumentError,
      );

      if (autoBackupSupportsCustomFolder) {
        await folder.write(settings, tmp.path);
        expect(appModel.autoBackup.settings.customFolder, tmp.path);
        expect(folder.read(settings), tmp.path);
        await expectLater(
          folder.write(settings, 'relative/dir'),
          throwsArgumentError,
        );
        await folder.write(settings, 'default');
        expect(appModel.autoBackup.settings.customFolder, isNull);
        expect(folder.read(settings), 'default');
      }
    });
  });

  testWidgets('服务器副本：没有互联服务器时开不了，关着写 false 照常', (WidgetTester tester) async {
    await boot(tester);
    final SettingsCliValue server = item('sync.auto_backup.server').cliValue!;
    final SettingsCliValue cloud = item('sync.auto_backup.cloud').cliValue!;
    await tester.runAsync(() async {
      await expectLater(server.write(settings, 'true'), throwsStateError);
      expect(appModel.autoBackup.settings.serverCopies, isFalse);
      await server.write(settings, 'false');
      expect(server.read(settings), 'false');
      await expectLater(cloud.write(settings, 'maybe'), throwsArgumentError);
    });
  });

  testWidgets('冷启动：控制通道建索引前等同步设置首载，读到存值而不是默认值', (WidgetTester tester) async {
    await boot(
      tester,
      seed: () async {
        await repo.setBackendType(SyncBackendType.ftp);
        await repo.setCloudSyncEnabled(false);
      },
    );
    await tester.runAsync(() async {
      final Map<String, SettingsIndexEntry> index = await loadSettingsIndex(
        settings,
        destinations: <SettingsDestination>[buildSyncBackupDestination()],
        bodyPages: const <CtlBodyPage>[],
      );
      // 默认值是 googleDrive / 云通道开着：没等首载就会读成那两样。
      expect(item('sync.mode').cliValue!.read(settings), 'ftp');
      expect(index['sync.mode']!.visible, isFalse, reason: '云通道关着，行隐藏');
    });
  });

  testWidgets('凭据表单开着时 CLI 写入：表单重读，之后键入不把旧值存回去', (WidgetTester tester) async {
    final SettingsCustomItem row =
        item('sync.webdav_config') as SettingsCustomItem;
    await boot(
      tester,
      seed: () async {
        await repo.setWebDavUrl('https://old.local/dav');
        await repo.setWebDavUsername('old');
      },
      body: row.builder,
    );
    List<String> fieldTexts() => tester
        .widgetList<EditableText>(find.byType(EditableText))
        .map((EditableText e) => e.controller.text)
        .toList();
    bool fieldsAre(String url, String user) {
      final List<String> texts = fieldTexts();
      return texts.length >= 2 && texts[0] == url && texts[1] == user;
    }

    await pumpRealUntil(
      tester,
      () => fieldsAre('https://old.local/dav', 'old'),
      what: 'WebDAV 表单读出库里的旧值',
    );
    expect(fieldTexts().take(2), <String>['https://old.local/dav', 'old']);

    await tester.runAsync(
      () => run('sync.webdav_config', <String, String>{
        'url': 'https://new.local/dav',
        'username': 'cli',
      }),
    );
    await pumpRealUntil(
      tester,
      () => fieldsAre('https://new.local/dav', 'cli'),
      what: '开着的表单跟着 CLI 写入的真值重读',
    );
    expect(fieldTexts().take(2), <String>[
      'https://new.local/dav',
      'cli',
    ], reason: '开着的表单跟着真值重读');

    // 用户接着改密码：onChanged 存整份表单，地址与账号必须是 CLI 写入的新值。
    await tester.enterText(find.byType(EditableText).at(2), 'pw');
    await pumpRealUntilAsync(
      tester,
      () async => await tester.runAsync(repo.getWebDavPassword) == 'pw',
      what: '改密码的 onChanged 存下整份表单',
    );
    await tester.runAsync(() async {
      expect(await repo.getWebDavUrl(), 'https://new.local/dav');
      expect(await repo.getWebDavUsername(), 'cli');
      expect(await repo.getWebDavPassword(), 'pw');
    });
  });

  testWidgets('云盘账号广播：登出与换后端都发，账号行据此重查', (WidgetTester tester) async {
    await boot(tester);
    await tester.runAsync(() async {
      final int before = SyncRepository.syncAccountRevision.value;
      await signOutSyncBackend(appModel.database, DropboxSyncBackend.instance);
      expect(SyncRepository.syncAccountRevision.value, greaterThan(before));
      final int afterSignOut = SyncRepository.syncAccountRevision.value;
      await item('sync.mode').cliValue!.write(settings, 'webDav');
      expect(
        SyncRepository.syncAccountRevision.value,
        greaterThan(afterSignOut),
      );
    });
  });
}
