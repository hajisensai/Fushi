// tests-for-changes: fushi/lib/**
// 复习库的变更流在 app 里的入口（SrsStoreChangeFeed，srs_providers.dart）。
//
// - 界面的重读信号（srsRevisionProvider）与互联推送信号（srsLocalWriteProvider）都由库的事件派生、只读：
//   同步拉入的事件让界面重读、不触发推送（反馈 I1Bg6uMZ32：以前拉入 → 修订号 +1 → 5 秒后又推一轮同步）；
//   本机写入两个都推进。来源由库的事件带着，不靠写入方选对递增函数。
// - 复习页自己的写入（quietly）不叫醒被它盖住的列表，欠下的一次在 settle 时补（评分后下一张卡掉帧的那个 BUG）。
// - 重读信号按类别分：只落了查词日志不叫醒任何列表，评分不叫醒只看内容的角标；说不清的变化全部叫醒。
// - 守卫：lib 里没有手动递增修订号的入口——写入方写库即可，漏通知 / 多通知都写不出来。
// - 拼起来的那一条：真实 SrsDbStore（真内核）接到 feed，经文件夹位置真跑一轮同步拉入——上面合成事件的用例只钉
//   「收到 pulled 不推」，引擎侧 srs_store_changes_test.dart 只钉「库把拉入标成 pulled」，这条钉两半接上之后的结果。
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase, SrsCardCacheRow;
import 'package:fushi_engine/srs/srs_builtin.dart' show srsLapisFieldId;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show SrsDayContext, SrsEntityKind, SrsFieldKeys, SrsTimeSource;

import '../helpers/source_corpus.dart';
import '../helpers/source_guard.dart';
import 'srs_test_support.dart';

/// 只会发事件的库。
class _EventStore implements SrsDbStore {
  final StreamController<SrsStoreChange> controller =
      StreamController<SrsStoreChange>.broadcast(sync: true);

  int checks = 0;
  SrsChangeOrigin? lastUnattributed;

  @override
  Stream<SrsStoreChange> get changes => controller.stream;

  int nowMs = DateTime.utc(2026, 10, 1, 12).millisecondsSinceEpoch;

  @override
  (int, SrsTimeSource) now() => (nowMs, SrsTimeSource.wall);

  @override
  Future<SrsDayContext> dayContext() async =>
      const SrsDayContext(utcOffsetMin: 0, rolloverHour: 4);

  @override
  void checkForChanges({
    SrsChangeOrigin unattributed = SrsChangeOrigin.external,
  }) {
    checks++;
    lastUnattributed = unattributed;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const SrsStoreChange _local = SrsStoreChange(
  origin: SrsChangeOrigin.local,
  stats: true,
);
const SrsStoreChange _pulled = SrsStoreChange(
  origin: SrsChangeOrigin.pulled,
  content: true,
);

void main() {
  group('SrsStoreChangeFeed', () {
    late _EventStore store;
    late ProviderContainer c;
    late int pushes;
    late int uiRebuilds;
    late Provider<int> ui;

    setUp(() async {
      store = _EventStore();
      pushes = 0;
      uiRebuilds = 0;
      // 一个照常订阅重读信号的界面数据源（牌组列表等同形）。
      ui = Provider<int>((Ref ref) {
        uiRebuilds++;
        return ref.watch(srsRevisionProvider);
      });
      c = ProviderContainer(
        overrides: <Override>[
          srsStoreProvider.overrideWith((Ref ref) => store),
        ],
      );
      addTearDown(c.dispose);
      c.listen<int>(ui, (int? a, int b) {}, fireImmediately: true);
      c.listen<int>(
        srsLocalWriteProvider,
        (int? a, int b) => pushes++,
        fireImmediately: false,
      );
      await c.read(srsStoreProvider.future);
      await Future<void>.delayed(Duration.zero);
      uiRebuilds = 0;
    });

    test('同步拉入：界面重读，不触发本机推送', () {
      final int before = c.read(srsRevisionProvider);
      store.controller.add(_pulled);
      expect(c.read(srsRevisionProvider), before + 1);
      expect(c.read(ui), before + 1);
      expect(uiRebuilds, 1, reason: '拉入的变更照样让界面重读');
      expect(pushes, 0, reason: '拉进来的数据不该再推回去');
    });

    test('本机写入：界面重读并触发推送；夹在两次拉入之间的本机写入也不漏', () {
      store.controller.add(_local);
      expect(c.read(srsLocalWriteProvider), 1);
      store.controller.add(_pulled);
      expect(c.read(srsLocalWriteProvider), 1);
      store.controller.add(_local);
      expect(c.read(srsLocalWriteProvider), 2);
      store.controller
        ..add(_pulled)
        ..add(_pulled);
      expect(c.read(srsLocalWriteProvider), 2);
      expect(c.read(srsRevisionProvider), 5);
    });

    test('复习页的写入（quietly）：推送照常，列表不重读；欠下的一次 settle 时补', () async {
      final SrsStoreChangeFeed feed = c.read(
        srsStoreChangeFeedProvider.notifier,
      );
      final int before = c.read(srsRevisionProvider);
      await feed.quietly(() async {
        store.controller
          ..add(_local)
          ..add(_local);
      });
      expect(c.read(srsRevisionProvider), before, reason: '评分不叫醒被盖住的列表');
      expect(c.read(srsLocalWriteProvider), 2, reason: '评分仍要通知互联推送');
      expect(uiRebuilds, 0);

      feed.settle();
      expect(c.read(srsRevisionProvider), before + 1, reason: '复习页退出时补一次');
      feed.settle();
      expect(c.read(srsRevisionProvider), before + 1, reason: '不欠就不发');

      // 压着的期间同步拉入的变更不压：与本页的评分无关，列表 / 复习页都要知道。
      await feed.quietly(() async {
        store.controller.add(_pulled);
      });
      expect(c.read(srsRevisionProvider), before + 2);
      // 出了 quietly 之后的本机写入照常让界面重读。
      store.controller.add(_local);
      expect(c.read(srsRevisionProvider), before + 3);
    });

    test('quietly 里改了卡片内容的那一笔（loudly）：列表此刻就重读，之前欠的一并还了', () async {
      final SrsStoreChangeFeed feed = c.read(
        srsStoreChangeFeedProvider.notifier,
      );
      final int before = c.read(srsRevisionProvider);
      await feed.quietly(() async {
        store.controller.add(_local);
        expect(c.read(srsRevisionProvider), before, reason: '评分照旧压着');
        await feed.loudly(() async {
          // 真库的事件比写入方法的返回晚一个微任务送到：压不压不能按送到的先后定。
          scheduleMicrotask(() => store.controller.add(_local));
        });
        expect(c.read(srsRevisionProvider), before + 1, reason: '编辑字段不压');
        store.controller.add(_local);
        expect(
          c.read(srsRevisionProvider),
          before + 1,
          reason: '出了 loudly 又压着',
        );
      });
      feed.settle();
      expect(c.read(srsRevisionProvider), before + 2, reason: 'loudly 之后欠的那一次');
      await feed.quietly(
        () => feed.loudly(() async {
          store.controller.add(_local);
        }),
      );
      feed.settle();
      expect(c.read(srsRevisionProvider), before + 3, reason: '还清了就不再欠');
    });

    test('纯界面状态的写入（quietly push: false）：不重读、不推送、也不欠重读', () async {
      final SrsStoreChangeFeed feed = c.read(
        srsStoreChangeFeedProvider.notifier,
      );
      final int before = c.read(srsRevisionProvider);
      await feed.quietly(() async {
        store.controller.add(_local);
      }, push: false);
      expect(c.read(srsRevisionProvider), before);
      expect(c.read(srsLocalWriteProvider), 0);
      feed.settle();
      expect(c.read(srsRevisionProvider), before);
    });

    test('库外的变化：同步下载到媒体只让界面重读；后台 isolate 写了库交给库自己认', () {
      final SrsStoreChangeFeed feed = c.read(
        srsStoreChangeFeedProvider.notifier,
      );
      final int before = c.read(srsRevisionProvider);
      feed.syncRoundChanged();
      expect(c.read(srsRevisionProvider), before + 1);
      expect(pushes, 0);

      feed.checkStore(writtenLocally: true);
      expect(store.checks, 1);
      expect(store.lastUnattributed, SrsChangeOrigin.local);
      expect(
        c.read(srsRevisionProvider),
        before + 1,
        reason: '不在这里跳：库认出变化后自己发事件',
      );
      feed.checkStore();
      expect(store.lastUnattributed, SrsChangeOrigin.external);
    });
  });

  group('按类别叫醒', () {
    /// 每个信号一个名字。
    final Map<String, ProviderListenable<int>> signals =
        <String, ProviderListenable<int>>{
          'content': srsContentRevisionProvider,
          'structure': srsStructureRevisionProvider,
          'stats': srsStatsRevisionProvider,
          'counts': srsDeckCountsRevisionProvider,
          'any': srsRevisionProvider,
          'live': srsLiveRevisionProvider,
          'push': srsLocalWriteProvider,
        };
    late _EventStore store;
    late ProviderContainer c;

    setUp(() async {
      store = _EventStore();
      c = ProviderContainer(
        overrides: <Override>[
          srsStoreProvider.overrideWith((Ref ref) => store),
        ],
      );
      addTearDown(c.dispose);
      for (final ProviderListenable<int> p in signals.values) {
        c.listen<int>(p, (int? a, int b) {});
      }
      await c.read(srsStoreProvider.future);
      await Future<void>.delayed(Duration.zero);
    });

    /// 跑 [body] 期间跳了的信号。
    Future<Set<String>> woke(FutureOr<void> Function() body) async {
      final Map<String, int> before = <String, int>{
        for (final MapEntry<String, ProviderListenable<int>> e
            in signals.entries)
          e.key: c.read(e.value),
      };
      await body();
      return <String>{
        for (final MapEntry<String, ProviderListenable<int>> e
            in signals.entries)
          if (c.read(e.value) != before[e.key]) e.key,
      };
    }

    SrsStoreChange local({
      bool content = false,
      bool structure = false,
      bool stats = false,
      bool rwkv = false,
    }) => SrsStoreChange(
      origin: SrsChangeOrigin.local,
      content: content,
      structure: structure,
      stats: stats,
      rwkv: rwkv,
    );

    test('只落了查词日志：只推送，不叫醒任何列表', () async {
      expect(await woke(() => store.controller.add(local())), <String>{
        'any',
        'push',
      });
    });

    test('开着过夜：翻日后第一次查词把计数类补叫一次，同一天里不再叫', () async {
      Future<Set<String>> lookup() => woke(() async {
        store.controller.add(local());
        await Future<void>.delayed(Duration.zero);
      });
      expect(await lookup(), <String>{'any', 'push'});
      // 次日 03:59 仍是同一个 SRS 日（4 点翻日）。
      store.nowMs = DateTime.utc(2026, 10, 2, 3, 59).millisecondsSinceEpoch;
      expect(await lookup(), <String>{'any', 'push'});
      store.nowMs = DateTime.utc(2026, 10, 2, 4).millisecondsSinceEpoch;
      expect(await lookup(), <String>{
        'stats',
        'counts',
        'any',
        'live',
        'push',
      });
      expect(await lookup(), <String>{'any', 'push'});
    });

    test('评分只叫醒统计与计数；收起牌组只叫醒牌组树与计数；改内容全部叫醒；RWKV 重查叫醒统计与计数', () async {
      expect(
        await woke(() => store.controller.add(local(stats: true))),
        <String>{'stats', 'counts', 'any', 'live', 'push'},
      );
      expect(
        await woke(() => store.controller.add(local(structure: true))),
        <String>{'structure', 'counts', 'any', 'live', 'push'},
      );
      expect(
        await woke(
          () => store.controller.add(
            local(content: true, structure: true, stats: true),
          ),
        ),
        signals.keys.toSet(),
      );
      expect(
        await woke(() => store.controller.add(local(rwkv: true))),
        <String>{'stats', 'counts', 'any', 'live', 'push'},
      );
    });

    test('说不清的变化（远程写入、换绑定、同步下载到媒体）叫醒全部', () async {
      final Set<String> all = signals.keys.toSet()..remove('push');
      expect(
        await woke(
          () => store.controller.add(
            const SrsStoreChange.everything(SrsChangeOrigin.remote),
          ),
        ),
        all,
      );
      expect(
        await woke(
          () => store.controller.add(
            const SrsStoreChange(
              origin: SrsChangeOrigin.external,
              binding: true,
            ),
          ),
        ),
        all,
      );
      expect(
        await woke(
          c.read(srsStoreChangeFeedProvider.notifier).syncRoundChanged,
        ),
        all,
      );
    });

    test('复习页压着的评分：伴屏照跟；欠的按类别补，别的类别的重读不替它还', () async {
      final SrsStoreChangeFeed feed = c.read(
        srsStoreChangeFeedProvider.notifier,
      );
      expect(
        await woke(
          () => feed.quietly(
            () async => store.controller.add(local(stats: true)),
          ),
        ),
        <String>{'live', 'push'},
      );
      // 收起牌组让牌组树的读者重读了，首页统计并没有：欠它的那次还在。
      store.controller.add(local(structure: true));
      expect(await woke(feed.settle), <String>{'stats', 'counts', 'live'});
      expect(await woke(feed.settle), isEmpty);
      // 复习页退出：到期数随时间走，计数类的补一次，角标这类只看内容的不动。
      expect(await woke(() => feed.settle(resurfaced: true)), <String>{
        'stats',
        'counts',
        'any',
        'live',
      });
    });

    test('远程复习的作用域：每个信号都换成作用域自己的一份', () async {
      final _EventStore remote = _EventStore();
      final ProviderContainer scope = ProviderContainer(
        parent: c,
        overrides: <Override>[
          ...srsCollectionScopeOverrides(remote),
          ...srsChangeFeedScopeOverrides(),
        ],
      );
      addTearDown(scope.dispose);
      for (final ProviderListenable<int> p in signals.values) {
        scope.listen<int>(p, (int? a, int b) {});
      }
      await scope.read(srsCollectionProvider.future);
      await Future<void>.delayed(Duration.zero);
      final Map<String, int> before = <String, int>{
        for (final MapEntry<String, ProviderListenable<int>> e
            in signals.entries)
          e.key: scope.read(e.value),
      };
      expect(
        await woke(
          () => remote.controller.add(
            const SrsStoreChange.everything(SrsChangeOrigin.local),
          ),
        ),
        isEmpty,
        reason: '主机的库变了，本机库的列表不重读',
      );
      for (final MapEntry<String, ProviderListenable<int>> e
          in signals.entries) {
        expect(
          scope.read(e.value),
          before[e.key]! +
              (e.key == 'stats'
                  ? 2
                  : e.key == 'counts'
                  ? 3
                  : 1),
          reason: '${e.key}：漏进 srsChangeFeedScopeOverrides 就还读本机库的那份',
        );
      }
    });
  });

  test('守卫：列表 / 计数只订自己依赖的类别，不订「任何落库」的信号', () {
    // 订「任何落库」= 每查一次词就重读一遍。例外要在这里写明理由。
    const Map<String, String> allowed = <String, String>{
      'lib/src/srs/srs_providers.dart': '定义处与远程复习作用域的覆写',
      'lib/src/srs/srs_retained_copy.dart': '收尾进度是本机状态，不属于任何一类；一次单行读',
    };
    final RegExp any = RegExp(r'\bsrsRevisionProvider\b');
    // 直接 watch 整个状态 = 任一计数跳都重建，同一个问题。
    final RegExp whole = RegExp(
      r'(watch|listen|listenManual)(<[^>]*>)?\(\s*srsStoreChangeFeedProvider\s*[,)]',
    );
    final List<String> hits = <String>[];
    for (final SourceFile e in dartSourcesUnder('lib')) {
      final String code = maskComments(e.text.replaceAll('\r\n', '\n'));
      if (whole.hasMatch(code)) hits.add('${e.path}: 订了整个变更流状态');
      if (any.hasMatch(code) && !allowed.keys.any(e.path.endsWith)) {
        hits.add('${e.path}: 订了 srsRevisionProvider');
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          '按读什么选信号：srsContentRevisionProvider / srsStructureRevisionProvider / '
          'srsStatsRevisionProvider / srsDeckCountsRevisionProvider（srs_providers.dart）。',
    );
  });

  test('守卫：lib 里没有手动递增修订号的入口，推送只听本机写入那一个信号', () {
    final RegExp manual = RegExp(
      r'bumpSrsRevision|bumpSrsLocalWrite|SrsRevisionOrigin|listenSrsLocalWrites|'
      r'srsRevisionProvider\s*\.notifier|srsLocalWriteProvider\s*\.notifier|'
      r'\.debugEmit\(',
    );
    final List<String> hits = <String>[];
    // 守的是手写代码里不手动递增修订号；生成文件语料默认不收。
    for (final SourceFile e in dartSourcesUnder('lib')) {
      final List<String> lines = maskComments(
        e.text.replaceAll('\r\n', '\n'),
      ).split('\n');
      for (int i = 0; i < lines.length; i++) {
        final String line = lines[i];
        if (line.trimLeft().startsWith('void debugEmit(')) continue;
        if (manual.hasMatch(line)) {
          hits.add('${e.path}:${i + 1}: ${line.trim()}');
        }
      }
    }
    expect(
      hits,
      isEmpty,
      reason:
          '写入方不通知界面：写库即可，库自己发变更事件（SrsDbStore.changes → srsStoreChangeFeedProvider）。'
          '库外的变化走 SrsStoreChangeFeed.checkStore / syncRoundChanged。',
    );

    final String runtime = File(
      'lib/src/srs/srs_app_runtime.dart',
    ).readAsStringSync();
    expect(
      RegExp(r'ref\.listen<int>\(\s*srsLocalWriteProvider').hasMatch(runtime),
      isTrue,
      reason: '本机推送挂在只随本机写入推进的 srsLocalWriteProvider 上',
    );
    expect(
      RegExp(r'ref\.listen<int>\(\s*srsRevisionProvider').hasMatch(runtime),
      isFalse,
      reason: '重读信号不分来源：拿它触发推送会把同步拉入也当成本机写入',
    );
  });

  test('真实复习库 + feed：同步一轮真拉进来，重读信号跳、推送信号不跳；本机写入两个都跳', () async {
    final Directory folder = Directory.systemTemp.createTempSync(
      'fushi_srs_feed_pull_',
    );
    addTearDown(() {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException {
        // 句柄滞后（Windows）：留给系统清理。
      }
    });
    final SrsFolderLocation loc = SrsFolderLocation(
      id: 'usb',
      path: folder.path,
      media: false,
    );
    final (FushiDatabase dbA, SrsDbStore a) = await openSrsTestStore(
      deviceId: 'a',
    );
    addTearDown(dbA.close);
    final (FushiDatabase dbB, SrsDbStore b) = await openSrsTestStore(
      deviceId: 'b',
    );
    addTearDown(dbB.close);
    Future<String> addNote(SrsDbStore s, String text) => s.createNote(
      noteTypeId: s.lapisNoteTypeId,
      fieldsById: <String, String>{
        srsLapisFieldId(kSrsTestProfile, 'Expression'): text,
      },
    );
    Future<void> round(SrsDbStore s) async {
      final SrsFolderSyncReport r = await srsSyncFolderLocation(
        location: loc,
        store: s,
      );
      expect(r.ops?.error, isNull);
    }

    await addNote(a, '猫');
    await addNote(b, '犬');
    // 先收敛（两边并成同一个集合，绑定变化都发生在这里）。
    for (int i = 0; i < 2; i++) {
      await round(a);
      await round(b);
    }

    final ProviderContainer c = ProviderContainer(
      overrides: <Override>[srsStoreProvider.overrideWith((Ref ref) => b)],
    );
    addTearDown(c.dispose);
    int pushes = 0;
    c.listen<int>(
      srsRevisionProvider,
      (int? x, int y) {},
      fireImmediately: true,
    );
    c.listen<int>(srsLocalWriteProvider, (int? x, int y) => pushes++);
    await c.read(srsStoreProvider.future);
    await Future<void>.delayed(Duration.zero);
    final int data0 = c.read(srsRevisionProvider);
    final int push0 = c.read(srsLocalWriteProvider);

    // a 写一条、发出去；b 这一轮只收（真内核的 ingest + ingest_finish 落到 b）。
    final String note = await addNote(a, '鳥');
    await round(a);
    expect(await b.note(note), isNull);
    await round(b);
    await Future<void>.delayed(Duration.zero);
    expect(await b.note(note), isNotNull, reason: '这一轮真的拉进来了');
    expect(c.read(srsRevisionProvider), greaterThan(data0), reason: '拉入要叫界面重读');
    expect(c.read(srsLocalWriteProvider), push0, reason: '拉进来的数据不该再推回去');
    expect(pushes, 0);

    // 对照：b 自己写一条，推送信号照样跳（上面的「不跳」不是因为 feed 没接上）。
    final List<SrsCardCacheRow> cards = await b.cardsOfNote(note);
    await b.editField(SrsEntityKind.card, cards.first.id, SrsFieldKeys.flag, 2);
    await Future<void>.delayed(Duration.zero);
    expect(c.read(srsLocalWriteProvider), push0 + 1);
    expect(pushes, 1);
  });
}
