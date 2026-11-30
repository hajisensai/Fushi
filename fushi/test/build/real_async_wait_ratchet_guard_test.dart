import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 在 testWidgets 里等真异步结果（另一个 isolate、引擎解码、原生线程、真实 IO），判据
/// 必须是那个状态本身，不能是「等了多久 / 转了几轮」：
/// `for (int i = 0; i < N && !done(); i++) { await tester.runAsync(...); ... }` 这种按
/// 轮数封顶的循环，是在猜对方 N 轮内该好了，机器一忙就猜错（2026-11-30 全量批次里
/// animated_avif_image_test 的伪红就是这一类）。统一用
/// `test/helpers/pump_real_until.dart` 的 `pumpRealUntil`：只看状态，墙钟超时只是挂死时的
/// 兜底。
///
/// [_allowance] 是写这个守卫时的存量（文件 → 处数），只许减：改掉一处就把数字调低 / 删掉
/// 那一行；新文件、新增的处数一律红。
const Map<String, int> _allowance = <String, int>{
  'test/anki/anki_sync_client_section_test.dart': 1,
  'test/anki/source_review_session_test.dart': 1,
  'test/feedback/feedback_draft_test.dart': 1,
  'test/feedback/feedback_pages_test.dart': 1,
  'test/feedback/feedback_paste_image_test.dart': 1,
  'test/feedback/feedback_video_account_pages_test.dart': 1,
  'test/floating_ball/round8_system_ball_motion_test.dart': 2,
  'test/media/audiobook/lyrics_apple_background_blur_cache_test.dart': 1,
  'test/media/collections/collection_art_scrape_clear_test.dart': 1,
  'test/media/tracking/plugin/tracking_plugins_ui_test_support.dart': 1,
  'test/media/video/subtitle/video_stream_subtitle_audio_panel_test.dart': 1,
  'test/pages/anime_download_task_entry_test.dart': 1,
  'test/pages/collection_detail_poster_hero_test.dart': 1,
  'test/pages/home_dashboard_page_test.dart': 5,
  'test/pages/home_video_collection_menu_cover_test.dart': 1,
  'test/pages/home_video_remote_multiselect_test.dart': 1,
  'test/pages/kavita_book_series_page_test.dart': 1,
  'test/pages/reader_remote_audiobook_update_test.dart': 1,
  'test/pages/reader_remote_concurrent_download_test.dart': 1,
  'test/pages/reader_remote_multiselect_test.dart': 1,
  'test/pages/subtitle_collection_panel_test.dart': 2,
  'test/pages/subtitle_collection_persist_notify_test.dart': 2,
  'test/pages/subtitle_download_path_traversal_test.dart': 1,
  'test/pages/subtitle_search_panel_reliability_test.dart': 1,
  'test/pages/video_open_lazy_cues_test.dart': 1,
  'test/pages/video_page_load_failures_test.dart': 1,
  'test/pages/video_quick_settings_sheet_test.dart': 1,
  'test/pages/video_remote/video_remote_library_sheet_test.dart': 1,
  'test/pages/video_speed_series_memory_test.dart': 1,
  'test/pages/video_stream_interrupted_reroute_test.dart': 1,
  'test/pages/video_subtitle_episode_inherit_test.dart': 1,
  'test/sync/game_stream_host_test.dart': 1,
  'test/widgets/prebaked_blur_image_test.dart': 1,
};

final RegExp _roundCappedLoop = RegExp(
  r'for \(int (\w+) = 0; \1 < \d+ && [^;]+; (?:\+\+\1|\1\+\+)\) \{',
);

/// [source] 里循环体内有 `runAsync` 的「轮数封顶」循环的处数。
int _roundCappedRealAsyncLoops(String source) {
  int count = 0;
  for (final RegExpMatch m in _roundCappedLoop.allMatches(source)) {
    int depth = 1;
    int i = m.end;
    while (depth > 0 && i < source.length) {
      final String ch = source[i];
      if (ch == '{') depth++;
      if (ch == '}') depth--;
      i++;
    }
    if (source.substring(m.end, i).contains('runAsync')) count++;
  }
  return count;
}

void main() {
  test('等真异步结果只看状态，不按轮数封顶（存量只许减）', () {
    final Map<String, int> found = <String, int>{};
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final int n = _roundCappedRealAsyncLoops(e.readAsStringSync());
      if (n > 0) found[e.path.replaceAll(r'\', '/')] = n;
    }
    expect(
      found.length,
      greaterThan(0),
      reason: '扫描塌了：存量一处都没扫到（或者已经全部改完，那就删掉这个守卫的存量表）',
    );
    final List<String> problems = <String>[
      for (final MapEntry<String, int> f in found.entries)
        if (f.value > (_allowance[f.key] ?? 0))
          '${f.key}: ${f.value} 处（存量 ${_allowance[f.key] ?? 0}）——'
              '改用 pumpRealUntil(tester, () => <状态>, what: ...)',
      for (final MapEntry<String, int> a in _allowance.entries)
        if ((found[a.key] ?? 0) < a.value)
          '${a.key}: 只剩 ${found[a.key] ?? 0} 处，把存量表里的 ${a.value} 调低 / 删掉这一行',
    ];
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
