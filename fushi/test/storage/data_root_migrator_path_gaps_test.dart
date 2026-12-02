import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show QueryRow, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/data_root_migrator.dart';
import '../helpers/app_prefs_host_context.dart';
import '../helpers/test_storage_roots.dart';

/// BUG-1174：数据根迁移的**路径改写**四处存量缺陷的行为守卫。
///
///  ① 漏改的列 / pref：galgames.cover_path、video_books.subtitle_source ×2、
///     media_items.image_url、profile_settings.value、galgame_library /
///     video_remote_subtitle / download_save_root(+history) / local_audio_db_path。
///  ② profile_settings 快照会把刚 rebase 好的路径整体退回旧值（切一次 Profile 就中招）。
///  ③ 新根落在旧根内部时，`startsWith(oldRoot)` 判据会把路径改写两遍 → 静默毁库。
///  ④ 改写必须在单事务里，中途失败整体回滚。
class _FakeAnkiRepository extends BaseAnkiRepository {
  AnkiSettings _settings = const AnkiSettings();

  @override
  Future<AnkiSettings> loadSettings() async => _settings;

  @override
  Future<void> saveSettings(AnkiSettings settings) async =>
      _settings = settings;

  @override
  Future<AnkiFetchResult> fetchConfiguration() => throw UnimplementedError();

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) => throw UnimplementedError();

  @override
  Future<bool> isDuplicate(String expression, String reading) async => false;

  @override
  Future<bool> createNoteType(AnkiNoteTypeTemplate template) =>
      throw UnimplementedError();

  @override
  Future<bool> createDeck(String name) => throw UnimplementedError();
}

void main() {
  late Directory tmp;
  late Directory oldDocs;
  late Directory oldSupport;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fushi_pathgap_');
    oldDocs = Directory(p.join(tmp.path, 'Documents'))
      ..createSync(recursive: true);
    oldSupport = Directory(p.join(tmp.path, 'support'))
      ..createSync(recursive: true);
  });

  tearDown(() {
    restoreEmptyTestStorageRoots();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String docs(List<String> segments) =>
      p.joinAll(<String>[oldDocs.path, ...segments]);

  /// 铺一份「每个漏项各有一条数据」的旧库。返回外部路径常量供断言复用。
  ///
  /// [registerRoots] 为 true（缺省）时按生产宿主的样子登记旧的 documents / support 根，
  /// 数据根内的值落 `fushi-root://`（迁移不改写、随根表解析）；false 时保持空根表，
  /// 全部值落 `fushi-ext:`，迁移逐值改写（④ 要验改写本身的事务性）。
  Future<void> seed(String dbDir, {bool registerRoots = true}) async {
    if (registerRoots) {
      registerTestStorageRoots(
        documents: oldDocs.path,
        support: oldSupport.path,
      );
    }
    for (final String rel in <String>[
      p.join('game_covers', 'g1.jpg'),
      p.join('video_covers', 'v1.jpg'),
      p.join('video_subtitles', 'ep01.ass'),
      p.join('fushi_books', 'Bk', 'cover.jpg'),
      p.join('anime_downloads', 'content', '.keep'),
      p.join('custom_fonts', 'a.ttf'),
    ]) {
      File(docs(<String>[rel]))
        ..createSync(recursive: true)
        ..writeAsStringSync('x');
    }
    // 偏好按 app 的登记表开库写：路径类键与生产一样落库内形态（逻辑路径文本）。
    final FushiDatabase db = FushiDatabase.forTestingDirectory(
      dbDir,
      hostContext: appPrefsTestHostContext(),
    );
    try {
      await db.upsertGalgame(
        GalgamesCompanion.insert(
          id: 'g1',
          name: 'Game One',
          exePath: rootRegistry.toStored(p.join('E:', 'Games', 'g1', 'g1.exe')),
          workdir: rootRegistry.toStored(p.join('E:', 'Games', 'g1')),
          addedAt: 1,
          coverPath: Value(
            rootRegistry.toStored(docs(<String>['game_covers', 'g1.jpg'])),
          ),
        ),
      );
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/V1',
          title: 'V1',
          videoPath: rootRegistry.toStored(p.join('E:', 'anime', 'V1.mkv')),
          coverPath: Value(
            rootRegistry.toStored(docs(<String>['video_covers', 'v1.jpg'])),
          ),
          subtitleSource: Value(docs(<String>['video_subtitles', 'ep01.ass'])),
        ),
      );
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'video/V2',
          title: 'V2',
          videoPath: rootRegistry.toStored(p.join('E:', 'anime', 'V2.mkv')),
          subtitleSource: const Value('off:'),
        ),
      );
      // F5b：副字幕源在 video_playback_settings（v183 由 video_books 并入）。V1 是数据根内
      // 外挂副本，V2 是 embedded: 哨兵。经类型化写口写（列转换器落库内形态，同生产）。
      await db.patchVideoPlaybackSettings(
        'video/V1',
        VideoPlaybackSettingsCompanion(
          secondarySubtitle: Value<String?>(
            docs(<String>['video_subtitles', 'ep01.sub.ass']),
          ),
          secondarySubtitleAt: const Value<int>(7),
        ),
      );
      await db.patchVideoPlaybackSettings(
        'video/V2',
        const VideoPlaybackSettingsCompanion(
          secondarySubtitle: Value<String?>('embedded:2'),
          secondarySubtitleAt: Value<int>(0),
        ),
      );
      // v106 AniDB 文件身份：一条数据根内（下载副本）、一条用户原位外部文件。
      await db.upsertAnidbFileIdentity(
        AnidbFileIdentitiesCompanion(
          ed2k: const Value('0123456789abcdef0123456789abcdef'),
          fileSize: const Value(1),
          anidbFileId: const Value(1),
          anidbAnimeId: const Value(2),
          anidbEpisodeId: const Value(3),
          filePath: Value(
            rootRegistry.toStored(
              docs(<String>['anime_downloads', 'content', 'ep.mkv']),
            ),
          ),
          resolvedAt: const Value(1),
          updatedAt: const Value(1),
        ),
      );
      await db.upsertAnidbFileIdentity(
        AnidbFileIdentitiesCompanion(
          ed2k: const Value('ffffffffffffffffffffffffffffffff'),
          fileSize: const Value(2),
          filePath: Value(
            rootRegistry.toStored(p.join('E:', 'anime', 'V2.mkv')),
          ),
          resolvedAt: const Value(1),
          updatedAt: const Value(1),
        ),
      );
      final int metadataWorkId = await db.upsertVideoMetadataWork(
        VideoMetadataWorksCompanion.insert(
          bookUid: const Value<String?>('video/V1'),
          mediaType: 'movie',
          title: 'V1',
          updatedAt: 1,
        ),
      );
      await db.upsertVideoMetadataExtra(
        VideoMetadataExtrasCompanion.insert(
          extraKey: 'local:video/V1',
          workId: metadataWorkId,
          bookUid: const Value<String?>('video/V1'),
          kind: 'extra',
          sourceKind: 'local',
          title: 'Local extra',
          thumbnailPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(
              docs(<String>['video_covers', 'v1.jpg']),
            ),
          ),
          updatedAt: 1,
        ),
      );
      await db.upsertMediaOpenHistory(
        MediaOpenHistoryCompanion(
          mediaType: const Value('reader_media_type'),
          mediaSource: const Value('reader_fushi'),
          mediaId: const Value('Bk'),
          snapshotJson: Value(
            jsonEncode(<String, Object?>{
              'title': 'Bk',
              'imageUrl': Uri.file(
                docs(<String>['fushi_books', 'Bk', 'cover.jpg']),
              ).toString(),
            }),
          ),
        ),
      );
      await db.upsertMediaOpenHistory(
        MediaOpenHistoryCompanion(
          mediaType: const Value('reader_media_type'),
          mediaSource: const Value('remote'),
          mediaId: const Value('Remote'),
          snapshotJson: Value(
            jsonEncode(<String, Object?>{
              'title': 'Remote',
              'imageUrl': 'https://example.com/cover.jpg',
            }),
          ),
        ),
      );
      await db.setPref(
        'galgame_library',
        jsonEncode(<Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'g1',
            'exePath': p.join('E:', 'Games', 'g1', 'g1.exe'),
            'coverPath': docs(<String>['game_covers', 'g1.jpg']),
          },
        ]),
      );
      await db.setPref(
        'video_remote_subtitle',
        jsonEncode(<String, String>{
          'remote/1#ep0': docs(<String>['video_subtitles', 'ep01.ass']),
          'remote/2#ep0': 'embedded:1',
          'remote/3#ep0': 'off:',
        }),
      );
      await db.setPref(
        'download_save_root',
        docs(<String>['anime_downloads', 'content']),
      );
      await db.setPref(
        'download_save_root_history',
        jsonEncode(<String>[
          docs(<String>['anime_downloads', 'content']),
          p.join('F:', 'downloads'),
        ]),
      );
      await db.setPref(
        'local_audio_db_path',
        p.join(dbDir, 'local_audio_1.db'),
      );
      await db.setPref('video_mpv_shader_dir', p.join('G:', 'mpv', 'shaders'));
      await db.setPref(
        'src:reader_fushi:font_catalog',
        jsonEncode(<String, dynamic>{
          'version': 1,
          'fonts': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'f1',
              'name': 'A',
              'path': docs(<String>['custom_fonts', 'a.ttf']),
            },
          ],
        }),
      );
    } finally {
      await db.close();
    }
  }

  /// 读回一份「路径快照」：所有被改写的字段的当前值，用来做等值断言与幂等断言。
  Future<Map<String, String?>> snapshot(String dbDir) async {
    final FushiDatabase db = FushiDatabase.forTestingDirectory(
      dbDir,
      hostContext: appPrefsTestHostContext(),
    );
    try {
      final Map<String, String?> out = <String, String?>{};
      final GalgameRow g = (await db.getAllGalgames()).single;
      out['galgames.coverPath'] = rootRegistry.resolveNullable(g.coverPath);
      out['galgames.exePath'] = rootRegistry.resolveNullable(g.exePath);
      for (final VideoBookRow v in await db.allVideoBooks()) {
        out['video.${v.bookUid}.cover'] = rootRegistry.resolveNullable(
          v.coverPath,
        );
        out['video.${v.bookUid}.sub'] = v.subtitleSource;
        out['video.${v.bookUid}.path'] = rootRegistry.resolveNullable(
          v.videoPath,
        );
      }
      for (final VideoPlaybackSettingsRow r
          in await db.select(db.videoPlaybackSettings).get()) {
        out['video.${r.videoUid}.sub2'] = r.secondarySubtitle;
        out['video.${r.videoUid}.sub2At'] = '${r.secondarySubtitleAt}';
      }
      for (final MediaOpenHistoryRow m in await db.getAllMediaOpenHistory()) {
        final Map<String, dynamic> snap =
            jsonDecode(m.snapshotJson) as Map<String, dynamic>;
        out['media.${m.mediaSource}/${m.mediaId}.image'] =
            snap['imageUrl'] as String?;
      }
      final List<QueryRow> extras = await db
          .customSelect(
            'SELECT extra_key, thumbnail_path FROM video_metadata_extras',
          )
          .get();
      for (final QueryRow row in extras) {
        out['extra.${row.read<String>('extra_key')}.thumbnail'] = _localPathOf(
          row.read<String?>('thumbnail_path'),
        );
      }
      final List<QueryRow> anidbFiles = await db
          .customSelect('SELECT ed2k, file_path FROM anidb_file_identities')
          .get();
      for (final QueryRow row in anidbFiles) {
        out['anidb.${row.read<String>('ed2k')}.path'] = _localPathOf(
          row.read<String?>('file_path'),
        );
      }
      // 偏好低层读口与 profile_settings 快照都是库内形态（路径类键是逻辑路径文本），
      // 断言本机路径经同一个读出换算（fixedPrefsCore）。
      final PrefsCore prefs = db.fixedPrefsCore(await db.getAllPrefs());
      for (final String key in <String>[
        'galgame_library',
        'video_remote_subtitle',
        'download_save_root',
        'download_save_root_history',
        'local_audio_db_path',
        'video_mpv_shader_dir',
        'src:reader_fushi:font_catalog',
      ]) {
        out['pref.$key'] = prefs.rawOf(key);
      }
      final List<QueryRow> rows = await db
          .customSelect(
            "SELECT key, value FROM profile_settings WHERE category = 'pref'",
          )
          .get();
      final PrefsCore profileView = db.fixedPrefsCore(<String, String>{
        for (final QueryRow r in rows)
          r.read<String>('key'): r.read<String>('value'),
      });
      for (final QueryRow r in rows) {
        final String key = r.read<String>('key');
        out['profile.$key'] = profileView.rawOf(key);
      }
      return out;
    } finally {
      await db.close();
    }
  }

  /// 断言快照里的每个数据根内路径都指向 [newDocs]，且外部路径纹丝不动。
  void expectRebasedOnto(Map<String, String?> snap, String newDocs) {
    String at(List<String> segments) =>
        p.joinAll(<String>[newDocs, ...segments]);

    expect(
      snap['galgames.coverPath'],
      equals(at(<String>['game_covers', 'g1.jpg'])),
    );
    expect(
      snap['galgames.exePath'],
      equals(p.join('E:', 'Games', 'g1', 'g1.exe')),
      reason: '外部游戏安装位置绝不能被改写',
    );
    expect(
      snap['video.video/V1.cover'],
      equals(at(<String>['video_covers', 'v1.jpg'])),
    );
    expect(
      snap['video.video/V1.sub'],
      equals(at(<String>['video_subtitles', 'ep01.ass'])),
    );
    expect(snap['video.video/V2.sub'], equals('off:'), reason: 'off: 哨兵必须原样保留');
    expect(
      snap['video.video/V1.sub2'],
      equals(at(<String>['video_subtitles', 'ep01.sub.ass'])),
      reason: 'video_playback_settings 里的外挂副字幕副本必须随数据根改写',
    );
    expect(snap['video.video/V1.sub2At'], equals('7'), reason: '改写路径不动 LWW 戳');
    expect(
      snap['video.video/V2.sub2'],
      equals('embedded:2'),
      reason: 'embedded: 哨兵必须原样保留',
    );
    expect(
      snap['video.video/V1.path'],
      equals(p.join('E:', 'anime', 'V1.mkv')),
      reason: '用户原位外部视频不该被改写',
    );
    expect(
      snap['extra.local:video/V1.thumbnail'],
      equals(at(<String>['video_covers', 'v1.jpg'])),
      reason: '本地视频附加内容复用的封面必须与 VideoBook.coverPath 同步重挂',
    );
    expect(
      snap['anidb.0123456789abcdef0123456789abcdef.path'],
      equals(at(<String>['anime_downloads', 'content', 'ep.mkv'])),
      reason: 'AniDB 文件身份的路径提示随数据根重挂，否则每个文件重算 ED2K',
    );
    expect(
      snap['anidb.ffffffffffffffffffffffffffffffff.path'],
      equals(p.join('E:', 'anime', 'V2.mkv')),
      reason: '用户原位外部视频的路径提示不该被改写',
    );
    expect(
      snap['media.reader_fushi/Bk.image'],
      equals(
        Uri.file(at(<String>['fushi_books', 'Bk', 'cover.jpg'])).toString(),
      ),
    );
    expect(
      snap['media.remote/Remote.image'],
      equals('https://example.com/cover.jpg'),
      reason: '远端 http 封面不是 file: URI，必须原样返回',
    );

    final List<dynamic> games =
        jsonDecode(snap['pref.galgame_library']!) as List<dynamic>;
    expect(
      (games.single as Map<String, dynamic>)['coverPath'],
      equals(at(<String>['game_covers', 'g1.jpg'])),
    );
    expect(
      (games.single as Map<String, dynamic>)['exePath'],
      equals(p.join('E:', 'Games', 'g1', 'g1.exe')),
    );

    final Map<String, dynamic> remote =
        jsonDecode(snap['pref.video_remote_subtitle']!) as Map<String, dynamic>;
    expect(
      remote['remote/1#ep0'],
      equals(at(<String>['video_subtitles', 'ep01.ass'])),
    );
    expect(remote['remote/2#ep0'], equals('embedded:1'));
    expect(remote['remote/3#ep0'], equals('off:'));

    expect(
      snap['pref.download_save_root'],
      equals(at(<String>['anime_downloads', 'content'])),
    );
    final List<dynamic> history =
        jsonDecode(snap['pref.download_save_root_history']!) as List<dynamic>;
    expect(history.first, equals(at(<String>['anime_downloads', 'content'])));
    expect(
      history.last,
      equals(p.join('F:', 'downloads')),
      reason: '外部盘的历史根不该被改写',
    );

    expect(
      snap['pref.video_mpv_shader_dir'],
      equals(p.join('G:', 'mpv', 'shaders')),
      reason: '用户外部 mpv 目录绝不能被改写',
    );

    final Map<String, dynamic> catalog =
        jsonDecode(snap['pref.src:reader_fushi:font_catalog']!)
            as Map<String, dynamic>;
    expect(
      (catalog['fonts'] as List<dynamic>).single['path'],
      equals(at(<String>['custom_fonts', 'a.ttf'])),
    );
  }

  test('① 迁移改写了全部漏项，外部路径纹丝不动', () async {
    await seed(oldSupport.path);
    final String newDataRoot = p.join(tmp.path, 'newroot');
    final List<String> prefWrites = <String>[];
    final (
      Directory newDocs,
      Directory newSupport,
    ) = await const DataRootMigrator().migrate(
      DataRootMigrationRequest(
        oldDocumentsRoot: oldDocs,
        oldSupportRoot: oldSupport,
        target: DataRootMigrationTarget.customRoot(newDataRoot),
        closeResources: () async {},
        commitLocation: (DataRootMigrationTarget t) async =>
            prefWrites.add(t.dataRootPrefValue!),
        documentsTopLevelIncludeNames: AppPaths.fushiOwnedDocumentsEntries,
      ),
    );
    expect(prefWrites, equals(<String>[newDataRoot]));
    // 模拟重启后宿主按新位置登记根。
    registerTestStorageRoots(documents: newDocs.path, support: newSupport.path);
    expectRebasedOnto(await snapshot(newSupport.path), newDocs.path);
  });

  test('② 迁移后「切 Profile」不会把路径退回旧值', () async {
    await seed(oldSupport.path);
    // 先造一个 Profile 并快照当前（旧根）prefs —— 这正是用户迁移前的真实状态。
    final FushiDatabase pre = FushiDatabase.forTestingDirectory(
      oldSupport.path,
      hostContext: appPrefsTestHostContext(),
    );
    late int profileId;
    try {
      final ProfileRepository repo = ProfileRepository(
        pre,
        _FakeAnkiRepository(),
      );
      profileId = await repo.createProfile('P1');
      await repo.snapshotCurrentSettings(profileId);
      // 前提：快照里确实存着旧根绝对路径。用 video_remote_subtitle（会进快照）；
      // download_save_root* 被 ProfileKeys.isExcludedPref 挡在快照外（设备本地键），
      // 所以它们只需改 preferences，不会被切 Profile 写回——这一点一并钉死。
      final List<QueryRow> rows = await pre
          .customSelect(
            "SELECT key, value FROM profile_settings WHERE category = 'pref' "
            "AND key IN ('video_remote_subtitle', 'src:reader_fushi:font_catalog', "
            "'download_save_root')",
          )
          .get();
      final Map<String, String> snapshotted = <String, String>{
        for (final QueryRow r in rows)
          r.read<String>('key'): r.read<String>('value'),
      };
      expect(
        snapshotted.keys.toSet(),
        equals(<String>{
          'video_remote_subtitle',
          'src:reader_fushi:font_catalog',
        }),
        reason: 'download_save_root 是设备本地键，按设计不进 Profile 快照',
      );
      expect(
        jsonDecode(
          pre.localPrefValue(
            'video_remote_subtitle',
            snapshotted['video_remote_subtitle']!,
          ),
        )['remote/1#ep0'],
        equals(docs(<String>['video_subtitles', 'ep01.ass'])),
        reason: '前提：快照里确实存着旧根绝对路径',
      );
    } finally {
      await pre.close();
    }

    final String newDataRoot = p.join(tmp.path, 'newroot');
    final (
      Directory newDocs,
      Directory newSupport,
    ) = await const DataRootMigrator().migrate(
      DataRootMigrationRequest(
        oldDocumentsRoot: oldDocs,
        oldSupportRoot: oldSupport,
        target: DataRootMigrationTarget.customRoot(newDataRoot),
        closeResources: () async {},
        commitLocation: (DataRootMigrationTarget t) async {},
        documentsTopLevelIncludeNames: AppPaths.fushiOwnedDocumentsEntries,
      ),
    );

    // 真正走一次 applyProfile（= 用户切 Profile），再看 live prefs 有没有被写回旧根。
    // 先模拟重启后宿主按新位置登记根。
    registerTestStorageRoots(documents: newDocs.path, support: newSupport.path);
    final FushiDatabase post = FushiDatabase.forTestingDirectory(
      newSupport.path,
      hostContext: appPrefsTestHostContext(),
    );
    try {
      final ProfileRepository repo = ProfileRepository(
        post,
        _FakeAnkiRepository(),
      );
      await repo.applyProfile(profileId);
      final PrefsCore prefs = post.fixedPrefsCore(await post.getAllPrefs());
      expect(
        prefs.rawOf('download_save_root'),
        equals(p.join(newDocs.path, 'anime_downloads', 'content')),
        reason: '设备本地键不进快照，切 Profile 后仍是迁移后的新值',
      );
      expect(
        (jsonDecode(prefs.rawOf('src:reader_fushi:font_catalog')!)
            as Map<String, dynamic>)['fonts'][0]['path'],
        equals(p.join(newDocs.path, 'custom_fonts', 'a.ttf')),
      );
      expect(
        jsonDecode(prefs.rawOf('video_remote_subtitle')!)['remote/1#ep0'],
        equals(p.join(newDocs.path, 'video_subtitles', 'ep01.ass')),
        reason:
            'BUG-1174 ②：切 Profile 把 profile_settings 快照原样写回 preferences，'
            '快照没被 rebase 的话刚迁好的路径会整体回滚到旧根——迁移当天一切正常，'
            '几天后用户切一次 Profile 才突然坏，极难归因',
      );
      expect(
        jsonDecode(prefs.rawOf('galgame_library')!).single['coverPath'],
        equals(p.join(newDocs.path, 'game_covers', 'g1.jpg')),
      );
    } finally {
      await post.close();
    }
  });

  test('③ 新根落在旧根内部时，同一改写连跑两次是 no-op（不会 Hibiki/data/Hibiki/data）', () async {
    await seed(oldSupport.path);
    // 正是 BUG-1115 的形态：newDocs 就在 oldDocs 里面。旧的 startsWith(oldRoot) 判据
    // 会把已改写过的路径再改一遍，产出 .../Hibiki/data/Hibiki/data/...，静默毁全库。
    final String newDocs = p.joinAll(<String>[
      oldDocs.path,
      ...AppPaths.defaultDocumentsChildSegments,
    ]);
    // 每遍都按「迁移前」的根表跑改写，跑完按新位置登记根（模拟重启）再快照。
    Future<void> runOnce() async {
      registerTestStorageRoots(
        documents: oldDocs.path,
        support: oldSupport.path,
      );
      await const DataRootMigrator().rebaseDatabasePathsForTesting(
        dbDirectory: oldSupport.path,
        oldDocumentsRoot: oldDocs.path,
        newDocumentsRoot: newDocs,
        newSupportRoot: oldSupport.path,
        documentsScopeEntries: AppPaths.fushiOwnedDocumentsEntries,
      );
      registerTestStorageRoots(documents: newDocs, support: oldSupport.path);
    }

    await runOnce();
    final Map<String, String?> first = await snapshot(oldSupport.path);
    expectRebasedOnto(first, newDocs);

    await runOnce();
    final Map<String, String?> second = await snapshot(oldSupport.path);
    expect(second, equals(first), reason: '第二遍必须是逐字节 no-op');
    expectRebasedOnto(second, newDocs);

    // 显式钉死「双重嵌套」这个具体症状。
    final String doubled = p.joinAll(<String>[
      newDocs,
      ...AppPaths.defaultDocumentsChildSegments,
    ]);
    for (final MapEntry<String, String?> e in second.entries) {
      expect(e.value ?? '', isNot(contains(doubled)), reason: e.key);
    }
  });

  test('v145：数据根内的曲目随根搬家、路径键不变；音乐来源的 owner 与「不再登记」不受影响', () async {
    // 生产宿主开库前按当前根登记根注册表：数据根内的曲目落 `fushi-root://documents/…`。
    registerTestStorageRoots(documents: oldDocs.path, support: oldSupport.path);
    final FushiDatabase db = FushiDatabase.forTestingDirectory(oldSupport.path);
    final int video = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'V',
        mediaKind: 'video',
        rootPath: 'E:/Anime',
        createdAt: 1,
      ),
    );
    final int auto = await db.insertMediaSource(
      MediaSourcesCompanion.insert(
        label: 'M',
        mediaKind: 'music',
        rootPath: 'E:/Anime/Drama',
        createdAt: 1,
        autoOwnerSourceId: Value<int?>(video),
      ),
    );
    await db.addMusicAutoSourceDismissal(video, 'E:/Anime/Other');
    final String oldTrack = p.join(oldDocs.path, 'audio_cd', 'Disc', '01.flac');
    await db.writeMusicScanBatch(
      MusicScanBatchWrite(
        tracks: <MusicTracksCompanion>[
          MusicTracksCompanion.insert(
            trackUid: 'cd1',
            path: rootRegistry.toStored(oldTrack),
            title: 'cd1',
            fileMtimeAt: 1,
            fileSize: 1,
            addedAt: 1,
          ),
        ],
        albums: const <MusicAlbumsCompanion>[],
        artists: const <MusicArtistsCompanion>[],
        credits: const <MusicTrackCreditsCompanion>[],
      ),
    );
    final String keyBefore =
        (await db.select(db.musicTracks).getSingle()).pathKey!;
    await db.close();

    final String newDocs = p.join(tmp.path, 'NewDocs');
    await const DataRootMigrator().rebaseDatabasePathsForTesting(
      dbDirectory: oldSupport.path,
      oldDocumentsRoot: oldDocs.path,
      newDocumentsRoot: newDocs,
      newSupportRoot: oldSupport.path,
      documentsScopeEntries: AppPaths.fushiOwnedDocumentsEntries,
    );
    // 重启后宿主按新位置登记根。
    registerTestStorageRoots(documents: newDocs, support: oldSupport.path);

    final FushiDatabase post = FushiDatabase.forTestingDirectory(
      oldSupport.path,
    );
    try {
      final MusicTrackRow t =
          (await post.select(post.musicTracks).get()).single;
      final String newTrack = p.join(newDocs, 'audio_cd', 'Disc', '01.flac');
      expect(rootRegistry.tryResolve(t.path), newTrack);
      // 比较键按逻辑路径算（BUG-5806）：根搬了家，键与搬家前同一个。
      expect(t.pathKey, musicTrackStoredPathKey(t.path));
      expect(t.pathKey, keyBefore);
      expect((await post.getMediaSourceById(auto))!.autoOwnerSourceId, video);
      expect(await post.musicAutoSourceDismissalsOf(video), <String>[
        'E:/Anime/Other',
      ]);
    } finally {
      await post.close();
    }
  });

  test('③b 作用域谓词：首段不在白名单里的路径不参与改写', () {
    final DocumentsPathRebaser rebaser = DocumentsPathRebaser(
      oldRoot: '/home/u/Documents',
      newRoot: '/home/u/Documents/Hibiki/data',
      scopeTopLevelNames: AppPaths.fushiOwnedDocumentsEntries,
      storedRoot: StorageRootId.documents,
    );
    expect(
      rebaser.rebase('/home/u/Documents/audiobooks/a.mp3'),
      equals('/home/u/Documents/Hibiki/data/audiobooks/a.mp3'),
    );
    // 已改写过的路径：首段是 Hibiki（不在白名单）→ 原样返回 = 幂等。
    expect(
      rebaser.rebase('/home/u/Documents/Hibiki/data/audiobooks/a.mp3'),
      equals('/home/u/Documents/Hibiki/data/audiobooks/a.mp3'),
    );
    // 用户自己的文件：不搬也不改。
    expect(
      rebaser.rebase('/home/u/Documents/thesis.docx'),
      equals('/home/u/Documents/thesis.docx'),
    );
    // 白名单项的前缀撞名不算命中（边界必须是分隔符）。
    expect(
      rebaser.rebase('/home/u/Documents/videos_backup/x.mkv'),
      equals('/home/u/Documents/videos_backup/x.mkv'),
    );
    // 大小写不敏感：hibikiExport 在 Windows 上会被搬走，路径必须一起改。
    expect(
      rebaser.rebase('/home/u/Documents/HibikiExport/card.jpg'),
      equals('/home/u/Documents/Hibiki/data/HibikiExport/card.jpg'),
    );
    // 根本体本身。
    expect(
      rebaser.rebase('/home/u/Documents'),
      equals('/home/u/Documents/Hibiki/data'),
    );
  });

  test('③c 整树搬移（无白名单）仍改写全部子路径', () {
    final DocumentsPathRebaser rebaser = DocumentsPathRebaser(
      oldRoot: '/old/documents',
      newRoot: '/new/documents',
      scopeTopLevelNames: null,
      storedRoot: StorageRootId.documents,
    );
    expect(
      rebaser.rebase('/old/documents/anything/deep/x'),
      equals('/new/documents/anything/deep/x'),
    );
    expect(rebaser.rebase('/elsewhere/x'), equals('/elsewhere/x'));
  });

  test('④ 改写中途失败：整段回滚，不留半改状态', () async {
    // 空根表：值全是 `fushi-ext:`，改写真的会逐值改，回滚才有东西可验。
    await seed(oldSupport.path, registerRoots: false);
    final Map<String, String?> before = await snapshot(oldSupport.path);
    DataRootMigrator.debugFailMidRebase = true;
    try {
      await expectLater(
        const DataRootMigrator().rebaseDatabasePathsForTesting(
          dbDirectory: oldSupport.path,
          oldDocumentsRoot: oldDocs.path,
          newDocumentsRoot: p.join(tmp.path, 'newroot', 'documents'),
          newSupportRoot: oldSupport.path,
          documentsScopeEntries: AppPaths.fushiOwnedDocumentsEntries,
        ),
        throwsA(isA<StateError>()),
      );
    } finally {
      DataRootMigrator.debugFailMidRebase = false;
    }
    expect(
      await snapshot(oldSupport.path),
      equals(before),
      reason:
          'BUG-1174 ④：改写必须在单事务里，中途失败整体回滚。逐行 UPDATE 的旧写法'
          '会留下「一半指新根、一半指旧根」的库，而外层回滚只搬文件、救不了半改的 DB',
    );
  });
}

/// 裸 SQL 读到的整值路径列是库内文本（逻辑路径）；换成本机路径再断言。
String? _localPathOf(String? stored) =>
    stored == null ? null : rootRegistry.resolve(StoredPath.parse(stored));
