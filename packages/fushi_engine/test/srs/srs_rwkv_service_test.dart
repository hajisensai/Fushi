// RWKV 排程接入：日志 → 回放行的转换规则、服务的增量追加 / 退回重放 / 检查点 / 全量重建 / 快照缓存 / 自动下载失败、
// store 的 RWKV-Instant 排队（按此刻的 R 选复习卡、不看到期日、同日间隔守卫、计数同口径）。
// 后端用替身（真库 + 真权重的端到端在 packages/fushi_rwkv 的测试里）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_cli/fushi_cli.dart' show CtlCall, CtlRoute;
import 'package:fushi_engine/srs/srs_browse.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_ctl_routes.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_op_ledger.dart';
import 'package:fushi_engine/srs/srs_projections.dart';
import 'package:fushi_engine/srs/srs_purge.dart';
import 'package:fushi_engine/srs/srs_rwkv_models.dart';
import 'package:fushi_engine/srs/srs_rwkv_service.dart';
import 'package:fushi_engine/srs/srs_stats.dart';
import 'package:fushi_engine/srs/srs_stats_loader.dart';
import 'package:fushi_rwkv/fushi_rwkv.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:test/test.dart' as package_test;
import 'package:fushi_engine/srs/srs_storage.dart';

import 'support/srs_fake_engine.dart';
import 'support/srs_rwkv_transcript.dart';
import 'support/srs_rwkv_wait.dart';
import 'support/srs_stats_rows.dart';
import 'support/srs_test_storage.dart';
import '../support/poll_until.dart';

const String kProfile = '01928c3e-0000-7000-8000-0000000000aa';
const int kDay = 86400000;

/// 夹具库的「今天」所用的 UTC 偏移（分钟）：冻结的对拍记录是在 UTC+8 下录的。
const int kFixtureUtcOffsetMin = 8 * 60;

/// 正在跑的用例名：对拍记录（support/srs_rwkv_transcript.dart）的键。
String _currentTest = '';

/// 同 package:test 的 `test`，另记下用例名。
void test(String name, dynamic Function() body) => package_test.test(name, () {
  _currentTest = name;
  return body();
});

/// 记录收到的命令；查询按卡的数字 id 给 [r]（没设的给 [defaultR]）。快照 = 已回放的卡（JSON）。
/// 撤销日志与分数表照原生契约模拟：append 记 (标签, 卡, 时刻)，unappend 只撤最近一条，rewindFrom 撤掉
/// 时刻 ≥ 它的条目（日志之前有 replay / restore 进来的行而够不着时返回 null）；分数表按 (卡, 版本) 命中，
/// append / unappend 作废同卡的项，replay / reset / restore 清空日志与表。
/// [replayedCards] 是回放顺序：RWKV 的结果取决于顺序，与一次全量回放的顺序相同才算精确。
class _FakeBackend implements SrsRwkvBackend {
  /// 对拍记录：挂到用例的记录上之后（[_Fixture.service]），每次调用记一条。关闭之后的调用不记
  /// （那时编排已经放手，残留的后台调用先后不定）。
  SrsRwkvTranscript? _t;
  List<Object?>? _log;

  void attach(SrsRwkvTranscript t) {
    if (_t != null) return;
    _t = t;
    _log = t.openBackend();
  }

  void _rec(List<Object?> Function(SrsRwkvTranscript t) event) {
    final SrsRwkvTranscript? t = _t;
    if (t == null || closed) return;
    _log!.add(event(t));
    t.events++;
  }

  final List<int> replayedCards = <int>[];
  final Map<int, double> r = <int, double>{};
  double defaultR = 0.5;
  int resets = 0;
  int restores = 0;
  int queries = 0;
  int appends = 0;

  /// 直接查询（[query]，不进分数表）的次数与行数：浏览页的保持率、统计页的此刻 R、检查器曲线走这里。
  int directQueries = 0;
  int directRows = 0;

  /// 每次直接查询的行数（按调用顺序）。
  final List<int> directBatches = <int>[];

  /// 经 [append] 进撤销日志的行数 / 经 [replay] 整块回放的行数。
  int appendedRows = 0;
  int replayedRows = 0;
  int unappends = 0;
  int rewinds = 0;
  final List<String> snapshotPaths = <String>[];
  final List<String> restorePaths = <String>[];
  bool failSnapshotWrite = false;

  /// 分数表重算过的行数（[updateScores] 的行 + [requeryScores] 的项）。
  int scoredRows = 0;
  int requeries = 0;
  int clears = 0;
  final List<(int, int, int)> journal = <(int, int, int)>[];
  final Map<int, (int, double)> scores = <int, (int, double)>{};
  bool closed = false;

  /// 没单独设过的卡在 [defaultR] 上按创建顺序加一个极小的量：R 完全相同时内核按卡 id（随机 UUID）
  /// 决胜，出卡顺序每次跑都不一样，对拍记录就不可复现；错开之后并列的卡一律按创建顺序出。
  double _r(int card) {
    final double? own = r[card];
    if (own != null) return own;
    final int? order = _t?.creationOrder(card);
    return order == null ? defaultR : defaultR + order * 1e-6;
  }

  @override
  Future<bool> append(RwkvRows rows, List<int> tags, List<int> ats) async {
    appends++;
    appendedRows += rows.length;
    for (int i = 0; i < rows.length; i++) {
      if (journal.isNotEmpty && ats[i] < journal.last.$3) {
        throw StateError('append out of time order');
      }
      replayedCards.add(rows.cardIdAt(i));
      journal.add((tags[i], rows.cardIdAt(i), ats[i]));
      scores.remove(rows.cardIdAt(i));
    }
    _rec(
      (SrsRwkvTranscript t) => <Object?>[
        'append',
        <Object?>[
          for (int i = 0; i < rows.length; i++)
            <Object?>[...t.row(rows, i), t.tag(tags[i]), t.time(ats[i])],
        ],
      ],
    );
    return true;
  }

  void _pop() {
    final (int _, int card, int _) = journal.removeLast();
    expect(replayedCards.removeLast(), card);
    scores.remove(card);
  }

  @override
  Future<bool> unappend(int tag) async {
    final bool hit = journal.isNotEmpty && journal.last.$1 == tag;
    _rec((SrsRwkvTranscript t) => <Object?>['unappend', t.tag(tag), hit]);
    if (!hit) return false;
    unappends++;
    _pop();
    return true;
  }

  @override
  Future<int?> rewindFrom(int atMs, int floorMs) async {
    if (floorMs >= atMs) {
      _rec(
        (SrsRwkvTranscript t) => <Object?>[
          'rewind',
          t.time(atMs),
          t.time(floorMs),
          null,
        ],
      );
      return null;
    }
    final int keep = journal.indexWhere(((int, int, int) e) => e.$3 >= atMs);
    final int from = keep < 0 ? journal.length : keep;
    rewinds++;
    final int n = journal.length - from;
    _rec(
      (SrsRwkvTranscript t) => <Object?>[
        'rewind',
        t.time(atMs),
        t.time(floorMs),
        n,
      ],
    );
    for (int i = 0; i < n; i++) {
      _pop();
    }
    return n;
  }

  @override
  Future<void> clearScores() async {
    _rec((SrsRwkvTranscript t) => <Object?>['clear']);
    clears++;
    scores.clear();
  }

  /// 给了就让 [lookupScores] 抛它（模拟 worker 崩了 / 已关）。
  Error? lookupError;

  @override
  Future<RwkvScoreLookup> lookupScores(
    Int64List cardIds,
    Uint64List versions,
  ) async {
    final Error? error = lookupError;
    if (error != null) {
      _rec((SrsRwkvTranscript t) => <Object?>['lookup', 'error']);
      throw error;
    }
    final Float32List out = Float32List(cardIds.length);
    final Uint8List found = Uint8List(cardIds.length);
    for (int i = 0; i < cardIds.length; i++) {
      final (int, double)? e = scores[cardIds[i]];
      if (e != null && e.$1 == versions[i]) {
        out[i] = e.$2;
        found[i] = 1;
      } else {
        out[i] = double.nan;
      }
    }
    _rec(
      (SrsRwkvTranscript t) => <Object?>[
        'lookup',
        t.sortedByCard(<List<Object?>>[
          for (int i = 0; i < cardIds.length; i++)
            <Object?>[
              t.card(cardIds[i]),
              t.version(t.card(cardIds[i]), versions[i]),
              found[i] == 1 ? out[i] : null,
            ],
        ]),
      ],
    );
    return RwkvScoreLookup(out, found);
  }

  @override
  Future<Float32List> updateScores(
    RwkvRows rows,
    Uint64List versions,
    Int64List anchorsMs,
  ) async {
    queries++;
    scoredRows += rows.length;
    final Float32List out = Float32List(rows.length);
    for (int i = 0; i < rows.length; i++) {
      out[i] = _r(rows.cardIdAt(i));
      scores[rows.cardIdAt(i)] = (versions[i], out[i]);
    }
    _rec(
      (SrsRwkvTranscript t) => <Object?>[
        'update',
        t.sortedByCard(<List<Object?>>[
          for (int i = 0; i < rows.length; i++)
            <Object?>[
              ...t.row(rows, i),
              t.version(t.card(rows.cardIdAt(i)), versions[i]),
              anchorsMs[i] < 0 ? null : t.time(anchorsMs[i]),
              out[i],
            ],
        ]),
      ],
    );
    return out;
  }

  final List<int> removed = <int>[];

  @override
  Future<int> removeScores(Int64List cardIds) async {
    int n = 0;
    for (final int id in cardIds) {
      removed.add(id);
      if (scores.remove(id) != null) n++;
    }
    final int gone = n;
    _rec(
      (SrsRwkvTranscript t) => <Object?>[
        'remove',
        <String>[for (final int id in cardIds) t.card(id)]..sort(),
        gone,
      ],
    );
    return n;
  }

  @override
  Future<int> requeryScores(int today, int nowMs) async {
    requeries++;
    scoredRows += scores.length;
    for (final int card in scores.keys.toList()) {
      scores[card] = (scores[card]!.$1, _r(card));
    }
    _rec(
      (SrsRwkvTranscript t) => <Object?>[
        'requery',
        today,
        t.time(nowMs),
        scores.length,
      ],
    );
    return scores.length;
  }

  void setR(String cardId, double value) =>
      r[SrsIds.ankiNumericIds(<String>[cardId]).single] = value;

  @override
  Future<void> replay(RwkvRows rows) async {
    _rec((SrsRwkvTranscript t) => <Object?>['replay', t.rowList(rows)]);
    journal.clear();
    replayedRows += rows.length;
    for (int i = 0; i < rows.length; i++) {
      replayedCards.add(rows.cardIdAt(i));
      scores.remove(rows.cardIdAt(i));
    }
  }

  @override
  Future<Float32List> query(RwkvRows rows) async {
    _rec(
      (SrsRwkvTranscript t) => <Object?>[
        'query',
        t.sortedByCard(<List<Object?>>[
          for (int i = 0; i < rows.length; i++) t.row(rows, i),
        ]),
      ],
    );
    queries++;
    directQueries++;
    directRows += rows.length;
    directBatches.add(rows.length);
    return Float32List.fromList(<double>[
      for (int i = 0; i < rows.length; i++) _r(rows.cardIdAt(i)),
    ]);
  }

  @override
  Future<Uint8List> snapshot() async =>
      Uint8List.fromList(utf8.encode(jsonEncode(replayedCards)));

  @override
  Future<void> restore(Uint8List snapshot) async {
    restores++;
    journal.clear();
    scores.clear();
    replayedCards
      ..clear()
      ..addAll(
        (jsonDecode(utf8.decode(snapshot)) as List<Object?>).cast<int>(),
      );
  }

  @override
  Future<void> snapshotToFile(String path) async {
    snapshotPaths.add(path);
    _rec(
      (SrsRwkvTranscript t) => <Object?>[
        'snapshot',
        p.basename(path),
        !failSnapshotWrite,
      ],
    );
    if (failSnapshotWrite) {
      await File(path).writeAsString('partial');
      throw const FileSystemException('injected snapshot write failure');
    }
    await File(path).writeAsBytes(await snapshot(), flush: true);
  }

  @override
  Future<void> restoreFromFile(String path) async {
    restorePaths.add(path);
    try {
      await restore(await File(path).readAsBytes());
    } catch (_) {
      _rec(
        (SrsRwkvTranscript t) => <Object?>['restore', p.basename(path), false],
      );
      rethrow;
    }
    _rec((SrsRwkvTranscript t) => <Object?>['restore', p.basename(path), true]);
  }

  @override
  Future<void> reset() async {
    _rec((SrsRwkvTranscript t) => <Object?>['reset']);
    resets++;
    if (resetGate != null && !resetEntered.isCompleted) resetEntered.complete();
    await resetGate?.future;
    journal.clear();
    scores.clear();
    replayedCards.clear();
  }

  /// 给了就卡在 reset 上（模拟全量重建跑了很久）；[resetEntered] 在进入时完成。
  Completer<void>? resetGate;
  final Completer<void> resetEntered = Completer<void>();

  @override
  Future<void> close() async {
    _rec((SrsRwkvTranscript t) => <Object?>['close']);
    closed = true;
  }
}

/// 被测服务外面记两个打分入口的参数与返回值、状态事件（对拍记录）。编排本身不改。
class _RecordedService extends SrsRwkvService {
  _RecordedService({
    required SrsDbStore store,
    required super.models,
    required super.snapshotDir,
    required super.openBackend,
    required SrsRwkvTranscript transcript,
    required ({List<Object?> store, List<Object?> status, List<Object?> scores})
    channels,
    super.journalSeed,
  }) : _t = transcript,
       _scores = channels.scores,
       super(store: SrsRwkvRecordingStore(store, transcript, channels.store)) {
    statusChanges.listen((SrsRwkvStatus s) {
      channels.status.add(<Object?>[
        s.phase.name,
        s.done,
        s.total,
        s.error != null,
      ]);
      transcript.events++;
    });
  }

  final SrsRwkvTranscript _t;
  final List<Object?> _scores;

  List<Object?> _result(List<SrsRwkvCandidate> cards, List<double>? scores) =>
      scores == null
      ? const <Object?>[]
      : _t.sortedByCard(<List<Object?>>[
          for (int i = 0; i < cards.length; i++)
            <Object?>[
              _t.cardOfId(cards[i].id),
              // NaN 不是合法 JSON 数字。
              scores[i].isFinite ? scores[i] : 'NaN',
            ],
        ]);

  @override
  Future<List<double>?> instantRetrievability(
    List<SrsRwkvCandidate> cards, {
    required int atMs,
  }) async {
    final List<double>? out = await super.instantRetrievability(
      cards,
      atMs: atMs,
    );
    _scores.add(<Object?>[
      'instant',
      _t.time(atMs),
      cards.length,
      out != null,
      _result(cards, out),
    ]);
    _t.events++;
    return out;
  }

  /// 「此刻」打分（[currentRetrievability] 也经这里）：每个时刻记一条，与一次一个时刻时的记录同形。
  @override
  Future<List<List<double>>?> currentRetrievabilityAt(
    List<SrsRwkvCandidate> cards, {
    required List<int> atMs,
  }) async {
    final List<List<double>>? out = await super.currentRetrievabilityAt(
      cards,
      atMs: atMs,
    );
    for (int t = 0; t < atMs.length; t++) {
      _scores.add(<Object?>[
        'current',
        _t.time(atMs[t]),
        cards.length,
        out != null,
        _result(cards, out?[t]),
      ]);
      _t.events++;
    }
    return out;
  }
}

/// 同一份日志一次全量回放出来的顺序（新开一个服务、空的快照目录）：精确对齐的基准。
Future<List<int>> _fullReplayOrder(_Fixture f) async {
  final _FakeBackend fresh = _FakeBackend();
  final SrsRwkvService service = f.serviceOpening(
    (File weights) async => fresh..attach(f.transcript),
    snapshotDir: Directory.systemTemp.createTempSync('srs_rwkv_full'),
  );
  await service.start();
  await _settled(service);
  await service.close();
  return fresh.replayedCards;
}

class _Fixture {
  _Fixture._(this.store, this.dir, this.clock)
    : transcript = SrsRwkvTranscript(clock[0]);

  final SrsDbStore store;
  final Directory dir;
  final List<int> clock;

  /// 这条用例的对拍记录（用了 [service] 的用例在结束时与夹具比较）。
  final SrsRwkvTranscript transcript;
  final List<SrsRwkvService> _services = <SrsRwkvService>[];

  /// 用例结束：等后台的编排停下来，关掉还开着的服务（存快照），再与夹具比较。
  Future<void> _finish(String name) async {
    // 连续 4 次（相隔 5 ms）事件数不变才算安静；不设轮数上限，等不到就是真没停下来。
    Future<void> quiesce() {
      int stable = -1;
      int seen = transcript.events;
      return pollUntil(
        () {
          stable = transcript.events == seen ? stable + 1 : 0;
          seen = transcript.events;
          return stable >= 4;
        },
        reason: 'RWKV 事件流安静下来',
        interval: const Duration(milliseconds: 5),
      );
    }

    if (_services.isEmpty) return;
    for (final SrsRwkvService s in _services) {
      await _idle(s);
    }
    await quiesce();
    for (final SrsRwkvService s in _services) {
      try {
        await s.close();
      } on Object {
        // 用例自己注入的存快照失败：照旧抛，这里不管。
      }
    }
    await quiesce();
    await srsRwkvCheckTranscript(name, transcript);
  }

  static Future<_Fixture> create({bool builtinDefaults = false}) async {
    final List<int> clock = <int>[
      DateTime.utc(2026, 3, 1, 12).millisecondsSinceEpoch,
    ];
    final SrsStorage srsStorage = await openTestSrsStorage();
    final SrsDbStore store = await SrsDbStore.open(
      core: srsStorage.core,
      profileUid: kProfile,
      deviceId: 'dev',
      engine: const SrsFakeEngine(),
      trustedClock: SrsTrustedClock(
        wallClockMs: () => clock[0],
        bootClockMs: () => clock[0],
      ),
      // 「今天」的时区钉成 UTC+8（夹具录制时的口径）：不钉就读跑测试那台机器的系统时区，日界与「今天结束」
      // 的时刻随机器变，冻结的对拍记录只在 UTC+8 的机器上对得上（CI 是 UTC）。
      localOffsetMin: () => kFixtureUtcOffsetMin,
    );
    // 这些用例测的是「按 R 合格」的排队规则：默认牌组没改过时带推荐的每天最少复习 40（会把 R 高于目标的卡补进
    // 来），这里显式关掉；测最少复习数的用例自己再写。
    if (!builtinDefaults) {
      await store.editFields(
        SrsEntityKind.deck,
        store.defaultDeckId,
        <String, Object?>{
          SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings().toValue(),
        },
      );
    }
    final _Fixture f = _Fixture._(
      store,
      Directory.systemTemp.createTempSync('srs_rwkv'),
      clock,
    );
    // 后注册的先跑：这时库还开着（[openTestSrsStorage] 的清理在它之后）。用例名到收尾时才取：
    // setUp 里建的夹具这时还看不到本条用例的名字。
    addTearDown(() => f._finish(_currentTest));
    return f;
  }

  void advance(int ms) => clock[0] += ms;

  Future<List<String>> cards(int n) async {
    final List<String> out = <String>[];
    for (int i = 0; i < n; i++) {
      final String noteId = await store.createNote(
        noteTypeId: store.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(kProfile, 'Expression'): 'w$i',
        },
      );
      out.add((await store.cardsOfNote(noteId)).single.id);
      transcript.registerCard(out.last);
    }
    return out;
  }

  /// 新卡答 Easy 直接毕业成复习卡（假引擎：间隔 6 天）。
  Future<void> graduate(List<String> cards) async {
    for (final String c in cards) {
      await store.answer(c, 4);
      advance(1000);
    }
  }

  /// 推到 [card] 存下的到期日之后（排程只由 Rust 的确定性 FSRS 算，间隔取决于真实参数，不写死天数）。
  /// 到期日带按卡 id（随机 UUID）做种的 fuzz，直接停在到期日当天的话之后的时刻每次跑都不同；
  /// 这里向上取到「距今 3650 天的整倍数」，fuzz 区间不跨这个整倍数时落点就是确定的，对拍记录可复现。
  Future<void> advancePastDue(String card) async {
    final int due = (await store.cardRow(card))!.dueDay!;
    final SrsDayContext day = await store.dayContext();
    final int today = day.dayIndexOf(clock[0]);
    final int ahead = due > today ? due - today : 0;
    clock[0] = day.dayStartMs(today + (ahead ~/ 3650 + 1) * 3650) + 3600 * 1000;
  }

  Future<void> useAlgorithm(SrsAlgorithm algorithm) async {
    await store.editFields(
      SrsEntityKind.deck,
      store.defaultDeckId,
      <String, Object?>{
        SrsFieldKeys.deckAlgorithm: <String, Object?>{
          'alg': algorithm.wire,
          'auto': false,
        },
      },
    );
  }

  /// 权重「已就绪」：替身后端不读它，只要长度与校验标记对得上。没就绪时下载一律失败（不碰网络）。
  SrsRwkvModels models({bool ready = true}) {
    final Directory modelDir = Directory('${dir.path}/models')
      ..createSync(recursive: true);
    final SrsRwkvModels models = SrsRwkvModels(
      dir: modelDir,
      createClient: () =>
          throw const SocketException('network disabled in tests'),
    );
    if (ready) {
      final File weights = models.weightsFile
        ..writeAsBytesSync(Uint8List(models.model.expectedBytes));
      File('${weights.path}.verified').writeAsStringSync(models.model.sha256);
    }
    return models;
  }

  SrsRwkvService service(
    _FakeBackend backend, {
    bool ready = true,
    int journalSeed = kSrsRwkvJournalSeed,
  }) => serviceOpening(
    (File weights) async => backend..attach(transcript),
    ready: ready,
    journalSeed: journalSeed,
  );

  /// 被测服务（[openBackend] 给替身后端；给出的后端要先 [_FakeBackend.attach] 到 [transcript]）。
  SrsRwkvService serviceOpening(
    Future<SrsRwkvBackend> Function(File weights) openBackend, {
    bool ready = true,
    int journalSeed = kSrsRwkvJournalSeed,
    Directory? snapshotDir,
  }) {
    final Directory state = snapshotDir ?? Directory('${dir.path}/state');
    final SrsRwkvService service = _RecordedService(
      store: store,
      models: models(ready: ready),
      snapshotDir: state,
      openBackend: openBackend,
      transcript: transcript,
      channels: transcript.openService(state),
      journalSeed: journalSeed,
    );
    _services.add(service);
    return service;
  }

  /// 默认牌组的「每答几题刷新 RWKV 分数」（牌组设置）。
  Future<void> setRefreshEvery(int n) => store.editFields(
    SrsEntityKind.deck,
    store.defaultDeckId,
    <String, Object?>{
      SrsFieldKeys.deckRwkvQueue: SrsRwkvQueueSettings(
        refreshEvery: n,
      ).toValue(),
    },
  );

  Future<int> reviewCount() async =>
      (await store.deckSummary(store.defaultDeckId))!.reviewCount;
}

/// 等编排的后台动作（整表重查、对齐、清除）跑完：排程内核在另一个 isolate 里，只 pump 事件队列等不到它。
Future<void> _idle(SrsRwkvService service) async {
  await pumpEventQueue();
  await service.debugSettled();
  await pumpEventQueue();
}

Future<void> _settled(SrsRwkvService service) =>
    srsRwkvAwaitPhase(service, SrsRwkvPhase.ready);

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  tearDownAll(srsRwkvWriteTranscripts);

  test('默认算法是 RWKV（Instant）', () async {
    expect(srsDefaultAlgorithm, SrsAlgorithm.rwkv);
    final _Fixture f = await _Fixture.create();
    final SrsSchedulingConfig config = await f.store.schedulingConfigFor(
      f.store.defaultDeckId,
    );
    expect(config.algorithm, SrsAlgorithm.rwkv);
    // 记忆状态与存下的到期日仍由 FSRS-7 维护。
    expect(config.algorithm.memoryAlgorithm, SrsAlgorithm.fsrs7);
  });

  test('deleteRetired 删掉退役权重（大模型、SM40、SM56、sm72e25）与标记，留下当前权重', () async {
    final Directory dir = Directory.systemTemp.createTempSync('rwkv_models');
    addTearDown(() => dir.deleteSync(recursive: true));
    final SrsRwkvModels models = SrsRwkvModels(dir: dir);
    final List<File> retired = <File>[
      for (final String name in kSrsRwkvRetiredWeightsNames) ...<File>[
        File('${dir.path}/$name')..writeAsStringSync('old'),
        File('${dir.path}/$name.verified')..writeAsStringSync('old'),
      ],
    ];
    expect(kSrsRwkvRetiredWeightsNames, contains('sm40_weights.int8.bin'));
    // 2026-11-07 换成 sm72e25：SM56 的权重与（中断时残留的）发布包也要清掉。
    expect(kSrsRwkvRetiredWeightsNames, contains('sm56_weights.int8.bin'));
    expect(kSrsRwkvRetiredWeightsNames, contains('sm56-package.zip'));
    // 2026-11-15 换成 Instant-Only 的 sm98：sm72e25 的权重也要清掉。
    expect(kSrsRwkvRetiredWeightsNames, contains('sm72e25_weights.int8.bin'));
    // 2026-11-27 换成 sm113 / 六层 sm130io：sm98 / sm101 的权重也要清掉。
    expect(kSrsRwkvRetiredWeightsNames, contains('sm98_weights.int8.bin'));
    expect(kSrsRwkvRetiredWeightsNames, contains('sm101_weights.int8.bin'));
    for (final SrsRwkvModelSize size in SrsRwkvModelSize.values) {
      expect(
        kSrsRwkvRetiredWeightsNames,
        isNot(contains(size.weights.fileName)),
      );
    }
    models.weightsFile.writeAsStringSync('current');

    await models.deleteRetired();

    for (final File f in retired) {
      expect(f.existsSync(), isFalse, reason: f.path);
    }
    expect(models.weightsFile.existsSync(), isTrue);
  });

  group('日志 → 回放行', () {
    test('按时间排序、card_type 与 elapsed 按上游规则；重置之前的丢弃', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(2);
      await f.store.answer(cards[0], 3); // 学习起点
      f.advance(60000);
      await f.store.answer(cards[1], 1);
      f.advance(kDay);
      await f.store.answer(cards[0], 3);
      f.advance(kDay * 3);
      await f.store.answer(cards[0], 3);
      final SrsDayContext day = await f.store.dayContext();
      List<int> ids(int i) => <int>[10 + i, 20 + i, 1, 1];
      final SrsRwkvReplay replay = await f.store.rwkvReplay(
        cards,
        <int>[...ids(0), ...ids(1)],
        day,
        since: 0,
      );
      final RwkvRows rows = replay.rows;
      expect(rows.length, 4);
      expect(
        <int>[for (int i = 0; i < 4; i++) rows.cardIdAt(i)],
        <int>[10, 11, 10, 10],
      );
      expect(replay.lastAt, f.clock[0]);
      expect(replay.count, 4);
      expect(replay.strays, isEmpty);
      final ByteData b = ByteData.sublistView(rows.bytes);
      int field(int row, int index) =>
          b.getInt64(row * 80 + 8 * index, Endian.little);
      // 第一条：学习序列起点 card_type 0，elapsed -1。
      expect(field(0, 5), 0);
      expect(field(0, 7), -1);
      expect(field(0, 8), -1);
      // 卡 0 的第三条：距上一条 3 天 / 3*86400 秒。
      expect(field(3, 7), 3);
      expect(field(3, 8), 3 * 86400);
      // day_offset 单调不减。
      for (int i = 1; i < 4; i++) {
        expect(field(i, 6), greaterThanOrEqualTo(field(i - 1, 6)));
      }

      // 「此刻」的查询行：间隔从最后一条保留评分算，ease 0。
      final SrsRwkvCardRows card0 = (await f.store.rwkvCardRows(
        <String>[cards[0]],
        ids(0),
        day,
      )).single;
      f.advance(kDay * 2);
      final RwkvRows now = srsRwkvNowRows(
        <SrsRwkvNowCard>[
          (
            cardId: 10,
            noteId: 20,
            deckId: 1,
            presetId: 1,
            last: card0.last,
            queue: SrsQueue.review,
          ),
        ],
        nowMs: f.clock[0],
        day: day,
      );
      final ByteData nb = ByteData.sublistView(now.bytes);
      expect(nb.getInt64(7 * 8, Endian.little), 2);
      expect(nb.getInt64(8 * 8, Endian.little), 2 * 86400);
      expect(now.easeAt(0), 0);

      // 撤销卡 0 最后一条：保留评分少一条，「追加最后一条」不再成立。
      final String last = card0.keptIds.last;
      expect(card0.appendRows(<String>[last]), isNotNull);
      expect(await f.store.undo(cards[0], last), isTrue);
      final SrsRwkvCardRows undone = (await f.store.rwkvCardRows(
        <String>[cards[0]],
        ids(0),
        day,
      )).single;
      expect(undone.keptIds, hasLength(2));
      expect(undone.appendRows(<String>[last]), isNull);

      // 末条（缓存层物化的 rwkv_last，BUG-5525）与逐卡重放的 last 是同一条：撤销前后、没有评分的卡都一致。
      final List<SrsRwkvLastRating?> lasts = await f.store.rwkvLastRatings(
        cards,
      );
      final List<SrsRwkvCardRows> replayed = await f.store.rwkvCardRows(
        cards,
        <int>[for (int i = 0; i < cards.length; i++) ...ids(i)],
        day,
      );
      expect(lasts, hasLength(cards.length));
      for (int i = 0; i < cards.length; i++) {
        final SrsRwkvLastRating? want = replayed[i].last;
        expect(lasts[i]?.at, want?.at, reason: 'card $i at');
        expect(lasts[i]?.rating, want?.rating, reason: 'card $i rating');
        expect(lasts[i]?.reviewType, want?.reviewType, reason: 'card $i type');
      }
      expect(lasts[0]?.at, undone.last?.at);
      expect(lasts[0]?.at, isNot(card0.last?.at));
      expect(
        (await f.store.rwkvLastRatings(<String>[cards[0]])).single?.at,
        undone.last?.at,
      );
    });
  });

  group('服务', () {
    test('原生库加载失败：原异常经状态事件报出，这一次与之后的命令都回 null，不漏进 zone', () async {
      final _Fixture f = await _Fixture.create();
      final List<Object> leaked = <Object>[];
      await runZonedGuarded(() async {
        final SrsRwkvService service = SrsRwkvService(
          store: f.store,
          models: f.models(),
          snapshotDir: Directory('${f.dir.path}/state-no-library'),
          // 注入加载失败：只试这一个不存在的文件。
          libraryPath: p.join(f.dir.path, 'missing', 'fushi_rwkv_lib'),
        );
        try {
          final Future<SrsRwkvStatus> failed = service.statusChanges.firstWhere(
            (SrsRwkvStatus s) => s.phase == SrsRwkvPhase.failed,
          );
          // 第一批：在起内核上等着的命令。
          final List<List<double>?>
          first = await Future.wait(<Future<List<double>?>>[
            service.instantRetrievability(const <SrsRwkvCandidate>[], atMs: 0),
            service.currentRetrievability(const <SrsRwkvCandidate>[], nowMs: 0),
          ]);
          expect(first, <List<double>?>[null, null]);
          final SrsRwkvStatus status = await failed;
          expect(status.error, isA<NativeLibraryUnavailableError>());
          expect(service.status.error, same(status.error));
          // 之后的命令：同一种形态，不另起内核、不换成别的错误。
          expect(
            await service.instantRetrievability(
              const <SrsRwkvCandidate>[],
              atMs: 0,
            ),
            isNull,
          );
          expect(await service.refresh(), isFalse);
          // 只为触发准备、不等结果（srs_db_store 排队里的那一处）。
          unawaited(
            service.instantRetrievability(const <SrsRwkvCandidate>[], atMs: 0),
          );
          await pumpEventQueue();
        } finally {
          await service.close();
        }
      }, (Object error, StackTrace stack) => leaked.add(error));
      expect(leaked, isEmpty);
    });

    test('流式保存失败保留旧快照和元数据，关闭后仍能恢复并追加新日志', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(2);
      await f.graduate(cards);
      final _FakeBackend backend = _FakeBackend();
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);

      final String temporaryPath = backend.snapshotPaths.last;
      final File snapshot = File(
        temporaryPath.substring(0, temporaryPath.length - '.tmp'.length),
      );
      final File metadata = File('${snapshot.path}.json');
      final Uint8List oldSnapshot = await snapshot.readAsBytes();
      final String oldMetadata = await metadata.readAsString();

      f.advance(kDay);
      await f.store.answer(cards.first, 3);
      await service.refresh();
      backend.failSnapshotWrite = true;
      final Future<void> statusClosed = service.statusChanges.drain<void>();
      await expectLater(service.close(), throwsA(isA<FileSystemException>()));
      await statusClosed;
      expect(backend.closed, isTrue);
      expect(await snapshot.readAsBytes(), oldSnapshot);
      expect(await metadata.readAsString(), oldMetadata);
      expect(await File(temporaryPath).readAsString(), 'partial');

      final _FakeBackend restored = _FakeBackend();
      final SrsRwkvService again = f.service(restored);
      f.store.rwkv = again;
      try {
        await again.start();
        await _settled(again);
        expect(restored.restorePaths, <String>[snapshot.path]);
        expect(restored.resets, 0);
        expect(restored.replayedCards, hasLength(2));
        // 快照之后那条没存进去的作答：对齐时按日志尾巴追加，不全量重建。
        expect(await again.refresh(), isTrue);
        expect(restored.resets, 0);
        expect(restored.appends, 1);
        expect(restored.replayedCards, hasLength(3));
      } finally {
        await again.close();
      }
    });

    test('损坏的快照文件被拒绝后从日志重建，并写回可恢复的快照', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(2);
      await f.graduate(cards);
      final _FakeBackend first = _FakeBackend();
      final SrsRwkvService service = f.service(first);
      await service.start();
      await _settled(service);
      await service.close();
      final String temporaryPath = first.snapshotPaths.last;
      final File snapshot = File(
        temporaryPath.substring(0, temporaryPath.length - '.tmp'.length),
      );
      await snapshot.writeAsString('corrupt');

      final _FakeBackend second = _FakeBackend();
      final SrsRwkvService again = f.service(second);
      try {
        await again.start();
        await _settled(again);
        expect(second.restorePaths, <String>[snapshot.path]);
        expect(second.resets, 1);
        expect(second.replayedCards, hasLength(2));
        expect(jsonDecode(await snapshot.readAsString()), hasLength(2));
      } finally {
        await again.close();
      }
    });

    test('阶段切换记进重活账本（BUG-4075 取证：采样窗口看得出是否卡在准备中 / 反复重建）', () async {
      final _Fixture f = await _Fixture.create();
      await f.graduate(await f.cards(2));
      final SrsRwkvService service = f.service(_FakeBackend());
      SrsOpLedger.reset();
      try {
        await service.start();
        await _settled(service);
        final String summary = SrsOpLedger.takeSummary() ?? '';
        expect(summary, contains('rwkv:preparing+1'));
        expect(summary, contains('rwkv:ready+1'));
      } finally {
        SrsOpLedger.reset();
        await service.close();
      }
    });

    test('设置里重建：期间「准备中」，RWKV 牌组的复习卡等它（不退回 FSRS-7），建好回到就绪', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(3);
      await f.graduate(cards);
      final _FakeBackend backend = _FakeBackend()..defaultR = 0.1;
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      f.advance(kDay);
      expect(await f.store.nextCard(f.store.defaultDeckId), isNotNull);

      backend.resetGate = Completer<void>();
      final Future<void> rebuilding = service.rebuild();
      await backend.resetEntered.future;
      expect(service.status.phase, SrsRwkvPhase.preparing);
      final SrsStudyState? during = await f.store.studyState(
        f.store.defaultDeckId,
      );
      expect(during!.next, isNull);
      expect(during.rwkvPending, isTrue);

      backend.resetGate!.complete();
      await rebuilding;
      expect(service.ready, isTrue);
      expect(backend.resets, 2);
      expect(backend.replayedCards, await _fullReplayOrder(f));
      expect(await f.store.nextCard(f.store.defaultDeckId), isNotNull);
      await service.close();
    });

    test(
      '同步来的评分插在已回放的行中间（同一天早几分钟、早几天）：按撤销日志退回再按时间顺序追加，与全量回放顺序相同，不重建、一直就绪',
      () async {
        final _Fixture f = await _Fixture.create();
        final List<String> cards = await f.cards(3);
        await f.graduate(cards);
        final _FakeBackend backend = _FakeBackend()..defaultR = 0.1;
        final SrsRwkvService service = f.service(backend);
        f.store.rwkv = service;
        await service.start();
        await _settled(service);
        f.advance(kDay);
        await f.store.answer(cards[0], 3);
        expect(await service.refresh(), isTrue);
        f.advance(60000);
        await f.store.answer(cards[2], 3);
        expect(await service.refresh(), isTrue);
        expect(backend.rewinds, 0, reason: 'later ratings are plain appends');

        // 早 5 分钟（对端设备时钟慢 / 离线一会儿）：插在 cards[0]、cards[2] 两条之前。
        f.advance(-6 * 60 * 1000);
        await f.store.answer(cards[1], 3);
        expect(await service.refresh(), isTrue);
        expect(service.ready, isTrue);
        expect(backend.resets, 1, reason: 'no full rebuild');
        expect(backend.rewinds, 1);
        expect(backend.replayedCards, await _fullReplayOrder(f));

        // 早两天（离线多天的设备）：仍在撤销日志里，照样就地退回。
        f.advance(-2 * kDay);
        await f.store.answer(cards[2], 3);
        expect(await service.refresh(), isTrue);
        expect(service.ready, isTrue);
        expect(backend.resets, 1);
        expect(backend.rewinds, 2);
        expect(backend.replayedCards, await _fullReplayOrder(f));
        await service.close();
      },
    );

    test(
      '退回重放的行多于撤销日志种子：前面整块 replay、只把末尾几条 append，顺序与全量回放相同（BUG-4075）',
      () async {
        final _Fixture f = await _Fixture.create();
        final List<String> cards = await f.cards(3);
        await f.graduate(cards);
        final _FakeBackend backend = _FakeBackend()..defaultR = 0.1;
        final SrsRwkvService service = f.service(backend, journalSeed: 1);
        f.store.rwkv = service;
        await service.start();
        await _settled(service);
        f.advance(kDay);
        await f.store.answer(cards[0], 3);
        expect(await service.refresh(), isTrue);
        f.advance(60000);
        await f.store.answer(cards[2], 3);
        expect(await service.refresh(), isTrue);
        final int appendedBefore = backend.appendedRows;
        final int replayedBefore = backend.replayedRows;

        // 插在已回放的那两条之前：分歧时刻之后有 3 行（新插的 + 原来那两条）。
        f.advance(-6 * 60 * 1000);
        await f.store.answer(cards[1], 3);
        expect(await service.refresh(), isTrue);
        expect(service.ready, isTrue);
        expect(backend.resets, 1, reason: 'no full rebuild');
        expect(
          backend.appendedRows - appendedBefore,
          1,
          reason: 'only the last journalSeed rows go through the undo journal',
        );
        expect(backend.replayedRows - replayedBefore, 2);
        expect(backend.replayedCards, await _fullReplayOrder(f));
        await service.close();
      },
    );

    test('撤销日志够不着（重启后从快照恢复）：从前一天的检查点恢复、只回放它之后的行，与全量回放顺序相同，不全量重建', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(3);
      await f.graduate(cards);
      final _FakeBackend first = _FakeBackend();
      final SrsRwkvService service = f.service(first);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      final int day0 = f.clock[0];
      // 第二天答一题；关闭时存快照，前一天的快照留作检查点。
      f.advance(kDay);
      await f.store.answer(cards[0], 3);
      expect(await service.refresh(), isTrue);
      await service.close();
      final List<String> state = Directory('${f.dir.path}/state')
          .listSync()
          .map((FileSystemEntity e) => e.path)
          .where((String p) => p.contains('.cp-'))
          .toList();
      expect(state, hasLength(2), reason: 'checkpoint snapshot + its meta');

      // 重启：从主快照恢复，撤销日志是空的。
      final _FakeBackend second = _FakeBackend();
      final SrsRwkvService again = f.service(second);
      f.store.rwkv = again;
      await again.start();
      await _settled(again);
      expect((second.restores, second.resets), (1, 0));

      // 晚到的评分：时刻落在检查点之后、第二天那条之前。
      f.clock[0] = day0 + kDay ~/ 2;
      await f.store.answer(cards[1], 3);
      await again.refresh();
      await _settled(again);
      expect(second.restores, 2, reason: 'restored the checkpoint');
      expect(second.resets, 0, reason: 'no full rebuild');
      expect(second.replayedCards, await _fullReplayOrder(f));

      // 检查点之后又能就地退回：再来一条更早的，走撤销日志。
      f.clock[0] = day0 + kDay ~/ 4;
      await f.store.answer(cards[2], 3);
      expect(await again.refresh(), isTrue);
      expect((second.restores, second.resets), (2, 0));
      expect(second.replayedCards, await _fullReplayOrder(f));
      await again.close();
    });

    test('检查点坏了：删掉它、落到全量重建，不转「出错」', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(3);
      await f.graduate(cards);
      final _FakeBackend first = _FakeBackend();
      final SrsRwkvService service = f.service(first);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      final int day0 = f.clock[0];
      f.advance(kDay);
      await f.store.answer(cards[0], 3);
      expect(await service.refresh(), isTrue);
      await service.close();
      List<File> checkpoints() => Directory('${f.dir.path}/state')
          .listSync()
          .whereType<File>()
          .where((File e) => e.path.contains('.cp-'))
          .toList();
      final File cp = checkpoints().singleWhere(
        (File e) => e.path.endsWith('.snap'),
      );
      // 元数据完好、快照本体写坏（截断 / 磁盘错误）：只有 restore 时才发现。
      cp.writeAsBytesSync(<int>[0xff, 0x00, 0x13]);

      final _FakeBackend second = _FakeBackend();
      final SrsRwkvService again = f.service(second);
      f.store.rwkv = again;
      await again.start();
      await _settled(again);
      expect((second.restores, second.resets), (1, 0));

      // 晚到的评分落在检查点之后：撤销日志够不着 → 试检查点（坏的）→ 全量重建。
      f.clock[0] = day0 + kDay ~/ 2;
      await f.store.answer(cards[1], 3);
      await again.refresh();
      await _settled(again);
      expect(again.status.phase, SrsRwkvPhase.ready);
      expect(second.restores, 2, reason: 'tried the corrupt checkpoint');
      expect(second.resets, 1, reason: 'fell through to a full rebuild');
      expect(second.replayedCards, await _fullReplayOrder(f));
      expect(cp.existsSync(), isFalse, reason: 'corrupt checkpoint deleted');
      expect(File('${cp.path}.json').existsSync(), isFalse);
      await again.close();
    });

    test('删过日志（指纹的行数对不上）：全量重建，期间「准备中」', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(4);
      await f.graduate(cards.sublist(0, 3));
      final _FakeBackend backend = _FakeBackend();
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      expect(backend.resets, 1);
      // 删掉最早的一条评分日志（如恢复备份改写了历史），再答一题：新行数与行数差对不上。新代里 RWKV 的指纹、回放与
      // 尾巴都沿派生层的日志索引 `log_ix` 与本机落库序 `log_seq`（内核 `cmd/training.rs`），没有「只删一条日志」的
      // 公开命令（彻底清除连卡一起删，改的不只是日志），所以走测试专用原始通道，按派生层一条日志操作出索引时的写法
      // （`derive.rs`：`log_ix` 与 `log_seq` 同删）删掉落库序最早的那条：效果与协议 3 删日志表最早一行相同。
      f.store.core.debugExecRaw(
        'DELETE FROM log_ix WHERE k = '
        '(SELECT k FROM log_seq WHERE n = (SELECT MIN(n) FROM log_seq))',
      );
      f.store.core.debugExecRaw(
        'DELETE FROM log_seq WHERE n = (SELECT MIN(n) FROM log_seq)',
      );
      await f.store.reloadLocal();
      final List<SrsRwkvPhase> phases = <SrsRwkvPhase>[];
      final StreamSubscription<SrsRwkvStatus> sub = service.statusChanges
          .listen((SrsRwkvStatus s) => phases.add(s.phase));
      await f.graduate(<String>[cards[3]]);
      await service.refresh();
      await _settled(service);
      await sub.cancel();
      expect(backend.resets, 2);
      expect(phases, contains(SrsRwkvPhase.preparing));
      expect(backend.replayedCards, await _fullReplayOrder(f));
      await service.close();
    });

    test('启动全量回放；作答只追加这一条；撤销按撤销日志撤回（不重建、不退回 FSRS）；快照命中', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(3);
      await f.graduate(cards);
      final _FakeBackend backend = _FakeBackend();
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      expect(backend.resets, 1);
      expect(backend.replayedCards, hasLength(3));

      f.advance(kDay);
      final String? next = await f.store.nextCard(f.store.defaultDeckId);
      expect(next, isNotNull);
      expect(backend.queries, greaterThan(0));
      final SrsAnswerPreview preview = await f.store.preview(next!);
      // 这次是按 R 进的队：日志记 rwkv（统计据此区分）；间隔与记忆状态仍是 FSRS-7 算的。
      expect(preview.algorithm, SrsAlgorithm.rwkv);
      expect(preview.params, hasLength(SrsAlgorithm.fsrs7.paramCount));

      final SrsReviewLog log = await f.store.answer(next, 3);
      expect(log.algorithm, 'rwkv');
      await service.refresh();
      expect(
        backend.resets,
        1,
        reason: 'a new answer is appended, not a rebuild',
      );
      expect(backend.replayedCards, hasLength(4));

      // 撤销最近一次作答：按撤销日志原样撤回，不全量重建，全程就绪（不退回 FSRS-7）。
      expect(await f.store.undo(next, log.id), isTrue);
      expect(await service.refresh(), isTrue);
      expect(service.ready, isTrue);
      expect(backend.resets, 1, reason: 'undo rewinds the journal');
      expect(backend.unappends, 1);
      expect(backend.replayedCards, hasLength(3));
      final SrsAnswerPreview again0 = await f.store.preview(next);
      expect(again0.algorithm, SrsAlgorithm.rwkv);

      // 关闭存快照；新服务从快照恢复，不重建。
      await service.close();
      expect(backend.closed, isTrue);
      final _FakeBackend second = _FakeBackend();
      final SrsRwkvService again = f.service(second);
      await again.start();
      await _settled(again);
      expect(second.restores, 1);
      expect(backend.snapshotPaths, isNotEmpty);
      expect(
        backend.snapshotPaths.every((String p) => p.endsWith('.tmp')),
        isTrue,
      );
      expect(second.restorePaths, hasLength(1));
      expect(File(second.restorePaths.single).existsSync(), isTrue);
      expect(second.resets, 0);
      expect(second.replayedCards, hasLength(3));
      await again.close();
    });

    test('两次对齐之间同一张卡答了两次（学习步「重来」后再答）：照样追加，不全量重建', () async {
      final _Fixture f = await _Fixture.create();
      f.transcript.unstable('作答之间不等对齐：后台对齐与下一次作答的先后取决于调度');
      final List<String> cards = await f.cards(2);
      await f.graduate(cards);
      final _FakeBackend backend = _FakeBackend();
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      expect(backend.resets, 1);
      expect(backend.replayedCards, hasLength(2));

      f.advance(kDay);
      await f.store.answer(cards[0], 1);
      f.advance(60000);
      await f.store.answer(cards[0], 3);
      f.advance(1000);
      await f.store.answer(cards[1], 3);
      expect(await service.refresh(), isTrue);
      expect(backend.resets, 1, reason: '只追加新的三条');
      expect(service.status.phase, SrsRwkvPhase.ready);
      expect(backend.replayedCards, hasLength(5));
      await service.close();
    });

    test(
      '一次对齐追加的新行多于撤销日志种子（同步拉回整段历史）：前面整块 replay、只把末尾几条 append，顺序与全量回放相同（BUG-4075）',
      () async {
        final _Fixture f = await _Fixture.create();
        final List<String> cards = await f.cards(3);
        await f.graduate(cards);
        final _FakeBackend backend = _FakeBackend()..defaultR = 0.1;
        final SrsRwkvService service = f.service(backend, journalSeed: 1);
        f.store.rwkv = service;
        await service.start();
        await _settled(service);
        final int appendedBefore = backend.appendedRows;
        final int replayedBefore = backend.replayedRows;

        // 不经本机作答的 onAnswered（像同步拉回的行）：三条新评分一次落进日志表，都严格晚于已回放的。
        f.store.rwkv = null;
        f.advance(kDay);
        await f.store.answer(cards[0], 3);
        f.advance(60000);
        await f.store.answer(cards[1], 3);
        f.advance(60000);
        final SrsReviewLog last = await f.store.answer(cards[2], 3);
        f.store.rwkv = service;

        expect(await service.refresh(), isTrue);
        expect(service.ready, isTrue);
        expect(backend.resets, 1, reason: 'no full rebuild');
        expect(backend.rewinds, 0, reason: 'appended, not rebased');
        expect(
          backend.appendedRows - appendedBefore,
          1,
          reason: 'only the last journalSeed rows go through the undo journal',
        );
        expect(backend.replayedRows - replayedBefore, 2);
        expect(backend.replayedCards, await _fullReplayOrder(f));

        // 末尾那条仍在撤销日志里：撤销最近一次作答照样就地撤回，不退回重放、不全量重建。
        expect(await f.store.undo(cards[2], last.id), isTrue);
        expect(await service.refresh(), isTrue);
        expect(backend.unappends, 1);
        expect(backend.rewinds, 0);
        expect(backend.resets, 1);
        expect(backend.replayedCards, await _fullReplayOrder(f));
        await service.close();
      },
    );

    test('全量重建读历史途中用户还在答题：不重复回放、对齐时也不再触发第二次重建', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(3);
      await f.graduate(cards);
      final _FakeBackend backend = _FakeBackend();
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      bool answered = false;
      service.debugAfterRebuildFingerprint = () async {
        if (answered) return;
        answered = true;
        // 记下指纹之后、读历史之前答了两张卡（先 0 后 1）。
        f.advance(kDay);
        await f.store.answer(cards[0], 3);
        f.advance(1000);
        await f.store.answer(cards[1], 3);
      };
      await service.start();
      await _settled(service);
      expect(backend.resets, 1);
      expect(backend.replayedCards, hasLength(5), reason: '3 次毕业 + 2 次作答，各一次');

      expect(await service.refresh(), isTrue);
      expect(backend.resets, 1, reason: '不因「比已回放的最后一条更早」再重建');
      expect(backend.replayedCards, hasLength(5), reason: '不把已回放的再追加一遍');

      f.advance(1000);
      await f.store.answer(cards[2], 3);
      expect(await service.refresh(), isTrue);
      expect(backend.replayedCards, hasLength(6));
      await service.close();
    });

    test(
      '权重没下载、下载失败：RWKV 牌组的复习卡不出、标 rwkvPending，绝不退回 FSRS-7 到期日，不碰网络',
      () async {
        final _Fixture f = await _Fixture.create();
        final List<String> cards = await f.cards(1);
        await f.graduate(cards);
        final _FakeBackend backend = _FakeBackend()..defaultR = 0.1;
        final SrsRwkvService service = f.service(backend, ready: false);
        f.store.rwkv = service;
        // 日志的 alg 只认牌组算法：RWKV 牌组就是 rwkv，不会因为 RWKV 没就绪记成 FSRS-7。
        final SrsAnswerPreview preview = await f.store.preview(cards.single);
        expect(preview.algorithm, SrsAlgorithm.rwkv);
        f.advance(kDay);
        SrsStudyState? s = await f.store.studyState(f.store.defaultDeckId);
        expect(s!.next, isNull);
        expect(s.rwkvPending, isTrue);
        await srsRwkvAwaitPhase(service, SrsRwkvPhase.failed);
        expect(service.status.phase, SrsRwkvPhase.failed);
        expect(backend.queries, 0);
        // 过了 FSRS 存下的到期日也不出：那是回退到 FSRS-7 排程（#时钟偏差反馈：不可接受）。
        await f.advancePastDue(cards.single);
        expect(await f.store.nextCard(f.store.defaultDeckId), isNull);
        s = await f.store.studyState(f.store.defaultDeckId);
        expect(s!.next, isNull);
        expect(s.rwkvPending, isTrue);
        expect(s.summary.reviewCount, 0);
        // 牌组列表 / 首页同一口径：0 不是「没有到期」，行上标 rwkvPending（界面显示「准备中」）。
        final SrsDeckSummary row = (await f.store.deckSummaries()).singleWhere(
          (SrsDeckSummary d) => d.deck.id == f.store.defaultDeckId,
        );
        expect(row.reviewCount, 0);
        expect(row.rwkvPending, isTrue);
        expect(
          (await f.store.deckSummary(f.store.defaultDeckId))!.rwkvPending,
          isTrue,
        );
        await service.close();
      },
    );

    test('牌组列表的 rwkvPending 只标子树里有 RWKV 牌组的行；就绪后清掉', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(2);
      await f.graduate(cards);
      final String fsrsDeck = await f.store.createDeck('FSRS only');
      await f.store.editFields(SrsEntityKind.deck, fsrsDeck, <String, Object?>{
        SrsFieldKeys.deckAlgorithm: <String, Object?>{
          'alg': SrsAlgorithm.fsrs7.wire,
          'auto': false,
        },
      });
      final _FakeBackend backend = _FakeBackend()..defaultR = 0.1;
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      f.advance(kDay);
      Future<Map<String, SrsDeckSummary>> read() async =>
          <String, SrsDeckSummary>{
            for (final SrsDeckSummary d in await f.store.deckSummaries())
              d.deck.id: d,
          };
      // 还没准备好（这次排队触发准备）：RWKV 的默认牌组标「准备中」，纯 FSRS 牌组不标。
      Map<String, SrsDeckSummary> rows = await read();
      expect(rows[f.store.defaultDeckId]!.rwkvPending, isTrue);
      expect(rows[f.store.defaultDeckId]!.reviewCount, 0);
      expect(rows[fsrsDeck]!.rwkvPending, isFalse);
      await _settled(service);
      rows = await read();
      expect(rows[f.store.defaultDeckId]!.rwkvPending, isFalse);
      expect(rows[f.store.defaultDeckId]!.reviewCount, 2);
      await service.close();
    });

    test(
      '已就绪时打分失败（worker 崩了）：转「出错」而不是静默 pending，丢掉后端；重试重开 worker 回到就绪',
      () async {
        final _Fixture f = await _Fixture.create();
        final List<String> cards = await f.cards(2);
        await f.graduate(cards);
        final _FakeBackend first = _FakeBackend()..defaultR = 0.1;
        final _FakeBackend second = _FakeBackend()..defaultR = 0.1;
        final List<_FakeBackend> opened = <_FakeBackend>[];
        final List<_FakeBackend> pool = <_FakeBackend>[first, second];
        final SrsRwkvService service = f.serviceOpening((File weights) async {
          final _FakeBackend b = pool.removeAt(0)..attach(f.transcript);
          opened.add(b);
          return b;
        });
        f.store.rwkv = service;
        await service.start();
        await _settled(service);
        f.advance(kDay);
        first.lookupError = StateError('worker exited');

        final SrsStudyState? s = await f.store.studyState(
          f.store.defaultDeckId,
        );
        expect(s!.next, isNull);
        expect(s.rwkvPending, isTrue);
        // 不能留在「就绪」：调用方等的「就绪」不会再来。
        expect(service.ready, isFalse);
        expect(service.status.phase, SrsRwkvPhase.failed);
        expect(service.status.error, isA<StateError>());
        expect(first.closed, isTrue, reason: 'the broken backend is discarded');

        // 设置 / 复习页的「重试」：重新打开 worker，从快照恢复，回到就绪、照常出卡。
        await service.start(force: true);
        await _settled(service);
        expect(opened, <_FakeBackend>[first, second]);
        expect(second.restores, 1, reason: 'restored from the saved snapshot');
        expect(await f.store.nextCard(f.store.defaultDeckId), isNotNull);
        await service.close();
      },
    );

    test(
      '无头宿主（没装配 RWKV 运行时）：RWKV 牌组按存下的 FSRS-7 到期日出，日志 alg 记 FSRS-7；装配后才记 rwkv',
      () async {
        final _Fixture f = await _Fixture.create();
        final List<String> cards = await f.cards(1);
        expect(f.store.rwkv, isNull);
        final SrsReviewLog graduated = await f.store.answer(cards.single, 4);
        expect(graduated.algorithm, SrsAlgorithm.fsrs7.wire);
        await f.advancePastDue(cards.single);
        expect(await f.store.nextCard(f.store.defaultDeckId), cards.single);
        final SrsAnswerPreview headless = await f.store.preview(cards.single);
        expect(headless.algorithm, SrsAlgorithm.fsrs7);
        final SrsReviewLog log = await f.store.answer(cards.single, 3);
        expect(log.algorithm, SrsAlgorithm.fsrs7.wire);

        final _FakeBackend backend = _FakeBackend();
        final SrsRwkvService service = f.service(backend);
        f.store.rwkv = service;
        expect(
          (await f.store.preview(cards.single)).algorithm,
          SrsAlgorithm.rwkv,
        );
        await service.close();
      },
    );

    test('FSRS 牌组不碰 RWKV', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(1);
      await f.useAlgorithm(SrsAlgorithm.fsrs7);
      await f.graduate(cards);
      final _FakeBackend backend = _FakeBackend();
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      final SrsAnswerPreview preview = await f.store.preview(cards.single);
      expect(preview.algorithm, SrsAlgorithm.fsrs7);
      await f.advancePastDue(cards.single); // 过了 FSRS 的到期日
      expect(await f.store.nextCard(f.store.defaultDeckId), cards.single);
      expect(backend.queries, 0);
      await service.close();
    });
  });

  group('常驻分数表与撤销日志', () {
    late _Fixture f;
    late List<String> cards;
    late _FakeBackend backend;
    late SrsRwkvService service;

    setUp(() async {
      f = await _Fixture.create();
      cards = await f.cards(8);
      await f.graduate(cards);
      backend = _FakeBackend()..defaultR = 0.5;
      // 这组钉的是局部作废与撤销日志：把按作答次数的整表重查调到够不着（那条在下一组）。
      await f.setRefreshEvery(1000);
      service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      f.advance(kDay);
    });

    tearDown(() => service.close());

    test('作答后只重算答过的那张；换日 / 牌组设置变化 / 同步合并整表重查', () async {
      final String deck = f.store.defaultDeckId;
      final String first = (await f.store.nextCard(deck))!;
      expect(backend.scoredRows, 8, reason: 'first queue scores every card');
      await f.store.answer(first, 3);
      f.advance(1000);
      final int queriesBefore = backend.queries;
      await f.store.deckSummary(deck);
      await f.store.nextCard(deck);
      expect(
        backend.scoredRows,
        8,
        reason:
            'the other cards hit the table; the answered card (answered today) '
            'is scored at now by a direct query, outside the day-end table',
      );
      expect(
        backend.queries - queriesBefore,
        2,
        reason: 'one direct query of the answered card per queue build',
      );
      expect(backend.requeries, 0);

      // 换日：整表按此刻重查（原生侧，不回读历史）。
      f.advance(kDay);
      await f.store.nextCard(deck);
      expect(backend.requeries, 1);

      // 牌组设置变化：整表重查。
      await f.store.editFields(SrsEntityKind.deck, deck, <String, Object?>{
        SrsFieldKeys.deckAlgorithm: <String, Object?>{
          'alg': SrsAlgorithm.rwkv.wire,
          'auto': false,
        },
      });
      await f.store.nextCard(deck);
      expect(backend.requeries, 2);
      expect(backend.clears, 1, reason: 'only the first build cleared');
    });

    test('统计页此刻的 R 直接查询、不碰排队的分数表：与排队来回切不整表重查', () async {
      final String deck = f.store.defaultDeckId;
      await f.store.nextCard(deck);
      expect(backend.scoredRows, 8);
      final List<SrsRwkvCandidate> all = <SrsRwkvCandidate>[
        for (final String id in cards)
          SrsRwkvCandidate(
            id: id,
            noteId: (await f.store.cardRow(id))!.noteId,
            deckId: deck,
            lastLogId: (await f.store.cardRow(id))!.lastLogId,
          ),
      ];
      for (int i = 0; i < 3; i++) {
        final int queriesBefore = backend.queries;
        final Map<String, double>? now = await f.store.instantRetrievabilityOf(
          all,
        );
        expect(now, hasLength(8));
        expect(backend.queries - queriesBefore, 1, reason: 'one direct query');
        await f.store.nextCard(deck);
        await f.store.deckSummary(deck);
      }
      expect(
        backend.requeries,
        0,
        reason: 'stats at now no longer moves the table off the day-end time',
      );
      expect(backend.scoredRows, 8, reason: 'queue keeps hitting the table');
    });

    test('浏览页按需要保持率：一次刷新最多打一次分，复用 / 不用保持率不打分（BUG-5999）', () async {
      final String deck = f.store.defaultDeckId;
      await f.store.nextCard(deck);
      final SrsBrowseSession browse = SrsBrowseSession(f.store);
      addTearDown(browse.close);
      ({int calls, int rows}) since(({int calls, int rows}) before) => (
        calls: backend.directQueries - before.calls,
        rows: backend.directRows - before.rows,
      );
      ({int calls, int rows}) mark() =>
          (calls: backend.directQueries, rows: backend.directRows);

      // 浏览页的一次刷新：查询 + 两次计数（快捷视图 / 积木面板），再取可见的那页行。
      Future<SrsBrowseResult> refresh({
        SrsBrowseSort sort = const SrsBrowseSort(),
        List<String> views = const <String>['is:due', 'is:new'],
        bool reuse = false,
      }) async {
        final SrsBrowseResult r = await browse.query(sort: sort, reuse: reuse);
        await browse.counts(views);
        await browse.counts(views, mode: SrsBrowseMode.notes);
        await r.all();
        return r;
      }

      // 不用保持率的查询与计数一张都不打；取行只为这一页按 RWKV 排队的卡打一次。
      ({int calls, int rows}) before = mark();
      final SrsBrowseResult first = await browse.query();
      await browse.counts(const <String>['is:due', 'is:new']);
      await browse.counts(const <String>['is:due'], mode: SrsBrowseMode.notes);
      expect(since(before), (calls: 0, rows: 0));
      final List<SrsBrowseRow> rows = await first.all();
      expect(since(before), (calls: 1, rows: 8));
      expect(rows.where((SrsBrowseRow r) => r.retention != null), hasLength(8));

      // 没有写入、同一个时间桶：复用命中，重取行也是表命中，一次都不打。
      before = mark();
      final SrsBrowseResult again = await refresh(reuse: true);
      expect(again, same(first));
      again.invalidateRows();
      await again.all();
      expect(since(before), (calls: 0, rows: 0));

      // 过了一个时间桶、整页都用保持率（按保持率排序 + `prop:r` 计数 + 取行）：整次刷新只打一次分。
      f.advance(kSrsBrowseRecallBucketMs);
      before = mark();
      await refresh(
        sort: const SrsBrowseSort(column: SrsBrowseSortColumn.retention),
        views: const <String>['prop:r<0.9', 'is:due'],
      );
      expect(since(before), (calls: 1, rows: 8));

      // 有新日志（作答）：钥匙变了，下一次刷新重新打一次（8 行那一次）。其余 1 行的直接查询是排队给「今天答过」的那张卡
      // 打此刻的分（浏览上下文的 RWKV 此刻会出的卡，与回忆率表无关）。
      await f.store.answer((await f.store.nextCard(deck))!, 3);
      final int batchesBefore = backend.directBatches.length;
      await refresh(
        sort: const SrsBrowseSort(column: SrsBrowseSortColumn.retention),
      );
      expect(
        backend.directBatches.skip(batchesBefore).where((int rows) => rows > 1),
        <int>[8],
      );
    });

    test('检查器曲线：一张卡几十个时刻是一次内核往返、一次查询（BUG-5999）', () async {
      final String deck = f.store.defaultDeckId;
      await f.store.nextCard(deck);
      final String id = cards.first;
      final int nowMs = f.store.now().$1;
      final List<int> times = <int>[
        for (int i = 0; i < 49; i++) nowMs + i * 3600000,
      ];
      final int queriesBefore = backend.queries;
      final List<double>? curve = await f.store.instantRecallAt(id, times);
      expect(curve, hasLength(49));
      expect(backend.queries - queriesBefore, 1, reason: '49 个时刻一次查询');
      // 与逐个时刻单独打分同值、同序。
      final SrsRwkvCandidate card = SrsRwkvCandidate(
        id: id,
        noteId: (await f.store.cardRow(id))!.noteId,
        deckId: deck,
        lastLogId: (await f.store.cardRow(id))!.lastLogId,
      );
      for (final int i in <int>[0, 24, 48]) {
        expect(
          (await service.currentRetrievability(<SrsRwkvCandidate>[
            card,
          ], nowMs: times[i]))!.single,
          curve![i],
        );
      }
    });

    test('撤销最近一次作答：撤回日志、只重算那张卡；撤更早的作答 → 退回重放（不重建）', () async {
      final String deck = f.store.defaultDeckId;
      final String a = (await f.store.nextCard(deck))!;
      final SrsReviewLog la = await f.store.answer(a, 3);
      f.advance(40000);
      final String b = (await f.store.nextCard(deck, exclude: <String>{a}))!;
      final SrsReviewLog lb = await f.store.answer(b, 1);
      f.advance(1000);
      await f.store.nextCard(deck);
      final int scored = backend.scoredRows;

      expect(await f.store.undo(b, lb.id), isTrue);
      await f.store.nextCard(deck);
      expect(service.ready, isTrue);
      expect(backend.unappends, 1);
      expect(backend.resets, 1);
      expect(backend.scoredRows, scored + 1);

      // 再撤 a：它现在又是撤销日志的最近一条。
      expect(await f.store.undo(a, la.id), isTrue);
      expect(await service.refresh(), isTrue);
      expect(backend.unappends, 2);
      expect(backend.resets, 1);
      expect(backend.replayedCards, hasLength(8));

      // 撤的不是最近一条（先答 c、d，再撤 c）：退到 c 之前、再追加 d——与全量回放顺序相同，不重建。
      final String c = (await f.store.nextCard(deck))!;
      final SrsReviewLog lc = await f.store.answer(c, 3);
      f.advance(40000);
      final String d = (await f.store.nextCard(deck, exclude: <String>{c}))!;
      await f.store.answer(d, 3);
      await service.refresh();
      expect(await f.store.undo(c, lc.id), isTrue);
      expect(await service.refresh(), isTrue);
      expect(service.ready, isTrue);
      expect(backend.resets, 1);
      expect(backend.rewinds, 1);
      expect(backend.replayedCards, hasLength(9));
      expect(backend.replayedCards, await _fullReplayOrder(f));
    });

    test('收段会话期间：要退回重放的对齐推到会话结束后做一次、再报就绪；分数表刷新并成一次', () async {
      final String deck = f.store.defaultDeckId;
      final String a = (await f.store.nextCard(deck))!;
      final SrsReviewLog la = await f.store.answer(a, 3);
      f.advance(40000);
      final String b = (await f.store.nextCard(deck, exclude: <String>{a}))!;
      await f.store.answer(b, 3);
      expect(await service.refresh(), isTrue);
      final String keyBefore = f.store.rwkvScoresKey;

      await f.store.sync2IngestBegin();
      expect(f.store.sync2Ingesting, isTrue);
      // 撤更早的作答：只能退回重放（整 profile 扫日志）。会话里不做，这次没有可用状态。
      expect(await f.store.undo(a, la.id), isTrue);
      expect(await service.refresh(), isFalse);
      expect(await service.refresh(), isFalse);
      expect(backend.rewinds, 0);
      expect(service.ready, isTrue, reason: 'state is kept, not rebuilt');
      // 会话里推进分数表刷新的写入（牌组设置）先攒着。
      await f.store.editFields(SrsEntityKind.deck, deck, <String, Object?>{
        SrsFieldKeys.deckAlgorithm: <String, Object?>{
          'alg': SrsAlgorithm.rwkv.wire,
          'auto': false,
        },
      });
      expect(f.store.rwkvScoresKey, keyBefore);
      // 整 profile 的回放等会话结束。
      bool replayed = false;
      final Future<void> replay = f.store
          .rwkvReplay(
            <String>[a],
            const <int>[1, 2, 3, 4],
            await f.store.dayContext(),
            since: 0,
          )
          .then((_) => replayed = true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(replayed, isFalse);

      final Future<SrsRwkvStatus> readyAgain = service.statusChanges.firstWhere(
        (SrsRwkvStatus s) => s.phase == SrsRwkvPhase.ready,
      );
      await f.store.sync2IngestEnd();
      await replay;
      await readyAgain;
      int rev(String key) => int.parse(key.split(':').last);
      expect(rev(f.store.rwkvScoresKey), rev(keyBefore) + 1);
      expect(backend.rewinds, 1);
      expect(backend.resets, 1, reason: 'no full rebuild');
      expect(await service.refresh(), isTrue);
      expect(backend.replayedCards, await _fullReplayOrder(f));
    });

    test('同一批里答了又撤回：相互抵消，不碰状态', () async {
      final String deck = f.store.defaultDeckId;
      final String a = (await f.store.nextCard(deck))!;
      await service.refresh();
      final int appends = backend.appends;
      // 作答与撤销都在下一次对齐之前落库（onAnswered 是 unawaited 的，这里先拿掉服务）。
      f.store.rwkv = null;
      final SrsReviewLog la = await f.store.answer(a, 3);
      expect(await f.store.undo(a, la.id), isTrue);
      f.store.rwkv = service;
      expect(await service.refresh(), isTrue);
      expect(backend.appends, appends);
      expect(backend.unappends, 0);
      expect(backend.resets, 1);
      expect(backend.replayedCards, hasLength(8));
    });
  });

  group('分数表整表重查按模型状态推进次数（HBK-AUDIT-019）与清除淘汰（HBK-AUDIT-020）', () {
    late _Fixture f;
    late List<String> cards;
    late _FakeBackend backend;
    late SrsRwkvService service;

    Future<void> open({int refreshEvery = 1}) async {
      backend = _FakeBackend()..defaultR = 0.5;
      if (refreshEvery != 1) await f.setRefreshEvery(refreshEvery);
      service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      f.advance(kDay);
    }

    setUp(() async {
      f = await _Fixture.create();
      cards = await f.cards(8);
      await f.graduate(cards);
    });

    tearDown(() => service.close());

    test('缺省每次作答后整表按最新状态重查：放后台、下一次排队生效', () async {
      await open();
      final String deck = f.store.defaultDeckId;
      final String a = (await f.store.nextCard(deck))!;
      expect(backend.requeries, 0);
      // 答 a 之后，模型的共享状态变了：别的卡（没有新日志）的 R 也变。
      for (final String c in cards) {
        backend.setR(c, 0.6);
      }
      final String low = cards.firstWhere((String c) => c != a);
      final int lowId = SrsIds.ankiNumericIds(<String>[low]).single;
      backend.setR(low, 0.3);
      await f.store.answer(a, 3);
      f.advance(1000);
      expect(await service.refresh(), isTrue);
      // 这一次排队不等整表重查：用表里现有的分数出卡，出完再在后台重查（不阻塞出卡的耗时由
      // srs_rwkv_answer_bench_test 真模型实测）。
      final String first = (await f.store.nextCard(deck))!;
      await _idle(service);
      expect(backend.requeries, 1);
      expect(backend.scores[lowId]!.$2, closeTo(0.3, 1e-9), reason: '后台重查完');
      // 下一题起用新分数：R 最低的那张先出。
      final String b = first == low
          ? cards.firstWhere((String c) => c != a && c != low)
          : first;
      await f.store.answer(b, 3);
      f.advance(1000);
      expect(await service.refresh(), isTrue);
      expect(await f.store.nextCard(deck, exclude: <String>{a, b}), low);
    });

    test('每答几题刷新是牌组设置：改了下一次排队就按新值数；小于 1 按 1', () async {
      expect(
        SrsRwkvQueueSettings.fromValue(<String, Object?>{
          'refreshEvery': 0,
        }).refreshEvery,
        1,
      );
      expect(const SrsRwkvQueueSettings().refreshEvery, 1, reason: '默认每题');
      await open();
      final String deck = f.store.defaultDeckId;
      await f.store.nextCard(deck);
      await f.setRefreshEvery(2);
      await f.store.nextCard(deck);
      expect(backend.requeries, 1, reason: '牌组设置变了：当场整表重查');
      await f.store.answer(cards[0], 3);
      f.advance(1000);
      expect(await service.refresh(), isTrue);
      await f.store.nextCard(deck);
      await _idle(service);
      expect(backend.requeries, 1, reason: '推进 1 次，没满 2 次');
      await f.store.answer(cards[1], 3);
      f.advance(1000);
      expect(await service.refresh(), isTrue);
      await f.store.nextCard(deck);
      await _idle(service);
      expect(backend.requeries, 2);
    });

    test('只数状态推进：连续直接评分（中间不排队）照样数满就重查', () async {
      await open(refreshEvery: 3);
      f.transcript.unstable('作答之间不等对齐：后台对齐与下一次作答的先后取决于调度');
      final String deck = f.store.defaultDeckId;
      await f.store.nextCard(deck);
      for (final String c in cards.take(2)) {
        await f.store.answer(c, 3);
        f.advance(1000);
      }
      expect(await service.refresh(), isTrue);
      await f.store.nextCard(deck);
      await _idle(service);
      expect(backend.requeries, 0, reason: '推进 2 次，没满 3 次');
      // 第三次作答之前不排队：以前按「部分命中的查询」计数，这里一次都不算。
      await f.store.answer(cards[2], 3);
      f.advance(1000);
      expect(await service.refresh(), isTrue);
      await f.store.nextCard(deck);
      await _idle(service);
      expect(backend.requeries, 1);
      // 撤回也是状态推进。
      final SrsReviewLog l = await f.store.answer(cards[3], 3);
      f.advance(1000);
      expect(await service.refresh(), isTrue);
      expect(await f.store.undo(cards[3], l.id), isTrue);
      expect(await service.refresh(), isTrue);
      await f.store.nextCard(deck);
      await _idle(service);
      expect(backend.requeries, 1, reason: '答 + 撤 = 2 次');
      await f.store.answer(cards[4], 3);
      f.advance(1000);
      expect(await service.refresh(), isTrue);
      await f.store.nextCard(deck);
      await _idle(service);
      expect(backend.requeries, 2);
    });

    test('永久清除的卡：分数表里的项删掉，整表重查不再算它', () async {
      await open();
      final String deck = f.store.defaultDeckId;
      await f.store.nextCard(deck);
      final String gone = cards.last;
      final int goneId = SrsIds.ankiNumericIds(<String>[gone]).single;
      expect(backend.scores.containsKey(goneId), isTrue);
      final String noteId = (await f.store.cardRow(gone))!.noteId;
      await f.store.deleteNote(noteId);
      final SrsPurgeReport r = await srsPurgeNotesNow(f.store, <String>[
        noteId,
      ]);
      expect(r.notes, 1);
      await _idle(service);
      expect(backend.removed, <int>[goneId]);
      expect(backend.scores.containsKey(goneId), isFalse);
      expect(backend.scores, hasLength(cards.length - 1));
    });
  });

  group('RWKV-Instant 排队', () {
    late _Fixture f;
    late List<String> cards;
    late _FakeBackend backend;
    late SrsRwkvService service;

    setUp(() async {
      f = await _Fixture.create();
      cards = await f.cards(8);
      await f.graduate(cards); // 都是复习卡，FSRS 的到期日在 6 天后
      backend = _FakeBackend()..defaultR = 0.95;
      service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
    });

    tearDown(() => service.close());

    test('不看到期日：没到期但 R ≤ 目标的按 R 升序出，计数同口径', () async {
      f.advance(kDay);
      backend
        ..setR(cards[0], 0.9)
        ..setR(cards[1], 0.6)
        ..setR(cards[2], 0.7);
      expect(await f.reviewCount(), 2);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[1]);
      expect(
        await f.store.nextCard(
          f.store.defaultDeckId,
          exclude: <String>{cards[1]},
        ),
        cards[2],
      );
    });

    test('到期了但 R 高于目标：不出', () async {
      f.advance(kDay * 30); // FSRS 早就到期
      expect(await f.reviewCount(), 0);
      expect(await f.store.nextCard(f.store.defaultDeckId), isNull);
      // 只有一张合格时只出它：别的卡按到期日早就该复习、FSRS 的 R 还更低，也不出。
      // （替身后端直接改 R，没有作答：分数表到换日才整表重查。排队按今天结束的时刻取分，查询行一天里不随时间
      // 走，「满 30 分钟」那条只对按此刻取分的统计有用。）
      f.advance(kDay);
      backend.setR(cards[3], 0.7);
      expect(await f.reviewCount(), 1);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[3]);
      expect(
        await f.store.nextCard(
          f.store.defaultDeckId,
          exclude: <String>{cards[3]},
        ),
        isNull,
      );
      // 目标保留率是牌组设置：调高到 0.97，R 0.95 的卡全部合格。
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{SrsFieldKeys.deckRetention: 0.97},
      );
      expect(await f.reviewCount(), cards.length);
    });

    test('同日重复的间隔守卫：30 秒且别的卡答过 5 次后才再出', () async {
      f.advance(kDay);
      f.transcript.unstable('作答之间不等对齐：后台对齐与下一次作答的先后取决于调度');
      backend.setR(cards[0], 0.1);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[0]);
      await f.store.answer(cards[0], 3); // 仍是复习卡，R 仍最低
      await service.refresh();
      for (int i = 1; i <= 5; i++) {
        backend.setR(cards[i], 0.5);
      }
      f.advance(40000);
      // 30 秒过了，但别的卡还没答够 5 次。
      expect(await f.store.nextCard(f.store.defaultDeckId), isNot(cards[0]));
      for (int i = 1; i <= 5; i++) {
        await f.store.answer(cards[i], 3);
        f.advance(1000);
      }
      await service.refresh();
      f.advance(31000);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[0]);
    });

    test('同日重复的间隔守卫可调：0 次 / 10 秒时 10 秒后就再出', () async {
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{
          SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings(
            repeatMinReviews: 0,
            repeatMinSeconds: 10,
          ).toValue(),
        },
      );
      f.advance(kDay);
      backend.setR(cards[0], 0.1);
      await f.store.answer(cards[0], 3);
      await service.refresh();
      f.advance(5000);
      expect(await f.store.nextCard(f.store.defaultDeckId), isNull);
      f.advance(6000);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[0]);
    });

    test('内置默认牌组没改过 RWKV 排队设置：按推荐值（与新建牌组同一份），R 都高于目标也补足最少复习数', () async {
      final _Fixture fresh = await _Fixture.create(builtinDefaults: true);
      final List<String> ids = await fresh.cards(3);
      await fresh.graduate(ids);
      final _FakeBackend b = _FakeBackend()..defaultR = 0.95;
      final SrsRwkvService s = fresh.service(b);
      fresh.store.rwkv = s;
      await s.start();
      await _settled(s);
      expect(
        (await fresh.store.deckTree())[fresh.store.defaultDeckId]!.rwkvQueue,
        SrsRwkvQueueSettings.forNewDeck,
      );
      fresh.advance(kDay);
      expect(await fresh.reviewCount(), 3, reason: '最少 40：R 全高于目标的 3 张都补进来');
      await s.close();
    });

    test('每天最少复习数：R 都高于目标时按 R 升序补足，今天复习过的算进去', () async {
      f.advance(kDay);
      backend
        ..setR(cards[2], 0.85)
        ..setR(cards[5], 0.82);
      // 默认 0 = 不启用：R 全高于 0.8，不出。
      expect(await f.reviewCount(), 0);
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{
          SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings(
            minReviewsPerDay: 3,
          ).toValue(),
        },
      );
      expect(await f.reviewCount(), 3);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[5]);
      await f.store.answer(cards[5], 3);
      await service.refresh();
      f.advance(1000);
      // 今天已复习 1 张：只再补 2 张；刚答的那张被间隔守卫挡住。
      expect(await f.reviewCount(), 2);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[2]);
    });

    test('每天最少复习数：随参数继承的子牌组共用设置所在牌组的一份配额，不是每个子牌组各补一份', () async {
      f.advance(kDay);
      final String a = await f.store.createDeck(
        'A',
        parentId: f.store.defaultDeckId,
      );
      final String b = await f.store.createDeck(
        'B',
        parentId: f.store.defaultDeckId,
      );
      for (final String d in <String>[a, b]) {
        await f.store.editFields(SrsEntityKind.deck, d, <String, Object?>{
          SrsFieldKeys.deckParamsMode: 'inherit',
        });
      }
      for (int i = 0; i < 8; i++) {
        await f.store.editFields(
          SrsEntityKind.card,
          cards[i],
          <String, Object?>{SrsFieldKeys.cardDeck: i < 4 ? a : b},
        );
        backend.setR(cards[i], 0.9 - i * 0.005);
      }
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{
          SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings(
            minReviewsPerDay: 3,
          ).toValue(),
        },
      );
      // 以前按卡所在牌组各补 3 张 = 6 张；配额记在参数归属牌组（默认牌组）上，整棵树一共 3 张，取 R 最低的 3 张。
      expect(await f.reviewCount(), 3);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[7]);
      // 在 A 里答一张：共用的配额也少一张。
      await f.store.answer(cards[0], 3);
      await service.refresh();
      f.advance(1000);
      expect(await f.reviewCount(), 2);
    });

    test('每天最少复习数按单位记：次数下同一张卡多答一次多扣一次；分钟下没到时长把高于目标的卡全交给内核补上，到了一张也不补', () async {
      f.advance(kDay);
      for (int i = 0; i < 6; i++) {
        backend.setR(cards[i], 0.9 - i * 0.01);
      }
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{
          SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings(
            minReviewsPerDay: 3,
            repeatMinReviews: 0,
            repeatMinSeconds: 0,
          ).toValue(),
        },
      );
      expect(
        (await f.store.deckTree())[f.store.defaultDeckId]!.limitUnit,
        SrsLimitUnit.reviews,
        reason: '没写过单位 = 作答次数',
      );
      expect(await f.reviewCount(), 3);
      // R 最低的 cards[5] 答两次（各 40 秒）：次数下用掉 2 次，只再补 1 张。
      for (int k = 0; k < 2; k++) {
        await f.store.answer(cards[5], 3, durationMs: 40000);
        await service.refresh();
        f.advance(1000);
        backend.setR(cards[5], 0.95);
      }
      expect(await f.reviewCount(), 1);
      // 卡片数下只算 1 张：再补 2 张。
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{SrsFieldKeys.deckLimitUnit: SrsLimitUnit.cards.wire},
      );
      expect(await f.reviewCount(), 2);
      // 分钟下：今天复习 80 秒 < 3 分钟 → 高于目标的 8 张（含今天答过、间隔守卫已过的那张）全部补上，不按 3 张截。
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{
          SrsFieldKeys.deckLimitUnit: SrsLimitUnit.minutes.wire,
        },
      );
      expect(await f.reviewCount(), cards.length);
      // 只换主上限单位：独立的分钟下限仍须把全部候选交给内核，不能只交 3 张。
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{
          SrsFieldKeys.deckLimitUnit: SrsLimitUnit.cards.wire,
          SrsFieldKeys.deckMinimumReviewUnit: SrsLimitUnit.minutes.wire,
        },
      );
      expect(await f.reviewCount(), cards.length);
      // 再答两次到 160 秒仍不满 3 分钟；第三次 200 秒满了：一张也不补。
      for (final int i in <int>[4, 3, 2]) {
        expect(await f.reviewCount(), greaterThan(0));
        await f.store.answer(cards[i], 3, durationMs: 40000);
        await service.refresh();
        f.advance(1000);
        backend.setR(cards[i], 0.95);
      }
      expect(await f.reviewCount(), 0);
    });

    test(
      '忽略每日复习上限：没写过这一项的旧牌组按每日复习上限截断；开了按 R 合格的卡全部计入；新建牌组写推荐值（不忽略上限）',
      () async {
        f.advance(kDay);
        for (int i = 0; i < 4; i++) {
          backend.setR(cards[i], 0.3);
        }
        await f.store.editFields(
          SrsEntityKind.deck,
          f.store.defaultDeckId,
          <String, Object?>{
            SrsFieldKeys.deckLimits: <String, Object?>{'new': 20, 'review': 2},
          },
        );
        // 默认牌组的 rwkvQueue 没开忽略上限：用户的上限照旧生效。
        expect(
          (await f.store.deckTree())[f.store.defaultDeckId]!
              .rwkvQueue
              .ignoreReviewLimit,
          isFalse,
        );
        expect(await f.reviewCount(), 2);
        await f.store.editFields(
          SrsEntityKind.deck,
          f.store.defaultDeckId,
          <String, Object?>{
            SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings(
              ignoreReviewLimit: true,
            ).toValue(),
          },
        );
        expect(await f.reviewCount(), 4, reason: '计数在 Rust 内核里按牌组寄存器算');
        expect(await f.store.nextCard(f.store.defaultDeckId), isNotNull);
        await f.store.editFields(
          SrsEntityKind.deck,
          f.store.defaultDeckId,
          <String, Object?>{
            SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings().toValue(),
          },
        );
        expect(await f.reviewCount(), 2);
        // 新建的牌组建时写上推荐值：复习上限是停止点、每天最少复习 40。
        final String fresh = await f.store.createDeck('New RWKV deck');
        final SrsDeckView freshDeck = (await f.store.deckTree())[fresh]!;
        expect(freshDeck.rwkvQueue, SrsRwkvQueueSettings.forNewDeck);
        expect(freshDeck.rwkvQueue.ignoreReviewLimit, isFalse);
        expect(freshDeck.rwkvQueue.minReviewsPerDay, 40);
        expect(freshDeck.newPerDay, 20);
        expect(freshDeck.reviewsPerDay, 200);
      },
    );

    test('新卡计划：FSRS 牌组按复习量多出（increased）与关掉调整都在内核计数里生效', () async {
      final String id = f.store.defaultDeckId;
      await f.store.editFields(SrsEntityKind.deck, id, <String, Object?>{
        // 按复习量调整只对 FSRS 牌组生效（RWKV 牌组见下一条）。
        SrsFieldKeys.deckAlgorithm: <String, Object?>{
          'alg': SrsAlgorithm.fsrs7.wire,
          'auto': false,
        },
        SrsFieldKeys.deckLimits: <String, Object?>{'new': 4, 'review': 200},
        SrsFieldKeys.deckNewPlan: const SrsNewCardPlan(
          boostPercent: 50,
        ).toValue(),
      });
      SrsDeckSummary s = (await f.store.deckSummaries()).firstWhere(
        (SrsDeckSummary d) => d.deck.id == id,
      );
      expect(s.newBudget.reason, SrsNewCardBudgetReason.increased);
      expect(s.newBudget.allowed, greaterThan(4));
      await f.store.editFields(SrsEntityKind.deck, id, <String, Object?>{
        SrsFieldKeys.deckNewPlan: const SrsNewCardPlan(
          autoLoad: false,
        ).toValue(),
      });
      s = (await f.store.deckSummaries()).firstWhere(
        (SrsDeckSummary d) => d.deck.id == id,
      );
      expect(s.newBudget.reason, isNull);
      expect(s.newBudget.allowed, 4);
      expect(s.newBudget.reviewBudget, 0);
    });

    test('新卡计划：RWKV 牌组写了 boost=50 也不按复习量调整，切回 FSRS 恢复', () async {
      final String id = f.store.defaultDeckId;
      // 缺省算法就是 RWKV：只写上限与新卡计划。
      await f.store.editFields(SrsEntityKind.deck, id, <String, Object?>{
        SrsFieldKeys.deckLimits: <String, Object?>{'new': 4, 'review': 200},
        SrsFieldKeys.deckNewPlan: const SrsNewCardPlan(
          boostPercent: 50,
        ).toValue(),
      });
      expect(
        (await f.store.deckTree()).schedulingConfig(id).algorithm,
        SrsAlgorithm.rwkv,
      );
      SrsDeckSummary s = (await f.store.deckSummaries()).firstWhere(
        (SrsDeckSummary d) => d.deck.id == id,
      );
      expect(s.newBudget.reason, isNull);
      expect(s.newBudget.allowed, 4);
      expect(s.newBudget.reviewBudget, 0);
      // 寄存器值照存：切回 FSRS 后同一份新卡计划立即生效。
      await f.store.editFields(SrsEntityKind.deck, id, <String, Object?>{
        SrsFieldKeys.deckAlgorithm: <String, Object?>{
          'alg': SrsAlgorithm.fsrs7.wire,
          'auto': false,
        },
      });
      s = (await f.store.deckSummaries()).firstWhere(
        (SrsDeckSummary d) => d.deck.id == id,
      );
      expect(s.newBudget.reason, SrsNewCardBudgetReason.increased);
      expect(s.newBudget.allowed, greaterThan(4));
    });

    test('没写过步长的 RWKV 牌组不用步长；写过的照用；FSRS 牌组仍是默认步长', () async {
      final SrsDeckTree tree = await f.store.deckTree();
      final SrsSchedulingConfig rwkv = tree.schedulingConfig(
        f.store.defaultDeckId,
      );
      expect(rwkv.algorithm, SrsAlgorithm.rwkv);
      expect(rwkv.learnStepsMinutes, isEmpty);
      expect(rwkv.relearnStepsMinutes, isEmpty);
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{
          SrsFieldKeys.deckSteps: <String, Object?>{
            'learn': <double>[5],
            'relearn': <double>[10],
          },
        },
      );
      SrsSchedulingConfig c = (await f.store.deckTree()).schedulingConfig(
        f.store.defaultDeckId,
      );
      expect(c.learnStepsMinutes, <double>[5]);
      expect(c.relearnStepsMinutes, <double>[10]);
      final String fsrs = await f.store.createDeck('FSRS deck');
      await f.store.editFields(SrsEntityKind.deck, fsrs, <String, Object?>{
        SrsFieldKeys.deckAlgorithm: <String, Object?>{
          'alg': SrsAlgorithm.fsrs7.wire,
          'auto': false,
        },
      });
      c = (await f.store.deckTree()).schedulingConfig(fsrs);
      expect(c.learnStepsMinutes, SrsDeckView.defaultLearnSteps);
      expect(c.relearnStepsMinutes, SrsDeckView.defaultRelearnSteps);
    });

    test('重学步长留空：答错的复习卡留在复习队列，由 RWKV 按 R 当天再出', () async {
      await f.store.editFields(
        SrsEntityKind.deck,
        f.store.defaultDeckId,
        <String, Object?>{
          SrsFieldKeys.deckSteps: <String, Object?>{
            'learn': <double>[],
            'relearn': <double>[],
          },
          SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings(
            repeatMinReviews: 0,
            repeatMinSeconds: 10,
          ).toValue(),
        },
      );
      final SrsDeckView deck = (await f.store
          .deckTree())[f.store.defaultDeckId]!;
      expect(deck.learnSteps, isEmpty);
      expect(deck.relearnSteps, isEmpty);
      f.advance(kDay);
      backend.setR(cards[0], 0.1);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[0]);
      await f.store.answer(cards[0], 1);
      expect(
        (await f.store.cardRow(cards[0]))!.queue,
        SrsQueue.review.wire,
        reason: '没有重学步：不进重学队列',
      );
      await service.refresh();
      f.advance(11000);
      expect(await f.store.nextCard(f.store.defaultDeckId), cards[0]);
    });

    test('手动重建：重置后按全部历史重新回放，回到就绪', () async {
      final int resetsBefore = backend.resets;
      backend.replayedCards.clear();
      await service.rebuild();
      expect(service.status.phase, SrsRwkvPhase.ready);
      expect(backend.resets, resetsBefore + 1);
      expect(backend.replayedCards, isNotEmpty);
    });
  });

  group('统计 / 浏览 / 词状态：按 R 排队的卡不按到期日解读', () {
    test('未来到期不计、可提取度用 RWKV；`is:due` 与出卡同口径；词状态不写天数', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(3);
      await f.graduate(cards);
      final _FakeBackend backend = _FakeBackend()..defaultR = 0.95;
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      f.advance(kDay);
      backend.setR(cards[0], 0.42);

      // 一次统计装载（= 一次 RWKV 打分）同时给聚合与逐卡视图：冻结的编排记录（support/srs_rwkv_transcript.dart）
      // 里这一步只打一次分，装载两次会多出一轮 query。
      final SrsStatsLoad stats = await loadSrsStats(f.store);
      final SrsFutureDue due = (await stats.report(futureDays: 30)).future;
      expect(due.byRecall, 3);
      expect(due.total, 0);
      expect(due.overdue, 0);
      expect(due.dailyLoad, 0);
      final StatCardRow c0 = StatsRows(
        await stats.rows(),
      ).cards.firstWhere((StatCardRow c) => c.id == cards[0]);
      expect(c0.byRecall, isTrue);
      expect(c0.retrievability, closeTo(0.42, 1e-6));

      final SrsBrowseSession browse = SrsBrowseSession(f.store);
      final Set<String> dueIds = <String>{
        for (final SrsBrowseRow r in await (await browse.query(
          query: 'is:due',
        )).all())
          r.cardId,
      };
      expect(dueIds, contains(cards[0]));
      expect(dueIds, isNot(contains(cards[1])));
      final Map<String, SrsBrowseRow> byId = <String, SrsBrowseRow>{
        for (final SrsBrowseRow r in await (await browse.query()).all())
          r.cardId: r,
      };
      expect(byId[cards[0]]!.dueInDays, isNull);
      // 行自己说清「按回忆率、此刻会不会出」：只给 null 时浏览页把整个 RWKV 牌组都显示成今天到期。
      expect(
        byId[cards[0]]!.due,
        isA<SrsBrowseDueByRecall>().having(
          (SrsBrowseDueByRecall d) => d.dueNow,
          'dueNow',
          isTrue,
        ),
      );
      expect(
        byId[cards[1]]!.due,
        isA<SrsBrowseDueByRecall>().having(
          (SrsBrowseDueByRecall d) => d.dueNow,
          'dueNow',
          isFalse,
        ),
        reason: 'R 0.95 高于目标：按回忆率排队，但今天不出',
      );
      await browse.close();

      final Map<String, SrsTermStatus> term = await f.store.lookupTermStatus(
        const <SrsTermQuery>[SrsTermQuery('w0', null)],
      );
      expect(term['w0']!.byRecall, isTrue);

      // RWKV 用不了：照旧按存下的到期日（排队也是），统计也照旧。
      await service.close();
      final SrsFutureDue fallback = (await (await loadSrsStats(
        f.store,
      )).report(futureDays: 3650)).future;
      expect(fallback.byRecall, 0);
      expect(fallback.total, 3);
    });

    // ctl / CLI / AI 读到的卡：按回忆率排队的复习卡写明 byRecall 与此刻会不会出，不给存下的 dueDay（那个不排队，
    // 被当成到期日就是浏览页把整个 RWKV 牌组显示成今天到期的同一类错）。
    test(
      'ctl / 浏览：srs/notes 与 srs/notes/:id 标出按回忆率排队与 dueNow；RWKV 用不了时回到存下的到期日',
      () async {
        final _Fixture f = await _Fixture.create();
        final List<String> cards = await f.cards(2);
        await f.graduate(cards);
        final _FakeBackend backend = _FakeBackend()..defaultR = 0.95;
        final SrsRwkvService service = f.service(backend);
        f.store.rwkv = service;
        await service.start();
        await _settled(service);
        f.advance(kDay);
        backend.setR(cards[0], 0.42);
        final List<CtlRoute> routes = srsCtlRoutes(
          SrsCtlHost(open: (String? _) async => SrsCtlTarget(f.store)),
        );
        Future<Map<String, Object?>> get(
          String path, [
          Map<String, Object?> body = const <String, Object?>{},
        ]) async {
          for (final CtlRoute route in routes) {
            if (route.method != 'GET') continue;
            final Map<String, String>? params = route.match(path);
            if (params == null) continue;
            return (await route.invoke(
                  CtlCall(
                    method: 'GET',
                    path: path,
                    params: params,
                    body: body,
                  ),
                ))!
                as Map<String, Object?>;
          }
          throw StateError('没有路由 $path');
        }

        final Map<String, Map<String, Object?>> items =
            <String, Map<String, Object?>>{
              for (final Object? i
                  in (await get('$kSrsCtlRoot/notes', <String, Object?>{
                        'mode': 'cards',
                      }))['items']!
                      as List<Object?>)
                (i! as Map<String, Object?>)['cardId']! as String:
                    i as Map<String, Object?>,
            };
        expect(items[cards[0]], containsPair('byRecall', true));
        expect(items[cards[0]], containsPair('dueNow', true));
        expect(items[cards[0]], containsPair('dueInDays', null));
        expect(items[cards[1]], containsPair('dueNow', false));

        for (final (String card, bool due) in <(String, bool)>[
          (cards[0], true),
          (cards[1], false),
        ]) {
          final String noteId = (await f.store.cardRow(card))!.noteId;
          final Map<String, Object?> json =
              ((await get('$kSrsCtlRoot/notes/$noteId'))['cards']!
                          as List<Object?>)
                      .single!
                  as Map<String, Object?>;
          expect(json, containsPair('byRecall', true));
          expect(json, containsPair('dueNow', due));
          expect(json.containsKey('dueDay'), isFalse, reason: '存下的到期日不排队，不给');
          expect(
            json.containsKey('intervalDays'),
            isFalse,
            reason: '存下的间隔是 FSRS 排的，RWKV 不按它出卡',
          );
        }

        // 保持率：按回忆率排队的卡给 RWKV 此刻的回忆率（与统计页同一来源），不是 FSRS 曲线。
        final SrsBrowseSession browse = SrsBrowseSession(f.store);
        final Map<String, SrsBrowseRow> rows = <String, SrsBrowseRow>{
          for (final SrsBrowseRow r in await (await browse.query()).all())
            r.cardId: r,
        };
        await browse.close();
        expect(rows[cards[0]]!.retention, closeTo(0.42, 1e-6));
        expect(rows[cards[1]]!.retention, closeTo(0.95, 1e-5));
        // 间隔：同理没有（显示「—」），不给存下的 FSRS 间隔。
        expect(rows[cards[0]]!.intervalDays, isNull);
        expect(rows[cards[1]]!.intervalDays, isNull);
        // 暂停 / 搁置的 RWKV 复习卡在浏览页照样列出、照样按回忆率排队口径：保持率也是 RWKV 回忆率（与统计页
        // 同一批卡），不因为此刻不出就没有。
        await f.store.setSuspended(cards[0], true);
        await f.store.buryUntil(
          cards[1],
          (await f.store.dayContext()).dayIndexOf(f.store.now().$1) + 1,
        );
        expect(await f.store.instantRecallNow(), <String, Matcher>{
          cards[0]: closeTo(0.42, 1e-6),
          cards[1]: closeTo(0.95, 1e-5),
        });
        final SrsBrowseSession held = SrsBrowseSession(f.store);
        final Map<String, SrsBrowseRow> heldRows = <String, SrsBrowseRow>{
          for (final SrsBrowseRow r in await (await held.query()).all())
            r.cardId: r,
        };
        await held.close();
        expect(heldRows[cards[0]]!.retention, closeTo(0.42, 1e-6));
        expect(heldRows[cards[1]]!.retention, closeTo(0.95, 1e-5));
        await f.store.setSuspended(cards[0], false);
        await f.store.buryUntil(cards[1], null);
        // 检查器「历史」页的曲线：同一张卡在各个时刻的 RWKV 回忆率，与请求的时刻同序。
        final int nowMs = f.store.now().$1;
        expect(
          await f.store.instantRecallAt(cards[0], <int>[nowMs, nowMs + kDay]),
          <Matcher>[closeTo(0.42, 1e-6), closeTo(0.42, 1e-6)],
        );
        expect(await f.store.instantRecallAt('nope', <int>[nowMs]), isNull);

        // RWKV 用不了：照旧按存下的到期日，不标 byRecall。
        await service.close();
        expect(await f.store.instantRecallNow(), isNull);
        expect(await f.store.instantRecallAt(cards[0], <int>[nowMs]), isNull);
        final String noteId = (await f.store.cardRow(cards[1]))!.noteId;
        final Map<String, Object?> fallback =
            ((await get('$kSrsCtlRoot/notes/$noteId'))['cards']!
                        as List<Object?>)
                    .single!
                as Map<String, Object?>;
        expect(fallback.containsKey('byRecall'), isFalse);
        expect(fallback['dueDay'], isA<int>());
        expect(fallback['intervalDays'], isA<int>());
        final SrsBrowseSession fallbackBrowse = SrsBrowseSession(f.store);
        for (final SrsBrowseRow r
            in await (await fallbackBrowse.query()).all()) {
          expect(
            r.due,
            isA<SrsBrowseDueInDays>(),
            reason: 'RWKV 用不了：浏览也按存下的到期日',
          );
          expect(r.intervalDays, isNotNull, reason: '也照旧给存下的间隔');
        }
        await fallbackBrowse.close();
      },
    );
  });

  // 上面的用例没走到的编排分支，补进对拍记录（support/srs_rwkv_transcript.dart）。
  group('对拍补充场景', () {
    Future<List<SrsRwkvCandidate>> candidates(
      _Fixture f,
      List<String> cards,
    ) async => <SrsRwkvCandidate>[
      for (final String id in cards)
        SrsRwkvCandidate(
          id: id,
          noteId: (await f.store.cardRow(id))!.noteId,
          deckId: (await f.store.cardRow(id))!.deckId,
          lastLogId: (await f.store.cardRow(id))!.lastLogId,
        ),
    ];

    test('分数表：同一天内距上次整表重查不满 30 分钟只查表，满了 / 时钟回拨整表重查', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(3);
      await f.graduate(cards);
      await f.setRefreshEvery(1000);
      final _FakeBackend backend = _FakeBackend()..defaultR = 0.5;
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      final List<SrsRwkvCandidate> all = await candidates(f, cards);
      final int t0 = f.clock[0] + 3600 * 1000;

      expect(await service.instantRetrievability(all, atMs: t0), hasLength(3));
      expect(backend.clears, 1);
      expect(backend.scoredRows, 3);
      expect(
        await service.instantRetrievability(all, atMs: t0 + 29 * 60 * 1000),
        hasLength(3),
      );
      expect(backend.requeries, 0, reason: 'under 30 minutes: table hits');
      expect(backend.scoredRows, 3);

      expect(
        await service.instantRetrievability(all, atMs: t0 + 30 * 60 * 1000),
        hasLength(3),
      );
      expect(backend.requeries, 1, reason: '30 minutes since the last requery');

      expect(
        await service.instantRetrievability(all, atMs: t0 + 20 * 60 * 1000),
        hasLength(3),
      );
      expect(backend.requeries, 2, reason: 'the clock went backwards');
      expect(backend.clears, 1);
      await service.close();
    });

    test('准备失败后的自动重试有退避：10 分钟内只有手动重试才再下载', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(1);
      await f.graduate(cards);
      final _FakeBackend backend = _FakeBackend();
      final SrsRwkvService service = f.service(backend, ready: false);
      f.store.rwkv = service;
      final List<SrsRwkvPhase> phases = <SrsRwkvPhase>[];
      final StreamSubscription<SrsRwkvStatus> sub = service.statusChanges
          .listen((SrsRwkvStatus s) => phases.add(s.phase));

      await service.start();
      expect(service.status.phase, SrsRwkvPhase.failed);
      await _idle(service);
      expect(phases, <SrsRwkvPhase>[
        SrsRwkvPhase.downloading,
        SrsRwkvPhase.failed,
      ]);

      // 排队触发的自动重试、不带 force 的 start：退避期内什么都不做。
      await service.start();
      expect(
        await service.instantRetrievability(
          await candidates(f, cards),
          atMs: f.clock[0],
        ),
        isNull,
      );
      await _idle(service);
      expect(phases, hasLength(2));

      // 设置 / 复习页的「重试」。
      await service.start(force: true);
      await _idle(service);
      expect(phases, <SrsRwkvPhase>[
        SrsRwkvPhase.downloading,
        SrsRwkvPhase.failed,
        SrsRwkvPhase.downloading,
        SrsRwkvPhase.failed,
      ]);
      expect(backend.resets, 0, reason: 'the runtime was never opened');
      await sub.cancel();
      await service.close();
    });

    test('改日界：分数表清空重算，状态按新的日序对齐后仍然就绪', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(3);
      await f.graduate(cards);
      await f.setRefreshEvery(1000);
      final _FakeBackend backend = _FakeBackend()..defaultR = 0.1;
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      f.advance(kDay);
      final String deck = f.store.defaultDeckId;
      expect(await f.store.nextCard(deck), isNotNull);
      expect(backend.clears, 1);

      await f.store.setDayRolloverHour(9);
      await f.store.nextCard(deck);
      await _settled(service);
      expect(await f.store.nextCard(deck), isNotNull);
      expect(backend.clears, greaterThanOrEqualTo(2));
      expect(service.ready, isTrue);
      await service.close();
    });

    test('卡换牌组：只有这张卡的分数表项按新版本重算，状态不重建', () async {
      final _Fixture f = await _Fixture.create();
      final List<String> cards = await f.cards(4);
      await f.graduate(cards);
      await f.setRefreshEvery(1000);
      final _FakeBackend backend = _FakeBackend()..defaultR = 0.1;
      final SrsRwkvService service = f.service(backend);
      f.store.rwkv = service;
      await service.start();
      await _settled(service);
      f.advance(kDay);
      await f.store.deckSummaries();
      expect(backend.scoredRows, 4);

      final String other = await f.store.createDeck('Other');
      await f.store.editFields(SrsEntityKind.deck, other, <String, Object?>{
        SrsFieldKeys.deckRwkvQueue: const SrsRwkvQueueSettings(
          refreshEvery: 1000,
        ).toValue(),
      });
      await f.store.editFields(SrsEntityKind.card, cards[1], <String, Object?>{
        SrsFieldKeys.cardDeck: other,
      });
      await f.store.deckSummaries();
      expect(backend.resets, 1, reason: 'moving a card is not a rebuild');
      expect(service.ready, isTrue);
      await service.close();
    });
  });
}
