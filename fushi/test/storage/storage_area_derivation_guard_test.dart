import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

import '../helpers/scan_scale.dart';
import '../helpers/storage_derivation_scan.dart';

/// D1 守卫：受管目录只从登记表派生（接替被删掉的 `documents_whitelist_guard_test`）。
///
/// 旧守卫的做法是「扫出 documents 根的字面量派生点，再对一遍手写白名单」。白名单现在
/// 由登记表派生（`AppPaths.fushiOwnedDocumentsEntries`），所以对齐不再需要守；要守的
/// 变成「有没有人绕开登记表手拼目录」——绕开了，那个目录就不在迁移白名单 / 存储类目 /
/// 证据豁免里，数据根迁移会把它留在旧位置（TODO-1226 同型）。
///
/// 四层，从硬到软：
///  1. documents 根的三种手拼写法：**零容忍**（迁完了，一处都不该再有）；
///  2. 已登记区域的目录名不许在登记表之外的路径构造里手写：从登记表**派生**出要查的
///     名字，新登记一个区域自动纳入；存量只减不增；
///  3. 其它数据根（support / temp / 缓存）下还没登记的字面量派生点：只减不增的棘轮；
///  4. 生产迁移入口确实把登记表派生的白名单接给了迁移引擎。
void main() {
  const List<String> scanRoots = <String>[
    'lib',
    '../packages/fushi_engine/lib',
    '../packages/fushi_audio/lib',
  ];

  late final List<File> sources = <File>[
    for (final String root in scanRoots) ...dartSourcesUnder(root),
  ];

  test('扫描规模哨兵（cwd = fushi/）', () {
    expectScanScale(
      sources.length,
      what: 'fushi/lib + fushi_engine/lib + fushi_audio/lib 下的 .dart',
      atLeast: 3600,
      measured: 4500,
    );
  });

  test('documents 根没有任何手拼字面量的派生点（零容忍）', () {
    final Map<String, List<String>> hits = <String, List<String>>{};
    for (final File f in sources) {
      final String code = codeOf(f);
      for (final RegExp re in kDocumentsLiteralDerivations) {
        for (final RegExpMatch m in re.allMatches(code)) {
          (hits[posixPath(f)] ??= <String>[]).add(m.group(0)!);
        }
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          'documents 根下的目录必须先登记成区域（app_storage_areas.dart 的 '
          'AppStorageArea / fushi_engine 的 EngineStorageArea），再用 '
          'AppPaths.areaDirectory / area.pathUnder 取路径。手拼字面量的目录不在数据根'
          '迁移白名单里，老扁平布局的用户迁移后它会留在旧根（数据分家）：$hits',
    );
  });

  test('已登记区域的目录名不在登记表之外的路径构造里手写（只减不增）', () {
    final Set<String> areaNames = <String>{
      for (final StorageArea a in kAppStorageAreas.areas) ...a.topLevelNames,
    };
    expect(areaNames.length, greaterThan(30));
    final Map<String, Set<String>> actual = registeredNameLiterals(
      sources,
      areaNames: areaNames,
      registryFiles: const <String>{
        'fushi_engine/lib/foundation/storage_area.dart',
        'lib/src/storage/app_storage_areas.dart',
        'lib/src/storage/export_directory.dart',
        'fushi_engine/lib/sync/fushi_sync_server.dart',
      },
    );
    final ({Map<String, Set<String>> added, Map<String, Set<String>> stale})
    diff = ratchetDiff(actual: actual, baseline: _registeredNameBaseline);
    expect(
      diff.added,
      isEmpty,
      reason:
          '这些文件在拼路径时手写了已登记区域的目录名。改成从区域取'
          '（EngineStorageArea.x.pathUnder(...) / AppPaths.areaDirectory(...) / '
          'area.topLevelName），不要往基线里加：${diff.added}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason: '这些字面量已经迁走了，把它们从 _registeredNameBaseline 里删掉：${diff.stale}',
    );
  });

  test('未登记的「数据根 + 字面量」派生点只减不增', () {
    final Map<String, Set<String>> actual = rootLiteralDerivations(sources);
    final ({Map<String, Set<String>> added, Map<String, Set<String>> stale})
    diff = ratchetDiff(actual: actual, baseline: _rootLiteralBaseline);
    expect(
      diff.added,
      isEmpty,
      reason:
          '新增了「数据根 .path + 字面量」的目录派生点。新目录先登记成 StorageArea，'
          '再从区域取路径；不要往基线里加（基线只是还没迁完的存量）：${diff.added}',
    );
    expect(
      diff.stale,
      isEmpty,
      reason: '这些派生点已经迁走了，把它们从 _rootLiteralBaseline 里删掉：${diff.stale}',
    );
  });

  test('历史 `/` 拼接形态的调用点只减不增（路径存储格式统一前的冻结形态）', () {
    final Map<String, int> actual = <String, int>{};
    for (final File f in sources) {
      final int n = 'slashJoinedPathUnder('.allMatches(codeOf(f)).length;
      if (n > 0) actual[posixPath(f)] = n;
    }
    expect(actual, <String, int>{
      '../packages/fushi_engine/lib/foundation/storage_area.dart': 1,
      'lib/src/anki/card_source_router.dart': 1,
      'lib/src/models/app_model.dart': 2,
      'lib/src/pages/implementations/home_page.dart': 1,
      'lib/src/sync/manual_sync_ui.dart': 2,
    }, reason: '新代码用 pathUnder；这里只留登记表落地前就用 `/` 手拼、且字符串会进持久化的调用点');
  });

  test('生产迁移入口把登记表派生的白名单接给了迁移引擎', () {
    // 白名单本身就是登记表的派生量（不是另一份清单）。
    expect(
      AppPaths.fushiOwnedDocumentsEntries,
      kAppStorageAreas.dataRootDocumentsEntries,
    );
    final File wiring = File(
      'lib/src/sync/sync_settings_schema/data_root.part.dart',
    );
    expect(wiring.existsSync(), isTrue);
    final String src = wiring.readAsStringSync();
    expect(
      RegExp(
        r'documentsTopLevelIncludeNames:\s*sharedDocumentsRoot\s*'
        r'\?\s*AppPaths\.fushiOwnedDocumentsEntries\s*:\s*null',
      ).hasMatch(src),
      isTrue,
      reason:
          '数据根迁移 UI 必须在默认根（共享 Documents）时把 '
          'AppPaths.fushiOwnedDocumentsEntries 传给 DataRootMigrationRequest.'
          'documentsTopLevelIncludeNames，否则会整树搬移用户 Documents（TODO-1226）。',
    );
  });
}

/// 路径构造里手写的已登记区域名（存量；只减不增）。
///
/// - `audiobook_storage.dart`：fushi_audio 在登记表（fushi_engine）之下，引用不到区域；
///   它的 persist 目录派生是有声书所有者的单一实现，存储页直接调它，不另抄一份。
/// - `video_subtitle_pipeline.dart` / `storage_usage_service.dart` 的 `video_subtitles`：
///   `<support>/asr_jobs/video_subtitles` 任务根（与 documents 根的字幕副本区域同名）。
const Map<String, Set<String>> _registeredNameBaseline = <String, Set<String>>{
  '../packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart': <String>{
    'audiobooks',
  },
  '../packages/fushi_engine/lib/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart':
      <String>{'video_subtitles'},
  'lib/src/storage/storage_usage_service.dart': <String>{'video_subtitles'},
};

/// 未登记的「数据根 + 字面量」派生点（存量；只减不增）。support 根下这些子系统登记成
/// 区域会改变存储页的类目归属，要先拍板（见 PR #4624 的「未迁完」）。
const Map<String, Set<String>> _rootLiteralBaseline = <String, Set<String>>{
  '../packages/fushi_audio/lib/src/audiobook/audiobook_storage.dart': <String>{
    'audiobooks',
  },
  '../packages/fushi_engine/lib/asr/cloud_whisper_transcription_service.dart':
      <String>{'chunk.webm', 'window.s16le'},
  '../packages/fushi_engine/lib/media/video/bluray/aacs_configuration.dart':
      <String>{'aacs'},
  '../packages/fushi_engine/lib/media/video/discovery/anime_tmdb_cross_reference.dart':
      <String>{'video_metadata'},
  '../packages/fushi_engine/lib/media/video/metadata/anidb_title_catalog.dart':
      <String>{'video_metadata'},
  '../packages/fushi_engine/lib/media/video/metadata/video_collection_relation_sync.dart':
      <String>{'anidb_anime'},
  '../packages/fushi_engine/lib/media/video/metadata/video_metadata_resolver.dart':
      <String>{'anidb_anime'},
  '../packages/fushi_engine/lib/media/video/metadata/video_scrape_sweep_ledger.dart':
      <String>{'video_scrape_sweep_ledger.json'},
  '../packages/fushi_engine/lib/media/video/video_subtitle_source.dart':
      <String>{'sub_'},
  '../packages/fushi_engine/lib/srs/srs_rwkv_attach.dart': <String>{'srs_rwkv'},
  '../packages/fushi_engine/lib/tts/local/gpt_sovits_local_engine.dart':
      <String>{'gpt_sovits'},
  '../packages/fushi_engine/lib/tts/local/irodori_local_engine.dart': <String>{
    'irodori_tts',
  },
  '../packages/fushi_engine/lib/tts/local/voicevox_local_engine.dart': <String>{
    'tts_engines',
  },
  'lib/src/anki/anki_deck_reposition_runner.dart': <String>{'backups'},
  'lib/src/anki/anki_media_dedup_runner.dart': <String>{'backups'},
  'lib/src/anki/anki_video_template_service.dart': <String>{'backups'},
  'lib/src/anki/lapis_template_service.dart': <String>{'backups'},
  'lib/src/asr_host/gpu_acceleration.dart': <String>{'gpu_runtime'},
  'lib/src/creator/enhancements/audio_recorder_enhancement.dart': <String>{
    'audio.m4a',
  },
  'lib/src/creator/enhancements/camera_enhancement.dart': <String>{'camera'},
  'lib/src/creator/enhancements/crop_image_enhancement.dart': <String>{
    'copyCrop',
  },
  'lib/src/creator/enhancements/pick_audio_enhancement.dart': <String>{
    'audioRecorder',
  },
  'lib/src/creator/enhancements/pick_image_enhancement.dart': <String>{
    'imagePicker',
  },
  'lib/src/diagnostics/previous_exit_log.dart': <String>{
    'metrickit',
    'previous_exit_state.json',
  },
  'lib/src/feedback/feedback_draft_store.dart': <String>{'feedback'},
  'lib/src/feedback/feedback_reply_state.dart': <String>{'feedback'},
  'lib/src/feedback/feedback_service.dart': <String>{'feedback'},
  'lib/src/feedback/feedback_store.dart': <String>{'feedback'},
  'lib/src/leaderboard/leaderboard_store.dart': <String>{'leaderboard'},
  'lib/src/lookup/gal_lookup_calibration_draft.dart': <String>{
    'gal_lookup_calibration',
  },
  'lib/src/media/audiobook/tts/cast/series_cast_resolver.dart': <String>{
    'tts_cast',
  },
  'lib/src/media/audiobook/tts/irodori_voice_packs.dart': <String>{
    'tts_voice_packs.json',
  },
  'lib/src/media/audiobook/tts/studio/tts_series_cast.dart': <String>{
    'tts_cast',
  },
  'lib/src/media/audiobook/tts/studio/tts_studio_service.dart': <String>{
    'tts_cast',
    'tts_render',
    'tts_render_jobs.json',
  },
  'lib/src/media/audiobook/tts/tts_services.dart': <String>{'tts_cache'},
  'lib/src/media/favorites/favorite_batch_mining_runner.dart': <String>{
    'sentence.',
  },
  'lib/src/media/manga/audio/manga_audio_stores.dart': <String>{
    'manga_audio',
    'manga_drama',
    'tts_cast',
  },
  'lib/src/media/manga/mihon/desktop_mihon_runtime.dart': <String>{
    'logs',
    'preferences',
  },
  'lib/src/media/manga/mihon/mihon_cookie_jar.dart': <String>{'mihon'},
  'lib/src/media/manga/mihon/mihon_sidecar_temp_dir.dart': <String>{
    'sidecar-tmp',
  },
  'lib/src/media/manga/reader/manga_upscale_controller.dart': <String>{
    'manga_upscale',
    'manga_upscale_models',
  },
  'lib/src/media/music/analysis/music_audio_analysis_service.dart': <String>{
    'music_analysis',
    'music_analysis_models',
  },
  'lib/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_store.dart':
      <String>{'music_visualizer_ai_themes'},
  'lib/src/media/music/lyrics/visualizer/lyric_visualizer_assets.dart':
      <String>{'visualizer_assets'},
  'lib/src/media/novel/online/lnreader_online_book.dart': <String>{'book.epub'},
  'lib/src/media/novel/web/web_novel_library.dart': <String>{'book.epub'},
  'lib/src/media/video/bluray_java_runtime.dart': <String>{'runtime.zip'},
  'lib/src/media/video/cover_ui/video_frame_cover_picker.dart': <String>{
    'cover.jpg',
    'preview_',
  },
  'lib/src/media/video/subtitle/configured_subtitle_providers.dart': <String>{
    'subtitle_catalogs',
  },
  'lib/src/media/video/subtitle/library_subtitle_fill_controller.dart':
      <String>{'subtitle_fill'},
  'lib/src/media/video/subtitle_embedded_fonts.dart': <String>{'font_'},
  'lib/src/mining/gal_loopback_voice_detector.dart': <String>{'asr_models'},
  'lib/src/models/app_model.dart': <String>{
    'aidoku',
    'audiobook_transcribe_jobs.json',
    'fushidicts',
    'host_jobs',
    'interconnect_manga',
    'kavita_manga',
    'lnreader',
    'mihon',
    'music_plugins',
    'tracking_plugins',
    'web_comic',
  },
  'lib/src/ops/ctl_data_routes.dart': <String>{
    'customDataRoot',
    'database',
    'defaultLocation',
    'support',
    'supportRoot',
    'temp',
  },
  'lib/src/pages/implementations/anki_settings_page.dart': <String>{
    'anki_backup_import_',
  },
  'lib/src/pages/implementations/crop_image_dialog_page.dart': <String>{'crop'},
  'lib/src/pages/implementations/music/music_lyrics_page.dart': <String>{
    'sentence.',
  },
  'lib/src/pages/implementations/reader_pdf_page.dart': <String>{'page.png'},
  'lib/src/pages/implementations/video_fushi/subtitle.part.dart': <String>{
    'fushi_remote_graphic_',
  },
  'lib/src/srs/srs_profile_cleanup.dart': <String>{'srs_rwkv'},
  'lib/src/srs/srs_remote_store_client.dart': <String>{'srs_remote_media'},
  'lib/src/storage/app_paths.dart': <String>{'Fushi', 'Hibiki', 'logs'},
  'lib/src/sync/fushi_remote_lookup_client.dart': <String>{
    'remote_lookup_audio_cache',
  },
  'lib/src/sync/sync_orchestrator.dart': <String>{
    'fushi_remote_',
    'fushi_remote_audio_',
    'sync_cache',
  },
  'lib/src/sync/sync_orchestrator/aggregate.part.dart': <String>{'sync_cache'},
  'lib/src/utils/misc/local_audio_db.dart': <String>{'local_audio_'},
};
