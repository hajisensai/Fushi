// tests-for-changes: fushi/lib/**
// 复习库的变更流在 app 里的入口（SrsStoreChangeFeed，srs_providers.dart）。
//
// - 界面的重读信号（srsRevisionProvider）与互联推送信号（srsLocalWriteProvider）都由库的事件派生、只读：
//   同步拉入的事件让界面重读、不触发推送（反馈 I1Bg6uMZ32：以前拉入 → 修订号 +1 → 5 秒后又推一轮同步）；
//   本机写入两个都推进。来源由库的事件带着，不靠写入方选对递增函数。
// - 复习页自己的写入（quietly）不叫醒被它盖住的列表，欠下的一次在 settle 时补（评分后下一张卡掉帧的那个 BUG）。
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
import 'package:fushi_srs/fushi_srs.dart' show SrsEntityKind, SrsFieldKeys;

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

  test('守卫：lib 里没有手动递增修订号的入口，推送只听本机写入那一个信号', () {
    final RegExp manual = RegExp(
      r'bumpSrsRevision|bumpSrsLocalWrite|SrsRevisionOrigin|listenSrsLocalWrites|'
      r'srsRevisionProvider\s*\.notifier|srsLocalWriteProvider\s*\.notifier|'
      r'\.debugEmit\(',
    );
    final List<String> hits = <String>[];
    for (final FileSystemEntity e in Directory(
      'lib',
    ).listSync(recursive: true)) {
      if (e is! File || !e.path.endsWith('.dart')) continue;
      final List<String> lines = maskComments(
        e.readAsStringSync().replaceAll('\r\n', '\n'),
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
