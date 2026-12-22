import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import 'package:fushi/src/storage/data_root_provenance.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// BUG-6372：旧版迁移误搬进 `<数据根>/support` 的平台固定项，启动时移回平台目录。

const String _oldKey = 'old-key-old-key-old-key-old-key-';
const String _newKey = 'new-key-new-key-new-key-new-key-';

/// 加密存储要真密文，见 `platform_fixed_restore_safety_test.dart`。
const Map<String, String> _misplaced = <String, String>{
  'browser_extension_crx.key': _oldKey,
  'window_icons/custom.png': 'icon',
  'music_lyrics_backdrop/bg.jpg': 'backdrop',
  'visualizer_assets/pack/a.png': 'asset',
  'ankimobile_imported_expressions.json': '[]',
  'logs/error_log.txt': 'old log',
};

/// 能重新生成 / 重新下载的（其中有可执行的）：不导入。
const Map<String, String> _regenerable = <String, String>{
  'fushi-browser-extension/manifest.json': 'manifest',
  'fushi-browser-extension/js/background.js': 'background',
  'fushi-browser-extension.crx': 'crx signed with the old key',
  'shortcut_icon_0123456789abcdef.ico': 'ico',
  'anki_mined_expression_cache/deck.json': 'mined',
  'voice_hook_runtime/v1/hook.dll': 'dll',
  'updates/setup.exe': 'setup',
  'srs_starter_packs/n5.apkg': 'apkg',
  'camera/a.jpg': 'camera',
};

/// 数据根里本来就该在的。
const Map<String, String> _data = <String, String>{
  'fushi.db': 'main database',
  'gpt_sovits/model.bin': 'model',
};

class _Killed extends Error {}

void main() {
  final TestDefaultBinaryMessenger messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const MethodChannel pathProvider = MethodChannel(
    'plugins.flutter.io/path_provider',
  );
  late Directory tmp;
  late Directory support;
  late Directory platform;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('fushi_restore_');
    support = Directory(p.join(tmp.path, 'root', 'support'))
      ..createSync(recursive: true);
    platform = Directory(p.join(tmp.path, 'platform'))..createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File at(Directory root, String rel) =>
      File(p.joinAll(<String>[root.path, ...rel.split('/')]));
  void writeAll(Directory root, Map<String, String> files) {
    files.forEach((String rel, String text) {
      at(root, rel)
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    });
  }

  Map<String, String> snapshot(Directory root) => <String, String>{
    for (final FileSystemEntity e in root.listSync(recursive: true))
      if (e is File)
        p.posix.joinAll(p.split(p.relative(e.path, from: root.path))): e
            .readAsStringSync(),
  };

  Future<PlatformFixedRestoreReport> restore({
    bool copy = false,
    void Function(PlatformFixedRestoreStep step, String path)? onStep,
  }) => restorePlatformFixedEntries(
    ConfirmedDataRoot.forTesting(support: support, platform: platform),
    hooks: PlatformFixedRestoreHooks(forceCopy: copy, onStep: onStep),
  );

  String fingerprintOf(String key) =>
      sha256.convert(key.codeUnits).toString().substring(0, 16);

  test('没有误搬：什么都不做，连平台目录都不碰', () async {
    writeAll(support, _data);
    platform.deleteSync();
    int steps = 0;
    final PlatformFixedRestoreReport report = await restore(
      onStep: (_, _) => steps++,
    );
    expect(report.isEmpty, isTrue);
    expect(steps, 0);
    expect(platform.existsSync(), isFalse);
    expect(snapshot(support), _data);
  });

  test('数据根里自带的偏好文件不算误搬', () async {
    writeAll(support, <String, String>{'shared_preferences.json': '{}'});
    expect((await restore()).isEmpty, isTrue);
    expect(snapshot(platform), isEmpty);
  });

  for (final bool copy in <bool>[false, true]) {
    test('不可再生的移回；可再生的不导入，扩展只留空壳等重建（copy=$copy）', () async {
      writeAll(support, <String, String>{
        ..._misplaced,
        ..._regenerable,
        ..._data,
      });
      final PlatformFixedRestoreReport report = await restore(copy: copy);
      expect(report.failures, isEmpty);
      expect(report.conflicts, isEmpty);
      expect(snapshot(platform), <String, String>{
        ..._misplaced,
        'fushi-browser-extension.crx': '',
      });
      final Directory shell = Directory(
        p.join(platform.path, 'fushi-browser-extension'),
      );
      expect(shell.listSync(), isEmpty);
      expect(snapshot(support), <String, String>{..._data, ..._regenerable});
      expect(
        Directory(p.join(platform.path, 'platform_fixed_restore')).existsSync(),
        isFalse,
      );
      // 再跑一遍是空操作，不每次启动都写日志。
      expect((await restore(copy: copy)).isEmpty, isTrue);
    });
  }

  test('平台目录已有同名内容：绝不覆盖；独立文件合并', () async {
    writeAll(support, _misplaced);
    writeAll(support, <String, String>{
      'logs/only_old.txt': 'only old',
      'window_icons/preset_default.png': 'same',
      'fushi-browser-extension/manifest.json': 'manifest',
    });
    final Map<String, String> theirs = <String, String>{
      'logs/error_log.txt': 'new log',
      'window_icons/preset_default.png': 'same',
      'fushi-browser-extension/manifest.json': 'new manifest',
    };
    writeAll(platform, theirs);
    Directory(
      p.join(platform.path, 'visualizer_assets', 'pack'),
    ).createSync(recursive: true);

    final PlatformFixedRestoreReport report = await restore();
    final Map<String, String> after = snapshot(platform);
    theirs.forEach((String rel, String text) => expect(after[rel], text));
    expect(after['logs/only_old.txt'], 'only old');
    expect(after['window_icons/custom.png'], 'icon');
    expect(after['visualizer_assets/pack/a.png'], 'asset');
    expect(snapshot(support), <String, String>{
      'logs/error_log.txt': 'old log',
      'fushi-browser-extension/manifest.json': 'manifest',
    });
    expect(report.conflicts, <String>[at(support, 'logs/error_log.txt').path]);
    // 重复跑结果不变。
    await restore();
    expect(snapshot(platform), after);
  });

  group('扩展签名私钥', () {
    const String name = 'browser_extension_crx.key';

    test('平台目录没有 → 旧钥归位', () async {
      writeAll(support, <String, String>{name: _oldKey});
      final PlatformFixedRestoreReport report = await restore();
      expect(snapshot(platform), <String, String>{name: _oldKey});
      expect(snapshot(support), isEmpty);
      expect(report.restored, <String>[at(support, name).path]);
    });

    for (final bool copy in <bool>[false, true]) {
      test('平台目录已生成新钥 → 继续用新的，旧的改名留在旁边（copy=$copy）', () async {
        writeAll(support, <String, String>{name: _oldKey});
        writeAll(platform, <String, String>{name: _newKey});
        final PlatformFixedRestoreReport report = await restore(copy: copy);
        final Map<String, String> expected = <String, String>{
          name: _newKey,
          '$name.${fingerprintOf(_oldKey)}': _oldKey,
        };
        expect(snapshot(platform), expected);
        expect(snapshot(support), isEmpty);
        expect(report.notes.single, contains('$name.'));
        await restore(copy: copy);
        expect(snapshot(platform), expected);
      });
    }

    test('平台目录那把是写坏的 → 旧钥归位，坏的也留着', () async {
      writeAll(support, <String, String>{name: _oldKey});
      writeAll(platform, <String, String>{name: 'half'});
      await restore();
      expect(snapshot(platform), <String, String>{
        name: _oldKey,
        '$name.${fingerprintOf('half')}': 'half',
      });
    });

    test('两边是同一把 → 不留多余的副本', () async {
      writeAll(support, <String, String>{name: _oldKey});
      writeAll(platform, <String, String>{name: _oldKey});
      await restore();
      expect(snapshot(platform), <String, String>{name: _oldKey});
      expect(snapshot(support), isEmpty);
    });
  });

  // 第 k 步被杀 / 出错，再启动一次。两把钥匙并存是最复杂的一种，一起跑。
  for (final bool copy in <bool>[false, true]) {
    for (final bool kill in <bool>[true, false]) {
      test('${copy ? '跨盘' : '同盘'}第 k 步${kill ? '被强杀' : '出错'}，'
          '再启动后全部移回，途中不丢', () async {
        final String aside =
            'browser_extension_crx.key.${fingerprintOf(_oldKey)}';
        final Map<String, String> want = <String, String>{
          ..._misplaced,
          'browser_extension_crx.key': _newKey,
          aside: _oldKey,
          'logs/new.txt': 'new',
        };
        int k = 1;
        while (true) {
          for (final Directory d in <Directory>[support, platform]) {
            d.deleteSync(recursive: true);
            d.createSync();
          }
          writeAll(support, <String, String>{..._misplaced, ..._data});
          writeAll(platform, <String, String>{
            'browser_extension_crx.key': _newKey,
            'logs/new.txt': 'new',
          });
          int n = 0;
          bool fired = false;
          try {
            await restore(
              copy: copy,
              onStep: (PlatformFixedRestoreStep step, String path) {
                if (++n != k) return;
                fired = true;
                if (kill) throw _Killed();
                throw FileSystemException(
                  'injected',
                  path,
                  const OSError('locked', 32),
                );
              },
            );
          } on _Killed {
            // 进程没了。
          }
          if (!fired) break;
          final Map<String, String> left = snapshot(support);
          final Map<String, String> placed = snapshot(platform);
          _misplaced.forEach((String rel, String text) {
            final String home = rel == 'browser_extension_crx.key'
                ? aside
                : rel;
            expect(
              left[rel] == text || placed[home] == text,
              isTrue,
              reason: '第 $k 步之后 $rel 两边都没有完整的一份',
            );
          });
          expect(placed['browser_extension_crx.key'], _newKey);

          await restore(copy: copy);
          expect(snapshot(platform), want, reason: '第 $k 步之后再启动');
          final Map<String, String> rest = snapshot(support);
          _data.forEach((String rel, String text) => expect(rest[rel], text));
          k++;
        }
        expect(k, greaterThan(_misplaced.length ~/ 2));
        // 平方级、每步真落盘：与别的测试同时跑时默认的 30 秒不够。
      }, timeout: const Timeout(Duration(minutes: 3)));
    }
  }

  test(
    '启动入口：按 data_root 找到误搬的，移回平台目录；默认位置不动',
    () async {
      messenger.setMockMethodCallHandler(pathProvider, (MethodCall call) async {
        expect(call.method, 'getApplicationSupportDirectory');
        return platform.path;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
      SharedPreferences.setMockInitialValues(<String, Object>{
        AppPaths.dataRootPrefKey: p.dirname(support.path),
      });
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      writeAll(support, <String, String>{..._misplaced, ..._data});
      await restorePlatformFixedEntriesAtStartup();
      expect(snapshot(platform), _misplaced);
      expect(snapshot(support)..remove('data_root_identity'), _data);
      expect(takePlatformFixedRestoreStartupReport(), contains('moved back'));
      expect(takePlatformFixedRestoreStartupReport(), isNull);

      await restorePlatformFixedEntriesAtStartup();
      expect(takePlatformFixedRestoreStartupReport(), isNull);
      // 数据根的盘不在：退回平台目录，什么都不做、不报错。
      await prefs.setString(
        AppPaths.dataRootPrefKey,
        p.join(tmp.path, 'unplugged'),
      );
      await restorePlatformFixedEntriesAtStartup();
      expect(takePlatformFixedRestoreStartupReport(), isNull);
      await prefs.remove(AppPaths.dataRootPrefKey);
      await restorePlatformFixedEntriesAtStartup();
      expect(snapshot(platform), _misplaced);
    },
    skip: Platform.isWindows || Platform.isLinux || Platform.isMacOS
        ? false
        : '只有桌面能自选数据根',
  );

  test('启动时没移回来、用户直接迁回默认位置：提交后再移一次，撞名的告诉用户', () async {
    writeAll(support, <String, String>{..._misplaced, ..._data});
    writeAll(platform, <String, String>{'window_icons/custom.png': 'newer'});
    final Directory docs = Directory(p.join(tmp.path, 'root', 'documents'));
    writeAll(docs, <String, String>{'fushi_books/a.html': 'book'});
    final Directory defaultDocs = Directory(p.join(tmp.path, 'Docs', 'data'));
    final List<String> left = <String>[];
    SharedPreferences.setMockInitialValues(<String, Object>{
      AppPaths.dataRootPrefKey: p.dirname(support.path),
    });
    final DataRootProvenance provenance = await DataRootProvenance.load();
    await provenance.registerLegacyRootOnce(
      support: support,
      platform: platform,
    );
    await const DataRootMigrator().migrate(
      DataRootMigrationRequest(
        oldDocumentsRoot: docs,
        oldSupportRoot: support,
        platformSupportRoot: platform,
        provenance: provenance,
        target: DataRootMigrationTarget.defaultLocation(
          pickedPath: defaultDocs.path,
          defaultDocumentsRoot: defaultDocs.path,
          platformSupportRoot: platform.path,
        ),
        documentsTopLevelIncludeNames: null,
        onPlatformFixedLeft: (List<String> paths) async => left.addAll(paths),
        commitLocation: (DataRootMigrationTarget _) async {},
      ),
    );
    expect(snapshot(platform), <String, String>{
      ..._misplaced,
      ..._data,
      'window_icons/custom.png': 'newer',
    });
    expect(left, <String>[p.join(support.path, 'window_icons')]);
    // 迁走、处理完了：登记撤掉。
    expect(provenance.knownSupportRoots, isEmpty);
    expect(at(support, 'window_icons/custom.png').readAsStringSync(), 'icon');
  });
}
