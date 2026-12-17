import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/models/prefs_core_access.dart';
import 'package:fushi/src/pages/implementations/custom_fonts_page.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/reader/custom_font_library.dart';
import 'package:fushi/src/reader/font_catalog.dart';
import 'package:fushi/src/reader/font_download_service.dart';
import 'package:fushi/src/reader/reader_settings.dart';
import 'package:fushi/src/sync/app_font_sync_local.dart';
import 'package:fushi/src/sync/browser_extension_font_catalog.dart';
import 'package:fushi/src/sync/extension_font_api.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/media_pref_keys.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/test_storage_roots.dart';

/// 字体目录是路径类偏好（`PrefKey.pathShape`）：库里存 `fushi-root://…` 逻辑路径，只有经
/// 连接的 PrefsCore 读出才是本机路径。字体库页 / 控制通道 / 浏览器扩展 / 字体同步曾经直接
/// `database.getPref` 读库内形态——保存过的字体全部「无法加载此字体」、删除删不掉文件、
/// 扩展与同步列不出文件。删字体文件只看当前这份目录，别的配置还引用着的文件被删掉。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory documents;
  late Directory fontsDir;
  late FushiDatabase db;
  late CustomFontLibrary library;

  String readerKey(String shortKey) =>
      dbSourcePrefKey(kReaderSourcePersistedKey, shortKey);

  File fakeFont(String name) {
    final File f = File(p.join(tempDir.path, 'src', name))
      ..createSync(recursive: true);
    f.writeAsBytesSync(<int>[
      0x00,
      0x01,
      0x00,
      0x00,
      ...List<int>.filled(64, 0),
    ]);
    return f;
  }

  Future<CustomFontCatalogRow> importFont(String name) async {
    final List<CustomFontCatalogRow> rows = await library.importFile(
      fakeFont(name).path,
      targets: <FontTarget>{FontTarget.body, FontTarget.dictionary},
    );
    return rows.singleWhere(
      (CustomFontCatalogRow r) => r.name == p.basenameWithoutExtension(name),
    );
  }

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('fushi_font_paths_');
    documents = Directory(p.join(tempDir.path, 'documents'))..createSync();
    registerTestStorageRoots(
      documents: documents.path,
      support: Directory(p.join(tempDir.path, 'support')).path,
    );
    // 带 app 偏好登记表开库：路径类键才会在写入时换成逻辑路径（与生产宿主一致）。
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      hostContext: appPrefsTestHostContext(),
    );
    await PreferencesRepository(db).loadFromDb();
    fontsDir = customFontsDirectory(documents);
    ReaderFushiSource.readerSettings = null;
    library = CustomFontLibrary(
      database: db,
      fontsDir: fontsDir,
      service: FontDownloadService(fontsDir: fontsDir),
      // 生产 persist 额外刷新 app 字体 / galgame 浮窗；写偏好是同一个口。
      persist:
          (
            ReaderSettings settings,
            FontCatalogState state,
            Map<String, List<Map<String, dynamic>>> legacy,
          ) => settings.saveFontLibraryState(state, legacy),
    );
  });

  tearDown(() async {
    ReaderFushiSource.readerSettings = null;
    await db.close();
    restoreEmptyTestStorageRoots();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('saved catalog is stored logical but every reader gets device paths '
      'that exist', () async {
    final CustomFontCatalogRow imported = await importFont('Saved.ttf');
    final String devicePath = imported.path!;
    expect(File(devicePath).existsSync(), isTrue);
    expect(p.isWithin(fontsDir.path, devicePath), isTrue);

    // 库内形态确实是逻辑路径（本 bug 的前提）。
    final String? stored = await db.getPref(
      readerKey(ReaderSettings.fontCatalogKey),
    );
    expect(stored, contains('fushi-root://'));
    expect(stored, isNot(contains(devicePath.replaceAll(r'\', r'\\'))));

    // 重新打开字体库（新的 ReaderSettings，同一连接缓存）：路径是本机路径、文件在。
    ReaderFushiSource.readerSettings = null;
    final ReaderSettings reopened = ReaderSettings(db);
    await reopened.initialise();
    final FontCatalogState state = reopened.fontLibraryState();
    expect(state.fonts.map((FontCatalogEntry e) => e.path), <String?>[
      devicePath,
    ]);
    expect(reopened.customFonts.single['path'], devicePath, reason: '阅读器读同一份');

    // 控制通道。
    final List<CustomFontCatalogRow> listed = await library.list();
    expect(listed.single.path, devicePath);

    // 浏览器扩展字体端点与字体同步。
    final AppModel appModel = AppModel(testPlatformServices())
      ..wireDatabaseForTesting(db)
      ..wireAppDirectoryForTesting(documents);
    final List<ExtensionFontEntry> ext = await BrowserExtensionFontCatalog(
      appModel,
    ).listFonts();
    expect(ext.map((ExtensionFontEntry e) => e.path), <String>[devicePath]);
    final FontCatalogState synced = await AppFontSyncLocal(
      appModel,
    ).readState();
    expect(synced.fonts.single.path, devicePath);
    expect(File(synced.fonts.single.path!).existsSync(), isTrue);
  });

  test(
    'reader settings over another profile snapshot resolve stored paths',
    () async {
      final CustomFontCatalogRow imported = await importFont('View.ttf');
      final String key = readerKey(ReaderSettings.fontKeyDictionary);
      final String storedList = db.storedPrefValue(
        key,
        jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'name': 'View',
            'path': imported.path,
            'enabled': true,
          },
        ]),
      );
      expect(storedList, contains('fushi-root://'));
      final ReaderSettings view = ReaderSettings.onCore(appPrefsCore(db))
        ..applyPrefsSnapshot(<String, String>{key: storedList});
      expect(view.dictionaryFonts.single['path'], imported.path);
    },
  );

  test('delete removes an unreferenced file and keeps one another profile '
      'snapshot still references', () async {
    final int active = await db.insertProfile(
      ProfilesCompanion.insert(name: 'Active', createdAt: 0, updatedAt: 0),
    );
    final int other = await db.insertProfile(
      ProfilesCompanion.insert(name: 'Other', createdAt: 0, updatedAt: 0),
    );
    await db.setPref(kActiveProfileIdPrefKey, '$active');

    final CustomFontCatalogRow shared = await importFont('Shared.ttf');
    final CustomFontCatalogRow alone = await importFont('Alone.ttf');

    Future<void> snapshot(int profileId, String path) async {
      final String key = readerKey(ReaderSettings.fontCatalogKey);
      await db.upsertProfileSetting(
        ProfileSettingsCompanion.insert(
          profileId: profileId,
          category: ProfileKeys.categoryPref,
          key: key,
          value: db.storedPrefValue(
            key,
            jsonEncode(<String, Object?>{
              'version': 1,
              'fonts': <Map<String, Object?>>[
                <String, Object?>{'id': 'x', 'name': 'X', 'path': path},
              ],
            }),
          ),
        ),
      );
    }

    // 别的配置引用 Shared；激活配置的快照是切走前的旧副本（引用 Alone），不算引用。
    await snapshot(other, shared.path!);
    await snapshot(active, alone.path!);

    final CustomFontRemoval keptRemoval = await library.remove(shared.id!);
    expect(keptRemoval.fileDeleted, isFalse);
    expect(File(shared.path!).existsSync(), isTrue);

    final CustomFontRemoval goneRemoval = await library.remove(alone.id!);
    expect(goneRemoval.fileError, isNull);
    expect(goneRemoval.fileDeleted, isTrue);
    expect(File(alone.path!).existsSync(), isFalse);
    expect(await library.list(), isEmpty);
  });

  test('effective scope follows the work session overlay, global scope does '
      'not', () async {
    final _FakeOverlay overlay = _FakeOverlay();
    // 换上假会话（attachOverlay 换掉已挂的 WorkProfileScope；appPrefsCore 见到已有叠加层不再挂）。
    db.prefsCore.attachOverlay(overlay);
    final ReaderSettings settings = ReaderSettings(db);
    await settings.initialise();

    FontCatalogState stateWith(String name) =>
        FontCatalogState.fromLegacy(<String, List<Map<String, dynamic>>>{
          ReaderSettings.fontKeyBody: <Map<String, dynamic>>[
            <String, dynamic>{'name': name, 'enabled': true},
          ],
        });
    List<String> names(FontCatalogState s) =>
        s.fonts.map((FontCatalogEntry e) => e.name).toList();

    await settings.saveFontLibraryState(stateWith('Session'), const {});
    await settings.saveFontLibraryState(
      stateWith('Global'),
      const {},
      scope: FontLibraryScope.global,
    );

    expect(names(settings.fontLibraryState()), <String>['Session']);
    expect(
      names(settings.fontLibraryState(scope: FontLibraryScope.global)),
      <String>['Global'],
    );
    expect(
      overlay.values[readerKey(ReaderSettings.fontCatalogKey)],
      contains('Session'),
    );
    expect(
      await db.getPref(readerKey(ReaderSettings.fontCatalogKey)),
      contains('Global'),
    );
  });

  test('reference check compares paths by value, not by spelling', () {
    final List<CustomFontCatalogRow> rows = <CustomFontCatalogRow>[
      CustomFontCatalogRow(
        id: 'a',
        name: 'A',
        path: p.join(tempDir.path, 'x', '..', 'A.ttf'),
        targetEnabled: const <FontTarget, bool>{FontTarget.body: true},
      ),
    ];
    expect(
      customFontFileStillReferenced(rows, p.join(tempDir.path, 'A.ttf')),
      isTrue,
    );
  });
}

/// 作品会话覆盖层的最小替身：接管阅读器命名空间，始终有会话。
final class _FakeOverlay implements PrefsOverlay {
  final Map<String, String> values = <String, String>{};

  static final String _prefix = dbSourcePrefKey(kReaderSourcePersistedKey, '');

  @override
  bool get isActive => true;

  @override
  bool covers(String key) => key.startsWith(_prefix);

  @override
  String? overlayRaw(String key) => values[key];

  @override
  Map<String, String> overlaySnapshot() => Map<String, String>.of(values);

  @override
  Future<void> write(String key, String? raw) async {
    if (raw == null) {
      values.remove(key);
    } else {
      values[key] = raw;
    }
  }

  @override
  void addListener(void Function() listener) {}

  @override
  void removeListener(void Function() listener) {}
}
