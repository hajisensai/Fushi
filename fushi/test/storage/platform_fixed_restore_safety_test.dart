import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';
// 契约测试要用插件自己的读写实现；它随 flutter_secure_storage 一起解析，应用代码不直接依赖。
// ignore: depend_on_referenced_packages
import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/privacy/media_lock_auth.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import 'package:fushi/src/storage/data_root_provenance.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart';
import 'package:fushi/src/storage/secure_storage_file.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// BUG-6372：恢复误搬的平台固定项时，任何情形都不能把唯一一份弄没。

const String _key = 'browser_extension_crx.key';
const String _secrets = 'flutter_secure_storage.dat';
const String _oldKey = 'old-key-old-key-old-key-old-key-';

void main() {
  late Directory tmp;
  late Directory support;
  late Directory platform;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('fushi_restore_safe_');
    support = Directory(p.join(tmp.path, 'root', 'support'))
      ..createSync(recursive: true);
    platform = Directory(p.join(tmp.path, 'platform'));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File at(Directory root, String rel) =>
      File(p.joinAll(<String>[root.path, ...rel.split('/')]));
  void write(Directory root, String rel, String text) => at(root, rel)
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  /// 真 junction（Windows）/ 符号链接。
  void linkDirectory(String path, String target) {
    if (Platform.isWindows) {
      final ProcessResult r = Process.runSync('cmd', <String>[
        '/c',
        'mklink',
        '/J',
        path,
        target,
      ]);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
    } else {
      Link(path).createSync(target);
    }
  }

  const Map<String, String> files = <String, String>{
    _key: _oldKey,
    'ankimobile_imported_expressions.json': '[1]',
    'logs/error_log.txt': 'log',
    'fushi-browser-extension/manifest.json': 'manifest',
    'updates/setup.exe': 'setup',
  };
  void writeAll() =>
      files.forEach((String rel, String text) => write(support, rel, text));
  void expectAllIn(Directory root) => files.forEach(
    (String rel, String text) => expect(
      at(root, rel).existsSync() ? at(root, rel).readAsStringSync() : null,
      text,
      reason: rel,
    ),
  );

  group('平台目录其实就是数据根里那一份', () {
    for (final bool copy in <bool>[false, true]) {
      test('平台目录整个是指过去的 junction：什么都不删（copy=$copy）', () async {
        writeAll();
        linkDirectory(platform.path, support.path);
        await restorePlatformFixedEntries(
          ConfirmedDataRoot.forTesting(support: support, platform: platform),
          hooks: PlatformFixedRestoreHooks(forceCopy: copy),
        );
        expectAllIn(support);
        expectAllIn(platform);
      });
    }

    test('数据根的 support 是指向平台目录的 junction', () async {
      support.deleteSync();
      platform.createSync();
      files.forEach((String rel, String text) => write(platform, rel, text));
      linkDirectory(support.path, platform.path);
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expectAllIn(platform);
    });

    test('子目录是 junction：那一项不动，其余照常移回', () async {
      writeAll();
      platform.createSync();
      for (final String name in <String>['logs', 'fushi-browser-extension']) {
        linkDirectory(p.join(platform.path, name), p.join(support.path, name));
      }
      at(support, 'updates/setup.exe').deleteSync();
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      write(platform, 'updates/setup.exe', 'setup');
      expectAllIn(platform);
      expect(at(support, 'logs/error_log.txt').readAsStringSync(), 'log');
    });

    test('单个文件是符号链接：那一份不删', () async {
      writeAll();
      platform.createSync();
      for (final String name in <String>[
        _key,
        'ankimobile_imported_expressions.json',
      ]) {
        Link(
          p.join(platform.path, name),
        ).createSync(p.join(support.path, name));
      }
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      for (final String name in <String>[
        _key,
        'ankimobile_imported_expressions.json',
      ]) {
        expect(at(platform, name).readAsStringSync(), files[name]);
      }
      expect(at(support, _key).readAsStringSync(), _oldKey);
    });

    test('迁移提交后的那次恢复同样不删', () async {
      writeAll();
      write(support, 'fushi.db', 'db');
      final Directory docs = Directory(p.join(tmp.path, 'root', 'documents'));
      write(docs, 'fushi_books/a.html', 'book');
      linkDirectory(platform.path, support.path);
      SharedPreferences.setMockInitialValues(<String, Object>{
        AppPaths.dataRootPrefKey: p.dirname(support.path),
      });
      final DataRootProvenance provenance = await DataRootProvenance.load();
      await provenance.registerLegacyRootOnce(
        support: support,
        platform: platform,
      );
      final DataRootMigrationTarget target = DataRootMigrationTarget.customRoot(
        p.join(tmp.path, 'next'),
      );
      await const DataRootMigrator().migrate(
        DataRootMigrationRequest(
          oldDocumentsRoot: docs,
          oldSupportRoot: support,
          platformSupportRoot: platform,
          provenance: provenance,
          target: target,
          documentsTopLevelIncludeNames: null,
          commitLocation: (DataRootMigrationTarget _) async {},
        ),
      );
      expectAllIn(platform);
      expect(at(target.supportRoot, 'fushi.db').readAsStringSync(), 'db');
    });
  });

  test('旧版误搬 → 迁回默认 → 再迁原目录：不被残留拒绝，残留如实列出', () async {
    final Directory root = Directory(p.join(tmp.path, 'root'));
    final Directory docs = Directory(p.join(root.path, 'documents'));
    final Directory defaultDocs = Directory(p.join(tmp.path, 'Docs', 'data'));
    write(docs, 'fushi_books/a.html', 'book');
    write(support, 'fushi.db', 'db');
    // 平台目录早有自己的一份，迁回时合并不了；安装包跨盘不复制。
    write(support, 'logs/error_log.txt', 'old log');
    write(support, 'updates/setup.exe', 'old setup');
    write(platform, 'logs/error_log.txt', 'new log');
    write(platform, 'updates/setup.exe', 'new setup');
    final List<String> leftovers = <String>[
      p.join(support.path, 'logs'),
      p.join(support.path, 'updates'),
    ];

    Future<List<String>> migrate(
      (Directory, Directory) from,
      DataRootMigrationTarget target,
    ) async {
      final List<String> left = <String>[];
      await const DataRootMigrator().migrate(
        DataRootMigrationRequest(
          oldDocumentsRoot: from.$1,
          oldSupportRoot: from.$2,
          platformSupportRoot: platform,
          target: target,
          documentsTopLevelIncludeNames: null,
          onPlatformFixedLeft: (List<String> paths) async => left.addAll(paths),
          commitLocation: (DataRootMigrationTarget _) async {},
        ),
      );
      return left;
    }

    final DataRootMigrationTarget home =
        DataRootMigrationTarget.defaultLocation(
          pickedPath: defaultDocs.path,
          defaultDocumentsRoot: defaultDocs.path,
          platformSupportRoot: platform.path,
        );
    expect(await migrate((docs, support), home), leftovers);

    final DataRootMigrationTarget again = DataRootMigrationTarget.customRoot(
      root.path,
    );
    DataRootTargetRejection? precheck() => validateDataRootTarget(
      target: again,
      oldDocumentsRoot: defaultDocs.path,
      oldSupportRoot: platform.path,
      existsAndHasFiles: (String path) => tmp
          .listSync(recursive: true)
          .any((e) => e is File && p.isWithin(path, e.path)),
    );
    expect(precheck(), isNull);
    expect(await migrate((defaultDocs, platform), again), leftovers);
    expect(at(support, 'fushi.db').readAsStringSync(), 'db');
    expect(at(support, 'logs/error_log.txt').readAsStringSync(), 'old log');
    expect(at(platform, 'logs/error_log.txt').readAsStringSync(), 'new log');

    // 真有别的数据照旧拒绝。
    expect(precheck(), DataRootTargetRejection.targetNotEmpty);
  });

  test('链接绝不新建：能改名的搬走，相对的、跨盘的连同整项原样留下并报告', () async {
    write(support, 'shared/real.txt', 'real');
    final String shared = p.join(support.path, 'shared');
    Link(p.join(support.path, 'window_icons')).createSync(shared);
    Link(p.join(support.path, 'logs')).createSync('shared');
    write(support, 'music_lyrics_backdrop/a.txt', 'a');
    Link(
      p.join(support.path, 'music_lyrics_backdrop', 'link'),
    ).createSync(shared);
    Link(p.join(support.path, _key)).createSync('shared/key');
    write(support, 'shared/key', _oldKey);
    platform.createSync();
    final ConfirmedDataRoot root = ConfirmedDataRoot.forTesting(
      support: support,
      platform: platform,
    );

    PlatformFixedRestoreReport report = await restorePlatformFixedEntries(
      root,
      hooks: const PlatformFixedRestoreHooks(forceCopy: true),
    );
    List<String> under(List<String> names) => <String>[
      for (final String name in names) p.join(support.path, name),
    ];
    expect(
      report.conflicts,
      unorderedEquals(
        under(<String>['window_icons', 'logs', 'music_lyrics_backdrop', _key]),
      ),
    );
    expect(report.signingKeyPending, isTrue);
    expect(platform.listSync(), isEmpty);

    report = await restorePlatformFixedEntries(root);
    expect(report.conflicts, unorderedEquals(under(<String>['logs', _key])));
    expect(report.signingKeyPending, isTrue);
    expect(at(platform, 'window_icons/real.txt').readAsStringSync(), 'real');
    expect(
      at(platform, 'music_lyrics_backdrop/link/real.txt').readAsStringSync(),
      'real',
    );
    expect(at(support, 'logs/real.txt').readAsStringSync(), 'real');
  });

  test('删掉的每一份误搬副本都写进报告', () async {
    write(support, _key, _oldKey);
    write(platform, _key, _oldKey);
    write(support, 'ankimobile_imported_expressions.json', '[1]');
    write(platform, 'ankimobile_imported_expressions.json', '[1]');
    final PlatformFixedRestoreReport report = await restorePlatformFixedEntries(
      ConfirmedDataRoot.forTesting(support: support, platform: platform),
    );
    expect(support.listSync(), isEmpty);
    expect('$report', contains(at(support, _key).path));
    expect(
      '$report',
      contains(at(support, 'ankimobile_imported_expressions.json').path),
    );
  });

  group('签名钥匙：32 字节但不是有效私钥', () {
    final Uint8List invalid = Uint8List(32); // 标量 0，签不了名。

    List<List<int>> keysIn(Directory root) => <List<int>>[
      for (final FileSystemEntity e in root.listSync())
        if (e is File && p.basename(e.path).startsWith(_key))
          e.readAsBytesSync(),
    ];

    test('平台目录那把无效 → 旧钥归位，无效的也留着', () async {
      write(support, _key, _oldKey);
      platform.createSync();
      at(platform, _key).writeAsBytesSync(invalid);
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(at(platform, _key).readAsStringSync(), _oldKey);
      expect(keysIn(platform), hasLength(2));
      expect(
        keysIn(platform).any((List<int> k) => listEquals(k, invalid)),
        isTrue,
      );
    });

    test('旧钥无效、平台目录没有 → 不占用现用位置', () async {
      platform.createSync();
      at(support, _key).writeAsBytesSync(invalid);
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(at(platform, _key).existsSync(), isFalse);
      expect(keysIn(platform).single, invalid);
    });
  });

  test('跨盘复制坏了（长度没变）→ 核对得出来，源不删、坏的不就位', () async {
    write(support, 'logs/error_log.txt', 'good');
    write(support, 'logs/sub/b.txt', 'good');
    platform.createSync();
    final PlatformFixedRestoreReport report = await restorePlatformFixedEntries(
      ConfirmedDataRoot.forTesting(support: support, platform: platform),
      hooks: PlatformFixedRestoreHooks(
        forceCopy: true,
        onStep: (PlatformFixedRestoreStep step, String path) {
          if (step != PlatformFixedRestoreStep.place) return;
          at(
            platform,
            'platform_fixed_restore/logs/sub/b.txt',
          ).writeAsStringSync('b@d!');
        },
      ),
    );
    expect(at(support, 'logs/sub/b.txt').readAsStringSync(), 'good');
    expect(at(support, 'logs/error_log.txt').readAsStringSync(), 'good');
    expect(at(platform, 'logs/sub/b.txt').existsSync(), isFalse);
    expect(report.failures, hasLength(1));
  });

  group('加密存储（真 DPAPI）', () {
    const WindowsSecureStorageFile codec = WindowsSecureStorageFile();
    void seal(Directory root, Map<String, String> entries) => at(root, _secrets)
      ..createSync(recursive: true)
      ..writeAsBytesSync(codec.encode(entries));
    Map<String, String>? open(File file) =>
        codec.decode(file.readAsBytesSync());
    List<File> asides() => <File>[
      for (final FileSystemEntity e in platform.listSync())
        if (e is File && p.basename(e.path).startsWith('$_secrets.')) e,
    ];

    for (final bool copy in <bool>[false, true]) {
      test('两边都有 → 按键合并，同名键以在用的为准，核对后删掉旧文件（copy=$copy）', () async {
        const Map<String, String> old = <String, String>{
          'archive_password_v1_a': 'only-in-old-pw',
          'archive_password_v1_b': 'old-pw',
        };
        seal(support, old);
        seal(platform, <String, String>{
          'archive_password_v1_b': 'current-pw',
          'archive_password_v1_c': 'only-in-current-pw',
        });
        final PlatformFixedRestoreReport report =
            await restorePlatformFixedEntries(
              ConfirmedDataRoot.forTesting(
                support: support,
                platform: platform,
              ),
              hooks: PlatformFixedRestoreHooks(forceCopy: copy),
            );
        const Map<String, String> merged = <String, String>{
          'archive_password_v1_a': 'only-in-old-pw',
          'archive_password_v1_b': 'current-pw',
          'archive_password_v1_c': 'only-in-current-pw',
        };
        expect(open(at(platform, _secrets)), merged);
        // 不留第二份：不然「忘记全部密码」之后盘上还有。
        expect(asides(), isEmpty);
        expect(support.listSync(), isEmpty);
        expect('$report', isNot(contains('-pw')));
        expect('$report', isNot(contains('archive_password')));

        await restorePlatformFixedEntries(
          ConfirmedDataRoot.forTesting(support: support, platform: platform),
        );
        expect(open(at(platform, _secrets)), merged);
      });
    }

    test('与插件互读：它写的解得开，合并后的它读得到', () async {
      platform.createSync();
      final TestDefaultBinaryMessenger messenger =
          TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
      const MethodChannel channel = MethodChannel(
        'plugins.flutter.io/path_provider',
      );
      messenger.setMockMethodCallHandler(
        channel,
        (MethodCall call) async => platform.path,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final FlutterSecureStorageWindows plugin = FlutterSecureStorageWindows();
      const Map<String, String> options = <String, String>{
        'useBackwardCompatibility': 'false',
      };
      await plugin.write(key: 'b', value: '密码', options: options);
      expect(open(at(platform, _secrets)), <String, String>{'b': '密码'});
      seal(support, <String, String>{'a': '旧密码'});
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(await plugin.readAll(options: options), <String, String>{
        'a': '旧密码',
        'b': '密码',
      });
    });

    for (final bool copy in <bool>[false, true]) {
      test('合并途中任一步被杀，再启动后结果一样、旧文件清掉（copy=$copy）', () async {
        const Map<String, String> old = <String, String>{'a': '1', 'b': 'old'};
        const Map<String, String> live = <String, String>{'b': '2'};
        int k = 1;
        for (; ; k++) {
          for (final Directory d in <Directory>[support, platform]) {
            if (d.existsSync()) d.deleteSync(recursive: true);
            d.createSync(recursive: true);
          }
          seal(support, old);
          seal(platform, live);
          int n = 0;
          bool killed = false;
          try {
            await restorePlatformFixedEntries(
              ConfirmedDataRoot.forTesting(
                support: support,
                platform: platform,
              ),
              hooks: PlatformFixedRestoreHooks(
                forceCopy: copy,
                onStep: (PlatformFixedRestoreStep step, String path) {
                  if (++n != k) return;
                  killed = true;
                  throw StateError('killed');
                },
              ),
            );
          } on StateError {
            // 进程没了。
          }
          if (!killed) break;
          expect(open(at(platform, _secrets))!['b'], '2', reason: '第 $k 步');
          await restorePlatformFixedEntries(
            ConfirmedDataRoot.forTesting(support: support, platform: platform),
          );
          expect(open(at(platform, _secrets)), <String, String>{
            'a': '1',
            'b': '2',
          }, reason: '第 $k 步');
          expect(asides(), isEmpty, reason: '第 $k 步');
          expect(support.listSync(), isEmpty, reason: '第 $k 步');
        }
        expect(k, greaterThan(2));
      });
    }

    test('合并结果读不回来 → 在用的不换、旧的不删，并告诉用户', () async {
      seal(support, <String, String>{'a': '1'});
      seal(platform, <String, String>{'b': '2'});
      final PlatformFixedRestoreReport report =
          await restorePlatformFixedEntries(
            ConfirmedDataRoot.forTesting(support: support, platform: platform),
            hooks: PlatformFixedRestoreHooks(
              onStep: (PlatformFixedRestoreStep step, String _) {
                if (step != PlatformFixedRestoreStep.place) return;
                seal(
                  Directory(p.join(platform.path, 'platform_fixed_restore')),
                  <String, String>{'b': '2'},
                );
              },
            ),
          );
      expect(open(at(platform, _secrets)), <String, String>{'b': '2'});
      expect(open(at(support, _secrets)), <String, String>{'a': '1'});
      expect(report.unmergedSecrets, <String>[at(support, _secrets).path]);
    });

    test('隐私锁的冷却记录不从旧文件带回来，在用的那条原样保留', () async {
      const String throttle = MediaLockThrottle.storageKey;
      seal(support, <String, String>{throttle: 'stale', 'a': '1'});
      seal(platform, <String, String>{'b': '2'});
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(open(at(platform, _secrets)), <String, String>{
        'a': '1',
        'b': '2',
      });

      seal(support, <String, String>{throttle: 'stale', 'c': '3'});
      seal(platform, <String, String>{throttle: 'active', 'b': '2'});
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(open(at(platform, _secrets)), <String, String>{
        throttle: 'active',
        'b': '2',
        'c': '3',
      });
    });

    test('现用文件还没有：冷却记录同样不带回来，其余照搬', () async {
      const String throttle = MediaLockThrottle.storageKey;
      platform.createSync();
      seal(support, <String, String>{throttle: 'stale', 'a': '1'});
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(open(at(platform, _secrets)), <String, String>{'a': '1'});
      expect(support.listSync(), isEmpty);

      at(platform, _secrets).deleteSync();
      seal(support, <String, String>{throttle: 'stale'});
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(at(platform, _secrets).existsSync(), isFalse);
      expect(support.listSync(), isEmpty);
    });

    test('旧的解不开：两边都原样保留；平台目录没有也不放进去（插件会删掉它）', () async {
      write(support, _secrets, 'another user sealed this');
      platform.createSync();
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(at(platform, _secrets).existsSync(), isFalse);
      expect(
        at(support, _secrets).readAsStringSync(),
        'another user sealed this',
      );

      seal(platform, <String, String>{'b': '2'});
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(open(at(platform, _secrets)), <String, String>{'b': '2'});
      expect(at(support, _secrets).existsSync(), isTrue);
    });

    for (final bool withLive in <bool>[false, true]) {
      test('忘记过全部密码 → 旧文件里的密码不带回来（现用文件${withLive ? '有' : '没有'}）', () async {
        const String prefix = archivePasswordKeyPrefix;
        seal(support, <String, String>{'${prefix}a': 'old-pw', 'other': '1'});
        platform.createSync();
        if (withLive) {
          seal(platform, <String, String>{'${prefix}new': 'saved later'});
        }
        await restorePlatformFixedEntries(
          ConfirmedDataRoot.forTesting(
            support: support,
            platform: platform,
            archivePasswordsForgotten: true,
          ),
        );
        expect(open(at(platform, _secrets)), <String, String>{
          'other': '1',
          if (withLive) '${prefix}new': 'saved later',
        });
        expect(support.listSync(), isEmpty);
      });
    }

    test('在用的解不开、旧的解得开 → 旧的归位，坏的改名留着', () async {
      seal(support, <String, String>{'a': '1'});
      write(platform, _secrets, 'garbage');
      await restorePlatformFixedEntries(
        ConfirmedDataRoot.forTesting(support: support, platform: platform),
      );
      expect(open(at(platform, _secrets)), <String, String>{'a': '1'});
      expect(asides().single.readAsStringSync(), 'garbage');
    });
  }, skip: Platform.isWindows ? false : '只有 Windows 有这个文件');
}
