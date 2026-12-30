// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 「复制完就删原件」必须先落盘（BUG-6404）：`File.copy` 返回时内容只在系统缓存里，此刻删掉
/// 原件再断电，两边都不完整。单个文件用 fushi_core 的 `copyFileToDisk`，整棵树用
/// `package:fushi_core/storage/directory_move.dart`（`moveDirectoryMerging` /
/// `copyTreeToDisk` / `copyTreeMerging`），不自己写递归复制。
///
/// 删原件的常常是调用方（整个暂存目录、整个旧目录），从复制那一行看不出来。所以裸
/// `.copy(` / `.copySync(` 逐处登记：每个文件有几处、为什么断电丢不了唯一的内容。多一处就
/// 红，写的人在那一刻决定改用落盘的那份还是登记理由。
///
/// 登记的理由由人判断，守卫只核对处数；登记过的文件后来新加了「删原件」，由下面第二条
/// （同一个接收者先 copy、随后 delete）尽量认出来。
const List<(String, Map<String, int>)>
_rawCopies = <(String, Map<String, int>)>[
  (
    '原件是用户选的文件，不动它',
    <String, int>{
      'lib/src/anki/ankimobile_repository.dart': 1,
      'lib/src/creator/enhancements/pick_audio_enhancement.dart': 1,
      'lib/src/creator/enhancements/pick_image_enhancement.dart': 1,
      'lib/src/feedback/feedback_store.dart': 1,
      'lib/src/media/audiobook/tts/tts_voice_settings_page.dart': 1,
      'lib/src/media/music/lyrics/visualizer/lyric_visualizer_assets.dart': 1,
      'lib/src/media/music/music_lyrics_backdrop_image.dart': 1,
      'lib/src/media/video/video_lua_script_manager.dart': 1,
      'lib/src/media/video/video_shader_manager.dart': 1,
      'lib/src/models/local_audio_manager.dart': 1,
      'lib/src/models/theme_notifier.dart': 1,
      'lib/src/ocr/manga_ocr_model_import.dart': 1,
      'lib/src/sync/external_reader_import/external_reader_backup_scan.dart': 1,
      'lib/src/utils/misc/app_icon_preferences.dart': 1,
      '../packages/fushi_engine/lib/media/cover_file_writer.dart': 1,
      '../packages/fushi_engine/lib/pdf/pdf_importer.dart': 1,
      '../packages/fushi_engine/lib/sync/local_audio_library_store.dart': 1,
    },
  ),
  (
    '导出 / 另存：原件留在应用里或能重新导出',
    <String, int>{
      'lib/src/media/audiobook/asr_transcribe_sheet.dart': 1,
      'lib/src/media/audiobook/audiobook_clip_delivery.dart': 1,
      'lib/src/media/video/subtitle/remote_video_subtitle_service.dart': 1,
      'lib/src/pages/implementations/feedback/feedback_dev_video_page.dart': 1,
      'lib/src/pages/implementations/library_recovery_page.dart': 1,
      'lib/src/pages/implementations/media_sources_view.dart': 1,
      'lib/src/pages/implementations/srs/srs_gen4_report_actions.dart': 1,
      'lib/src/pages/implementations/srs/srs_media_actions.dart': 1,
      'lib/src/pages/implementations/video_fushi/clip_export.part.dart': 1,
      'lib/src/srs/srs_import_entry.dart': 1,
      'lib/src/sync/auto_backup/received_device_backups.dart': 1,
      'lib/src/utils/misc/collection_exporter.dart': 1,
      'lib/src/utils/misc/image_file_saver.dart': 1,
      'lib/src/utils/misc/log_exporter.dart': 1,
      '../packages/fushi_engine/lib/sync/local_library_host_service/books.part.dart':
          1,
    },
  ),
  (
    '源留着：复制的是库里还在用的那份',
    <String, int>{
      'lib/src/media/audiobook/tts/cast/cast_avatar_package.dart': 2,
      'lib/src/media/manga/reader/page/manga_selection_dispatch.dart': 1,
      'lib/src/pages/implementations/reader_fushi/audiobook.part.dart': 1,
      'lib/src/pages/implementations/video_fushi/subtitle.part.dart': 1,
      'lib/src/sync/auto_backup/backup_folder_mirror.dart': 2,
      'lib/src/sync/backup_service.dart': 3,
      'lib/src/sync/backup_service/blob_paths.part.dart': 1,
      'lib/src/sync/backup_service/restore.part.dart': 2,
      'lib/src/updates/local_update_notifier.dart': 1,
      'lib/src/utils/misc/update_checker_download.dart': 1,
      '../packages/fushi_core/lib/src/database/database.dart': 1,
      '../packages/fushi_engine/lib/anki_sync/anki_sync_session.dart': 1,
      '../packages/fushi_engine/lib/media/video/subtitle/asr_proofread/video_subtitle_host_job_runner.dart':
          1,
      '../packages/fushi_engine/lib/ocr/manga_ocr_custom_model.dart': 1,
      '../packages/fushi_engine/lib/srs/apkg/anki_collection_snapshot.dart': 1,
      '../packages/fushi_engine/lib/srs/srs_library_rebuild.dart': 1,
      '../packages/fushi_engine/lib/sync/local_directory_asset_store.dart': 2,
      '../packages/fushi_engine/lib/tts/local/gpt_sovits_local_package.dart': 1,
    },
  ),
  (
    '撤销 / 回滚用的备份，断电丢的只是「能撤销」',
    <String, int>{
      'lib/src/media/audiobook/tts/studio/tts_cast_avatar_retention.dart': 2,
      'lib/src/media/manga/audio/manga_audio_package_import.dart': 1,
      'lib/src/media/metadata/book_art_store.dart': 2,
      'lib/src/media/metadata/book_metadata_scrape_facade.dart': 1,
      'lib/src/media/video/video_subtitle_attach.dart': 2,
      'lib/src/ops/ctl_tts_batch.dart': 4,
      'lib/src/ops/ctl_tts_support.dart': 2,
      'lib/src/platform/desktop/linux_steam_shortcut.dart': 1,
      '../packages/fushi_engine/lib/media/item_scrape/item_scrape_store.dart':
          1,
      '../packages/fushi_engine/lib/media/video/metadata/video_work_claim_snapshot.dart':
          3,
      '../packages/fushi_engine/lib/mining/metadata/galgame_scrape_snapshot.dart':
          3,
      '../packages/fushi_engine/lib/tts/manga_audio/manga_audio_script.dart': 1,
      '../packages/fushi_server/lib/src/backup/server_backup.dart': 1,
    },
  ),
  (
    '源是能重新下载 / 解压 / 生成的文件',
    <String, int>{
      'lib/src/creator/mining_tts_fallback.dart': 1,
      'lib/src/feedback/feedback_video.dart': 1,
      'lib/src/lookup/browser_extension_copy.dart': 1,
      'lib/src/media/manga/mihon/mihon_manager.dart': 1,
      'lib/src/media/manga/online/mokuro_moe_volume_downloader.dart': 1,
      'lib/src/media/music/metadata/music_dlsite_scraper.dart': 1,
      'lib/src/media/video/video_graphic_subtitle_timing.part.dart': 3,
      'lib/src/mining/galgame_helper_installer.dart': 1,
      'lib/src/mining/galgame_hook_runtime_stage.dart': 1,
      'lib/src/models/dictionary_import_manager.dart': 1,
      'lib/src/reader/font_download_service.dart': 3,
      'lib/src/srs/donation/srs_donation_flow.dart': 1,
      'lib/src/srs/srs_card_tts_audio.dart': 1,
      'lib/src/sync/book_content_recovery.dart': 1,
      'lib/src/sync/font_sync.dart': 1,
      'lib/src/utils/misc/updaters/windows_updater.dart': 1,
      '../packages/fushi_dictionary/lib/src/formats/abbyy_lingvo_format.dart':
          1,
      '../packages/fushi_dictionary/lib/src/formats/mdict_format.dart': 1,
      '../packages/fushi_engine/lib/sync/fushi_sync_server.dart': 1,
      '../packages/fushi_server/lib/src/cli.dart': 2,
    },
  ),
  (
    '紧接着自己落盘（要先改修改时间 / 同步上下文 / 成批）',
    <String, int>{
      'lib/src/anki/source_review_draft_store.dart': 1,
      'lib/src/creator/enhancements/audio_recorder_enhancement.dart': 1,
      'lib/src/storage/android_stray_library_merge.dart': 1,
      'lib/src/storage/data_root_migrator.dart': 1,
      '../packages/fushi_core/lib/src/utils/flush_file.dart': 1,
      '../packages/fushi_core/lib/storage/directory_move.dart': 3,
      '../packages/fushi_server/lib/src/backup/server_restore_swap.dart': 1,
    },
  ),
  (
    '源不删，或同一内容还在归档 / 暂存以外的地方',
    <String, int>{
      'lib/src/media/audiobook/tts/studio/tts_chapter_set.dart': 2,
      '../packages/fushi_engine/lib/media/manga/manga_archive_importer.dart': 1,
      '../packages/fushi_engine/lib/media/manga/manga_importer.dart': 3,
      '../packages/fushi_engine/lib/srs/sync2/srs_location_store.dart': 2,
    },
  ),
];

void main() {
  // 原件本身就是刚下载 / 刚生成、从没落过盘的临时文件，或能随时重新得到：落盘副本不会让
  // 断电后的结果更好。新增条目要写清为什么。
  const Map<String, String> exempt = <String, String>{
    'lib/src/media/manga/mihon/mihon_manager.dart': '刚下载的扩展 APK，可重装',
    'lib/src/media/music/metadata/music_dlsite_scraper.dart': '刚下载的封面',
    'lib/src/media/video/video_subtitle_attach.dart': '复制的是回退备份，之后删的是装失败的新文件',
    'lib/src/mining/galgame_helper_installer.dart': '刚解压的组件，可重装',
    'lib/src/sync/font_sync.dart': '刚下载的字体，落盘后还核哈希',
    'lib/src/utils/misc/log_exporter.dart': '导出的日志，原日志还在',
    'lib/src/pages/implementations/media_sources_view.dart': '导出的诊断包，可重新导出',
    '../packages/fushi_engine/lib/mining/metadata/galgame_scrape_snapshot.dart':
        '撤销刮削的暂存封面，可重新刮',
    '../packages/fushi_engine/lib/srs/sync2/srs_location_store.dart':
        '不同方法里的同名调用，不是搬移',
  };

  test('裸复制逐处登记：新的要么落盘，要么写明丢不了', () {
    final RegExp copy = RegExp(r'\.copy(?:Sync)?\(\s*[^)\s]');
    // `_PendingLink.copy(` / `FlutterClipboard.copy(` 是具名构造 / 静态方法，不是复制文件。
    final RegExp typeName = RegExp(r'(?:^|\W)_?[A-Z]\w*\s*$');
    final Map<String, int> found = <String, int>{};
    for (final SourceFile file in productDartSources()) {
      final String text = file.masked;
      for (final Match match in copy.allMatches(text)) {
        final int from = match.start - 60;
        if (typeName.hasMatch(
          text.substring(from < 0 ? 0 : from, match.start),
        )) {
          continue;
        }
        found.update(file.path, (int n) => n + 1, ifAbsent: () => 1);
      }
    }
    expect(
      found,
      <String, int>{
        for (final (String _, Map<String, int> files) in _rawCopies) ...files,
      },
      reason:
          '多出来的：之后（在任何地方）会删 / 覆盖原件就改用 copyFileToDisk / '
          'copyTreeToDisk；不会才登记。少了的：改登记的处数',
    );
  });

  test('复制后删原件的地方都先落盘', () {
    final Set<String> offenders = <String>{};
    for (final SourceFile file in productDartSources()) {
      // 先按文本粗筛：几千个文件逐个解析语法树太慢。
      if (!file.text.contains('copy') || !file.text.contains('delete')) {
        continue;
      }
      final DartSource source = DartSource.file(file.path);
      final List<MethodInvocation> calls = <MethodInvocation>[
        for (final CompilationUnit unit in source.units)
          ...nodesOf<MethodInvocation>(unit),
      ];
      for (final MethodInvocation copy in calls) {
        final Expression? original = receiverOf(copy);
        if (original == null || !_named(copy, 'copy')) continue;
        final bool deleted = calls.any(
          (MethodInvocation c) =>
              _named(c, 'delete') &&
              c.offset > copy.offset &&
              c.offset < copy.end + 700 &&
              receiverOf(c)?.toSource() == original.toSource(),
        );
        if (deleted) offenders.add(file.path);
      }
    }
    expect(
      offenders,
      exempt.keys.toSet(),
      reason: '多出来的：改用 copyFileToDisk；少了的：从 exempt 删掉',
    );
  });
}

/// [call] 是 [name] 或它的同步版。
bool _named(MethodInvocation call, String name) =>
    call.methodName.name == name || call.methodName.name == '${name}Sync';
