import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/backup_path_rebase.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_storage_roots.dart';
import 'temp_dir_cleanup.dart';

void main() {
  // ── BUG-183 unit: pure font-list path rebasing ──────────────────────────
  //
  // A full-data backup captures custom-font paths as absolute paths under the
  // SOURCE device's `<appDoc>/custom_fonts`. On the importing device that root
  // differs, so the stored paths would not resolve → fonts "imported & enabled
  // but never apply". rebaseFontListJson rewrites every file-font path onto the
  // new root, leaving system fonts (path == null) and unrelated paths alone.
  group('rebaseFontListJson', () {
    test('rebases each file-font path from old root onto the new root', () {
      const String json =
          '['
          '{"name":"Klee One","path":"/old/app/custom_fonts/Klee_1.ttf",'
          '"enabled":true},'
          '{"name":"Mincho","path":"/old/app/custom_fonts/Mincho_2.otf",'
          '"enabled":false}'
          ']';
      final String out = rebaseFontListJson(
        json,
        '/old/app/custom_fonts',
        '/new/app/custom_fonts',
      );
      final List<dynamic> decoded = jsonDecode(out) as List<dynamic>;
      expect((decoded[0] as Map)['path'], '/new/app/custom_fonts/Klee_1.ttf');
      expect((decoded[1] as Map)['path'], '/new/app/custom_fonts/Mincho_2.otf');
      expect((decoded[0] as Map)['name'], 'Klee One');
      expect((decoded[0] as Map)['enabled'], true);
      expect((decoded[1] as Map)['enabled'], false);
    });

    test('leaves a system font (null path) untouched', () {
      const String json = '[{"name":"Yu Gothic","path":null,"enabled":true}]';
      final String out = rebaseFontListJson(
        json,
        '/old/app/custom_fonts',
        '/new/app/custom_fonts',
      );
      final List<dynamic> decoded = jsonDecode(out) as List<dynamic>;
      expect((decoded[0] as Map)['path'], isNull);
      expect((decoded[0] as Map)['name'], 'Yu Gothic');
    });

    test('leaves a path that is not under the old root unchanged', () {
      const String json =
          '[{"name":"Sys","path":"/usr/share/fonts/X.ttf","enabled":true}]';
      final String out = rebaseFontListJson(
        json,
        '/old/app/custom_fonts',
        '/new/app/custom_fonts',
      );
      final List<dynamic> decoded = jsonDecode(out) as List<dynamic>;
      expect((decoded[0] as Map)['path'], '/usr/share/fonts/X.ttf');
    });

    test('rebases windows backslash paths', () {
      const String json =
          r'[{"name":"F","path":"C:\\OldA\\custom_fonts\\F_1.ttf",'
          r'"enabled":true}]';
      final String out = rebaseFontListJson(
        json,
        r'C:\OldA\custom_fonts',
        r'D:\NewB\custom_fonts',
      );
      final List<dynamic> decoded = jsonDecode(out) as List<dynamic>;
      expect((decoded[0] as Map)['path'], r'D:\NewB\custom_fonts\F_1.ttf');
    });

    test('returns the input verbatim on malformed JSON (never throws)', () {
      const String junk = 'not json at all';
      expect(
        rebaseFontListJson(junk, '/old/custom_fonts', '/new/custom_fonts'),
        junk,
      );
    });

    test('returns the input verbatim when JSON is not a list', () {
      const String obj = '{"name":"x"}';
      expect(
        rebaseFontListJson(obj, '/old/custom_fonts', '/new/custom_fonts'),
        obj,
      );
    });
  });

  // ── BUG-183 integration: export packs fonts + import restores & rebases ──
  group('BackupService custom-font round-trip', () {
    test('export packs the custom_fonts tree and import restores files + '
        'rebases font config keys onto this device', () async {
      // 第 3 批 D2-backup：字体偏好里的路径存逻辑路径（`fushi-root://documents/custom_fonts/…`），
      // 字体树落回本机同一区域，换设备不改写就解析到本机。两台设备各自登记受管根，库用带 app
      // 偏好登记表的上下文开（写入 / 读出边界按形态换算，与生产宿主一致）。
      addTearDown(restoreEmptyTestStorageRoots);
      final Directory srcRoot = await Directory.systemTemp.createTemp(
        'bug183_src_',
      );
      addTearDown(() async {
        if (srcRoot.existsSync()) await cleanupTempDir(srcRoot);
      });
      final Directory srcDir = Directory(p.join(srcRoot.path, 'db'))
        ..createSync();
      final Directory srcFontsDir = Directory(
        p.join(srcRoot.path, 'custom_fonts'),
      )..createSync();
      registerTestStorageRoots(documents: srcRoot.path, support: srcDir.path);

      final String bodyFontPath = p.join(srcFontsDir.path, 'Klee_1.ttf');
      final String uiFontPath = p.join(srcFontsDir.path, 'Mincho_2.otf');
      await File(bodyFontPath).writeAsString('FAKE-BODY-FONT');
      await File(uiFontPath).writeAsString('FAKE-UI-FONT');

      final FushiDatabase srcDb = FushiDatabase.forTestingDirectory(
        srcDir.path,
        hostContext: appPrefsTestHostContext(),
      );
      await srcDb.setPref(
        'src:reader_fushi:custom_fonts',
        jsonEncode(<Map<String, dynamic>>[
          {'name': 'Klee One', 'path': bodyFontPath, 'enabled': true},
        ]),
      );
      await srcDb.setPref(
        'src:reader_fushi:app_ui_fonts',
        jsonEncode(<Map<String, dynamic>>[
          {'name': 'Mincho', 'path': uiFontPath, 'enabled': true},
          {'name': 'Yu Gothic', 'path': null, 'enabled': true},
        ]),
      );
      await srcDb.setPref(
        'src:reader_fushi:dict_fonts',
        jsonEncode(<Map<String, dynamic>>[
          {'name': 'Klee One', 'path': bodyFontPath, 'enabled': false},
        ]),
      );
      // TODO-864: video subtitle font target also carries an absolute path that
      // must be stripped/rebased on export+import.
      await srcDb.setPref(
        'src:reader_fushi:video_sub_fonts',
        jsonEncode(<Map<String, dynamic>>[
          {'name': 'Mincho', 'path': uiFontPath, 'enabled': true},
        ]),
      );
      await srcDb.setPref(
        'src:reader_fushi:game_lookup_fonts',
        jsonEncode(<Map<String, dynamic>>[
          {'name': 'Klee One', 'path': bodyFontPath, 'enabled': true},
        ]),
      );
      await srcDb.setPref(
        'src:reader_fushi:floating_lyric_fonts',
        jsonEncode(<Map<String, dynamic>>[
          {'name': 'Mincho', 'path': uiFontPath, 'enabled': true},
        ]),
      );
      await srcDb.setPref(
        'src:reader_fushi:font_catalog',
        jsonEncode(<String, dynamic>{
          'version': 1,
          'fonts': <Map<String, dynamic>>[
            {'id': 'font_1', 'name': 'Klee One', 'path': bodyFontPath},
            {'id': 'font_2', 'name': 'Mincho', 'path': uiFontPath},
            {'id': 'font_3', 'name': 'Yu Gothic', 'path': null},
          ],
        }),
      );
      await srcDb.setPref(
        'src:reader_fushi:font_targets',
        jsonEncode(<String, dynamic>{
          'version': 1,
          'targets': <String, dynamic>{
            'custom_fonts': <Map<String, dynamic>>[
              {'fontId': 'font_1', 'enabled': true},
            ],
            'app_ui_fonts': <Map<String, dynamic>>[
              {'fontId': 'font_2', 'enabled': true},
              {'fontId': 'font_3', 'enabled': true},
            ],
            'dict_fonts': <Map<String, dynamic>>[
              {'fontId': 'font_1', 'enabled': false},
            ],
            'game_lookup_fonts': <Map<String, dynamic>>[
              {'fontId': 'font_1', 'enabled': true},
            ],
            'floating_lyric_fonts': <Map<String, dynamic>>[
              {'fontId': 'font_2', 'enabled': true},
            ],
          },
        }),
      );

      final Directory zipDir = await Directory.systemTemp.createTemp(
        'bug183_zip_',
      );
      addTearDown(() async {
        if (zipDir.existsSync()) await cleanupTempDir(zipDir);
      });
      final String zipPath = '${zipDir.path}/backup.zip';

      final BackupService service = BackupService(
        db: srcDb,
        dbDirectory: srcDir.path,
        appVersion: '1.0.0',
        fontsRootDirectory: srcFontsDir.path,
      );
      final BackupMeta meta = await service.createBackup(zipPath);
      await srcDb.close();

      // 格式 2：库里是逻辑路径，清单不记源设备的内容根（第 3 批 D2-backup）。
      expect(meta.formatVersion, kBackupFormatVersion);
      expect(meta.fontsRoot, isNull);

      final result = await BackupRestoreService.validateBackup(zipPath);
      expect(result, isNotNull);

      final Directory dstRoot = await Directory.systemTemp.createTemp(
        'bug183_dst_',
      );
      addTearDown(() async {
        if (dstRoot.existsSync()) await cleanupTempDir(dstRoot);
      });
      final Directory dstDir = Directory(p.join(dstRoot.path, 'db'))
        ..createSync();
      final Directory dstFontsDir = Directory(
        p.join(dstRoot.path, 'custom_fonts'),
      );
      registerTestStorageRoots(documents: dstRoot.path, support: dstDir.path);

      await BackupRestoreService.restoreBackup(
        dbDirectory: dstDir.path,
        zipPath: zipPath,
        fontsRootDirectory: dstFontsDir.path,
      );

      expect(
        await File(p.join(dstFontsDir.path, 'Klee_1.ttf')).exists(),
        isTrue,
      );
      expect(
        await File(p.join(dstFontsDir.path, 'Mincho_2.otf')).exists(),
        isTrue,
      );
      expect(
        await File(p.join(dstFontsDir.path, 'Klee_1.ttf')).readAsString(),
        'FAKE-BODY-FONT',
      );

      final FushiDatabase dstDb = FushiDatabase.forTestingDirectory(
        dstDir.path,
        hostContext: appPrefsTestHostContext(),
      );
      addTearDown(dstDb.close);
      // 低层读口交库内形态；读回的库用 app 偏好登记表开、经同一个读出换算按本机路径断言。
      final PrefsCore prefs = dstDb.fixedPrefsCore(await dstDb.getAllPrefs());

      final List<dynamic> body =
          jsonDecode(prefs.rawOf('src:reader_fushi:custom_fonts')!)
              as List<dynamic>;
      expect((body[0] as Map)['path'], p.join(dstFontsDir.path, 'Klee_1.ttf'));
      expect(
        await File((body[0] as Map)['path'] as String).exists(),
        isTrue,
        reason: 'rebased body-font path must resolve to a real file',
      );

      final List<dynamic> ui =
          jsonDecode(prefs.rawOf('src:reader_fushi:app_ui_fonts')!)
              as List<dynamic>;
      expect((ui[0] as Map)['path'], p.join(dstFontsDir.path, 'Mincho_2.otf'));
      expect((ui[1] as Map)['path'], isNull);

      final List<dynamic> dict =
          jsonDecode(prefs.rawOf('src:reader_fushi:dict_fonts')!)
              as List<dynamic>;
      expect((dict[0] as Map)['path'], p.join(dstFontsDir.path, 'Klee_1.ttf'));
      expect((dict[0] as Map)['enabled'], false);

      // TODO-864: the video subtitle font's source-device absolute path must be
      // rebased onto this device's root (not leaked), proving the new key is in
      // both `_legacyFontPrefKeys` whitelists.
      final List<dynamic> videoSub =
          jsonDecode(prefs.rawOf('src:reader_fushi:video_sub_fonts')!)
              as List<dynamic>;
      expect(
        (videoSub[0] as Map)['path'],
        p.join(dstFontsDir.path, 'Mincho_2.otf'),
      );
      expect(
        (videoSub[0] as Map)['path'],
        isNot(contains(srcFontsDir.path)),
        reason:
            'video subtitle font absolute path must not leak the source '
            'device root',
      );
      final List<dynamic> gameLookup =
          jsonDecode(prefs.rawOf('src:reader_fushi:game_lookup_fonts')!)
              as List<dynamic>;
      expect(
        (gameLookup[0] as Map)['path'],
        p.join(dstFontsDir.path, 'Klee_1.ttf'),
      );
      expect(
        (gameLookup[0] as Map)['path'],
        isNot(contains(srcFontsDir.path)),
        reason:
            'game lookup font absolute path must not leak the source '
            'device root',
      );
      final List<dynamic> floatingLyric =
          jsonDecode(prefs.rawOf('src:reader_fushi:floating_lyric_fonts')!)
              as List<dynamic>;
      expect(
        (floatingLyric[0] as Map)['path'],
        p.join(dstFontsDir.path, 'Mincho_2.otf'),
      );
      expect(
        (floatingLyric[0] as Map)['path'],
        isNot(contains(srcFontsDir.path)),
        reason:
            'floating lyric font absolute path must not leak the source '
            'device root',
      );

      final Map<String, dynamic> catalog =
          jsonDecode(prefs.rawOf('src:reader_fushi:font_catalog')!)
              as Map<String, dynamic>;
      final List<dynamic> catalogFonts = catalog['fonts'] as List<dynamic>;
      final Map<String, Object?> catalogPathById = <String, Object?>{
        for (final dynamic row in catalogFonts)
          (row as Map<dynamic, dynamic>)['id'] as String: row['path'],
      };
      expect(catalogPathById['font_1'], p.join(dstFontsDir.path, 'Klee_1.ttf'));
      expect(
        catalogPathById['font_2'],
        p.join(dstFontsDir.path, 'Mincho_2.otf'),
      );
      expect(catalogPathById['font_3'], isNull);

      final Map<String, dynamic> targets =
          jsonDecode(prefs.rawOf('src:reader_fushi:font_targets')!)
              as Map<String, dynamic>;
      final Map<String, dynamic> targetRows =
          (targets['targets'] as Map<dynamic, dynamic>).cast<String, dynamic>();
      final List<dynamic> dictRows = targetRows['dict_fonts'] as List<dynamic>;
      expect((dictRows.single as Map<dynamic, dynamic>)['fontId'], 'font_1');
      expect((dictRows.single as Map<dynamic, dynamic>)['enabled'], false);
      final List<dynamic> gameRows =
          targetRows['game_lookup_fonts'] as List<dynamic>;
      expect((gameRows.single as Map<dynamic, dynamic>)['fontId'], 'font_1');
      expect((gameRows.single as Map<dynamic, dynamic>)['enabled'], true);
      final List<dynamic> lyricRows =
          targetRows['floating_lyric_fonts'] as List<dynamic>;
      expect((lyricRows.single as Map<dynamic, dynamic>)['fontId'], 'font_2');
    });

    test('legacy backup (no fontsRoot) imports without crashing', () async {
      final Directory srcDir = await Directory.systemTemp.createTemp(
        'bug183_legacy_src_',
      );
      addTearDown(() async {
        if (srcDir.existsSync()) await cleanupTempDir(srcDir);
      });
      final FushiDatabase onDisk = FushiDatabase.forTestingDirectory(
        srcDir.path,
      );
      final BackupService realLegacy = BackupService(
        db: onDisk,
        dbDirectory: srcDir.path,
        appVersion: '0.9.0',
      );
      final Directory zipDir = await Directory.systemTemp.createTemp(
        'bug183_legacy_zip_',
      );
      addTearDown(() async {
        if (zipDir.existsSync()) await cleanupTempDir(zipDir);
      });
      final String zipPath = '${zipDir.path}/legacy.zip';
      final BackupMeta meta = await realLegacy.createBackup(zipPath);
      expect(meta.fontsRoot, isNull);
      await onDisk.close();

      final Directory dstDir = await Directory.systemTemp.createTemp(
        'bug183_legacy_dst_',
      );
      final Directory dstFontsDir = await Directory.systemTemp.createTemp(
        'bug183_legacy_dst_fonts_',
      );
      addTearDown(() async {
        if (dstDir.existsSync()) await cleanupTempDir(dstDir);
        if (dstFontsDir.existsSync()) await cleanupTempDir(dstFontsDir);
      });

      await BackupRestoreService.restoreBackup(
        dbDirectory: dstDir.path,
        zipPath: zipPath,
        fontsRootDirectory: dstFontsDir.path,
      );
      expect(File('${dstDir.path}/fushi.db').existsSync(), isTrue);
    });
  });
}
