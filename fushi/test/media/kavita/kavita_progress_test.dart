import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:fushi/src/media/kavita/kavita_progress_resolver.dart';
import 'package:fushi/src/media/kavita/kavita_progress_sync.dart';
import 'package:fushi_engine/media/kavita/kavita_api.dart';
import 'package:fushi_engine/media/kavita/kavita_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/kavita_progress_dto.dart';

void main() {
  group('resolveKavitaProgress', () {
    // 服务器页（null = 没有这章的记录）、本地页（null = 从没读过）、上次一致的页。
    const List<(int?, int?, int?, KavitaSyncAction, String)> table =
        <(int?, int?, int?, KavitaSyncAction, String)>[
          (null, null, null, KavitaSyncAction.none, '两侧都没有'),
          (9, null, null, KavitaSyncAction.adoptServer, '只有服务器有'),
          (0, null, null, KavitaSyncAction.none, '服务器只有书首'),
          (null, 4, null, KavitaSyncAction.pushLocal, '只有本机有'),
          (null, 0, null, KavitaSyncAction.none, '本机只有书首'),
          (5, 5, 1, KavitaSyncAction.inSync, '同一页'),
          (12, 5, 5, KavitaSyncAction.adoptServer, '只有服务器离开了一致的页'),
          (5, 8, 5, KavitaSyncAction.pushLocal, '只有本机离开了一致的页'),
          (12, 8, 5, KavitaSyncAction.conflict, '两侧都离开了一致的页'),
          (0, 8, 8, KavitaSyncAction.conflict, '服务器被标未读'),
          (9, 3, null, KavitaSyncAction.conflict, '从没一致过、两侧都有：不猜谁新'),
          (0, 3, null, KavitaSyncAction.conflict, '从没一致过、服务器有第 0 页的记录'),
          (0, 3, 0, KavitaSyncAction.pushLocal, '一致的页就是第 0 页'),
          (9, 0, null, KavitaSyncAction.adoptServer, '从没一致过、本机停在书首'),
        ];
    for (final (int?, int?, int?, KavitaSyncAction, String) c in table) {
      test(c.$5, () {
        expect(
          resolveKavitaProgress(
            serverPage: c.$1,
            localPage: c.$2,
            agreedPage: c.$3,
          ),
          c.$4,
        );
      });
    }

    test('finished chapter is the last zero-based page', () {
      expect(isKavitaChapterFinished(page: 11, totalPages: 12), isTrue);
      expect(isKavitaChapterFinished(page: 10, totalPages: 12), isFalse);
      expect(isKavitaChapterFinished(page: 0, totalPages: 0), isFalse);
    });
  });

  group('KavitaProgressSync', () {
    const KavitaProgressTarget target = KavitaProgressTarget(
      seriesId: 477,
      volumeId: 4146,
      chapterId: 43011,
      libraryId: 5,
      totalPages: 12,
    );

    /// 记录所有请求；[failFirst] 个写请求返回 503；[serverGet] 控制 get-progress。
    ({KavitaApi api, List<http.Request> log}) harness({
      int failFirst = 0,
      Map<String, Object?>? serverGet,
      Future<void>? firstSave,
    }) {
      final List<http.Request> log = <http.Request>[];
      int failed = 0;
      bool saving = false;
      // 有状态：推送前每次都读一遍，写进去的页要读得回来。
      Map<String, Object?> progress =
          serverGet ??
          kavitaProgressDto(chapterId: 1, pageNum: 0, modifiedAt: null);
      final KavitaApi api = KavitaApi(
        serverUrl: 'http://kavita.test',
        apiKey: 'K',
        client: MockClient((http.Request r) async {
          if (r.url.path == '/api/Plugin/authenticate') {
            return http.Response('{"token":"jwt"}', 200);
          }
          log.add(r);
          if (r.url.path == '/api/Reader/get-progress') {
            return http.Response(jsonEncode(progress), 200);
          }
          if (r.url.path == '/api/Reader/chapter-info') {
            return http.Response('{"pages":12}', 200);
          }
          if (firstSave != null && !saving) {
            saving = true;
            await firstSave;
          }
          if (r.method == 'POST' && failed < failFirst) {
            failed++;
            return http.Response('', 503);
          }
          final Object? page = r.url.path == '/api/Reader/progress'
              ? (jsonDecode(r.body) as Map<String, Object?>)['pageNum']
              : 12;
          progress = <String, Object?>{
            'pageNum': page,
            'lastModifiedUtc': '2026-12-01T00:00:00Z',
          };
          return http.Response('', 200);
        }),
      );
      return (api: api, log: log);
    }

    List<int> pushedPages(List<http.Request> log) => <int>[
      for (final http.Request r in log)
        if (r.url.path == '/api/Reader/progress')
          (jsonDecode(r.body) as Map<String, Object?>)['pageNum']! as int,
    ];

    test('debounces to the last page only', () {
      fakeAsync((FakeAsync async) {
        final h = harness();
        final KavitaProgressSync sync = KavitaProgressSync(
          api: h.api,
          target: target,
        );
        sync.reportPage(1);
        async.elapse(const Duration(seconds: 3));
        sync.reportPage(2);
        async.elapse(const Duration(seconds: 3));
        sync.reportPage(3);
        async.elapse(const Duration(seconds: 9));
        async.flushMicrotasks();
        expect(pushedPages(h.log), isEmpty, reason: 'still inside debounce');
        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(pushedPages(h.log), <int>[3]);
        expect(sync.hasPending, isFalse);
        sync.dispose();
      });
    });

    test('skips pages equal to the last pushed one', () {
      fakeAsync((FakeAsync async) {
        final h = harness();
        final KavitaProgressSync sync = KavitaProgressSync(
          api: h.api,
          target: target,
          agreedPage: 4,
        );
        sync.reportPage(4);
        async.elapse(const Duration(seconds: 30));
        async.flushMicrotasks();
        expect(pushedPages(h.log), isEmpty);
        sync.dispose();
      });
    });

    test('retries with backoff after a failure and then succeeds', () {
      fakeAsync((FakeAsync async) {
        final h = harness(failFirst: 2);
        final KavitaProgressSync sync = KavitaProgressSync(
          api: h.api,
          target: target,
        );
        sync.reportPage(5);
        async.elapse(const Duration(seconds: 11));
        async.flushMicrotasks();
        expect(pushedPages(h.log).length, 1);
        expect(sync.hasPending, isTrue);
        expect(sync.failureCount, 1);
        async.elapse(const Duration(seconds: 16)); // 15 s backoff
        async.flushMicrotasks();
        expect(pushedPages(h.log).length, 2);
        expect(sync.failureCount, 2);
        async.elapse(const Duration(seconds: 31)); // 30 s backoff
        async.flushMicrotasks();
        expect(pushedPages(h.log).length, 3);
        expect(sync.hasPending, isFalse);
        expect(sync.failureCount, 0);
        sync.dispose();
      });
    });

    test('finishing the last page also marks the chapter read', () {
      fakeAsync((FakeAsync async) {
        final h = harness();
        int? pushedAt;
        final KavitaProgressSync sync = KavitaProgressSync(
          api: h.api,
          target: target,
          nowMs: () => 777,
          onPushed: (int page, String? scroll, int at) => pushedAt = at,
        );
        sync.reportPage(11);
        async.elapse(const Duration(seconds: 11));
        async.flushMicrotasks();
        expect(pushedPages(h.log), <int>[11]);
        final Iterable<http.Request> reads = h.log.where(
          (http.Request r) => r.url.path == '/api/Reader/mark-multiple-read',
        );
        expect(reads.length, 1);
        expect(
          (jsonDecode(reads.single.body) as Map<String, Object?>)['chapterIds'],
          <int>[43011],
        );
        expect(pushedAt, 777);
        sync.dispose();
      });
    });

    test('flush pushes immediately (reader close)', () {
      fakeAsync((FakeAsync async) {
        final h = harness();
        final KavitaProgressSync sync = KavitaProgressSync(
          api: h.api,
          target: target,
        );
        sync.reportPage(6, bookScrollId: 'p/a');
        bool? ok;
        sync.flush().then((bool v) => ok = v);
        async.flushMicrotasks();
        expect(ok, isTrue);
        final http.Request req = h.log.last;
        expect(
          (jsonDecode(req.body) as Map<String, Object?>)['bookScrollId'],
          'p/a',
        );
        sync.dispose();
      });
    });

    test('上一次推送在途时关书：关书前翻到的最后一页也推完才算结束', () {
      fakeAsync((FakeAsync async) {
        final Completer<void> firstSave = Completer<void>();
        final h = harness(firstSave: firstSave.future);
        final KavitaProgressSync sync = KavitaProgressSync(
          api: h.api,
          target: target,
        );
        sync.reportPage(3);
        unawaited(sync.flush());
        async.flushMicrotasks();
        expect(pushedPages(h.log), <int>[3]);

        // 与两个会话的 close() 同序：翻页 → flush → dispose。
        sync.reportPage(9);
        bool? ok;
        sync.flush().then((bool v) {
          ok = v;
          sync.dispose();
        });
        firstSave.complete();
        async.flushMicrotasks();
        expect(pushedPages(h.log), <int>[3, 9]);
        expect(ok, isTrue);
      });
    });

    test('旧会话推送挂住、放手后又重开同一章：旧会话的待推页作废，新页最后落到服务器', () {
      fakeAsync((FakeAsync async) {
        final Completer<void> firstSave = Completer<void>();
        final h = harness(firstSave: firstSave.future);
        KavitaProgressSync open() => KavitaProgressSync(
          api: h.api,
          target: target,
          ownership: KavitaProgressSync.takeOwnership(h.api, target.chapterId),
        );
        final KavitaProgressSync old = open();
        old.reportPage(3);
        unawaited(old.flush());
        async.flushMicrotasks();
        old.reportPage(9);
        unawaited(old.flush());
        old.dispose(); // 关书限时到点放手。

        final KavitaProgressSync fresh = open();
        bool? oldOk;
        old.flush().then((bool v) => oldOk = v);
        fresh.reportPage(11);
        bool? ok;
        fresh.flush().then((bool v) => ok = v);
        async.flushMicrotasks();
        expect(pushedPages(h.log), <int>[3], reason: '挂住的那次还可能落到服务器，新页要排在它后面发');
        firstSave.complete();
        async.flushMicrotasks();
        // 11 是最后一页；9 若在它之后发出去就把进度退回去了。
        expect(pushedPages(h.log), <int>[3, 11]);
        expect(ok, isTrue);
        expect(oldOk, isFalse, reason: '第 9 页没推出去，不能报成功');
        fresh.dispose();
      });
    });

    test('只建推送器不接手：正在读的会话照常推', () {
      fakeAsync((FakeAsync async) {
        final h = harness();
        final KavitaProgressSync reading = KavitaProgressSync(
          api: h.api,
          target: target,
          ownership: KavitaProgressSync.takeOwnership(h.api, target.chapterId),
        );
        KavitaProgressSync(api: h.api, target: target).dispose();
        reading.reportPage(4);
        unawaited(reading.flush());
        async.flushMicrotasks();
        expect(pushedPages(h.log), <int>[4]);
        reading.dispose();
      });
    });

    test(
      'refuses to overwrite a foreign server position until the user rules',
      () {
        fakeAsync((FakeAsync async) {
          final h = harness(
            serverGet: <String, Object?>{
              'pageNum': 9,
              'lastModifiedUtc': DateTime.utc(
                2026,
                10,
                26,
                12,
              ).toIso8601String(),
            },
          );
          KavitaProgress? seen;
          final KavitaProgressSync sync = KavitaProgressSync(
            api: h.api,
            target: target,
            agreedPage: 1,
            onServerNewer: (KavitaProgress s) => seen = s,
          );
          sync.reportPage(3);
          async.elapse(const Duration(seconds: 11));
          async.flushMicrotasks();
          expect(seen?.pageNum, 9);
          expect(pushedPages(h.log), isEmpty);
          expect(sync.hasPending, isFalse);

          // 没裁决就继续翻页：仍要先核对、仍被拒，不能在下一页悄悄覆盖服务器。
          seen = null;
          sync.reportPage(4);
          async.elapse(const Duration(seconds: 11));
          async.flushMicrotasks();
          expect(seen?.pageNum, 9);
          expect(pushedPages(h.log), isEmpty);

          // 用户选择保留本地 -> 标记已裁决 -> 再翻页即推。
          sync.acceptRuling(ruledPage: 9);
          sync.reportPage(3);
          async.elapse(const Duration(seconds: 11));
          async.flushMicrotasks();
          expect(pushedPages(h.log), <int>[3]);
          sync.dispose();
        });
      },
    );

    test('裁决只对弹窗里那一页有效：之后别的设备又读到别处，仍拒推', () {
      fakeAsync((FakeAsync async) {
        final h = harness(
          serverGet: <String, Object?>{
            'pageNum': 7,
            'lastModifiedUtc': '2026-12-01T00:00:00Z',
          },
        );
        final KavitaProgressSync sync = KavitaProgressSync(
          api: h.api,
          target: target,
          agreedPage: 1,
          ruledPage: 9,
        );
        sync.reportPage(3);
        async.elapse(const Duration(seconds: 11));
        async.flushMicrotasks();
        expect(pushedPages(h.log), isEmpty);
        sync.dispose();
      });
    });

    test('旧会话挂住的推送晚于新会话接手才被确认：新会话接着推，不当成别的设备', () {
      fakeAsync((FakeAsync async) {
        final Completer<void> firstSave = Completer<void>();
        final h = harness(firstSave: firstSave.future);
        KavitaProgressSync open() => KavitaProgressSync(
          api: h.api,
          target: target,
          ownership: KavitaProgressSync.takeOwnership(h.api, target.chapterId),
        );
        final KavitaProgressSync old = open()..reportPage(3);
        unawaited(old.flush());
        async.flushMicrotasks();
        old.dispose();
        final KavitaProgressSync fresh = open()..reportPage(5);
        unawaited(fresh.flush());
        firstSave.complete();
        async.flushMicrotasks();
        expect(pushedPages(h.log), <int>[3, 5]);
        fresh.dispose();
      });
    });

    test('停在打开时的页、停在落点都不算翻页；翻走再翻回来算', () {
      fakeAsync((FakeAsync async) {
        final h = harness();
        final KavitaProgressSync sync = KavitaProgressSync(
          api: h.api,
          target: target,
          agreedPage: 4,
          restingPage: 6,
        );
        sync.reportPage(6);
        sync.reportPage(0, atLanding: true);
        expect(sync.hasPending, isFalse);
        sync.reportPage(7);
        sync.reportPage(0, atLanding: true);
        async.elapse(const Duration(seconds: 11));
        async.flushMicrotasks();
        expect(sync.hasPending, isFalse);
        expect(pushedPages(h.log), <int>[0]);
        sync.dispose();
      });
    });

    test('只有一屏的章：从落点往后翻出本章算读完', () {
      fakeAsync((FakeAsync async) {
        final h = harness();
        final KavitaProgressSync sync = KavitaProgressSync(
          api: h.api,
          target: target,
          restingPage: 11,
        );
        sync.reportPage(11, atLanding: true, readToEnd: true);
        async.elapse(const Duration(seconds: 11));
        async.flushMicrotasks();
        expect(pushedPages(h.log), <int>[11]);
        sync.dispose();
      });
    });

    test(
      'a quiet server (page 0, no history) does not block the first push',
      () {
        fakeAsync((FakeAsync async) {
          final h = harness(serverGet: <String, Object?>{'pageNum': 0});
          final KavitaProgressSync sync = KavitaProgressSync(
            api: h.api,
            target: target,
          );
          sync.reportPage(2);
          async.elapse(const Duration(seconds: 11));
          async.flushMicrotasks();
          expect(pushedPages(h.log), <int>[2]);
          sync.dispose();
        });
      },
    );
  });
}
