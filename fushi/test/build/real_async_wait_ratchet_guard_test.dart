// tests-for-changes: fushi/test/**
// tests-for-changes: packages/*/test/**
// tests-for-changes: packages/*/*

// 整仓源码解析进语法树，单个 tester 就占数 GB：按重型套件切批（dist_plan.dart
// kDistMemHeavyTag，BUG-5993）。
@Tags(<String>['mem-heavy'])
library;

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/real_wait_scan.dart';

// 等异步结果只看状态，不按「轮数 / 墙钟预算」封顶：
//
// ```dart
// for (int i = 0; i < 20 && !done(); i++) {
//   await Future<void>.delayed(const Duration(milliseconds: 5));
// }
// expect(done(), isTrue);
// ```
//
// 这种写法把「后台工作 N 轮 / N×5ms 内做完」当成了断言的一部分，整机满载（全量跑、远端
// worker 并发）时后台慢一点就判红，而被测行为并没有错（2026-11-30 animated_avif_image_test、
// 复审 #4777 music_server_offline_queue_test 都是这一类）。改用：
// - 有变化信号：`test/helpers/listenable_wait.dart` 的 `untilListenable`（事件驱动）；
// - `testWidgets` 里等真异步：`test/helpers/pump_real_until.dart` 的 `pumpRealUntil`；
// - 其余真实时钟：`test/helpers/real_until.dart` 的 `untilReal` / `untilRealAsync`。
// 三者都只在条件成立时返回，墙钟超时只是挂死兜底，到点报出「哪个条件没满足」。
//
// 同一件事换个写法——条件只剩轮数上限，把「等到了」挪进循环体的 `if (<cond>) break;`：
//
// ```dart
// for (int i = 0; i < 20; i++) {
//   await Future<void>.delayed(const Duration(milliseconds: 5));
//   if (done()) break;
// }
// expect(done(), isTrue);
// ```
//
// 语义与上面完全相同，一并在列。`while` / `do` 同理：`while (i < N && !done())`、
// `while (!done() && sw.elapsed < const Duration(seconds: 5))`（墙钟预算）、
// `while (DateTime.now().isBefore(deadline)) { ...; if (done()) break; }` 都是这一类。
//
// 判据按语法树，分两种预算（循环体里都得有**真实时钟**等待：`tester.runAsync(...)`、
// `Future.delayed(...)`、`Future(...)`、`pumpEventQueue()`、`sleep(...)`，或调用了同文件
// 里含这些的函数——`_flush(tester)` 一类本地包装，往里看一层）：
//
// **墙钟预算**——只认结构，与循环体里别的语句无关：循环的「出口」（循环条件的 `&&` 各项，
// 加上循环体里以 `break;` / `return` 收尾、跳出本循环的 `if` 的条件 `||` 各项；`!(a || b)`
// / `!(a && b)` 先按德摩根展开）里有一项读了真实时钟（`sw.elapsed…`、`DateTime.now()`、
// `.isBefore` / `.isAfter`；往里追一层：存了墙钟读数的局部变量、包着墙钟判断的本地函数
// `expired()`），而且出口不止这一项（还带着「等到了」那一项）。墙钟到点就静默出循环，结果取决于整机多忙；循环体里
// 顺手采样（`sizes.add(...)`）、推一步（`proc.progress(...)`）都改变不了这一点（复审 #4785：
// 原判据把「不带 await 的调用语句」一律当驱动，采样一行就放过了三处墙钟轮询）。只有墙钟
// 一项的（`while (sw.elapsed < d) { await ...; }`，定时观察一段时间）、到点抛异常的
// （`if (sw.elapsed > d) throw ...;`，挂死兜底）不在其列。
//
// **轮数预算**——三条同时成立才算：
// 1. 循环条件里拿计数器（`for` 的循环变量，或循环体 / 条件里自增自减的变量）跟上限比
//    （`i < N`、`N > i`、`i != N` 等，左右两侧都认）；并且要么条件是 `&&` 链（还带着「没等到」那一项），
//    要么条件只有轮数、循环体里有以 `break;` / `return` 收尾、跳出本循环的 `if`；
// 2. 循环体里有真实时钟等待（同上）；
// 3. 循环体只是在等：没有交互 / 驱动动作（`tester.tap` / `sendKeyEvent` / `drag` …，或不带
//    `await` 的调用语句，如模拟进程的 `proc.progress(...)`、冲 fake 队列的
//    `fake.flushMicrotasks()`）。带动作的是「一步步驱动直到到位」的步进循环，每轮的结果由
//    动作决定，轮数上限只防死循环。不算驱动的调用语句：调用的正是出口条件里那个判定
//    （`done();`，只是重查状态）；记录 / 断言观测值——往测试自己声明的集合 / 缓冲（列表 /
//    集合 / 映射、`StringBuffer`，哪一层闭包里声明的都算）里 `add` / `addAll` / `insert` /
//    `write…`，或 `print` / `debugPrint` / `log` / `expect`。往 `StreamController` 之类
//    别的对象里 `add` 是在喂被测对象，算驱动。
// 只 `await tester.pump(...)` 的循环推进的是 fake 时钟，结果确定，不在其列。以 `break`
// 跳出的存量已全部改完；判据收紧后新认出的 `return` 跳出 / 体内墙钟出口存量按文件冻结在
// [_ledger]（BUG-5767），只减不增。
//
// **「给它一段时间、断言某事没发生」不在其列**：那种循环没有「等到了」的出口——只有轮数
// （`for (i < 20) { await Future.delayed(5ms); }` 后接 `expect(x, isFalse)`）或只有墙钟一项
// （`while (sw.elapsed < d) { await ...; }`，定时观察一段时间），判据第 1 条与墙钟预算的
// 「不止这一项」都不满足，不会被认出；想表达「没发生」就写成这两种形态之一，不加条件出口。
//
// 例外的边界（BUG-6055）：只有轮数、无出口的定长等待（含包成本地函数 `_settle(tester)` 再调用的），**后面紧跟正向断言**
// （`for (i < 10) { delayed; pump }` 后接 `expect(opened, hasLength(1))`）不豁免，照轮数预算
// 计入——那是「定长等一会儿、再断言某事发生了」，满载时等不到就伪红，要改成等断言读的那份
// 状态（`untilRealAsync` / `pumpRealUntilAsync`）；只推进动画的改 fake 时钟 `pump(duration)`。
// 紧跟 `isEmpty` / `isNull` / `isFalse` / `findsNothing` / `hasLength(0)` 这类「没发生」
// 匹配器的才豁免。
//
// 扫描范围：`fushi/test`，加上 `packages/*/test`（纯 Dart 包，2026-12-11 起，
// test-wallclock-poll-budget：self-linux 上 fushi_engine 的 RWKV / irodori 用例按
// 「500×2ms」轮询伪红）。包里没有 Flutter，等待一律用各包 `test/support/poll_until.dart`
// 的 `pollUntil`（同样只看状态、不设自己的时限），有变化信号的直接等事件
// （`stream.firstWhere`、`completer.future`）。账本里包内文件写成 `../packages/...`。
//
// 上面三个 fushi helper 与 `pollUntil` 默认都**不设自己的时限**：唯一的时限是测试的超时，
// 超时后收尾阶段按 what / reason 报出哪个条件没满足（`test/helpers/pending_wait.dart`）。

/// 等待 helper 自己的契约测试：拿恒 false 判据测「等不到时按 what 报失败」正是它的本职。
const Set<String> _waitContractTests = <String>{
  'test/helpers/wait_helpers_test.dart',
};

/// 存量账本：按文件冻结的预算等待，只减不增、登记数与现状相等；新写的一律不许登记。
/// BUG-5767 认出的存量与 `packages/*/test` 纳入扫描时认出的 33 处已于 2026-12-11 改成只看
/// 状态的等待（BUG-6050），只剩一处：
/// - `srsSettle`（34 个 SRS 页面测试共用）：「账本空且无待排帧」连续 3 轮就停、最多 400 轮。
///   改成无上限后 `srs_browse_page_test`「多选 → 批量暂停 → 撤销」挂满 10 分钟——有页面在
///   收尾后仍一直排着帧，那些用例实际靠 400 轮上限静默收场。要先逐个查清是哪段动画 / 哪个
///   在途操作停不下来，再改判据，不能直接去掉上限。
///
/// BUG-6055 收紧判据（「无出口、只有轮数」的定长等待后接正向断言也算）时认出的 74 个文件
/// 共 375 处，2026-12-12 按文件登记，清理条件：逐处按根因改成等断言读的那份状态
/// （`pumpUntilState` / `pumpRealUntilAsync` / `untilReal`），只为推进动画的改 fake 时钟
/// `pump(duration)`，改完一个文件就从这里删一行。manga_series_page_* 同类实例已全部改完，
/// 不在账。
const Map<String, int> _ledger = <String, int>{
  'test/srs/srs_test_support.dart': 1,
  '../packages/fushi_engine/test/ai/agent/agent_session_test.dart': 8,
  '../packages/fushi_engine/test/sync/assistant/agent_assistant_host_test.dart':
      2,
  'test/anki/anki_sync_client_section_test.dart': 3,
  'test/asr_host/asr_model_downloads_test.dart': 7,
  'test/corpus/library_corpus_service_test.dart': 2,
  'test/feedback/feedback_reply_background_test.dart': 2,
  'test/leaderboard_ui/leaderboard_ui_test.dart': 30,
  'test/media/audiobook/audiobook_play_request_coalesce_test.dart': 6,
  'test/media/drag_drop/plugin_package_drop_test.dart': 2,
  'test/media/import/book_import_dialog_epub_metadata_title_test.dart': 1,
  'test/media/manga/manga_ocr_follow_reader_test.dart': 16,
  'test/media/manga/manga_panel_prewarm_test.dart': 6,
  'test/media/manga/manga_series_page_phase_c_test.dart': 19,
  'test/media/manga/ocr/manga_ocr_job_registry_stop_test.dart': 5,
  'test/media/manga/ocr/manga_ocr_job_registry_test.dart': 2,
  'test/media/manga/online_manga_thumbnail_prefetch_test.dart': 4,
  'test/media/music/analysis/music_audio_analysis_service_test.dart': 2,
  'test/media/music/apple_music/apple_music_output_backend_test.dart': 2,
  'test/media/music/apple_music/apple_music_station_test.dart': 16,
  'test/media/music/lyrics/music_lyrics_live_test.dart': 5,
  'test/media/music/music_player_engine_failover_test.dart': 6,
  'test/media/music/music_queue_feed_test.dart': 3,
  'test/media/tags/tag_picker_sheet_test.dart': 7,
  'test/media/tracking/book_tracking_dialog_scrollbar_test.dart': 1,
  'test/media/tracking/media_tracking_settings_sync_sites_test.dart': 1,
  'test/media/tracking/tracking_failed_send_test.dart': 1,
  'test/media/tracking/tracking_page_f5_test.dart': 18,
  'test/media/tracking/tracking_page_test.dart': 33,
  'test/media/tracking/tracking_series_link_ui_test.dart': 13,
  'test/media/video/embedded_subtitle_disk_queue_test.dart': 5,
  'test/media/video/embedded_text_bridge_test.dart': 4,
  'test/media/video/online/anime_source_detail_page_test.dart': 1,
  'test/media/video/smart_subtitle_mask_test.dart': 1,
  'test/mining/advanced_mining/advanced_mining_controller_test.dart': 1,
  'test/mining/gal_hook_session_controller_test.dart': 2,
  'test/models/dictionary_format_upgrade_test.dart': 3,
  'test/ocr/manga_ocr_cancel_waits_exit_test.dart': 2,
  'test/pages/home_srs_panel_test.dart': 12,
  'test/pages/home_video_persisted_remote_list_test.dart': 6,
  'test/pages/illustrations_viewer_unread_blur_test.dart': 3,
  'test/pages/jimaku_search_identity_test.dart': 1,
  'test/pages/kavita_book_series_page_test.dart': 4,
  'test/pages/manga_fushi_page_test.dart': 6,
  'test/pages/media_server/media_server_continue_card_test.dart': 2,
  'test/pages/media_server/media_server_library_card_test.dart': 3,
  'test/pages/media_server/media_server_settings_entry_test.dart': 1,
  'test/pages/media_source_row_busy_scope_test.dart': 1,
  'test/pages/music/music_continue_listening_test.dart': 2,
  'test/pages/music/music_hidden_tracks_masthead_test.dart': 1,
  'test/pages/music/music_server_album_library_test.dart': 5,
  'test/pages/music/music_sources_pages_test.dart': 16,
  'test/pages/music_audio_effects_page_test.dart': 10,
  'test/pages/music_library_page_test.dart': 2,
  'test/pages/music_lyrics_page_test.dart': 8,
  'test/pages/reader_remote_audiobook_update_test.dart': 1,
  'test/pages/reader_remote_download_followups_test.dart': 5,
  'test/pages/reader_remote_sources_coexist_test.dart': 1,
  'test/pages/subtitle_search_panel_reliability_test.dart': 2,
  'test/pages/video_lookup_favorite_mirror_test.dart': 1,
  'test/presence/discord_presence_controller_test.dart': 9,
  'test/settings/settings_fold_services_manga_test.dart': 1,
  'test/srs/srs_conflicts_duplicates_test.dart': 1,
  'test/srs/srs_conflicts_held_delete_test.dart': 2,
  'test/srs/srs_conflicts_pending_adopt_test.dart': 1,
  'test/srs/srs_deck_list_first_sync_test.dart': 1,
  'test/srs/srs_history_page_test.dart': 1,
  'test/sync/book_series_sync_order_test.dart': 1,
  'test/sync/host_manifest_body_test.dart': 4,
  'test/sync/manga_ocr_host_cancel_waits_exit_test.dart': 7,
  'test/sync/remote_video_watched_label_stale_test.dart': 3,
  'test/sync/sync_resource_locks_test.dart': 1,
  'test/tools/sched_daemon_test.dart': 2,
  'test/utils/animated_avif_image_test.dart': 2,
  'test/utils/misc/desktop_audio_playback_native_play_future_test.dart': 3,
  'test/widgets/cover_remount_cache_test.dart': 1,
};

void main() {
  test('判据自检：认得预算轮询，不误伤 fake 时钟循环与普通循环', () {
    const String src = '''
Future<void> a(bool Function() done) async {
  for (int i = 0; i < 20 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
Future<void> b(dynamic tester, bool Function() done) async {
  for (int round = 0; round < 200 && (round < 5 || !done()); round++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 20));
  }
}
Future<void> c(dynamic tester, bool Function() done) async {
  for (int i = 0; i < 20 && !done(); i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}
Future<void> d(List<int> xs) async {
  for (int i = 0; i < xs.length; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
Future<void> _flush(dynamic tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
}
Future<void> e(dynamic tester, bool Function() ready) async {
  for (int i = 0; i < 80 && !ready(); i++) {
    await _flush(tester);
  }
}
Future<void> f(dynamic tester, bool Function() reached, dynamic proc) async {
  for (int i = 0; i < 40 && !reached(); i++) {
    await tester.sendKeyEvent(1);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  for (int i = 0; i < 200 && !proc.exited; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    proc.progress(i);
  }
  int quiet = 0;
  for (int round = 0; round < 30 && quiet < 2; round++) {
    await Future<void>.delayed(Duration.zero);
    quiet += await proc.sync();
  }
  List<int> rows = const <int>[];
  for (int i = 0; i < 200 && rows.isEmpty; i++) {
    await Future<void>.delayed(Duration.zero);
    rows = await proc.query();
  }
}
Future<void> g(dynamic tester, bool Function() done, List<int> xs) async {
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (done()) break;
  }
  for (int i = 0; 30 > i; i++) {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    if (done()) {
      break;
    }
  }
  for (int i = 0; 20 > i && !done(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  for (int i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
    for (final int x in xs) {
      if (x == i) break;
    }
  }
  for (int i = 0; i < 40; i++) {
    await tester.sendKeyEvent(1);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    if (done()) break;
  }
}
Future<void> h(dynamic tester, bool Function() done) async {
  int i = 0;
  while (i < 20 && !done()) { // HIT
    i++;
    await Future<void>.delayed(Duration.zero);
  }
  final Stopwatch sw = Stopwatch()..start();
  while (!done() && sw.elapsed < const Duration(seconds: 5)) { // HIT
    await Future<void>(() {});
  }
  final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) { // HIT
    await pumpEventQueue();
    if (done()) {
      print('done');
      break;
    }
  }
  do { // HIT
    await Future<void>.delayed(Duration.zero);
    done();
  } while (!done() && sw.elapsedMilliseconds < 5000);
  for (int i = 0; i < 20 && !done(); i++) { // HIT
    await Future<void>.delayed(Duration.zero);
    done();
  }
  while (!done()) {
    if (sw.elapsed > const Duration(seconds: 20)) throw StateError('hang');
    await Future<void>.delayed(Duration.zero);
  }
  while (sw.elapsed < const Duration(seconds: 1)) {
    await Future<void>.delayed(Duration.zero);
  }
  while (!done() && sw.elapsed < const Duration(seconds: 5)) { // HIT
    await Future<void>.delayed(Duration.zero);
    tester.poke();
  }
}
Future<void> k(bool Function() done, dynamic proc) async {
  final List<int> sizes = <int>[];
  final Stopwatch sw = Stopwatch()..start();
  while (!done() && sw.elapsed < const Duration(seconds: 10)) { // HIT
    await Future<void>.delayed(Duration.zero);
    sizes.add(1);
  }
  for (int i = 0; i < 20 && !done(); i++) { // HIT
    await Future<void>.delayed(Duration.zero);
    sizes.add(i);
  }
  while (!done()) { // HIT
    await Future<void>.delayed(Duration.zero);
    if (sw.elapsed > const Duration(seconds: 5)) break;
  }
  for (int i = 0; i < 20; i++) { // HIT
    if (done()) return;
    await Future<void>.delayed(Duration.zero);
  }
  for (int i = 0; i < 20 && !done(); i++) {
    await Future<void>.delayed(Duration.zero);
    proc.add(i);
  }
}
Future<void> m(bool Function() done, dynamic tester) async {
  final Stopwatch sw = Stopwatch()..start();
  while (!(done() || sw.elapsed > const Duration(seconds: 5))) { // HIT
    await Future<void>.delayed(Duration.zero);
  }
  bool expired() => sw.elapsed > const Duration(seconds: 5);
  while (!done() && !expired()) { // HIT
    await Future<void>.delayed(Duration.zero);
  }
  for (int i = 0; i < 20 && !done(); i++) { // HIT
    await Future<void>.delayed(Duration.zero);
    expect(1, 1);
  }
  for (int i = 0; i != 20 && !done(); i++) { // HIT
    await Future<void>.delayed(Duration.zero);
  }
  while (!done()) { // HIT
    await Future<void>.delayed(Duration.zero);
    final int ms = sw.elapsedMilliseconds;
    if (ms > 5000) break;
  }
  for (int i = 0; i < 20 && !done(); i++) { // HIT
    await Future<void>.delayed(Duration.zero);
    log('waiting');
  }
  final StreamController<int> events = StreamController<int>();
  for (int i = 0; i < 20 && !done(); i++) {
    await Future<void>.delayed(Duration.zero);
    events.add(i);
  }
}
void group1(bool Function() done) {
  final List<int> samples = <int>[];
  test('x', () async {
    for (int i = 0; i < 20 && !done(); i++) { // HIT
      await Future<void>.delayed(Duration.zero);
      samples.add(i);
    }
  });
}
''';
    expect(roundCappedRealWaits(src), <int>[
      2,
      7,
      26,
      45,
      51,
      55,
      62,
      82,
      87,
      91,
      98,
      102,
      113,
      121,
      125,
      129,
      133,
      // 德摩根形式、本地谓词、`!=` 上限、局部变量存的墙钟读数、体里只有 expect / log、
      // 往外层闭包声明的列表里采样：都还是在等。往 StreamController 里 add 是驱动。
      144,
      148,
      151,
      155,
      158,
      163,
      176,
    ]);
  });

  test('判据自检：只有轮数的定长等待，后接正向断言判命中，后接「没发生」断言不判', () {
    const String src = '''
Future<void> positive(dynamic tester, List<int> opened) async {
  await tester.runAsync(() async {
    for (int i = 0; i < 10; i++) { // HIT
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    }
  });
  expect(opened, hasLength(1));
}
Future<void> positiveOutside(dynamic tester, dynamic job) async {
  for (int i = 0; i < 10; i++) { // HIT
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  final dynamic j = job;
  expect(j, isNotNull);
}
Future<void> notNegative(dynamic tester, List<int> opened) async {
  for (int i = 0; i < 10; i++) { // HIT
    await Future<void>.delayed(Duration.zero);
  }
  expect(opened, isNot(isEmpty));
}
Future<void> negative(dynamic tester, List<int> opened, dynamic job) async {
  for (int i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(opened, isEmpty);
  for (int i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(job, isNull);
  for (int i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(opened, hasLength(0));
  for (int i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  expect(find.text('x'), findsNothing);
}
Future<void> noAssertion(dynamic tester) async {
  for (int i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
  await tester.tap(1);
}
Future<void> _settle(dynamic tester) async {
  for (int i = 0; i < 10; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await tester.pump();
  }
}
Future<void> viaHelper(dynamic tester, List<int> opened) async {
  await _settle(tester); // HIT
  expect(opened, hasLength(1));
}
Future<void> viaHelperNegative(dynamic tester, List<int> opened) async {
  await _settle(tester);
  expect(opened, isEmpty);
}
Future<void> viaHelperThenAction(dynamic tester) async {
  await _settle(tester);
  await tester.tap(1);
}
Future<void> fakeClock(dynamic tester, List<int> opened) async {
  for (int i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(opened, hasLength(1));
}
''';
    final List<String> lines = src.split('\n');
    expect(roundCappedRealWaits(src), <int>[
      for (int i = 0; i < lines.length; i++)
        if (lines[i].contains('// HIT')) i + 1,
    ]);
  });

  test('判据自检：逐项走清单的 for（循环变量在体内当数据读）不算等待预算', () {
    const String src = '''
Future<void> a(bool Function() done, List<String> keys, dynamic s) async {
  final List<Future<void>> writes = <Future<void>>[];
  for (int i = 0; !done() && i < keys.length; i++) {
    await Future<void>.delayed(Duration.zero);
    writes.add(s.write(keys[i]));
  }
}
Future<void> b(bool Function() done) async {
  for (int i = 0; i < 60; i++) {
    if (i >= 4 && done()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
''';
    expect(roundCappedRealWaits(src), <int>[9]);
  });

  test('判据自检：认得交给等待（含本地包装、包装套包装）的恒值判据，不误伤看状态的判据', () {
    const String src = '''
Future<void> settle(dynamic tester, bool Function() done) async {
  await pumpRealUntil(tester, done, what: 'x', minRounds: 5);
}
Future<void> outer(dynamic tester, {required bool Function() until}) =>
    settle(tester, until);
Future<void> viaClosure(dynamic tester, bool Function() until) async {
  await tester.runAsync(() async {
    await untilRealAsync(() async {
      await tester.pump();
      return until();
    }, what: 'u');
  });
}
Future<void> notAWait(bool Function() f) async => f();
Future<void> t(dynamic tester, dynamic n, dynamic x, bool ready) async {
  await settle(tester, () => false); // HIT
  await settle(tester, () => true); // HIT
  await outer(tester, until: () => false); // HIT
  await viaClosure(tester, () { return false; }); // HIT
  await untilReal(() => (false), what: 'x'); // HIT
  await untilRealAsync(() async => true, what: 'x'); // HIT
  await untilListenable(n, () => false, what: 'x'); // HIT
  await settle(tester, () => ready);
  await settle(tester, () => !ready);
  await outer(tester, until: () => ready);
  await notAWait(() => false);
  await x.settle(tester, () => ready);
  await untilReal(() { return ready; }, what: 'x');
}
''';
    final List<String> lines = src.split('\n');
    expect(constantConditionWaits(src), <int>[
      for (int i = 0; i < lines.length; i++)
        if (lines[i].contains('// HIT')) i + 1,
    ]);
  });

  test('test/ 下没有交给等待的恒值判据（() => false 必然超时、() => true 是按轮数猜）', () {
    final List<String> hits = <String>[];
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      if (_waitContractTests.contains(path)) continue;
      for (final int line in constantConditionWaits(e.readAsStringSync())) {
        hits.add('$path:$line');
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          '等待的判据要读被测对象的真实状态（存储队列空了、请求答完了、回调答复了、'
          '路由出栈了…）；断言「不会发生」时先等那件可能发生的事的完成信号：\n'
          '${hits.join('\n')}',
    );
  });

  test(
    '判据自检：认得 testWidgets 里 runAsync 外的 untilReal*（含本地包装），不误伤 runAsync 内与普通 test',
    () {
      const String src = '''
Future<void> settle(bool Function() done) => untilReal(done, what: 'x');
Future<void> inRealZone(dynamic tester, bool Function() done) =>
    tester.runAsync(() => untilReal(done, what: 'x'));
Future<void> contentReady(dynamic tester) => untilRealAsync(() async {
  await tester.pump();
  return true;
}, what: 'x');
void main() {
  testWidgets('a', (WidgetTester tester) async {
    await untilReal(() => ready, what: 'x'); // HIT
    await untilRealAsync(() async => ready, what: 'x'); // HIT
    await settle(() => ready); // HIT
    await tester.runAsync(() async {
      await untilReal(() => ready, what: 'x');
      await contentReady(tester);
    });
    await inRealZone(tester, () => ready);
    await pumpRealUntil(tester, () => ready, what: 'x');
  });
  widgetCase('b', (WidgetTester tester) async {
    await settle(() => ready); // HIT
  });
  test('c', () async {
    await untilReal(() => ready, what: 'x');
    await settle(() => ready);
  });
}
''';
      final List<String> lines = src.split('\n');
      expect(currentZoneWaitsInWidgetTests(src), <int>[
        for (int i = 0; i < lines.length; i++)
          if (lines[i].contains('// HIT')) i + 1,
      ]);
    },
  );

  test(
    'test/ 下 testWidgets 里没有 runAsync 外的 untilReal / untilRealAsync（fake zone 里挂死）',
    () {
      final List<String> hits = <String>[];
      for (final FileSystemEntity e in Directory(
        'test',
      ).listSync(recursive: true)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final String path = e.path.replaceAll(r'\', '/');
        for (final int line in currentZoneWaitsInWidgetTests(
          e.readAsStringSync(),
        )) {
          hits.add('$path:$line');
        }
      }
      expect(
        hits,
        isEmpty,
        reason:
            'testWidgets 里等真异步用 pumpRealUntil / pumpRealUntilAsync（每轮 runAsync 让出 + '
            'pump），或把整段放进 tester.runAsync(...)：\n${hits.join('\n')}',
      );
    },
  );

  test('判据自检：认得等待与紧随断言读的状态错位，不误伤同一状态、控件树与写明的屏障', () {
    const String src = '''
Future<void> waitUntil(bool Function() done) => untilReal(done, what: 'x');
Future<void> settle(dynamic tester, bool Function() until) =>
    pumpRealUntil(tester, until, what: 'x');
Future<void> t(dynamic tester, dynamic service, dynamic loopback, dynamic job,
    dynamic platform, dynamic hooks) async {
  await untilReal(() => loopback.grabRecentCalls != 0, what: 'x'); // HIT
  expect(service.entries, hasLength(1));
  await waitUntil(() => loopback.grabRecentCalls != 0); // HIT
  await Future<void>.delayed(const Duration(milliseconds: 5));
  expect(service.entries.single.fallbackReason, 'x');
  await settle(tester, () => hooks.inFlight == false); // HIT
  await tester.pump();
  final int n = 1;
  expect(service.events, isEmpty);
  await tester.runAsync(() async {
    await untilReal(() => loopback.done, what: 'x'); // HIT
  });
  expect(service.entries, isEmpty);
  await untilReal(() => job.isTerminal, what: 'x');
  expect(job.status, 'cancelled');
  await untilReal(() => platform.player != null, what: 'x');
  final dynamic player = platform.player!;
  expect(player.landed, isFalse);
  bool done() => service.entries.isNotEmpty;
  await waitUntil(done);
  expect(service.entries.single, 'x');
  await settle(tester, () => service.loaded);
  expect(find.text('x'), findsOneWidget);
  await settle(tester, () => find.text('x').evaluate().isNotEmpty);
  expect(service.loaded, isTrue);
  // 屏障：PUT 被 gate 卡住时待传槽位已登记。
  await untilReal(() => loopback.grabRecentCalls != 0, what: 'x');
  expect(service.entries, hasLength(1));
  // 屏障：
  await untilReal(() => loopback.grabRecentCalls != 0, what: 'x'); // HIT
  expect(service.entries, hasLength(1));
  await untilReal(() => loopback.grabRecentCalls != 0, what: 'x');
  service.poke();
  expect(service.entries, hasLength(1));
  await untilListenable(service, () => service.ready, what: 'x');
  expect(service.value, 1);
}
''';
    final List<String> lines = src.split('\n');
    expect(mismatchedWaitAssertions(src), <int>[
      for (int i = 0; i < lines.length; i++)
        if (lines[i].contains('// HIT')) i + 1,
    ]);
  });

  test('test/ 下紧随等待的断言读的是等待判据读过的状态（否则写明屏障）', () {
    final List<String> hits = <String>[];
    for (final FileSystemEntity e in Directory(
      'test',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final String path = e.path.replaceAll(r'\', '/');
      if (_waitContractTests.contains(path)) continue;
      for (final int line in mismatchedWaitAssertions(e.readAsStringSync())) {
        hits.add('$path:$line');
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          '等到的条件就是随后断言依赖的终态：等的是中间状态 / 另一个对象，断言就读到没收尾的'
          '状态（满载时红），等的是正确实现不会出现的状态就挂到超时。改成等断言读的那份状态；'
          '等的确实是它「之前一定已发生」的标志时，在等待前写 `// 屏障：<理由>`：\n'
          '${hits.join('\n')}',
    );
  });

  test('test/ 与 packages/*/test 下没有新的轮数 / 墙钟预算封顶的真实时钟等待（存量只减不增）', () {
    final Map<String, int> counts = <String, int>{};
    final List<String> lines = <String>[];
    for (final File file in _scannedTestSources()) {
      final String path = file.path.replaceAll(r'\', '/');
      for (final int line in roundCappedRealWaits(file.readAsStringSync())) {
        counts[path] = (counts[path] ?? 0) + 1;
        lines.add('$path:$line');
      }
    }
    final List<String> problems = <String>[
      for (final String path in <String>{...counts.keys, ..._ledger.keys})
        if ((counts[path] ?? 0) > (_ledger[path] ?? 0))
          '$path：${_ledger[path] ?? 0} → ${counts[path]} 处。新增的改用 '
              'untilListenable（有变化信号）/ pumpRealUntil（testWidgets）/ '
              'untilReal（其余）/ pollUntil（packages/*/test），只看状态，不许往账本里加'
        else if ((counts[path] ?? 0) < (_ledger[path] ?? 0))
          '$path：已从 ${_ledger[path]} 减到 ${counts[path] ?? 0} 处，把 _ledger '
              '里的登记数改成 ${counts[path] ?? 0}'
              '${counts[path] == null ? '（删掉这一行）' : ''}',
    ];
    expect(
      problems,
      isEmpty,
      reason: '${problems.join('\n')}\n\n当前全部命中：\n${lines.join('\n')}',
    );
  });
}

/// 守卫扫的测试源码：`fushi/test` 与每个 `packages/<包>/test`（工作目录是 `fushi/`）。
List<File> _scannedTestSources() {
  final List<Directory> roots = <Directory>[
    Directory('test'),
    for (final FileSystemEntity pkg in Directory('../packages').listSync())
      if (pkg is Directory && Directory('${pkg.path}/test').existsSync())
        Directory('${pkg.path}/test'),
  ];
  return <File>[
    for (final Directory root in roots)
      for (final FileSystemEntity e in root.listSync(recursive: true))
        if (e is File && e.path.endsWith('.dart')) e,
  ];
}
