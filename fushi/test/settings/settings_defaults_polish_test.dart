import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/anki_settings_drift_store.dart';
import 'package:fushi/src/media/video/video_orientation_policy.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/prefs/app_pref_keys.dart';
import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/settings/settings_destination.dart';
import 'package:fushi/src/settings/settings_schema_video.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/pref_redaction_policy.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import '../sync/temp_dir_cleanup.dart';

class _TestAnkiRepo extends BaseAnkiRepository {
  _TestAnkiRepo({required super.settingsStore});

  @override
  Future<AnkiFetchResult> fetchConfiguration() async =>
      const AnkiFetchResult.error('n/a');

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async => const MineOutcome.success();

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) async => false;

  @override
  Future<bool> createDeck(String name) async => false;
}

/// PR 2「默认即好用」（A 档）回归守卫：
/// - A1: 移动端进入视频默认仍是横屏（`landscape`，拍板台 P9AS-fvjJh「默认方向不改」）；
/// - A2: 移动端默认记住每部作品的横竖屏方向（`true`），兼容显式关；
/// - A3: 制卡「作品名标签挂在分类标签下」新装默认开、老用户升级保留关，
///       遵循 `PrefPolicy.installScopedLocal`、Profile 快照与备份清理契约。
void main() {
  SettingsItem findItem(SettingsDestination d, String id) => d.sections
      .expand((SettingsSection s) => s.items)
      .firstWhere((SettingsItem i) => i.id == id);

  group('A1/A2 视频移动端方向默认值', () {
    late FushiDatabase db;
    late PreferencesRepository prefs;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
    });

    tearDown(() async {
      prefs.dispose();
      await db.close();
    });

    test('全新库：进入方向默认 landscape、记住每部作品方向默认 true', () {
      expect(
        prefs.videoEntryOrientation,
        VideoEntryOrientation.landscape.storageValue,
      );
      expect(
        VideoEntryOrientation.fromStorage(prefs.videoEntryOrientation),
        VideoEntryOrientation.landscape,
      );
      expect(prefs.videoRememberOrientation, isTrue);
    });

    test('设置 schema 的 defaultValue 与偏好读取端保持单一真值一致', () {
      final SettingsDestination picture = buildVideoPictureDestination();
      final SettingsSegmentedItem<String> entryItem =
          findItem(picture, 'video.playback.entry_orientation')
              as SettingsSegmentedItem<String>;
      final SettingsSwitchItem rememberItem =
          findItem(picture, 'video.playback.remember_orientation')
              as SettingsSwitchItem;

      expect(entryItem.defaultValue, prefs.videoEntryOrientation);
      expect(rememberItem.defaultValue, prefs.videoRememberOrientation);
    });

    test('显式保存过的偏好值原样保留（老用户手动选择不被覆盖）', () async {
      await prefs.setVideoEntryOrientation(
        VideoEntryOrientation.videoAspect.storageValue,
      );
      await prefs.setVideoRememberOrientation(false);

      expect(
        prefs.videoEntryOrientation,
        VideoEntryOrientation.videoAspect.storageValue,
      );
      expect(prefs.videoRememberOrientation, isFalse);
    });
  });

  group('A3 制卡层级标签 InstallDefault', () {
    late FushiDatabase db;
    late PreferencesRepository prefs;
    late _TestAnkiRepo ankiRepo;

    setUp(() async {
      db = FushiDatabase.forTesting(NativeDatabase.memory());
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      ankiRepo = _TestAnkiRepo(settingsStore: DriftAnkiSettingsStore(() => db));
    });

    tearDown(() async {
      prefs.dispose();
      await db.close();
    });

    Future<void> reloadPrefs() async {
      prefs.dispose();
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
    }

    test('判定标记键登记策略：installScopedLocal + state（不随备份/同步/Profile 出境，不抬水位）', () {
      final String key = kAnkiTagNestTitleInstallDefaultPref.name;
      expect(SyncRepository.installScopedPrefKeys.keys, contains(key));
      expect(SyncRepository.deviceLocalPrefKeys.keys, contains(key));
      expect(PrefRedactionPolicy.isDeviceLocalOrCredential(key), isTrue);
      expect(ProfileKeys.isExcludedPref(key), isTrue);
      expect(kFushiPrefRegistry.signalsOtherProcesses(key), isFalse);
    });

    test('全新安装：一次性写入 tagNestTitleUnderCategory=true，且水位同步不误报跨进程变更', () async {
      await settleAnkiTagNestTitleInstallDefault(database: db, prefs: prefs);

      expect(
        prefs.get(kAnkiTagNestTitleInstallDefaultPref),
        kAnkiTagNestTitleInstallDefaultNested,
      );
      final AnkiSettings loaded = await ankiRepo.loadSettings();
      expect(loaded.tagNestTitleUnderCategory, isTrue);
      expect(
        await prefs.refreshFromDbIfChanged(),
        isFalse,
        reason: '本进程启动写入应同步水位，不触发无谓重载',
      );
    });

    test('全新安装：早于 ensureDefaultProfile 运行后，默认 Profile 快照与切换均保留 true', () async {
      await settleAnkiTagNestTitleInstallDefault(database: db, prefs: prefs);
      final ProfileRepository profileRepo = ProfileRepository(db, ankiRepo);
      await profileRepo.ensureDefaultProfile();

      final int defaultId = await profileRepo.getActiveProfileId();
      await profileRepo.applyProfile(defaultId);
      expect((await ankiRepo.loadSettings()).tagNestTitleUnderCategory, isTrue);
    });

    test('幂等：新装用户后续关闭开关并重启，不会被再次翻回开启', () async {
      await settleAnkiTagNestTitleInstallDefault(database: db, prefs: prefs);
      final AnkiSettings current = await ankiRepo.loadSettings();
      await ankiRepo.saveSettings(
        current.copyWith(tagNestTitleUnderCategory: false),
      );
      await prefs.setPref('first_time_setup', false);
      await prefs.setOnboardingCompleted(value: true);

      await reloadPrefs();
      await settleAnkiTagNestTitleInstallDefault(database: db, prefs: prefs);

      expect(
        prefs.get(kAnkiTagNestTitleInstallDefaultPref),
        kAnkiTagNestTitleInstallDefaultNested,
      );
      expect(
        (await ankiRepo.loadSettings()).tagNestTitleUnderCategory,
        isFalse,
      );
    });

    test('新手引导导入推荐包（无制卡历史、无 anki_settings）：忽略包内偏好信号，仍按新装开启', () async {
      await prefs.setPref('first_time_setup', false);
      await prefs.setOnboardingCompleted(value: true);
      await prefs.setPref('last_selected_deck', 'Pack deck');

      await settleAnkiTagNestTitleInstallDefault(
        database: db,
        prefs: prefs,
        freshOnboardingPackImport: true,
      );

      expect(
        prefs.get(kAnkiTagNestTitleInstallDefaultPref),
        kAnkiTagNestTitleInstallDefaultNested,
      );
      expect((await ankiRepo.loadSettings()).tagNestTitleUnderCategory, isTrue);
    });

    final Map<
      String,
      Future<void> Function(FushiDatabase, PreferencesRepository, _TestAnkiRepo)
    >
    existingUserSignals =
        <
          String,
          Future<void> Function(
            FushiDatabase,
            PreferencesRepository,
            _TestAnkiRepo,
          )
        >{
          'first_time_setup 已落盘': (_, PreferencesRepository r, _) =>
              r.setPref('first_time_setup', false),
          'onboarding_completed 已落盘': (_, PreferencesRepository r, _) =>
              r.setOnboardingCompleted(value: true),
          'last_selected_deck 已落盘': (_, PreferencesRepository r, _) =>
              r.setPref('last_selected_deck', 'Mining'),
          'last_selected_model 已落盘': (_, PreferencesRepository r, _) =>
              r.setPref('last_selected_model', 'Lapis'),
          '已有 anki_settings 行（默认 false）': (_, _, _TestAnkiRepo a) =>
              a.saveSettings(const AnkiSettings(selectedDeckName: 'Mining')),
          '已有制卡历史': (FushiDatabase d, _, _) => d.customStatement(
            'INSERT INTO mined_sentences (source, date_key, created_at) '
            "VALUES ('book', '2026-10-01', 0)",
          ),
          '已有待发队列': (FushiDatabase d, _, _) => d.customStatement(
            'INSERT INTO pending_mine_queue (id, created_at, expression) '
            "VALUES ('a1', 0, '猫')",
          ),
        };

    for (final MapEntry<
          String,
          Future<void> Function(
            FushiDatabase,
            PreferencesRepository,
            _TestAnkiRepo,
          )
        >
        entry
        in existingUserSignals.entries) {
      test('老用户升级信号「${entry.key}」→ 判定 flat，保留平级标签 false', () async {
        await entry.value(db, prefs, ankiRepo);
        await settleAnkiTagNestTitleInstallDefault(database: db, prefs: prefs);

        expect(
          prefs.get(kAnkiTagNestTitleInstallDefaultPref),
          kAnkiTagNestTitleInstallDefaultFlat,
        );
        expect(
          (await ankiRepo.loadSettings()).tagNestTitleUnderCategory,
          isFalse,
        );
      });
    }

    test('老用户此前已手动开启层级标签：升级判定后原样保留 true', () async {
      await ankiRepo.saveSettings(
        const AnkiSettings(tagNestTitleUnderCategory: true),
      );
      await prefs.setPref('first_time_setup', false);

      await settleAnkiTagNestTitleInstallDefault(database: db, prefs: prefs);

      expect(
        prefs.get(kAnkiTagNestTitleInstallDefaultPref),
        kAnkiTagNestTitleInstallDefaultFlat,
      );
      expect((await ankiRepo.loadSettings()).tagNestTitleUnderCategory, isTrue);
    });

    test('备份导出剥离判定键，导入设置时清除旧判定以便按恢复后的数据重判', () async {
      final Directory tmp = await Directory.systemTemp.createTemp(
        'fushi_tag_nest_backup_',
      );
      addTearDown(() => cleanupTempDir(tmp));

      final Directory srcDir = await Directory(
        p.join(tmp.path, 'src'),
      ).create(recursive: true);
      final FushiDatabase srcDb = FushiDatabase(srcDir.path);
      await srcDb.setPrefTyped<String>(
        kAnkiTagNestTitleInstallDefaultPref.name,
        kAnkiTagNestTitleInstallDefaultNested,
      );
      await srcDb.setPrefTyped<bool>('onboarding_completed', true);
      final String zipPath = p.join(tmp.path, 'backup.zip');
      await BackupService(
        db: srcDb,
        dbDirectory: srcDir.path,
        appVersion: '2.0.0',
      ).createBackup(zipPath);
      await srcDb.close();

      // 导出产物不含判定键。
      final Directory unpacked = await Directory(
        p.join(tmp.path, 'unpacked'),
      ).create(recursive: true);
      final Archive archive = ZipDecoder().decodeBytes(
        File(zipPath).readAsBytesSync(),
      );
      final ArchiveFile dbEntry = archive.files.firstWhere(
        (ArchiveFile f) => f.name == fushiDatabaseFileName,
      );
      File(
        p.join(unpacked.path, fushiDatabaseFileName),
      ).writeAsBytesSync(dbEntry.content as List<int>);
      final FushiDatabase packedDb = FushiDatabase(unpacked.path);
      addTearDown(packedDb.close);
      expect(
        await packedDb.getPref(kAnkiTagNestTitleInstallDefaultPref.name),
        isNull,
      );

      // 恢复到空白目标目录：重启重判时依据恢复出的 onboarding_completed 判成老用户 flat。
      final Directory dstDir = await Directory(
        p.join(tmp.path, 'dst'),
      ).create(recursive: true);
      await BackupRestoreService.restoreBackup(
        dbDirectory: dstDir.path,
        zipPath: zipPath,
      );
      final FushiDatabase dstDb = FushiDatabase(dstDir.path);
      final PreferencesRepository dstPrefs = PreferencesRepository(dstDb);
      addTearDown(() async {
        dstPrefs.dispose();
        await dstDb.close();
      });
      await dstPrefs.loadFromDb();
      expect(dstPrefs.get(kAnkiTagNestTitleInstallDefaultPref), isEmpty);

      await settleAnkiTagNestTitleInstallDefault(
        database: dstDb,
        prefs: dstPrefs,
      );
      expect(
        dstPrefs.get(kAnkiTagNestTitleInstallDefaultPref),
        kAnkiTagNestTitleInstallDefaultFlat,
      );
      final _TestAnkiRepo dstAnki = _TestAnkiRepo(
        settingsStore: DriftAnkiSettingsStore(() => dstDb),
      );
      expect((await dstAnki.loadSettings()).tagNestTitleUnderCategory, isFalse);
    });
  });
}
