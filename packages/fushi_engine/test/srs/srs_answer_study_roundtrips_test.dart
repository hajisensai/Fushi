// 复习页「评分 → 下一张」的往返守卫与基准。
//
// 一次作答 = 预览（一次内核命令）+ 写日志 / 刷缓存 / 排队（同一次 `apply` 命令，study.rs）：内核命令数是常数，
// 不随库大小增长；计数、下一张、预取的猜测都出自这一次排队（复习页不再另调 deckSummary / nextCard）。
//
// 基准（手动；默认跳过）：FUSHI_SRS_ANSWER_BENCH=<笔记数>（每条两张卡）dart test test/srs/srs_answer_study_roundtrips_test.dart
// 库开在临时文件上、走后台 isolate 连接（与 app 相同）。大库导入很慢：再设 FUSHI_SRS_ANSWER_BENCH_DB=<库目录>，
// 目录不存在时只导入并存到那里（不计时作答），存在时拷一份来量（前后两版量同一份库）。
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsReviewLog;
import 'package:test/test.dart';

import 'apkg/apkg_test_support.dart';
import 'apkg/srs_apkg_import_bench_test.dart' show benchApkg;
import 'apkg/srs_apkg_import_test.dart' show kFullOptions;
import 'support/srs_query_counter.dart';
import 'support/srs_test_storage.dart';

const String _uid = '01928c3e-0000-7000-8000-0000000a5e01';

Future<(SrsDbStore, SrsReadCounter)> _open({
  bool inline = true,
  String? path,
  String? copyFrom,
}) async {
  final SrsReadCounter counter = SrsReadCounter();
  final Directory tmp = Directory.systemTemp.createTempSync('srs_ans_');
  // 基准缓存的是一个新代库目录：拷进临时目录再开（不改缓存）。
  if (copyFrom != null) copyTestSrsLibrary(copyFrom, tmp.path);
  addTearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // 句柄晚释放。
    }
  });
  if (path != null) Directory(path).createSync(recursive: true);
  final TestSrs srs = openTestSrsIn(path ?? tmp.path);
  final SrsDbStore store = await SrsDbStore.open(
    core: srs.core,
    profileUid: _uid,
    deviceId: 'dev',
    engine: const FakeFsrsEngine(),
    fallbackRolloverHour: () => 4,
  );
  return (store, counter);
}

Future<void> _import(SrsDbStore store, int notes) async {
  await importAnkiPackage(
    store: store,
    bytes: benchApkg(notes),
    storeMedia: (String name, Uint8List b, String _) async => name,
    options: kFullOptions,
    zstdDecompress: (Uint8List b) => null,
  );
}

/// 卡最多的顶层牌组。
Future<String> _biggestRoot(SrsDbStore store) async =>
    (await store.deckSummaries())
        .where((SrsDeckSummary d) => d.depth == 0)
        .reduce(
          (SrsDeckSummary a, SrsDeckSummary b) =>
              a.totalCards >= b.totalCards ? a : b,
        )
        .deck
        .id;

/// 一次作答的开销：内核命令数与 Drift 语句数。
typedef _Cost = ({int core, int statements});

/// 连答 [answers] 张（都按「良好」），返回每次作答的最大开销。每次都核对排出的下一张与重新排队一致。
Future<_Cost> _answerLoop(
  SrsDbStore store,
  SrsReadCounter counter,
  String deck,
  int answers,
) async {
  String? next = (await store.studyState(deck))!.next;
  int core = 0;
  int statements = 0;
  for (int i = 0; i < answers && next != null; i++) {
    final int before = store.debugCoreCommands;
    counter.reset();
    final SrsAnswerOutcome out = await store.answerAndStudy(
      next,
      3,
      studyDeckId: deck,
    );
    core = core > store.debugCoreCommands - before
        ? core
        : store.debugCoreCommands - before;
    final int s = counter.count('select') + counter.count('insert');
    statements = statements > s ? statements : s;
    final SrsStudyState plan = out.study!;
    final SrsStudyState fresh = (await store.studyState(deck))!;
    expect(plan.next, fresh.next);
    expect(plan.summary.newCount, fresh.summary.newCount);
    expect(plan.summary.learnCount, fresh.summary.learnCount);
    expect(plan.summary.reviewCount, fresh.summary.reviewCount);
    next = plan.next;
  }
  return (core: core, statements: statements);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('评分 → 下一张：两次内核命令，开销不随库大小增长，排出的下一张与重新排队一致', () async {
    final (SrsDbStore store, SrsReadCounter counter) = await _open();
    await _import(store, 30);
    final String deck = await _biggestRoot(store);
    final _Cost small = await _answerLoop(store, counter, deck, 5);
    await _import(store, 300);
    final _Cost large = await _answerLoop(store, counter, deck, 5);
    // 预览 + apply（写入、刷新、排队一起）。
    expect(small.core, 2, reason: 'small: $small');
    expect(large.core, 2, reason: 'large: $large');
    expect(
      large.statements,
      lessThanOrEqualTo(small.statements),
      reason: 'small=$small large=$large [${counter.summary()}]',
    );
  });

  test('翻面前用时随日志落库、读回（内核原样保留 qdur）；超过总用时的按总用时记', () async {
    final (SrsDbStore store, SrsReadCounter _) = await _open();
    await _import(store, 3);
    final String deck = await _biggestRoot(store);
    final String first = (await store.studyState(deck))!.next!;
    final SrsAnswerOutcome a = await store.answerAndStudy(
      first,
      3,
      durationMs: 5200,
      questionMs: 3100,
      studyDeckId: deck,
    );
    expect(a.log.durationMs, 5200);
    expect(a.log.questionMs, 3100);
    final String second = a.study!.next!;
    final SrsAnswerOutcome b = await store.answerAndStudy(
      second,
      3,
      durationMs: 2000,
      questionMs: 9000,
    );
    expect(b.log.questionMs, 2000);
    final String third = (await store.studyState(deck))!.next!;
    final SrsAnswerOutcome c = await store.answerAndStudy(
      third,
      3,
      durationMs: 1000,
    );
    expect(c.log.questionMs, isNull);

    final Map<String, List<SrsReviewLog>> logs = await store.logsOfCards(
      <String>[first, second, third],
    );
    SrsReviewLog read(String card, String id) =>
        logs[card]!.singleWhere((SrsReviewLog l) => l.id == id);
    expect(read(first, a.log.id).questionMs, 3100);
    expect(read(first, a.log.id).durationMs, 5200);
    expect(read(first, a.log.id).extra, isNot(contains('qdur')));
    expect(read(second, b.log.id).questionMs, 2000);
    expect(read(third, c.log.id).questionMs, isNull);
  });

  test('srsQuestionMsWithin：null 照旧、负数按 0、不超过总用时', () {
    expect(srsQuestionMsWithin(null, 5000), isNull);
    expect(srsQuestionMsWithin(-3, 5000), 0);
    expect(srsQuestionMsWithin(7000, 5000), 5000);
    expect(srsQuestionMsWithin(7000, -1), 0);
    expect(srsQuestionMsWithin(1200, 5000), 1200);
  });

  final String? bench = Platform.environment['FUSHI_SRS_ANSWER_BENCH'];
  test(
    '基准：评分 → 下一张',
    () async {
      final String? cached = Platform.environment['FUSHI_SRS_ANSWER_BENCH_DB'];
      final bool build = cached != null && !Directory(cached).existsSync();
      final (SrsDbStore store, SrsReadCounter counter) = await _open(
        inline: false,
        path: build ? cached : null,
        copyFrom: build ? null : cached,
      );
      final Stopwatch imp = Stopwatch()..start();
      if (cached == null || build) await _import(store, int.parse(bench!));
      if (build) {
        stdout.writeln('BENCH built $cached in ${imp.elapsedMilliseconds}ms');
        return;
      }
      // 第一次排队（牌组列表的计数）建常驻队列（native/fushi_fsrs/src/store/queue.rs）：整份读一遍缓存行与
      // 30 天日志；之后的排队只做增量。
      final Stopwatch open = Stopwatch()..start();
      final String deck = await _biggestRoot(store);
      final SrsStudyState first = (await store.studyState(deck))!;
      stdout.writeln(
        'BENCH import=${imp.elapsedMilliseconds}ms '
        'firstStudy=${open.elapsedMilliseconds}ms deck=$deck '
        'total=${first.summary.totalCards} new=${first.summary.newCount} '
        'learn=${first.summary.learnCount} review=${first.summary.reviewCount}',
      );
      String? next = first.next;
      final List<int> ms = <int>[];
      int core = 0;
      int statements = 0;
      // 前 40 张评「良好」（复习卡出队），再 20 张评「重来」（进重学队列：学习卡路径）。
      for (int i = 0; i < 60 && next != null; i++) {
        final int before = store.debugCoreCommands;
        counter.reset();
        final Stopwatch sw = Stopwatch()..start();
        final SrsAnswerOutcome out = await store.answerAndStudy(
          next,
          i < 40 ? 3 : 1,
          studyDeckId: deck,
        );
        ms.add(sw.elapsedMicroseconds);
        core += store.debugCoreCommands - before;
        statements += counter.count('select') + counter.count('insert');
        next = out.study!.next;
      }
      // 前几次含首轮 worker / 语句缓存预热，只看稳定段。
      final List<int> again = ms.length > 40
          ? (ms.sublist(40)..sort())
          : <int>[0];
      final List<int> steady = ms.sublist(5, ms.length.clamp(5, 40))..sort();
      stdout.writeln(
        'BENCH answers=${ms.length} median=${steady[steady.length ~/ 2] / 1000}ms '
        'p90=${steady[(steady.length * 9) ~/ 10] / 1000}ms '
        'first=${ms.first / 1000}ms '
        'core/answer=${core / ms.length} drift/answer=${statements / ms.length} '
        'again(n=${ms.length > 40 ? ms.length - 40 : 0}) median=${again[again.length ~/ 2] / 1000}ms',
      );
    },
    skip: bench == null ? 'set FUSHI_SRS_ANSWER_BENCH=<notes>' : false,
    timeout: const Timeout(Duration(minutes: 120)),
  );
}
