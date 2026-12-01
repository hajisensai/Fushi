import 'package:test/test.dart';
import 'package:fushi_engine/utils/misc/download_plan.dart';
import 'package:fushi_engine/utils/misc/source_speed_ledger.dart';

/// 三家来源，url 按字典序递增——定序的兜底规则会先挑 a，所以「摊开」「择快」这类
/// 断言只要看到 b/c 被选中，就一定是策略起了作用，而不是兜底顺序碰巧对了。
const DownloadSource a = DownloadSource(url: 'https://a.example/part');
const DownloadSource b = DownloadSource(url: 'https://b.example/part');
const DownloadSource c = DownloadSource(url: 'https://c.example/part');
const List<DownloadSource> all = <DownloadSource>[a, b, c];

/// 一次「取片并跑完」：pick → 记录 → release。
String runOnce(
  SourceSpeedLedger ledger, {
  required Map<String, double> bytesPerSecond,
  int bytes = 8 << 20,
  int perSourceLimit = 3,
  DateTime? now,
}) {
  final DownloadSource picked = ledger.pick(
    all,
    perSourceLimit: perSourceLimit,
    now: now,
  );
  final double speed = bytesPerSecond[picked.url]!;
  ledger.recordSuccess(
    picked.url,
    bytes: bytes,
    elapsed: Duration(microseconds: (bytes / speed * 1e6).round()),
    now: now,
  );
  ledger.release(picked.url);
  return picked.url;
}

void main() {
  group('冷启动', () {
    test('每家都先拿到一次探测，不会全压在字典序第一家', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      final List<String> picked = <String>[
        for (int i = 0; i < 3; i++)
          runOnce(
            ledger,
            bytesPerSecond: <String, double>{
              a.url: 1e6,
              b.url: 1e6,
              c.url: 1e6,
            },
          ),
      ];
      expect(picked.toSet(), <String>{a.url, b.url, c.url});
    });

    test('样本小到全被丢弃时，摊开仍然成立', () {
      // 回归点：摊开若以「有没有速度样本」为准，样本一旦全被 minSampleBytes 丢掉，
      // 每家就永远算「没测过」，兜底的 url 定序会把所有片钉在 a 上。
      final SourceSpeedLedger ledger = SourceSpeedLedger(
        minSampleBytes: 1 << 20,
      );
      final List<String> picked = <String>[
        for (int i = 0; i < 3; i++)
          runOnce(
            ledger,
            bytes: 1024,
            bytesPerSecond: <String, double>{
              a.url: 1e6,
              b.url: 1e6,
              c.url: 1e6,
            },
          ),
      ];
      expect(ledger.speedOf(a.url), isNull, reason: '小样本不该记进吞吐');
      expect(picked.toSet(), <String>{a.url, b.url, c.url});
    });
  });

  group('择快', () {
    test('测完一轮之后，片都派给最快的那家', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      final Map<String, double> speeds = <String, double>{
        a.url: 1e6,
        b.url: 1e6,
        c.url: 9e6, // c 最快，且它的 url 排在最后
      };
      // 前三次是探测；之后应该稳定落在 c。
      for (int i = 0; i < 3; i++) {
        runOnce(ledger, bytesPerSecond: speeds);
      }
      final List<String> steady = <String>[
        for (int i = 0; i < 5; i++) runOnce(ledger, bytesPerSecond: speeds),
      ];
      expect(steady, everyElement(c.url));
      expect(ledger.speedOf(c.url)! > ledger.speedOf(a.url)!, isTrue);
    });

    test('最快的一家在飞到顶就退给次快的', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      final Map<String, double> speeds = <String, double>{
        a.url: 5e6,
        b.url: 1e6,
        c.url: 9e6,
      };
      for (int i = 0; i < 3; i++) {
        runOnce(ledger, bytesPerSecond: speeds);
      }
      // 不 release，占住名额。
      final DownloadSource first = ledger.pick(all, perSourceLimit: 1);
      final DownloadSource second = ledger.pick(all, perSourceLimit: 1);
      final DownloadSource third = ledger.pick(all, perSourceLimit: 1);
      expect(first.url, c.url, reason: '最快的先上');
      expect(second.url, a.url, reason: 'c 到顶，退给次快的 a');
      expect(third.url, b.url, reason: 'a 也到顶，只剩 b');
    });

    test('样本过期后那家重新拿到探测机会', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger(
        probeAfter: const Duration(minutes: 2),
      );
      final DateTime t0 = DateTime(2026, 8, 30, 12);
      final Map<String, double> speeds = <String, double>{
        a.url: 9e6,
        b.url: 1e6,
        c.url: 1e6,
      };
      // 前三次探测各一次，之后都落在最快的 a 上——a 的"试过次数"因此远高于 b/c。
      for (int i = 0; i < 8; i++) {
        runOnce(ledger, bytesPerSecond: speeds, now: t0);
      }
      expect(
        ledger.pick(all, perSourceLimit: 3, now: t0).url,
        a.url,
        reason: '刚测完，选最快的 a',
      );
      ledger.release(a.url);
      // 十分钟后样本全过期，重新进入探测：按试过次数排，轮到被冷落的 b/c——
      // 开局慢的来源不能被永久打入冷宫。
      final DateTime later = t0.add(const Duration(minutes: 10));
      expect(ledger.pick(all, perSourceLimit: 3, now: later).url, isNot(a.url));
    });
  });

  group('失败冷却', () {
    test('失败的来源冷却期内不再派片，冷却结束后回来', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      final DateTime t0 = DateTime(2026, 8, 30, 12);
      final Map<String, double> speeds = <String, double>{
        a.url: 1e6,
        b.url: 1e6,
        c.url: 9e6,
      };
      for (int i = 0; i < 3; i++) {
        runOnce(ledger, bytesPerSecond: speeds, now: t0);
      }
      ledger.recordFailure(
        c.url,
        kind: DownloadSourceFailure.interrupted,
        now: t0,
      );
      expect(ledger.isCoolingDown(c.url, now: t0), isTrue);

      // 最快的那家挂了，别的片不该继续撞上去。
      final DownloadSource duringCooldown = ledger.pick(
        all,
        perSourceLimit: 3,
        now: t0,
      );
      expect(duringCooldown.url, isNot(c.url));
      ledger.release(duringCooldown.url);

      final DateTime after = t0.add(const Duration(seconds: 5));
      expect(ledger.isCoolingDown(c.url, now: after), isFalse);
      expect(ledger.pick(all, perSourceLimit: 3, now: after).url, c.url);
    });

    test('连续失败退避加长但不超过上限', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger(
        maxCooldown: const Duration(seconds: 4),
      );
      final DateTime t0 = DateTime(2026, 8, 30, 12);
      ledger.recordFailure(
        a.url,
        kind: DownloadSourceFailure.interrupted,
        now: t0,
      );
      expect(
        ledger.isCoolingDown(a.url, now: t0.add(const Duration(seconds: 2))),
        isFalse,
        reason: '第一次失败退避 1s',
      );
      for (int i = 0; i < 5; i++) {
        ledger.recordFailure(
          a.url,
          kind: DownloadSourceFailure.interrupted,
          now: t0,
        );
      }
      expect(
        ledger.isCoolingDown(a.url, now: t0.add(const Duration(seconds: 3))),
        isTrue,
      );
      expect(
        ledger.isCoolingDown(a.url, now: t0.add(const Duration(seconds: 5))),
        isFalse,
        reason: '退避封顶在 maxCooldown',
      );
    });

    test('全部来源都在冷却时退化成按在飞数轮转，不会把片饿死', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      final DateTime t0 = DateTime(2026, 8, 30, 12);
      for (final DownloadSource s in all) {
        ledger.recordFailure(
          s.url,
          kind: DownloadSourceFailure.interrupted,
          now: t0,
        );
      }
      // `returnsNormally` 挡不住「恒返回同一家」这种退化——那也是「不抛」。
      // 连取三次**不 release**，让在飞计数累积起来：全员冷却时判据一路平手，
      // 摊开靠的就是在飞数，三次必须落在三家上。中间 release 的话每次都回到
      // 平手，会退到 url 定序恒返回同一家——那测的是定序兜底，不是摊开。
      final List<String> picks = <String>[
        for (int i = 0; i < 3; i++)
          ledger.pick(all, perSourceLimit: 3, now: t0).url,
      ];
      expect(picks.toSet(), <String>{a.url, b.url, c.url});
    });
  });

  test('exclude 把候选排空时回退到全表，而不是无源可下', () {
    final SourceSpeedLedger ledger = SourceSpeedLedger();
    final DownloadSource picked = ledger.pick(
      all,
      perSourceLimit: 3,
      exclude: <String>{a.url, b.url, c.url},
    );
    // 断言具体是哪一家：`contains(picked.url)` 按 pick 的构造不可能失败——它只可能
    // 返回候选表里的元素，那条断言唯一能抓的是抛异常。全员被排除、谁都没测过、
    // 在飞数都是 0，判据一路平手到 url 定序兜底，结果必须是字典序第一个。
    expect(
      picked.url,
      <String>[
        a.url,
        b.url,
        c.url,
      ].reduce((String x, String y) => x.compareTo(y) <= 0 ? x : y),
    );
  });

  test('release 不会把在飞数减成负数', () {
    final SourceSpeedLedger ledger = SourceSpeedLedger();
    // 先 pick 再多 release 一次：只 release 没 pick 过的 url 会走「stat 不存在
    // 直接返回」那条早退，clamp 那行一次都执行不到，删掉它测试照样绿。
    ledger.pick(<DownloadSource>[a], perSourceLimit: 3);
    expect(ledger.inFlightOf(a.url), 1);
    ledger.release(a.url);
    ledger.release(a.url);
    expect(ledger.inFlightOf(a.url), 0, reason: '多余的 release 不得把计数减成负');
    ledger.pick(<DownloadSource>[a], perSourceLimit: 3);
    expect(
      ledger.inFlightOf(a.url),
      1,
      reason: '若上一步减成 -1，这里会是 0，该来源会被永远当成「有空位」',
    );
  });

  group('perSourceLimitFor', () {
    test('单来源时就是全部并发', () {
      expect(
        SourceSpeedLedger.perSourceLimitFor(concurrency: 4, sourceCount: 1),
        4,
      );
    });

    test('多来源时快的那家多拿，但不许占满并发', () {
      // 4 并发 2 来源：快的 3、慢的 1。若不封顶就是 4，慢的那家一条都排不进去，
      // 它的带宽和新样本一起没了。
      expect(
        SourceSpeedLedger.perSourceLimitFor(concurrency: 4, sourceCount: 2),
        3,
      );
      expect(
        SourceSpeedLedger.perSourceLimitFor(concurrency: 4, sourceCount: 3),
        3,
      );
      expect(
        SourceSpeedLedger.perSourceLimitFor(concurrency: 8, sourceCount: 3),
        6,
      );
    });

    test('来源数达到或超过并发数时不得塌成纯轮转（生产最常见的形状）', () {
      // 清单切片线路每片的来源数 = 分片基址数 + 主 URL + 镜像数。两个切片基址
      // + 主 URL + 一个镜像 = 4，而默认并发也是 4 —— 这不是极端情况，是默认部署。
      //
      // 旧公式 `并发 - (来源数 - 1)` 在这里算出 1，被 max(1, ...) 钉住，于是选源
      // 退化成纯轮转：哪怕一家快 500 倍，它也一条连接都多不了，整条 PR 的卖点
      // 在最常见的配置下等于没做。
      expect(
        SourceSpeedLedger.perSourceLimitFor(concurrency: 4, sourceCount: 4),
        2,
      );
      expect(
        SourceSpeedLedger.perSourceLimitFor(concurrency: 4, sourceCount: 5),
        2,
      );
      expect(
        SourceSpeedLedger.perSourceLimitFor(concurrency: 4, sourceCount: 8),
        1,
        reason: '来源数远超并发时确实只剩一条，那时轮转本来就是对的',
      );
    });

    test('并发少于来源数时每家一条', () {
      expect(
        SourceSpeedLedger.perSourceLimitFor(concurrency: 1, sourceCount: 3),
        1,
      );
    });
  });

  group('偏好档（钉住的来源 / 中转镜像只兜底）', () {
    const DownloadSource pinned = DownloadSource(
      url: 'https://z-pinned.example/part',
    );
    const DownloadSource preferred = DownloadSource(
      url: 'https://a-direct.example/part',
      preference: 1,
    );
    const DownloadSource mirror = DownloadSource(
      url: 'https://0-mirror.example/part',
      preference: 2,
    );
    const List<DownloadSource> tiered = <DownloadSource>[
      mirror,
      preferred,
      pinned,
    ];

    test('最优档健康时只派给它，哪怕别档没测过、在飞数已到顶', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      for (int i = 0; i < 4; i++) {
        expect(ledger.pick(tiered, perSourceLimit: 1).url, pinned.url);
      }
    });

    test('最优档冷却 / 本片失败才落到下一档，再不行才用中转镜像', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      final DateTime now = DateTime(2026, 12, 1);
      ledger.recordFailure(
        pinned.url,
        kind: DownloadSourceFailure.interrupted,
        now: now,
      );
      expect(
        ledger.pick(tiered, perSourceLimit: 4, now: now).url,
        preferred.url,
      );
      expect(
        ledger
            .pick(
              tiered,
              perSourceLimit: 4,
              exclude: <String>{preferred.url},
              now: now,
            )
            .url,
        mirror.url,
      );
    });

    test('不可达不是短冷却：首选档连不上就一直派给下一档，直到它有片成功', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      final DateTime now = DateTime(2026, 12, 1);
      ledger
        ..recordFailure(
          pinned.url,
          kind: DownloadSourceFailure.unreachable,
          now: now,
        )
        ..recordFailure(
          preferred.url,
          kind: DownloadSourceFailure.unreachable,
          now: now,
        );
      expect(ledger.isUnreachable(pinned.url), isTrue);
      // 远超任何冷却上限之后，被黑洞的首选来源也不能回来再吃一片、再白等一次超时。
      final DateTime muchLater = now.add(const Duration(hours: 1));
      for (int i = 0; i < 4; i++) {
        final DownloadSource got = ledger.pick(
          tiered,
          perSourceLimit: 1,
          now: muchLater,
        );
        expect(got.url, mirror.url);
        ledger.release(got.url);
      }
      // 只有实打实成功一片才恢复它的档位。
      ledger.recordSuccess(
        pinned.url,
        bytes: 1,
        elapsed: const Duration(seconds: 1),
      );
      expect(ledger.isUnreachable(pinned.url), isFalse);
      expect(ledger.pick(tiered, perSourceLimit: 4).url, pinned.url);
    });

    test('全部不可达时照样派片，不会无源可下', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      for (final DownloadSource s in tiered) {
        ledger.recordFailure(s.url, kind: DownloadSourceFailure.unreachable);
      }
      expect(ledger.pick(tiered, perSourceLimit: 4).url, pinned.url);
    });

    test('冷却过了回到最优档', () {
      final SourceSpeedLedger ledger = SourceSpeedLedger();
      final DateTime now = DateTime(2026, 12, 1);
      ledger.recordFailure(
        pinned.url,
        kind: DownloadSourceFailure.interrupted,
        now: now,
      );
      expect(
        ledger
            .pick(
              tiered,
              perSourceLimit: 4,
              now: now.add(const Duration(minutes: 1)),
            )
            .url,
        pinned.url,
      );
    });

    test('DownloadPlan 把偏好档带到每片的来源上', () {
      final DownloadPlan plan = DownloadPlan.forConnections(
        urls: <String>[pinned.url, preferred.url, mirror.url],
        totalBytes: 64 << 20,
        connectionCount: 4,
        sourcePreference: <String, int>{preferred.url: 1, mirror.url: 2},
      );
      for (final DownloadPart part in plan.parts) {
        expect(
          <String, int>{
            for (final DownloadSource s in part.sources) s.url: s.preference,
          },
          <String, int>{pinned.url: 0, preferred.url: 1, mirror.url: 2},
        );
      }
    });
  });
}
