import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/anki/forwarded_mine_codec.dart';
import 'package:fushi/src/anki/pending_mining/pending_mine_store.dart';
import 'package:fushi/src/anki/pending_mining/pending_mining_anki_repository.dart';
import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/anki/mining_chain.dart' show MiningChainLicense;
import 'package:fushi/src/anki/mining_destination_choice_anki_repository.dart';

/// 可编排结果的假后端：按调用顺序吐 [outcomes]，记下每次收到的词与封面字节。
class _FakeBackend implements BaseAnkiRepository {
  _FakeBackend({
    List<MineOutcome>? outcomes,
    this.batchMining = false,
    this.queueUndelivered = true,
    this.switchesApp = false,
    this.throwFor = const <String>{},
    this.onMine,
  }) : outcomes = outcomes ?? <MineOutcome>[];

  final List<MineOutcome> outcomes;
  final bool batchMining;
  final void Function(String expression)? onMine;

  /// 「连不上 Anki 时暂存」开关；默认关的产品行为由单独的用例钉住，其余用例
  /// 测的是开着时的队列语义。
  final bool queueUndelivered;
  final bool switchesApp;

  /// 收到这些词时违约抛异常（MineOutcome 契约本是永不抛）。
  final Set<String> throwFor;

  /// 后端「认得」的词（AnkiMobile 上就是本机账本）。
  final Set<String> inAnki = <String>{};

  @override
  Future<bool> isDuplicate(String expression, String reading) async =>
      inAnki.contains(expression);
  final List<String> expressions = <String>[];
  final List<String?> coverContents = <String?>[];

  @override
  Future<AnkiSettings> loadSettings() async => AnkiSettings(
    batchMiningEnabled: batchMining,
    queueUndeliveredMinesEnabled: queueUndelivered,
  );

  @override
  bool get switchesAppPerNote => switchesApp;

  @override
  Future<MineOutcome> mineEntry({
    required String rawPayloadJson,
    required AnkiMiningContext context,
  }) async {
    final Map<String, Object?> fields =
        jsonDecode(rawPayloadJson) as Map<String, Object?>;
    final String expression = fields['expression']! as String;
    expressions.add(expression);
    onMine?.call(expression);
    if (throwFor.contains(expression)) throw StateError('backend bug');
    final String? cover = context.coverPath;
    coverContents.add(
      cover != null && File(cover).existsSync()
          ? File(cover).readAsStringSync()
          : null,
    );
    return outcomes.isEmpty
        ? const MineOutcome.success(deckName: 'd')
        : outcomes.removeAt(0);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// 这些用例里待发队列层就是整条链（最外层）。
extension on PendingMiningAnkiRepository {
  Future<PendingFlushReport> flushOutermost({bool interactive = false}) =>
      flush(chain: this, interactive: interactive);
}

MineOutcome _refused() =>
    MineOutcome.failure('refused', errorCode: AnkiErrorCode.connectionRefused);

void main() {
  late FushiDatabase db;
  late Directory tmp;
  late PendingMineStore store;
  late List<Uri> opened;

  setUp(() async {
    PendingMiningAnkiRepository.debugReset();
    db = FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));
    tmp = await Directory.systemTemp.createTemp('pending_mine_queue');
    // 队列按 createdAt（毫秒）再按随机 id 排：同一毫秒内连制的卡顺序由 id 决定，断言
    // 先后的用例会随机红。注入严格递增的时钟，入队次序就是发送次序。
    int tick = DateTime.now().millisecondsSinceEpoch;
    store = PendingMineStore(
      db: () => db,
      root: () async => Directory('${tmp.path}/${PendingMineStore.dirName}'),
      clock: () => tick++,
    );
    opened = <Uri>[];
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  PendingMiningAnkiRepository repoOver(_FakeBackend backend) =>
      PendingMiningAnkiRepository(
        license: MiningChainLicense.forTesting,
        inner: backend,
        store: store,
        payloadBuilder: ForwardedMinePayloadBuilder(
          dictMediaLoader:
              (List<({String dictionary, String path})> requests) async =>
                  <Uint8List?>[
                    for (final ({String dictionary, String path}) _ in requests)
                      null,
                  ],
        ),
        openUrl: (Uri uri) async {
          opened.add(uri);
          return true;
        },
      );

  /// 模拟调用方：临时封面在 mineEntry 返回后立刻被删。
  Future<MineOutcome> mine(
    PendingMiningAnkiRepository repo,
    String word,
  ) async {
    final File cover = File('${tmp.path}/cover_$word.jpg')
      ..writeAsStringSync('cover-$word');
    try {
      return await repo.mineEntry(
        rawPayloadJson: jsonEncode(<String, String>{
          'expression': word,
          'reading': 'r-$word',
        }),
        context: AnkiMiningContext(sentence: 's-$word', coverPath: cover.path),
      );
    } finally {
      cover.deleteSync();
    }
  }

  test('后端拒绝连接：卡冻结进队列（含媒体），返回 queued', () async {
    final _FakeBackend backend = _FakeBackend(
      outcomes: <MineOutcome>[_refused()],
    );
    final MineOutcome outcome = await mine(repoOver(backend), 'a');

    expect(outcome.result, MineResult.queued);
    final List<PendingMineRow> rows = await store.all();
    expect(rows.map((PendingMineRow r) => r.expression), <String>['a']);
    expect(rows.single.reading, 'r-a');
    expect(rows.single.status, PendingMineStatus.pending);
    final payload = await store.readPayload(rows.single.id);
    expect(utf8.decode(payload!.coverBytes!), 'cover-a');
  });

  test('已配对主机连上了但不收卡（例如复习库要升级）：确定没送到，卡冻结进队列', () async {
    final _FakeBackend backend = _FakeBackend(
      outcomes: <MineOutcome>[
        MineOutcome.failure(
          'not accepting cards',
          errorCode: AnkiErrorCode.pairedDeviceMiningUnavailable,
        ),
      ],
    );
    final MineOutcome outcome = await mine(repoOver(backend), 'upgrade');

    expect(outcome.result, MineResult.queued);
    expect(
      (await store.all()).map((PendingMineRow r) => r.expression),
      <String>['upgrade'],
    );
  });

  test('「连不上时暂存」默认关：拒绝连接原样报失败，不入队', () async {
    expect(const AnkiSettings().queueUndeliveredMinesEnabled, isFalse);
    expect(
      AnkiSettings.fromJson(
        const <String, Object?>{},
      ).queueUndeliveredMinesEnabled,
      isFalse,
    );
    final _FakeBackend backend = _FakeBackend(
      outcomes: <MineOutcome>[_refused()],
      queueUndelivered: false,
    );
    final MineOutcome outcome = await mine(repoOver(backend), 'off');

    expect(outcome.result, MineResult.error);
    expect(outcome.errorCode, AnkiErrorCode.connectionRefused);
    expect(await store.count(), 0);
  });

  test('请求可能已送达的失败（超时 / 未知）不入队，原样报失败', () async {
    for (final String code in <String>[
      AnkiErrorCode.connectionTimeout,
      AnkiErrorCode.connectionUnknown,
    ]) {
      final _FakeBackend backend = _FakeBackend(
        outcomes: <MineOutcome>[MineOutcome.failure('x', errorCode: code)],
      );
      final MineOutcome outcome = await mine(repoOver(backend), code);
      expect(outcome.result, MineResult.error, reason: code);
    }
    expect(await store.count(), 0);
  });

  test('批量模式：不碰后端，直接入队', () async {
    final _FakeBackend backend = _FakeBackend(batchMining: true);
    final MineOutcome outcome = await mine(repoOver(backend), 'b');

    expect(outcome.result, MineResult.queued);
    expect(backend.expressions, isEmpty);
    expect(await store.count(), 1);
  });

  // 反馈 _eqP_ypmq8：批量制卡攒的卡被「回前台」的自动补发发走，待发卡片显示为空。
  test('批量模式：自动补发（非交互）不发送，用户点「全部发送」才发', () async {
    final _FakeBackend backend = _FakeBackend(batchMining: true);
    final PendingMiningAnkiRepository repo = repoOver(backend);
    await mine(repo, 'p');
    await mine(repo, 'q');
    expect(await store.count(), 2);

    final PendingFlushReport auto = await repo.flushOutermost();
    expect(auto.skipped, isTrue);
    expect(auto.remaining, 2);
    expect(backend.expressions, isEmpty, reason: '回前台 / 启动的自动补发不得发走批量攒的卡');
    expect(await store.count(), 2);

    final PendingMineRow first = (await store.all()).first;
    final PendingFlushReport autoOne = await repo.flushOne(first.id);
    expect(autoOne.skipped, isTrue);
    expect(backend.expressions, isEmpty);

    final PendingFlushReport manual = await repo.flushOutermost(
      interactive: true,
    );
    expect(manual.delivered, 2);
    expect(backend.expressions, <String>['p', 'q']);
    expect(await store.count(), 0);
  });

  test('非批量模式：自动补发照常发送', () async {
    final PendingMiningAnkiRepository offlineRepo = repoOver(
      _FakeBackend(outcomes: <MineOutcome>[_refused()]),
    );
    await mine(offlineRepo, 'n');
    final _FakeBackend online = _FakeBackend();
    final PendingFlushReport report = await repoOver(online).flushOutermost();
    expect(report.skipped, isFalse);
    expect(online.expressions, <String>['n']);
  });

  test('补发：按入队顺序重放、媒体还原；送达出队，不可达就停下', () async {
    final _FakeBackend offline = _FakeBackend(
      outcomes: <MineOutcome>[_refused(), _refused(), _refused()],
    );
    final PendingMiningAnkiRepository offlineRepo = repoOver(offline);
    for (final String w in <String>['x', 'y', 'z']) {
      await mine(offlineRepo, w);
    }
    expect(await store.count(), 3);

    // 第一张送达，第二张又连不上：第三张不该被尝试。
    final _FakeBackend flaky = _FakeBackend(
      outcomes: <MineOutcome>[const MineOutcome.success(), _refused()],
    );
    final PendingFlushReport first = await repoOver(flaky).flushOutermost();
    expect(flaky.expressions, <String>['x', 'y']);
    expect(flaky.coverContents, <String?>['cover-x', 'cover-y']);
    expect(first.delivered, 1);
    expect(first.unreachable, isTrue);
    expect(first.remaining, 2);
    // 停下的原因随报告带回（界面据此说清是连不上 Anki 还是连不上互联服务端）。
    expect(first.stopOutcome?.errorCode, AnkiErrorCode.connectionRefused);

    final _FakeBackend online = _FakeBackend();
    final PendingFlushReport second = await repoOver(online).flushOutermost();
    expect(online.expressions, <String>['y', 'z']);
    expect(second.delivered, 2);
    expect(await store.count(), 0);
    expect(
      Directory('${tmp.path}/${PendingMineStore.dirName}').listSync(),
      isEmpty,
      reason: '送达后载荷文件要一起删掉',
    );
  });

  test('BUG-4287：补发送达的卡带回的提示（「保存到」被退回主机默认）进补发报告', () async {
    final PendingMiningAnkiRepository offlineRepo = repoOver(
      _FakeBackend(outcomes: <MineOutcome>[_refused(), _refused(), _refused()]),
    );
    for (final String w in <String>['a', 'b', 'c']) {
      await mine(offlineRepo, w);
    }
    // 第一张没提示，第二张带回提示，第三张连不上：提示仍随「停下」的报告带回。
    final PendingFlushReport stopped = await repoOver(
      _FakeBackend(
        outcomes: <MineOutcome>[
          const MineOutcome.success(),
          const MineOutcome.success(notice: 'Save to was reset.'),
          _refused(),
        ],
      ),
    ).flushOutermost();
    expect(stopped.unreachable, isTrue);
    expect(stopped.notice, 'Save to was reset.');

    final PendingFlushReport done = await repoOver(
      _FakeBackend(
        outcomes: <MineOutcome>[
          const MineOutcome.success(notice: 'Save to was reset.'),
        ],
      ),
    ).flushOutermost();
    expect(done.delivered, 1);
    expect(done.notice, 'Save to was reset.');

    // 没提示的补发不带。
    await mine(offlineRepo, 'd');
    expect((await repoOver(_FakeBackend()).flushOutermost()).notice, isNull);
  });

  test('补发：Anki 拒收的标 failed 并继续，重复视为已送达', () async {
    final PendingMiningAnkiRepository offlineRepo = repoOver(
      _FakeBackend(outcomes: <MineOutcome>[_refused(), _refused(), _refused()]),
    );
    for (final String w in <String>['p', 'q', 'r']) {
      await mine(offlineRepo, w);
    }
    final _FakeBackend backend = _FakeBackend(
      outcomes: <MineOutcome>[
        MineOutcome.failure('bad field'),
        const MineOutcome.duplicate(),
        const MineOutcome.success(),
      ],
    );
    final PendingFlushReport report = await repoOver(backend).flushOutermost();

    expect(backend.expressions, <String>['p', 'q', 'r']);
    expect(report.failed, 1);
    expect(report.delivered, 2);
    expect(report.failureOutcome?.errorDetail, 'bad field');
    final List<PendingMineRow> left = await store.all();
    expect(left.single.expression, 'p');
    expect(left.single.status, PendingMineStatus.failed);
    expect(left.single.lastError, 'bad field');

    // failed 不自动补发，重试后才会。
    expect((await repoOver(_FakeBackend()).flushOutermost()).delivered, 0);
    await store.retry(left.single.id);
    expect((await repoOver(_FakeBackend()).flushOutermost()).delivered, 1);
  });

  test('反馈 NYjj59uzBY：「全部发送」连失败卡一起重试，不再报 0/0/0；自动补发仍不碰失败卡', () async {
    final PendingMiningAnkiRepository offline = repoOver(
      _FakeBackend(batchMining: true),
    );
    for (final String w in <String>['f1', 'f2', 'f3']) {
      await mine(offline, w);
    }
    // 三张都被拒收，停在 failed（真实现场：AnkiDroid Unknown URL，700 张）。
    final PendingFlushReport rejected = await repoOver(
      _FakeBackend(
        outcomes: <MineOutcome>[
          MineOutcome.failure('AnkiDroid: Unknown URL'),
          MineOutcome.failure('AnkiDroid: Unknown URL'),
          MineOutcome.failure('AnkiDroid: Unknown URL'),
        ],
      ),
    ).flushOutermost(interactive: true);
    expect(rejected.failed, 3);
    expect(
      (await store.all()).every(
        (PendingMineRow r) => r.status == PendingMineStatus.failed,
      ),
      isTrue,
    );

    // 自动补发不碰失败卡。
    final _FakeBackend auto = _FakeBackend();
    expect((await repoOver(auto).flushOutermost()).delivered, 0);
    expect(auto.expressions, isEmpty);

    // 「全部发送」：第一张又被拒、后两张送达——报告与列表一致。
    final _FakeBackend manual = _FakeBackend(
      outcomes: <MineOutcome>[MineOutcome.failure('still bad')],
    );
    final PendingFlushReport report = await repoOver(
      manual,
    ).flushOutermost(interactive: true);
    expect(manual.expressions, <String>['f1', 'f2', 'f3']);
    expect(report.delivered, 2);
    expect(report.failed, 1);
    final PendingMineRow left = (await store.all()).single;
    expect(left.expression, 'f1');
    expect(left.status, PendingMineStatus.failed);
    expect(left.lastError, 'still bad');
  });

  test('反馈 NYjj59uzBY：后端不可达时停下，没轮到的失败卡保持 failed 与原错误', () async {
    final PendingMiningAnkiRepository offline = repoOver(
      _FakeBackend(batchMining: true),
    );
    await mine(offline, 'g1');
    await mine(offline, 'g2');
    await repoOver(
      _FakeBackend(
        outcomes: <MineOutcome>[
          MineOutcome.failure('old-1'),
          MineOutcome.failure('old-2'),
        ],
      ),
    ).flushOutermost(interactive: true);

    final _FakeBackend down = _FakeBackend(outcomes: <MineOutcome>[_refused()]);
    final PendingFlushReport report = await repoOver(
      down,
    ).flushOutermost(interactive: true);
    expect(report.unreachable, isTrue);
    expect(down.expressions, <String>['g1']);
    final List<PendingMineRow> rows = await store.all();
    expect(rows.first.status, PendingMineStatus.pending);
    expect(rows.last.status, PendingMineStatus.failed);
    expect(rows.last.lastError, 'old-2');
  });

  test('反馈 NYjj59uzBY：AnkiMobile「全部发送」也会拉起失败卡', () async {
    final PendingMiningAnkiRepository offline = repoOver(
      _FakeBackend(batchMining: true, switchesApp: true),
    );
    await mine(offline, 'm1');
    await repoOver(
      _FakeBackend(
        switchesApp: true,
        outcomes: <MineOutcome>[MineOutcome.failure('not installed')],
      ),
    ).flushOutermost(interactive: true);
    expect((await store.all()).single.status, PendingMineStatus.failed);

    final _FakeBackend mobile = _FakeBackend(switchesApp: true);
    final PendingFlushReport report = await repoOver(
      mobile,
    ).flushOutermost(interactive: true);
    expect(mobile.expressions, <String>['m1']);
    expect(report.awaitingConfirmation, isTrue);
  });

  test('直接制卡成功 = 后端可达：顺带补发队列', () async {
    final PendingMiningAnkiRepository offlineRepo = repoOver(
      _FakeBackend(outcomes: <MineOutcome>[_refused()]),
    );
    await mine(offlineRepo, 'old');

    final _FakeBackend backend = _FakeBackend();
    final PendingMiningAnkiRepository repo = repoOver(backend);
    expect((await mine(repo, 'new')).result, MineResult.success);
    // 自动补发走同一把串行锁：再排一轮空补发即可等到它结束。
    await repo.flushOutermost();
    expect(backend.expressions, <String>['new', 'old']);
    expect(await store.count(), 0);
  });

  test('AnkiMobile：回前台不自动补发；x-success 回跳才出队，发完才请求同步', () async {
    final PendingMiningAnkiRepository offlineRepo = repoOver(
      _FakeBackend(batchMining: true, switchesApp: true),
    );
    await mine(offlineRepo, 'm1');
    await mine(offlineRepo, 'm2');

    final _FakeBackend mobile = _FakeBackend(switchesApp: true);
    final PendingMiningAnkiRepository repo = repoOver(mobile);

    // 回前台的自动补发：什么都不做。
    expect((await repo.flushOutermost()).skipped, isTrue);
    expect(mobile.expressions, isEmpty);

    // 用户点「全部发送」：拉起第一张，行仍在队列里（等回跳确认）。
    await repo.flushOutermost(interactive: true);
    expect(mobile.expressions, <String>['m1']);
    expect(await store.count(), 2);
    expect(opened, isEmpty);

    // 词条对不上的回跳（来自别的直接制卡）不算数。
    await repo.confirmAnkiMobileDelivery('别的词');
    expect(mobile.expressions, <String>['m1']);
    expect(await store.count(), 2);

    // m1 回跳：出队并拉起 m2；此时还不能同步——m2 还没存进 AnkiMobile。
    await repo.confirmAnkiMobileDelivery('m1');
    expect(mobile.expressions, <String>['m1', 'm2']);
    expect(await store.count(), 1);
    expect(opened, isEmpty);

    // m2 回跳：队列清空，这时才请求 AnkiMobile 同步。
    await repo.confirmAnkiMobileDelivery('m2');
    expect(await store.count(), 0);
    expect(opened, <Uri>[ankiMobileSyncUri]);

    // 之后的回前台 / 回跳都不再触发任何东西。
    await repo.flushOutermost();
    await repo.confirmAnkiMobileDelivery('m2');
    expect(opened, <Uri>[ankiMobileSyncUri]);
  });

  test('AnkiMobile：用户取消（没有回跳）时卡不丢，下次「全部发送」重发它', () async {
    await mine(
      repoOver(_FakeBackend(batchMining: true, switchesApp: true)),
      'c1',
    );

    final _FakeBackend mobile = _FakeBackend(switchesApp: true);
    final PendingMiningAnkiRepository repo = repoOver(mobile);
    await repo.flushOutermost(interactive: true);
    // 用户在 AnkiMobile 里取消、手动切回：没有 x-success。
    expect((await repo.flushOutermost()).skipped, isTrue);
    expect(await store.count(), 1, reason: '没确认送达就不能出队');

    await repo.flushOutermost(interactive: true);
    expect(mobile.expressions, <String>['c1', 'c1']);
    await repo.confirmAnkiMobileDelivery('c1');
    expect(await store.count(), 0);
  });

  test('补发中的意外（载荷丢失 / 后端违约抛异常）标 failed，不挡住后面的卡', () async {
    final PendingMiningAnkiRepository offlineRepo = repoOver(
      _FakeBackend(batchMining: true),
    );
    for (final String w in <String>['lost', 'boom', 'ok']) {
      await mine(offlineRepo, w);
    }
    final PendingMineRow lost = (await store.all()).first;
    File(
      '${tmp.path}/${PendingMineStore.dirName}/${lost.id}.json',
    ).deleteSync();

    final _FakeBackend backend = _FakeBackend(throwFor: <String>{'boom'});
    final PendingFlushReport report = await repoOver(backend).flushOutermost();

    expect(backend.expressions, <String>['boom', 'ok']);
    expect(report.delivered, 1);
    expect(report.failed, 2);
    expect(report.unreachable, isFalse);
    final List<PendingMineRow> left = await store.all();
    expect(left.map((PendingMineRow r) => r.expression), <String>[
      'lost',
      'boom',
    ]);
    expect(
      left.every((PendingMineRow r) => r.status == PendingMineStatus.failed),
      isTrue,
    );
  });

  test('BUG-2778：本机制、已上传到中转的卡不在本机补发，留给落地设备', () async {
    await mine(repoOver(_FakeBackend(batchMining: true)), 'up');
    final PendingMineRow row = (await store.all()).single;
    await (db.update(db.pendingMineQueue)
          ..where(($PendingMineQueueTable t) => t.id.equals(row.id)))
        .write(const PendingMineQueueCompanion(uploaded: Value<bool>(true)));

    final _FakeBackend backend = _FakeBackend();
    await repoOver(backend).flushOutermost();

    expect(backend.expressions, isEmpty, reason: '否则两台设备各落一张');
    expect(await store.sendable(), isEmpty);
    final PendingMineRow kept = (await store.rows()).single;
    expect(kept.status, PendingMineStatus.pending);
    expect(await store.markSending(row.id), isFalse);
  });

  test('上传过的卡被标送达（用户删 / 快照过期）：标 landed，行留给中转清理远端', () async {
    await mine(repoOver(_FakeBackend(batchMining: true)), 'up');
    final PendingMineRow row = (await store.all()).single;
    await (db.update(db.pendingMineQueue)
          ..where(($PendingMineQueueTable t) => t.id.equals(row.id)))
        .write(const PendingMineQueueCompanion(uploaded: Value<bool>(true)));

    await store.markDelivered(row);

    expect(await store.all(), isEmpty);
    final PendingMineRow landed = (await store.rows()).single;
    expect(landed.status, PendingMineStatus.landed);
    expect(await store.sendable(), isEmpty, reason: 'landed 不能被再次补发');
  });

  test('孤儿载荷与半截 .tmp 在补发前被清掉，有行的载荷保留', () async {
    await mine(repoOver(_FakeBackend(batchMining: true)), 'keep');
    final Directory dir = Directory('${tmp.path}/${PendingMineStore.dirName}');
    File('${dir.path}/orphan.json').writeAsStringSync('{}');
    File('${dir.path}/half.json.tmp').writeAsStringSync('{');

    // 补发一个不可达的后端：卡留在队列里，只看清理效果。
    await repoOver(
      _FakeBackend(outcomes: <MineOutcome>[_refused()]),
    ).flushOutermost();

    final List<String> names = dir
        .listSync()
        .map((FileSystemEntity e) => e.uri.pathSegments.last)
        .toList();
    final String keepId = (await store.all()).single.id;
    expect(names, <String>['$keepId.json']);
  });

  test('AnkiMobile：切过去期间 Fushi 被杀、回跳冷启动，照样确认出队', () async {
    await mine(
      repoOver(_FakeBackend(batchMining: true, switchesApp: true)),
      'k1',
    );
    await repoOver(
      _FakeBackend(switchesApp: true),
    ).flushOutermost(interactive: true);

    // 进程重启：内存里什么都没了，只剩库里那张 sending。
    PendingMiningAnkiRepository.debugReset();
    final PendingMiningAnkiRepository fresh = repoOver(
      _FakeBackend(switchesApp: true),
    );
    await fresh.confirmAnkiMobileDelivery('k1');

    expect(await store.count(), 0);
    expect(opened, <Uri>[ankiMobileSyncUri]);
  });

  test('AnkiMobile：残留的 sending 卡即使本机账本记过这个词，也退回重发（不静默丢卡）', () async {
    await mine(
      repoOver(_FakeBackend(batchMining: true, switchesApp: true)),
      'seen',
    );
    await repoOver(
      _FakeBackend(switchesApp: true),
    ).flushOutermost(interactive: true);

    // 账本里有这个词（例如以前制过卡），但这次被取消了。
    final _FakeBackend mobile = _FakeBackend(switchesApp: true)
      ..inAnki.add('seen');
    await repoOver(mobile).flushOutermost(interactive: true);

    expect(mobile.expressions, <String>[
      'seen',
    ], reason: '重新拉起，由 AnkiMobile 查重');
    expect(await store.count(), 1, reason: '没有回跳确认就不出队');
  });

  test('AnkiMobile：连发链中途断了（下一张失败），已确认的那张照样请求同步', () async {
    final PendingMiningAnkiRepository offline = repoOver(
      _FakeBackend(batchMining: true, switchesApp: true),
    );
    await mine(offline, 'a1');
    await mine(offline, 'a2');

    final _FakeBackend mobile = _FakeBackend(
      switchesApp: true,
      outcomes: <MineOutcome>[
        const MineOutcome.success(),
        MineOutcome.failure('AnkiMobile is not installed'),
      ],
    );
    final PendingMiningAnkiRepository repo = repoOver(mobile);
    await repo.flushOutermost(interactive: true);
    await repo.confirmAnkiMobileDelivery('a1');

    expect(mobile.expressions, <String>['a1', 'a2']);
    expect(opened, <Uri>[ankiMobileSyncUri]);
    final PendingMineRow left = (await store.all()).single;
    expect(left.expression, 'a2');
    expect(left.status, PendingMineStatus.failed);
  });

  // 拍板台 pr5205b：没选过去向的互联 client 问不了用户时，卡冻结成「待定去向」而不是丢掉；
  // 去向定了以后按新去向放行。
  group('待定去向', () {
    const MineOutcome unsaved = MineOutcome(
      MineResult.error,
      errorCode: AnkiErrorCode.miningDestinationUnchosen,
    );

    Future<MineOutcome> hold(
      PendingMiningAnkiRepository repo,
      String word,
    ) async {
      final File cover = File('${tmp.path}/cover_$word.jpg')
        ..writeAsStringSync('cover-$word');
      try {
        return await repo.holdAwaitingDestination(
          rawPayloadJson: jsonEncode(<String, String>{'expression': word}),
          context: AnkiMiningContext(sentence: 's', coverPath: cover.path),
          unsaved: unsaved,
          notice: 'choose first',
        );
      } finally {
        cover.deleteSync();
      }
    }

    /// 去向还没定的链：待发队列层外面套着去向选择层。
    MiningDestinationChoiceAnkiRepository asking(
      PendingMiningAnkiRepository queue,
    ) => MiningDestinationChoiceAnkiRepository(
      license: MiningChainLicense.forTesting,
      inner: queue,
      localBackend: queue,
      hold: queue.holdAwaitingDestination,
      deps: MiningDestinationChoiceLayerDeps(
        choose: () async => MiningDestinationChoiceOutcome.cannotAsk,
        current: () => queue,
      ),
    );

    test('冻结：返回已入队并带说明，行是「待定去向」，不补发、不上传、不能经重试 / 单发绕过', () async {
      final _FakeBackend backend = _FakeBackend();
      final PendingMiningAnkiRepository repo = repoOver(backend);
      final MineOutcome outcome = await hold(repo, '猫');
      expect(outcome.result, MineResult.queued);
      expect(outcome.notice, 'choose first');

      final PendingMineRow row = (await store.all()).single;
      expect(row.status, PendingMineStatus.awaitingDestination);
      expect(await store.sendable(), isEmpty);
      expect(await store.sendableIncludingFailed(), isEmpty);
      expect(await store.markUploaded(row.id), isFalse);
      expect(await store.markSending(row.id), isFalse);
      await store.retry(row.id);
      expect(
        (await store.byId(row.id))!.status,
        PendingMineStatus.awaitingDestination,
      );
      expect((await repo.flushOne(row.id, interactive: true)).skipped, isTrue);

      // 去向仍没定（链上还有去向选择层）：自动补发与「全部发送」都不动它。
      await repo.flush(chain: asking(repo));
      await repo.flush(chain: asking(repo), interactive: true);
      expect(backend.expressions, isEmpty);
      expect(
        (await store.all()).single.status,
        PendingMineStatus.awaitingDestination,
      );
    });

    test('去向定成待发队列补发的那个后端（本机 Anki / 已配对设备）：交给队列并补发，封面还在', () async {
      await hold(repoOver(_FakeBackend()), '猫');
      final _FakeBackend backend = _FakeBackend();
      final PendingFlushReport report = await repoOver(
        backend,
      ).flushOutermost();
      expect(report.delivered, 1);
      expect(backend.expressions, <String>['猫']);
      expect(backend.coverContents, <String?>['cover-猫']);
      expect(await store.count(), 0);
    });

    test('后端连不上：交给队列后留在待发里等下一次补发（没有丢）', () async {
      await hold(repoOver(_FakeBackend()), '猫');
      final PendingFlushReport report = await repoOver(
        _FakeBackend(outcomes: <MineOutcome>[_refused()]),
      ).flushOutermost();
      expect(report.unreachable, isTrue);
      expect((await store.all()).single.status, PendingMineStatus.pending);
    });

    test('AnkiMobile：交给队列，但回前台的自动补发不拉起 AnkiMobile', () async {
      await hold(repoOver(_FakeBackend()), '猫');
      final _FakeBackend mobile = _FakeBackend(switchesApp: true);
      expect((await repoOver(mobile).flushOutermost()).skipped, isTrue);
      expect(mobile.expressions, isEmpty);
      expect((await store.all()).single.status, PendingMineStatus.pending);
    });

    test('去向定成队列外面的层（Fushi 复习）：经整条链落卡后出队，不发给队列的后端', () async {
      final _FakeBackend anki = _FakeBackend();
      final PendingMiningAnkiRepository queue = repoOver(anki);
      await hold(queue, '猫');
      await hold(queue, '犬');
      final _FakeBackend review = _FakeBackend(
        outcomes: <MineOutcome>[
          const MineOutcome.success(),
          const MineOutcome.duplicate(),
        ],
      );
      final PendingFlushReport report = await queue.flush(chain: review);
      expect(review.expressions, <String>['猫', '犬']);
      expect(review.coverContents.first, 'cover-猫');
      expect(anki.expressions, isEmpty);
      expect(report.delivered, 0, reason: '没有一张经队列的后端');
      expect(await store.count(), 0);
    });

    test('经整条链没落下：留在「待定去向」并记原因；自动放行不再碰，「全部发送」再试', () async {
      final _FakeBackend anki = _FakeBackend();
      final PendingMiningAnkiRepository queue = repoOver(anki);
      await hold(queue, '猫');
      final _FakeBackend review = _FakeBackend(
        outcomes: <MineOutcome>[MineOutcome.failure('review store busy')],
      );
      await queue.flush(chain: review);
      PendingMineRow row = (await store.all()).single;
      expect(row.status, PendingMineStatus.awaitingDestination);
      expect(row.lastError, 'review store busy');

      await queue.flush(chain: review);
      expect(review.expressions, <String>['猫'], reason: '自动放行不重试记了原因的卡');

      await queue.flush(chain: review, interactive: true);
      expect(review.expressions, <String>['猫', '猫']);
      expect(anki.expressions, isEmpty);
      expect(await store.count(), 0);
    });

    test('冻结本身失败：报调用方给的「没有保存」', () async {
      final PendingMiningAnkiRepository repo = repoOver(_FakeBackend());
      await db.close();
      final MineOutcome outcome = await hold(repo, '猫');
      expect(outcome.errorCode, AnkiErrorCode.miningDestinationUnchosen);
      db = FushiDatabase.forTesting(
        DatabaseConnection(NativeDatabase.memory()),
      );
    });

    test('BUG-6316：后台制卡 queued 带 landed 时，落地前不删行、落地失败记错留行、落地成功才删行', () async {
      final _FakeBackend anki = _FakeBackend();
      final PendingMiningAnkiRepository queue = repoOver(anki);
      await hold(queue, '猫');

      // (a) 后台写入尚未落地：行必须仍在 awaitingDestination 中。
      final Completer<MineOutcome> failLanded = Completer<MineOutcome>();
      final Completer<void> firstMined = Completer<void>();
      final _FakeBackend reviewFail = _FakeBackend(
        outcomes: <MineOutcome>[
          MineOutcome.queued(deckName: 'd', landed: failLanded.future),
        ],
        onMine: (String _) {
          if (!firstMined.isCompleted) firstMined.complete();
        },
      );
      final Future<int> firstRelease = queue.releaseAwaitingDestination(
        reviewFail,
      );
      // 确定性等待 mineEntry 返回并推进到 await outcome.landed! 挂起，避免受负载影响。
      await firstMined.future;
      await Future<void>.delayed(Duration.zero);
      expect(reviewFail.expressions, <String>['猫']);
      final List<PendingMineRow> inFlight = await store.awaitingDestination();
      expect(inFlight.map((PendingMineRow r) => r.expression), <String>[
        '猫',
      ], reason: '后台写入尚未落地前绝不能删除 SQLite 中的待定行');

      // (b) 后台写入以失败落地：行仍留在 awaitingDestination，并写入 lastError。
      failLanded.complete(MineOutcome.failure('boom'));
      expect(await firstRelease, 0);
      final List<PendingMineRow> afterFailure = await store
          .awaitingDestination();
      expect(afterFailure, hasLength(1));
      expect(afterFailure.single.expression, '猫');
      expect(afterFailure.single.lastError, 'boom');

      // (c) 交互式重放，后台写入最终成功落地：成功后行被删除。
      final Completer<MineOutcome> okLanded = Completer<MineOutcome>();
      final Completer<void> secondMined = Completer<void>();
      final _FakeBackend reviewOk = _FakeBackend(
        outcomes: <MineOutcome>[
          MineOutcome.queued(deckName: 'd', landed: okLanded.future),
        ],
        onMine: (String _) {
          if (!secondMined.isCompleted) secondMined.complete();
        },
      );
      final Future<int> secondRelease = queue.releaseAwaitingDestination(
        reviewOk,
        interactive: true,
      );
      await secondMined.future;
      await Future<void>.delayed(Duration.zero);
      expect(
        await store.awaitingDestination(),
        hasLength(1),
        reason: '成功落地前仍不能提前删行',
      );
      okLanded.complete(const MineOutcome.success(deckName: 'd'));
      expect(await secondRelease, 1);
      expect(await store.awaitingDestination(), isEmpty);
      expect(await store.count(), 0);
    });
  });
}
