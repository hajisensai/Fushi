import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/app_pref_mirrors.dart';
import 'package:fushi/src/models/local_audio_manager.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/profile/profile_keys.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/profile/work_profile_scope.dart';
import 'package:fushi/src/utils/misc/local_audio_db.dart';
import 'package:fushi/src/utils/misc/tts_channel.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart';
import 'package:fushi_engine/profile/combo/settings_tree.dart' show SettingKey;
import 'package:fushi_engine/sync/deletion_propagation.dart' show DeleteScope;
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../helpers/app_prefs_host_context.dart';
import '../helpers/fake_anki_repository.dart';
import '../helpers/test_platform_services.dart';
import '../helpers/test_storage_roots.dart';

/// 反馈 AZeE3s35vj（拍板选 a）：打开绑定了别的配置的书，单词音频源（来源列表、本地发音库登记、
/// TTS 兜底倍速）跟着换成那份配置的，离开换回来；书里改音频源改的是那份配置。同步收库这类与
/// 打开着哪部作品无关的操作照旧落激活配置。
void main() {
  final TestWidgetsFlutterBinding binding =
      TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late FushiDatabase db;
  late PreferencesRepository prefs;
  late AppModel app;
  late ProfileRepository repo;
  late ProfileViewModel vm;
  late int boundId;
  late String japanese;
  late String english;
  final WorkProfileScope scope = WorkProfileScope.instance;
  final Object reader = Object();

  void writeLibrary(String path, String word) {
    final Database audio = sqlite3.open(path);
    audio
      ..execute(
        'CREATE TABLE entries '
        '(expression TEXT, reading TEXT, file TEXT, source TEXT)',
      )
      ..execute('CREATE TABLE android (file TEXT, source TEXT, data BLOB)')
      ..execute('INSERT INTO entries VALUES (?, ?, ?, ?)', <Object?>[
        word,
        '',
        '$word.mp3',
        'src',
      ])
      ..execute('INSERT INTO android VALUES (?, ?, ?)', <Object?>[
        '$word.mp3',
        'src',
        Uint8List.fromList(utf8.encode(word)),
      ])
      ..dispose();
  }

  Future<String?> profileRow(String key) async {
    for (final ProfileSettingRow r in await db.getProfileSettings(boundId)) {
      if (r.category == ProfileKeys.categoryPref && r.key == key) {
        return r.value;
      }
    }
    return null;
  }

  List<String> localLabels() => <String>[
    for (final AudioSourceConfig s in app.audioSourceConfigs)
      if (s.kind == AudioSourceKind.localAudio) s.displayLabel,
  ];

  Future<bool> nativeHas(String word) async =>
      await TtsChannel.instance.queryLocalAudio(word, '', dbIndex: 0) != null;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('work_word_audio_');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => root.path,
    );
    scope.debugReset();
    db = FushiDatabase.forTesting(
      NativeDatabase.memory(),
      hostContext: appPrefsTestHostContext(),
    );
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    final Directory support = Directory(p.join(root.path, 'support'))
      ..createSync();
    registerTestStorageRoots(
      documents: p.join(root.path, 'documents'),
      support: support.path,
    );
    app = AppModel(testPlatformServices())
      ..wireLocalAudioForTesting(prefsRepo: prefs, databaseDirectory: support)
      ..wireDatabaseForTesting(db);
    registerAppPrefMirrors(
      prefs.core,
      dictionaryPopupProcess: false,
      applyOf: (AppPrefMirror mirror) => (_) async {
        if (mirror == AppPrefMirror.localAudioNativeLibraryHandle) {
          await app.localAudioManager.bindForNativeHandler();
        }
      },
    );
    repo = ProfileRepository(db, FakeAnkiRepository());
    vm = ProfileViewModel(repo, () async {}, ProfileDraftCoordinator());
    await vm.stream.firstWhere(
      (ProfileUiState s) => !s.isLoading && s.profiles.isNotEmpty,
    );
    boundId = await repo.createProfile('English');
    await repo.setBookProfile('book-en', boundId);

    japanese = p.join(support.path, 'japanese.db');
    english = p.join(support.path, 'english.db');
    writeLibrary(japanese, 'neko');
    writeLibrary(english, 'cat');
    // 激活配置（日语）：只登记了日语库。
    await app.setAudioSourceConfigs(<AudioSourceConfig>[
      AudioSourceConfig.localAudio(
        label: 'Japanese',
        path: japanese,
        enabled: true,
      ),
    ]);
    await setTtsFallbackSpeed(prefs, 1.0);
    // 英语配置：另一份库 + 另一个在线源 + 另一个倍速。
    final LocalAudioDbEntry entry = LocalAudioDbEntry(
      path: english,
      displayName: 'English',
      enabled: true,
    );
    await repo.combos.writeSettings(boundId, <SettingKey, String?>{
      for (final MapEntry<String, Object> e in <String, Object>{
        'local_audio_dbs': jsonEncode(<Object>[entry.toJson()]),
        'audio_source_configs': <Object>[
          AudioSourceConfig.localAudio(
            label: 'English',
            path: english,
            enabled: true,
          ).toJson(),
          AudioSourceConfig.remoteAudio(
            url: 'https://en.example/{term}',
            label: 'Online',
            enabled: true,
          ).toJson(),
        ],
        kTtsFallbackSpeedPref: 1.5,
      }.entries)
        SettingKey(ProfileKeys.categoryPref, e.key): PrefCodec.encode(e.value),
    });
    await prefs.core.settled;
  });

  tearDown(() async {
    scope.debugReset();
    await prefs.core.settled;
    vm.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await LocalAudioDb.waitForPendingIndexing();
    await TtsChannel.instance.setLocalAudioDbs(<LocalAudioDbConfig>[]);
    prefs.dispose();
    await db.close();
    root.deleteSync(recursive: true);
    restoreEmptyTestStorageRoots();
  });

  Future<void> openBook() async {
    await vm.enterWorkSession(
      owner: reader,
      bookUid: 'book-en',
      mediaType: ProfileMediaKind.epub,
    );
    await prefs.core.settled;
  }

  Future<void> closeBook() async {
    vm.leaveWorkSession(reader);
    await prefs.core.settled;
  }

  test('打开书：来源列表、发音库句柄、TTS 倍速都换成绑定配置的，离开换回来', () async {
    expect(localLabels(), <String>['Japanese']);
    expect(await nativeHas('neko'), isTrue);

    await openBook();
    expect(localLabels(), <String>['English']);
    expect(app.enabledAudioSources, contains('https://en.example/{term}'));
    expect(ttsFallbackSpeedOf(prefs), 1.5);
    expect(await nativeHas('cat'), isTrue, reason: '原生侧绑的是绑定配置的库');
    expect(await nativeHas('neko'), isFalse);

    await closeBook();
    expect(localLabels(), <String>['Japanese']);
    expect(
      app.enabledAudioSources,
      isNot(contains('https://en.example/{term}')),
    );
    expect(ttsFallbackSpeedOf(prefs), 1.0);
    expect(await nativeHas('neko'), isTrue);
    expect(await nativeHas('cat'), isFalse);
  });

  test('书里改音频源与倍速：写进绑定配置，激活配置不动，再打开还在', () async {
    await openBook();
    final List<AudioSourceConfig> edited = <AudioSourceConfig>[
      ...app.audioSourceConfigs,
      AudioSourceConfig.remoteAudio(
        url: 'https://more.example/{term}',
        label: 'More',
        enabled: true,
      ),
    ];
    await app.setAudioSourceConfigs(edited);
    await setTtsFallbackSpeed(prefs, 0.8);
    expect(await nativeHas('cat'), isTrue);
    expect(
      await profileRow('audio_source_configs'),
      contains('https://more.example/{term}'),
    );
    expect(
      await profileRow('local_audio_dbs'),
      db.storedPrefValue(
        'local_audio_dbs',
        PrefCodec.encode(
          jsonEncode(<Object>[
            for (final LocalAudioDbEntry e in app.localAudioManager.entries)
              e.toJson(),
          ]),
        ),
      ),
      reason: '快照行存库内形态，与 preferences 表同一口径',
    );
    expect(await profileRow('local_audio_dbs'), isNot(contains(root.path)));

    await closeBook();
    expect(localLabels(), <String>['Japanese']);
    expect(
      app.enabledAudioSources,
      isNot(contains('https://more.example/{term}')),
    );
    expect(ttsFallbackSpeedOf(prefs), 1.0);

    await openBook();
    expect(app.enabledAudioSources, contains('https://more.example/{term}'));
    expect(ttsFallbackSpeedOf(prefs), 0.8);
  });

  test('开着书时同步收到新库：登记进激活配置，书的配置与发音不受影响', () async {
    await openBook();
    final String? before = await profileRow('local_audio_dbs');
    final String incoming = p.join(root.path, 'incoming.db');
    writeLibrary(incoming, 'inu');
    await app.importSyncedLocalAudioDb(
      LocalAudioPackageContents(
        dbFile: File(incoming),
        displayName: 'Synced',
        enabled: true,
        sources: const <LocalAudioSourcePref>[],
      ),
    );
    expect(localLabels(), <String>['English']);
    expect(await profileRow('local_audio_dbs'), before);
    expect(await nativeHas('cat'), isTrue);

    await closeBook();
    expect(localLabels(), <String>['Japanese', 'Synced']);
    expect(await nativeHas('neko'), isTrue);
  });

  test('书里移除一个激活配置仍登记着的库：不写全设备删除墓碑', () async {
    await openBook();
    await app.setAudioSourceConfigs(<AudioSourceConfig>[
      AudioSourceConfig.localAudio(label: 'J', path: japanese, enabled: true),
    ], scope: DeleteScope.keepLocalOnly);
    await app.setAudioSourceConfigs(
      const <AudioSourceConfig>[],
      scope: DeleteScope.syncEverywhere,
    );
    expect(
      await db.getSyncDeletionTombstonesOfType(
        SyncTombstoneKind.localaudio.dbValue,
      ),
      isEmpty,
    );
    await closeBook();
    expect(localLabels(), <String>['Japanese']);
    expect(File(japanese).existsSync(), isTrue);
  });
}
