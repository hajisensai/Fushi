import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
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
    });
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
    });
    expect(
      AppPaths.fushiOwnedDocumentsEntries.containsAll(
        AppPaths.libraryEvidenceIgnoredEntries,
      ),
      isTrue,
    );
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
                ...a.topLevelNames,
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
      StorageCategoryId.web: <String>{'webArchive', 'browser'},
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
        StorageEntryDeletability.cacheBulk,
      ),
      'srs_backups': (StorageCategoryId.database, StorageEntryDeletability.no),
      'sync-data': (StorageCategoryId.database, StorageEntryDeletability.no),
      'backups': (StorageCategoryId.database, StorageEntryDeletability.no),
      'gpu_runtime': (StorageCategoryId.models, StorageEntryDeletability.no),
      'asr_models': (StorageCategoryId.models, StorageEntryDeletability.no),
      'asr_runtimes': (StorageCategoryId.models, StorageEntryDeletability.no),
      'manga_upscale_models': (
        StorageCategoryId.models,
        StorageEntryDeletability.no,
      ),
      'music_analysis_models': (
        StorageCategoryId.models,
        StorageEntryDeletability.no,
      ),
      'manga_panel_detector': (
        StorageCategoryId.models,
        StorageEntryDeletability.no,
      ),
      'tts_cache': (StorageCategoryId.cache, StorageEntryDeletability.confirm),
      'tts_cast': (StorageCategoryId.database, StorageEntryDeletability.no),
      'tts_render': (StorageCategoryId.database, StorageEntryDeletability.no),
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
    });
  });

  test('平台 support 目录下每个区域的类目与区域级可删性', () {
    expect(
      under(StorageRootId.platformSupport),
      <String, (StorageCategoryId, StorageEntryDeletability)>{
        'camera': (StorageCategoryId.cache, StorageEntryDeletability.no),
        'copyCrop': (StorageCategoryId.cache, StorageEntryDeletability.no),
        'crop': (StorageCategoryId.cache, StorageEntryDeletability.no),
        'audioRecorder': (StorageCategoryId.cache, StorageEntryDeletability.no),
        'imagePicker': (StorageCategoryId.cache, StorageEntryDeletability.no),
        'visualizer_assets': (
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
      },
    );
  });

  test('缓存根下登记的区域都是纯缓存', () {
    expect(
      under(StorageRootId.appCache),
      <String, (StorageCategoryId, StorageEntryDeletability)>{
        'manga_upscale': (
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
      },
    );
    expect(under(StorageRootId.temp), isEmpty);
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
      'tts_cache',
      'epub_image_index',
      'manga_upscale',
      'music_analysis',
      'fushidicts',
    });
  });

  test('进一键清缓存的区域：只有读写方不持有句柄、缺了就现算的纯缓存', () {
    expect(
      <String>{
        for (final StorageArea a in kAppStorageAreas.areas)
          if (a.entryDeletability == StorageEntryDeletability.cacheBulk)
            a.relativePath,
      },
      <String>{
        'epub_image_index',
        'manga_upscale',
        'music_analysis',
        'fushidicts',
      },
    );
  });

  test('单文件区域只出现在「数据库」类目（别的类目按目录列直接子项）', () {
    final RegExp fileLike = RegExp(r'\.[a-z0-9]+$');
    for (final StorageArea a in kAppStorageAreas.areas) {
      if (!fileLike.hasMatch(a.relativePath)) continue;
      expect(a.category, StorageCategoryId.database, reason: a.id);
      expect(a.root, StorageRootId.support, reason: a.id);
    }
  });
}
