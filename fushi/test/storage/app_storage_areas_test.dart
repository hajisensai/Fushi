import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        ManagedArea,
        ManagedAreaTable,
        fushiDatabaseFileName,
        kDatabaseOpenLockFileName,
        kRestorePointsDirName,
        managedLedgerAreaIds;
import 'package:fushi/src/storage/export_directory.dart'
    show kLegacyExportDirectoryName;

/// D1：受管存储区域登记表替掉了 `AppPaths.fushiOwnedDocumentsEntries` /
/// `libraryEvidenceIgnoredEntries` / 存储页 `kStorageCategoryDocumentsChildren` 三份手写
/// 清单。磁盘目录名是冻结的持久化名（改名 = 老用户的数据留在旧位置），这里把切换前那三份
/// 清单的内容原样钉住：登记表派生出来的东西必须与它们逐项一致，改动磁盘布局必须同时改这里
/// 并带搬迁。
void main() {
  test('登记表在 app 进程里构造得出来（唯一性 / 可删性约束全过）', () {
    expect(kAppStorageAreas.areas, isNotEmpty);
  });

  test('数据根迁移白名单与切换前的手写清单逐项一致', () {
    expect(AppPaths.fushiOwnedDocumentsEntries, <String>{
      'audiobooks',
      'fushi_books',
      kLegacyBooksDirectoryName,
      'video_covers',
      'game_covers',
      'music_covers',
      'video_subtitles',
      'mpv_shaders',
      'mpv_scripts',
      'remote_videos',
      'videos',
      'anime_downloads',
      'custom_fonts',
      'fushiExport',
      kLegacyExportDirectoryName,
      'browser',
      'thumbnails',
      'dictionaryResources',
      'dictionaryImportWorkingDirectory',
      'webArchive',
      'recommended_pack',
      'onboarding_tutorial',
      'manual_torrents',
      'card_source_drafts',
      'srs_profile_backups',
      'audio_cd',
      'music_downloads',
      'srs_backups',
      'inbox_imports',
      'web_adblock',
    });
  });

  // 书库根里 app 自己的记账物（书库消失哨兵、覆盖导入的同级暂存目录）登记成了区域，
  // 但数据根迁移搬哪些东西不许变：共享 Documents 根的白名单迁移从来不带它们。上面那条
  // 钉的是白名单与登记它们之前逐项相同；这里钉它们确实登记了、且靠显式属性留在旧根
  // （不是靠「没登记所以不在白名单里」）。
  test('书库哨兵与覆盖导入暂存目录登记在 documents 根，声明不随数据根迁移', () {
    final Map<String, StorageArea> stayBehind = <String, StorageArea>{
      for (final StorageArea a in kAppStorageAreas.under(
        StorageRootId.documents,
      ))
        if (a.staysBehindOnDataRootMove) a.relativePath: a,
    };
    expect(stayBehind.keys.toSet(), <String>{
      '.fushi_library_sentinel',
      '.fushi_library_sentinel.tmp',
      'fushi_books.import-tmp',
      'fushi_books.import-old',
      'audiobooks.import-tmp',
      'audiobooks.import-old',
      'custom_fonts.import-tmp',
      'custom_fonts.import-old',
      'videos.import-tmp',
      'videos.import-old',
      'game_covers.import-tmp',
      'game_covers.import-old',
    });
    for (final StorageArea a in stayBehind.values) {
      expect(a.migratesWithDataRoot, isFalse, reason: a.id);
      expect(a.countsAsLibraryEvidence, isFalse, reason: a.id);
      expect(a.entryDeletability, StorageEntryDeletability.no, reason: a.id);
      expect(
        AppPaths.fushiOwnedDocumentsEntries,
        isNot(contains(a.relativePath)),
        reason: a.id,
      );
    }
    // 白名单 = documents 根下全部顶层名去掉这些：没有第三种「在根下却不知道搬不搬」。
    expect(
      AppPaths.fushiOwnedDocumentsEntries,
      kAppStorageAreas
          .topLevelNamesUnder(StorageRootId.documents)
          .difference(stayBehind.keys.toSet()),
    );
    expect(AppPaths.libraryRootBookkeepingNames, stayBehind.keys.toSet());
    // 存储页：哨兵归「数据库与内部数据」，暂存目录跟着目标的类目。
    expect(AppStorageArea.librarySentinel.category, StorageCategoryId.database);
    for (final StorageArea target in kTreeImportTargetAreas) {
      for (final TreeImportStagingArea a in TreeImportStagingArea.allOf(
        target,
      )) {
        expect(kAppStorageAreas.areas, contains(a), reason: a.id);
        expect(a.category, target.category, reason: a.id);
      }
    }
  });

  test('覆盖导入的目标区域（暂存目录从它派生）', () {
    expect(kTreeImportTargetAreas, <StorageArea>[
      EngineStorageArea.epubBooks,
      EngineStorageArea.audiobooks,
      AppStorageArea.customFonts,
      AppStorageArea.restoredVideos,
      AppStorageArea.gameCovers,
      EngineStorageArea.srsMedia,
    ]);
  });

  test('刻意不随数据根走的导出物（video_clips）登记在用户导出根下', () {
    expect(AppStorageArea.videoClips.root, StorageRootId.userExports);
    expect(AppStorageArea.videoClips.migratesWithDataRoot, isFalse);
    expect(AppPaths.fushiOwnedDocumentsEntries, isNot(contains('video_clips')));
  });

  test('书库证据豁免与切换前一致', () {
    expect(AppPaths.libraryEvidenceIgnoredEntries, <String>{
      'fushiExport',
      kLegacyExportDirectoryName,
      'dictionaryImportWorkingDirectory',
      'recommended_pack',
      'onboarding_tutorial',
      // 过滤规则缺了重新下，只有它不说明这里是书库。
      'web_adblock',
    });
    expect(
      AppPaths.fushiOwnedDocumentsEntries.containsAll(
        AppPaths.libraryEvidenceIgnoredEntries,
      ),
      isTrue,
    );
    // 书库根里的记账物不在白名单里（探测不看它们），也就不在这份豁免里。
    expect(
      AppPaths.libraryEvidenceIgnoredEntries.intersection(
        AppPaths.libraryRootBookkeepingNames,
      ),
      isEmpty,
    );
  });

  test('按文件名认书库内容时排除的名字：占位、半截复制、书库根里的记账物', () {
    expect(AppPaths.isLibraryEvidenceFileName('.nomedia'), isFalse);
    expect(AppPaths.isLibraryEvidenceFileName('a.mp3.fushi-part'), isFalse);
    expect(
      AppPaths.isLibraryEvidenceFileName('.fushi_library_sentinel'),
      isFalse,
    );
    expect(
      AppPaths.isLibraryEvidenceFileName('.fushi_library_sentinel.tmp'),
      isFalse,
    );
    for (final String name in AppPaths.libraryRootBookkeepingNames) {
      expect(AppPaths.isLibraryEvidenceFileName(name), isFalse, reason: name);
    }
    // 白名单里「目录不算证据」的那几项只是目录名，同名的文件照样是书库内容。
    for (final String name in AppPaths.fushiOwnedDocumentsEntries) {
      expect(AppPaths.isLibraryEvidenceFileName(name), isTrue, reason: name);
    }
    expect(AppPaths.isLibraryEvidenceFileName('book.epub'), isTrue);
  });

  test('documents 根下的存储类目归属与切换前一致', () {
    final Map<StorageCategoryId, Set<String>> byCategory =
        <StorageCategoryId, Set<String>>{
          for (final StorageCategoryId id in StorageCategoryId.values)
            id: <String>{
              for (final StorageArea a in kAppStorageAreas.inCategory(
                id,
                StorageRootId.documents,
              ))
                // 书库根里的记账物（哨兵、覆盖导入暂存目录）是这之后登记的，类目见上面
                // 「书库哨兵与覆盖导入暂存目录…」那条。
                if (a.migratesWithDataRoot) ...a.topLevelNames,
            },
        }..removeWhere((StorageCategoryId _, Set<String> v) => v.isEmpty);
    expect(byCategory, <StorageCategoryId, Set<String>>{
      StorageCategoryId.books: <String>{
        'fushi_books',
        kLegacyBooksDirectoryName,
        'audiobooks',
      },
      StorageCategoryId.dictionaries: <String>{
        'dictionaryResources',
        'dictionaryImportWorkingDirectory',
        'recommended_pack',
      },
      StorageCategoryId.videoDownloads: <String>{
        'remote_videos',
        'anime_downloads',
        'videos',
        'manual_torrents',
        'audio_cd',
        'music_downloads',
        'inbox_imports',
      },
      StorageCategoryId.covers: <String>{
        'video_covers',
        'game_covers',
        'music_covers',
        'thumbnails',
      },
      StorageCategoryId.subtitles: <String>{'video_subtitles'},
      StorageCategoryId.shaders: <String>{'mpv_shaders', 'mpv_scripts'},
      StorageCategoryId.customFonts: <String>{'custom_fonts'},
      StorageCategoryId.web: <String>{'webArchive', 'browser', 'web_adblock'},
      StorageCategoryId.exports: <String>{
        'fushiExport',
        kLegacyExportDirectoryName,
        'card_source_drafts',
      },
      StorageCategoryId.database: <String>{
        'onboarding_tutorial',
        'srs_backups',
        'srs_profile_backups',
      },
    });
  });

  // 逐项冻结：一个区域换类目 / 换可删性就是存储页的用户可见变化（挪类目、冒出或
  // 消失一个删除按钮），必须是有意为之。拍板台 design-arch-b1-storage-areas。
  Map<String, (StorageCategoryId, StorageEntryDeletability)> under(
    StorageRootId root,
  ) => <String, (StorageCategoryId, StorageEntryDeletability)>{
    for (final StorageArea a in kAppStorageAreas.under(root))
      a.relativePath: (a.category, a.entryDeletability),
  };

  test('support 根下每个区域的类目与区域级可删性', () {
    expect(under(StorageRootId.support), <
      String,
      (StorageCategoryId, StorageEntryDeletability)
    >{
      'imported_videos': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'asr_jobs': (
        StorageCategoryId.subtitleJobs,
        StorageEntryDeletability.confirm,
      ),
      'ocr_models': (
        StorageCategoryId.ocrModels,
        StorageEntryDeletability.confirm,
      ),
      'aacs': (StorageCategoryId.database, StorageEntryDeletability.no),
      'video_metadata': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'anidb_anime': (StorageCategoryId.database, StorageEntryDeletability.no),
      'video_scrape_sweep_ledger.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 改下载根搬内容的进行中记录（启动恢复靠它判提交没提交，删了就认不出半截搬移）。
      'download_root_move.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'data_root_identity': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 删 Profile 的离开通知记账（发件箱 + 已读集合），删了就丢提醒。
      'srs_departures.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'srs_rwkv': (StorageCategoryId.models, StorageEntryDeletability.no),
      'gpt_sovits': (StorageCategoryId.models, StorageEntryDeletability.no),
      'irodori_tts': (StorageCategoryId.models, StorageEntryDeletability.no),
      'tts_engines': (StorageCategoryId.models, StorageEntryDeletability.no),
      'srs_media': (StorageCategoryId.database, StorageEntryDeletability.no),
      'pending_mine_queue': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'epub_image_index': (
        StorageCategoryId.cache,
        StorageEntryDeletability.no,
      ),
      'srs_backups': (StorageCategoryId.database, StorageEntryDeletability.no),
      'combo_migration_backups': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'dictionary_script_storage': (
        StorageCategoryId.dictionaries,
        StorageEntryDeletability.no,
      ),
      'sync-data': (StorageCategoryId.database, StorageEntryDeletability.no),
      'backups': (StorageCategoryId.database, StorageEntryDeletability.no),
      'gpu_runtime': (StorageCategoryId.models, StorageEntryDeletability.no),
      'asr_models': (StorageCategoryId.models, StorageEntryDeletability.no),
      'asr_runtimes': (StorageCategoryId.models, StorageEntryDeletability.no),
      'manga_upscale_models': (
        StorageCategoryId.models,
        StorageEntryDeletability.no,
      ),
      // 汉字笔顺数据（KanjiVG）：删除走外观页「笔顺数据」行。
      'kanji_strokes': (StorageCategoryId.models, StorageEntryDeletability.no),
      'music_analysis_models': (
        StorageCategoryId.models,
        StorageEntryDeletability.no,
      ),
      'manga_panel_detector': (
        StorageCategoryId.models,
        StorageEntryDeletability.no,
      ),
      'tts_cache': (StorageCategoryId.cache, StorageEntryDeletability.no),
      'tts_cast': (StorageCategoryId.database, StorageEntryDeletability.no),
      'tts_render': (StorageCategoryId.database, StorageEntryDeletability.no),
      'srs_card_loopback_port': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'srs_donation_pending': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'setting-map.tsv': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'private-fingerprint.key': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'tts_render_jobs.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'tts_voice_packs.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'tts_reference_audio': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'manga_audio': (StorageCategoryId.database, StorageEntryDeletability.no),
      'audiobook_package': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'remote_book_undo': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'manga_drama': (StorageCategoryId.database, StorageEntryDeletability.no),
      'audiobook_transcribe_jobs.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'feedback': (StorageCategoryId.database, StorageEntryDeletability.no),
      'leaderboard': (StorageCategoryId.database, StorageEntryDeletability.no),
      'gal_lookup_calibration': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'galgame': (StorageCategoryId.database, StorageEntryDeletability.no),
      'mihon': (StorageCategoryId.database, StorageEntryDeletability.no),
      'mihon_anime': (StorageCategoryId.database, StorageEntryDeletability.no),
      'lnreader': (StorageCategoryId.database, StorageEntryDeletability.no),
      'aidoku': (StorageCategoryId.database, StorageEntryDeletability.no),
      'web_comic': (StorageCategoryId.database, StorageEntryDeletability.no),
      'kavita_manga': (StorageCategoryId.database, StorageEntryDeletability.no),
      'interconnect_manga': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'music_plugins': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'tracking_plugins': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'music_visualizer_ai_themes': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'subtitle_catalogs': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'subtitle_fill': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'host_jobs': (StorageCategoryId.database, StorageEntryDeletability.no),
      'manga_ocr_jobs': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'remote_lookup_audio_cache': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'sync_cache': (StorageCategoryId.database, StorageEntryDeletability.no),
      'corpus': (StorageCategoryId.database, StorageEntryDeletability.no),
      'anki_sync': (StorageCategoryId.database, StorageEntryDeletability.no),
      'video_mine_queue': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'page_backdrop': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 备份导入放在主库旁边的固定名伴生文件：全部「数据库 · 只读」（与登记前没人
      // 认领时的归类一致；到期可删的快照由 DatabaseSnapshotsOwner 认领）。
      for (final String name in const <String>[
        'fushi.db.sync-preserve.json',
        'fushi.db.pre-restore.bak',
        'fushi.db.pre-overwrite.bak',
        'fushi.db.overwrite-snapshot-notice',
        'fushi.db.overwrite-snapshot-created',
        'fushi.db.merge-preserve.json',
        'fushi.db.pre-merge.bak',
        'fushi.db.merge-src',
        'fushi.db.merge-src-srs',
        'fushi.db.merge-preview-src',
        'fushi.db.restore-src',
        'fushi.db.restore-local',
        'fushi.db.restore-point-src',
        '.restore_point_download',
        'fushi.db.restore-probe',
        'fushi.db.merge-src.probe',
        'srs.db.restore-new',
        'srs.db.restore-new-unapplied',
        'srs-restore-staged',
      ])
        name: (StorageCategoryId.database, StorageEntryDeletability.no),
      'card_source_relocation_v1.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'asr_models.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'youtube_stream_cache.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'library_content_audit.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'library_content_audit.json.tmp': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'library_sentinel.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'library_sentinel.json.tmp': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 复习媒体的覆盖导入暂存目录（目标在 support 根，跟着所在的根走）。
      'srs_media.import-tmp': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'srs_media.import-old': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'android_library_location.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      fushiDatabaseFileName: (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 主库与复习库的还原点（回滚 / 保留策略归还原点自己的流程，存储页只读）。
      kRestorePointsDirName: (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 复习库（当前协议 4 的库与封存的协议 3 库）。
      'srs4.db': (StorageCategoryId.database, StorageEntryDeletability.no),
      'srs.db': (StorageCategoryId.database, StorageEntryDeletability.no),
      'local_audio_migration.lock': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 开库 / 换库锁（fushi_core `database_swap.dart`）。
      kDatabaseOpenLockFileName: (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 互联 host 的子系统（两个宿主都有，声明在引擎，这里是 app 上的落点）。
      'sync-tls': (StorageCategoryId.database, StorageEntryDeletability.no),
      'video_fingerprints.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 本地音频库（两个宿主同一落点，引擎声明）。
      'local_audio.import-tmp': (
        EngineStorageArea.localAudioLibraries.category,
        StorageEntryDeletability.no,
      ),
      'local_audio': (
        StorageCategoryId.dictionaries,
        StorageEntryDeletability.no,
      ),
      // 请求在跑时占着：归缓存类目，但不进一键清缓存。
      'screen_ocr': (StorageCategoryId.cache, StorageEntryDeletability.no),
    });
  });

  test('嵌在别的区域里面的区域：根下那一项有顶层区域认领，类目一致', () {
    // 存储页 / 数据根迁移按根下的直接子项记账，嵌套区域不另外出一项；它在登记表里是
    // 为了让取路径的代码有登记可依。根下那一项必须已经归一个顶层区域，且类目相同
    // （否则同一批字节会被两个类目各说一遍）。
    final List<StorageArea> nested = <StorageArea>[
      for (final StorageArea a in kAppStorageAreas.areas)
        if (!a.isTopLevel) a,
    ];
    expect(
      <String>{for (final StorageArea a in nested) a.relativePath},
      <String>{'anime_downloads/content', 'anime_downloads/resume'},
    );
    for (final StorageArea a in nested) {
      final List<StorageArea> owners = <StorageArea>[
        for (final StorageArea o in kAppStorageAreas.under(a.root))
          if (o.isTopLevel &&
              o.topLevelNames.toSet().containsAll(a.topLevelNames))
            o,
      ];
      expect(owners, hasLength(1), reason: a.id);
      expect(owners.single.category, a.category, reason: a.id);
      expect(a.entryDeletability, StorageEntryDeletability.no, reason: a.id);
    }
  });

  test('平台 support 目录下每个区域的类目与区域级可删性', () {
    expect(under(StorageRootId.platformSupport), <
      String,
      (StorageCategoryId, StorageEntryDeletability)
    >{
      // 数据根搬移的账本：断电后靠它恢复，不给删。
      'data_root_move.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'camera': (StorageCategoryId.cache, StorageEntryDeletability.no),
      'copyCrop': (StorageCategoryId.cache, StorageEntryDeletability.confirm),
      'crop': (StorageCategoryId.cache, StorageEntryDeletability.confirm),
      'audioRecorder': (StorageCategoryId.cache, StorageEntryDeletability.no),
      'imagePicker': (StorageCategoryId.cache, StorageEntryDeletability.no),
      'visualizer_assets': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'music_lyrics_backdrop': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'widget_covers': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'anki_mined_expression_cache': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'voice_hook_runtime': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'logs': (StorageCategoryId.database, StorageEntryDeletability.no),
      'fushi-browser-extension': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      // 扩展的 .crx 导出与它的签名钥匙（钥匙删了扩展 ID 就变，更新装不上去）。
      'fushi-browser-extension.crx': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'browser_extension_crx.key': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'srs_starter_packs': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'shared_preferences.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'ankimobile_imported_expressions.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'window_icons': (StorageCategoryId.database, StorageEntryDeletability.no),
      // 桌面 / 开始菜单的 .lnk 按绝对路径指着它。
      'shortcut_icons': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'audio_recorder': (StorageCategoryId.cache, StorageEntryDeletability.no),
      // 插件直接写在平台目录里的：加密存储与图片缓存索引。
      'flutter_secure_storage.dat': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'libCachedImageData.json': (
        StorageCategoryId.database,
        StorageEntryDeletability.no,
      ),
      'platform_fixed_restore': (
        StorageCategoryId.cache,
        StorageEntryDeletability.no,
      ),
      // 下载到一半的安装包：安装交接时还要用，不进一键清缓存。
      'updates': (StorageCategoryId.cache, StorageEntryDeletability.no),
    });
  });

  test('缓存根下登记的区域都是纯缓存', () {
    expect(under(StorageRootId.appCache), <
      String,
      (StorageCategoryId, StorageEntryDeletability)
    >{
      'manga_upscale': (
        StorageCategoryId.cache,
        StorageEntryDeletability.cacheBulk,
      ),
      'manga_annotation_pages': (
        StorageCategoryId.cache,
        StorageEntryDeletability.cacheBulk,
      ),
      'music_analysis': (
        StorageCategoryId.cache,
        StorageEntryDeletability.cacheBulk,
      ),
      'fushidicts': (
        StorageCategoryId.cache,
        StorageEntryDeletability.cacheBulk,
      ),
      'updates': (StorageCategoryId.cache, StorageEntryDeletability.cacheBulk),
      'music': (StorageCategoryId.cache, StorageEntryDeletability.cacheBulk),
      'remote_video_lists': (
        StorageCategoryId.cache,
        StorageEntryDeletability.cacheBulk,
      ),
      'fushi_sync_obf': (
        StorageCategoryId.cache,
        StorageEntryDeletability.cacheBulk,
      ),
      'content_hash_cache.json': (
        StorageCategoryId.cache,
        StorageEntryDeletability.cacheBulk,
      ),
    });
    expect(
      under(StorageRootId.temp),
      <String, (StorageCategoryId, StorageEntryDeletability)>{
        'fushi_mining_tts': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'fushi_lookup_tts': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'fushi_srs_tts': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'fushi_timing_audio': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'music_embedded_cover': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'music_device_catalog': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'widget_now_playing': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'fushi_share': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'srs_write_relay': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'srs_remote_media': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'fushi_webview_body': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'import_staging': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'manga_stream_cache': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'hibiki_remote_audiobooks': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'hibiki_remote_books': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'clipboard_image': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'remote_cover_cache': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
        'fushi_graphic_sub_tracks': (
          StorageCategoryId.cache,
          StorageEntryDeletability.cacheBulk,
        ),
      },
    );
  });

  test('区域级可删的只有这些（其余一律只读，条目级放开由所有者认领）', () {
    final Set<String> deletable = <String>{
      for (final StorageArea a in kAppStorageAreas.areas)
        if (a.entryDeletability != StorageEntryDeletability.no) a.relativePath,
    };
    expect(deletable, <String>{
      'browser',
      'webArchive',
      'fushiExport',
      'card_source_drafts',
      'ocr_models',
      'asr_jobs',
      // 旧版裁剪暂存的残留：已经没人写、没人拿着。
      'copyCrop',
      'crop',
      // 缓存 / 临时根整根都是缓存：登记只是给目录一个名字，可删性与登记前
      // （没登记的子项 = 纯缓存）一致。
      for (final StorageRootId root in <StorageRootId>[
        StorageRootId.appCache,
        StorageRootId.temp,
        StorageRootId.scratch,
      ])
        for (final StorageArea a in kAppStorageAreas.under(root))
          a.relativePath,
    });
  });

  test('进一键清缓存的区域全在整根都是缓存的根下，那里的区域也全都进', () {
    // 持久根下的缓存（朗读合成缓存、插图索引…）有自己的删除协议，区域级只读、由所有者
    // 逐条放开；缓存 / 临时根下的东西系统随时会清，登记前后都是纯缓存。
    for (final StorageArea a in kAppStorageAreas.areas) {
      expect(
        a.entryDeletability == StorageEntryDeletability.cacheBulk,
        a.root.wholeRootIsCache,
        reason: a.id,
      );
    }
  });

  test('持久根下的单文件区域只出现在「数据库」类目，且只在 support / 平台 support 根下', () {
    // 存储页把单文件区域当成它自己唯一的子项（storage_usage_service 的
    // `_childrenSync`）。documents 根下放的是内容目录，单个状态文件一律放 support /
    // 平台 support——唯一的例外是书库消失哨兵（及其写到一半的那份）：它描述的就是书库
    // 根本身，只能放在那里（存储页对它的处理由 storage_usage_service_test 的「书库根里
    // 的记账物」那条钉住）。缓存 / 临时根整根按直接子项列（文件与目录一视同仁，
    // `cache()` 的第 1 部分），不受这条限制。
    const Set<StorageArea> libraryRootMarkers = <StorageArea>{
      AppStorageArea.librarySentinel,
      AppStorageArea.librarySentinelPending,
    };
    final RegExp fileLike = RegExp(r'\.[a-z0-9]+$');
    for (final StorageArea a in kAppStorageAreas.areas) {
      if (!fileLike.hasMatch(a.relativePath) &&
          !libraryRootMarkers.contains(a)) {
        continue;
      }
      if (a.root.wholeRootIsCache) continue;
      expect(a.category, StorageCategoryId.database, reason: a.id);
      expect(
        a.root,
        libraryRootMarkers.contains(a)
            ? StorageRootId.documents
            : anyOf(StorageRootId.support, StorageRootId.platformSupport),
        reason: a.id,
      );
    }
  });

  test('受管文件账本声明的区域都在本宿主的受管区域表里，且不被更深的区域遮住（第 3 批 D3）', () {
    final ManagedAreaTable table = kAppStorageAreas.managedAreas;
    // 账本列声明的区域加按书键派生的持久目录所在区域（BUG-5825）。
    final Set<String> declared = managedLedgerAreaIds();
    expect(declared, isNotEmpty);
    for (final String id in declared) {
      final ManagedArea? area = table.byId[id];
      expect(area, isNotNull, reason: '$id 不在受管根上：账本永远登记不到它');
      expect(
        table.areaOf(area!.root, '${area.relativePath}/probe.bin')?.id,
        id,
        reason: '$id 里的文件被认成了别的区域：账本列只收它声明的区域',
      );
    }
  });
}
