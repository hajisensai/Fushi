// 互联制卡落到服务端复习库（docs/specs/2026-11-05-server-srs-design.md §4.8）：没配 Anki 时默认进复习；手机可在
// 请求里挑 profile 与牌组，回包说实际落到了哪；服务端没有所选的就退回默认并如实说；查重按卡要去的地方判。
import 'dart:io';
import 'dart:math';

import 'package:fushi_anki/fushi_anki_core.dart';
import 'package:fushi_core/fushi_core.dart' show SrsNoteCacheRow;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/sync/fushi_remote_api_handlers.dart';
import 'package:fushi_engine/sync/immersion_mine_payload.dart';
import 'package:fushi_server/src/config/server_srs_config.dart';
import 'package:fushi_server/src/remote_mining_host.dart';
import 'package:fushi_server/src/server_srs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/fake_rwkv.dart';

const String kJa = '01928c3e-0000-7000-8000-00000000a0a0';
const String kZh = '01928c3e-0000-7000-8000-00000000b0b0';

void main() {
  late Directory tmp;
  late ServerSrs srs;
  late ServerRemoteMiningService mining;
  ServerSrsConfig config = const ServerSrsConfig();

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_server_srs_mine_');
    config = const ServerSrsConfig(profiles: <String>[kJa, kZh]);
    srs = ServerSrs(
      // RWKV 权重不联网下载（下载当场失败 = RWKV 没就绪）。
      rwkvHttpClient: noNetworkHttpClient,
      support: Directory(p.join(tmp.path, 'support'))..createSync(),
      syncData: Directory(p.join(tmp.path, 'interconnect'))..createSync(),
      deviceId: 'server-device',
      hostId: 'host',
      config: () => config,
    );
    await srs.start();
    await srs.syncNow();
    // 没带 fushi-anki-sync：只有复习。
    mining = ServerRemoteMiningService(srs: srs, srsConfig: () => config);
  });

  tearDown(() async {
    await srs.stop();
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // Windows 句柄晚释放：留给系统清理。
    }
  });

  test('defaultDestination：说的就是没点名落点的卡真去的地方（浏览器扩展制的卡都是）', () async {
    // 只有复习。
    expect((await mining.defaultDestination()).toJson(), <String, Object?>{
      'destination': 'review',
      'ready': true,
    });
    ServerRemoteMiningService withAnki({required bool configured}) =>
        ServerRemoteMiningService(
          srs: srs,
          srsConfig: () => config,
          mineCard: (String raw, AnkiMiningContext _) async =>
              const MineOutcome.success(),
          ankiReady: () => true,
          ankiConfigured: () async => configured,
        );
    // 自动：Anki 登录了就去 Anki；牌组 / 字段没选好时说落不下，不说「好了」。
    for (final bool configured in <bool>[true, false]) {
      final ServerMiningDestination d = await withAnki(
        configured: configured,
      ).defaultDestination();
      expect(d.kind, 'anki');
      expect(d.ready, configured);
    }
    // 什么都没有。
    expect((await ServerRemoteMiningService().defaultDestination()).toJson(), {
      'destination': null,
      'ready': false,
    });
  });

  Future<Map<String, dynamic>> mine(
    String expression, {
    Map<String, Object?>? target,
  }) => buildRemoteMineResponse(<String, dynamic>{
    'fields': <String, Object?>{
      'expression': expression,
      'reading': '',
      'glossary': 'meaning of $expression',
    },
    'sentence': '$expression。',
    'target': ?target,
  }, mining: mining);

  Future<bool> duplicate(
    String expression, {
    Map<String, Object?>? target,
  }) async =>
      (await buildRemoteDuplicateResponse(<String, dynamic>{
            'expression': expression,
            'target': ?target,
          }, mining: mining))['duplicate']
          as bool;

  Future<int> notes(String uid) => srs.storeFor(uid)!.userNoteCount();

  Future<String?> deckOfOnlyNote(String uid) async {
    final SrsDbStore store = srs.storeFor(uid)!;
    final List<SrsNoteCacheRow> rows = await store.noteRows();
    final List<String> cardDecks = <String>[
      for (final SrsNoteCacheRow r in rows)
        for (final c in await store.cardsOfNote(r.id)) c.deckId,
    ];
    if (cardDecks.isEmpty) return null;
    return (await store.deckTree()).fullName(cardDecks.first);
  }

  test('没配 Anki：默认进默认 profile 的复习库，回包说落到了哪；之后查重为真', () async {
    expect(await duplicate('食べる'), isFalse);
    final Map<String, dynamic> r = await mine('食べる');
    expect(r['result'], 'success', reason: '$r');
    expect((r['landed'] as Map)['kind'], 'review');
    expect((r['landed'] as Map)['profile'], kJa);
    expect(await notes(kJa), 1);
    expect(await notes(kZh), 0);
    expect(await duplicate('食べる'), isTrue);
  });

  test('手机挑了中文那份的某个牌组：卡落在那里；查重也按那份判', () async {
    final SrsDbStore zh = srs.storeFor(kZh)!;
    await zh.createDeck('Mining');
    final Map<String, dynamic> r = await mine(
      '吃饭',
      target: <String, Object?>{
        'kind': 'review',
        'profile': kZh,
        'deck': 'Mining',
      },
    );
    expect(r['result'], 'success', reason: '$r');
    expect(r['landed'], <String, Object?>{
      'kind': 'review',
      'profile': kZh,
      'deck': 'Mining',
    });
    expect(await deckOfOnlyNote(kZh), 'Mining');
    expect(await notes(kJa), 0);
    expect(
      await duplicate('吃饭', target: <String, Object?>{'profile': kZh}),
      isTrue,
    );
    expect(
      await duplicate('吃饭', target: <String, Object?>{'profile': kJa}),
      isFalse,
      reason: '日语那份里没有',
    );
  });

  test('服务端没有所选的 profile / 牌组：退回默认并如实说；所选 Anki 不可用时退到复习', () async {
    final Map<String, dynamic> unknown = await mine(
      '飲む',
      target: <String, Object?>{
        'profile': '01928c3e-0000-7000-8000-00000000dead',
        'deck': 'Nope',
      },
    );
    expect(unknown['result'], 'success');
    expect((unknown['landed'] as Map)['profile'], kJa);
    expect(unknown['targetUnavailable'], isTrue, reason: '点名了牌组 = 显式选择，退回要如实说');
    expect(await notes(kJa), 1);

    // 只带手机自己的 profile uid（= 主机默认）：服务端没有那份就落默认 profile，不算退回。
    final Map<String, dynamic> own = await mine(
      '書く',
      target: <String, Object?>{
        'profile': '01928c3e-0000-7000-8000-00000000beef',
      },
    );
    expect((own['landed'] as Map)['profile'], kJa);
    expect(own.containsKey('targetUnavailable'), isFalse);

    final Map<String, dynamic> anki = await mine(
      '走る',
      target: <String, Object?>{'kind': 'anki'},
    );
    expect(anki['result'], 'success');
    expect((anki['landed'] as Map)['kind'], 'review');
    expect(anki['targetUnavailable'], isTrue);
  });

  test(
    'mining_decks 按牌组全名生效；手机点名的牌组主机没有 → 整个退回服务端默认并报 targetUnavailable',
    () async {
      final SrsDbStore ja = srs.storeFor(kJa)!;
      await ja.createDeck('Configured');
      config = ServerSrsConfig(
        profiles: const <String>[kJa, kZh],
        miningDecks: const <String, String>{kJa: 'Configured'},
      );
      final Map<String, dynamic> r = await mine('泳ぐ');
      expect(r['result'], 'success', reason: '$r');
      expect((r['landed'] as Map)['deck'], 'Configured');
      expect(await deckOfOnlyNote(kJa), 'Configured');
      expect((await mining.miningTargets())['default'], <String, Object?>{
        'kind': 'review',
        'profile': kJa,
        'deck': 'Configured',
      });
      // BUG-4288：每份 profile 报出不点名时落进的牌组，手机不再把它另列一遍。
      final List<Object?> review =
          (await mining.miningTargets())['review']! as List<Object?>;
      expect((review.first! as Map)['defaultDeck'], 'Configured');
      expect(
        (review.last! as Map)['defaultDeck'],
        (await srs.storeFor(kZh)!.deckTree()).fullName(
          srs.storeFor(kZh)!.defaultDeckId,
        ),
      );

      final Map<String, dynamic> gone = await mine(
        '歌う',
        target: <String, Object?>{
          'kind': 'review',
          'profile': kJa,
          'deck': 'Deleted deck',
        },
      );
      expect(gone['result'], 'success');
      expect(gone['targetUnavailable'], isTrue, reason: '$gone');
      expect(gone['landed'], <String, Object?>{
        'kind': 'review',
        'profile': kJa,
        'deck': 'Configured',
      });

      // 点名别的 profile 里一个已删的牌组：不落那份 profile 的默认牌组，整个退回服务端默认（日语、Configured）。
      final int zhBefore = await notes(kZh);
      final Map<String, dynamic> goneZh = await mine(
        '跑',
        target: <String, Object?>{
          'kind': 'review',
          'profile': kZh,
          'deck': 'Deleted deck',
        },
      );
      expect(goneZh['result'], 'success', reason: '$goneZh');
      expect(goneZh['targetUnavailable'], isTrue);
      expect(goneZh['landed'], <String, Object?>{
        'kind': 'review',
        'profile': kJa,
        'deck': 'Configured',
      });
      expect(await notes(kZh), zhBefore, reason: '卡不该进点名 profile 的默认牌组');
      // 查重同一口径：查的是服务端默认（日语）那一份。
      expect(
        await duplicate(
          '跑',
          target: <String, Object?>{
            'kind': 'review',
            'profile': kZh,
            'deck': 'Deleted deck',
          },
        ),
        isTrue,
      );
    },
  );

  test('/api/mine/preview：按没点名落点的卡真去的地方列字段，不落卡；两边都没有 → 空列表', () async {
    Future<List<String>> names() async => <String>[
      for (final MinedFieldPreview f in (await mining.previewMine(
        ImmersionMinePayload.fromJson(<String, dynamic>{
          'fields': <String, dynamic>{'expression': '見る'},
          'sentence': '空を見る。',
        }),
      ))!)
        if (f.value == '見る') f.name,
    ];
    expect(await names(), isNotEmpty);
    expect(await duplicate('見る'), isFalse, reason: '预览不落卡');

    config = const ServerSrsConfig();
    await srs.applyConfig();
    expect(await names(), isEmpty);
  });

  test('/api/mine/targets 列出服务提供的 profile 与牌组；没有 Anki 时不带 anki', () async {
    await srs.storeFor(kZh)!.createDeck('Mining');
    final Map<String, Object?> t = await mining.miningTargets();
    expect(t['default'], <String, Object?>{'kind': 'review', 'profile': kJa});
    final List<Object?> review = t['review']! as List<Object?>;
    expect(review.map((Object? e) => (e! as Map)['profile']), <String>[
      kJa,
      kZh,
    ]);
    expect((review.last! as Map)['decks'], contains('Mining'));
    expect(t.containsKey('anki'), isFalse);

    // 复习关了、也没有 Anki：制卡回 notConfigured，查重为假。
    config = const ServerSrsConfig();
    await srs.applyConfig();
    expect((await mine('見る'))['result'], 'notConfigured');
    expect(await duplicate('食べる'), isFalse);
  });

  // BUG-6846：第一轮同步没跑完的 profile 不算「主机没有」。
  group('复习库还在打开', () {
    setUp(() async {
      // 日语那份开着，中文那份刚勾选。
      config = const ServerSrsConfig(profiles: <String>[kJa]);
      await srs.applyConfig();
    });

    Future<void> addZh({String defaultProfile = ''}) async {
      config = ServerSrsConfig(
        profiles: const <String>[kJa, kZh],
        defaultProfile: defaultProfile,
      );
      await srs.applyConfig();
      expect(srs.isOpening(kZh), isTrue);
    }

    test('点名它 / 手机自己就是它 / 它是默认：等它打开好，卡落进它', () async {
      for (final Map<String, Object?>? target in <Map<String, Object?>?>[
        <String, Object?>{'kind': 'review', 'profile': kZh},
        <String, Object?>{'profile': kZh},
        null,
      ]) {
        config = const ServerSrsConfig(profiles: <String>[kJa]);
        await srs.applyConfig();
        await addZh(defaultProfile: target == null ? kZh : '');
        final Map<String, dynamic> r = await mine(
          '吃饭 ${target?.length}',
          target: target,
        );
        expect(r['result'], 'success', reason: '$r');
        expect((r['landed'] as Map)['profile'], kZh);
        expect(r.containsKey('targetUnavailable'), isFalse);
      }
      expect(await notes(kJa), 0);
      expect(await notes(kZh), 3);
    });

    test('一直没打开好：回可重试的 srs_opening，不落别处、不让手机重置「保存到」；点名别的照常', () async {
      // 同步位置坏了：第一轮跑不成，那份停在打开中。
      await srs.syncRoot.delete(recursive: true);
      File(srs.syncRoot.path).writeAsStringSync('not a directory');
      await addZh(defaultProfile: kZh);
      final List<String> anki = <String>[];
      mining = ServerRemoteMiningService(
        srs: srs,
        srsConfig: () => config,
        mineCard: (String raw, AnkiMiningContext _) async {
          anki.add(raw);
          return MineOutcome.success();
        },
        // 带了 helper、没配好 Anki（docker 的默认样子）：默认仍是复习。
        ankiReady: () => false,
      );
      for (final Map<String, Object?>? target in <Map<String, Object?>?>[
        <String, Object?>{'kind': 'review', 'profile': kZh, 'deck': 'Mining'},
        <String, Object?>{'profile': kZh},
        null,
      ]) {
        final Map<String, dynamic> r = await mine('吃饭', target: target);
        expect(r['result'], 'error', reason: '$target');
        expect(r['errorCode'], 'srs_opening');
        expect(r['errorKind'], 'transient');
        expect(r['detail'], srs.profile(kZh)!.lastError);
        expect(r.containsKey('landed'), isFalse);
        expect(r.containsKey('targetUnavailable'), isFalse);
        expect(await duplicate('吃饭', target: target), isFalse);
      }
      expect(await notes(kJa), 0);
      expect(anki, isEmpty);

      final Map<String, dynamic> ja = await mine(
        '食べる',
        target: <String, Object?>{'kind': 'review', 'profile': kJa},
      );
      expect((ja['landed'] as Map)['profile'], kJa);
      final Map<String, dynamic> toAnki = await mine(
        '走る',
        target: <String, Object?>{'kind': 'anki'},
      );
      expect((toAnki['landed'] as Map)['kind'], 'anki');
      expect(anki, hasLength(1));
    });

    test('有结论的「用不了」照旧退回默认并如实说', () async {
      await addZh();
      await srs.openingSettled(kZh);
      srs.profile(kZh)!.state = ServerSrsProfileState.encrypted;
      final Map<String, dynamic> r = await mine(
        '吃饭',
        target: <String, Object?>{'kind': 'review', 'profile': kZh},
      );
      expect((r['landed'] as Map)['profile'], kJa);
      expect(r['targetUnavailable'], isTrue);
    });

    test('启动后服务已在听、复习库还没轮到打开：也算打开中', () async {
      final ServerSrs fresh = ServerSrs(
        rwkvHttpClient: noNetworkHttpClient,
        support: Directory(p.join(tmp.path, 'support2'))..createSync(),
        syncData: Directory(p.join(tmp.path, 'interconnect2'))..createSync(),
        deviceId: 'server-device-2',
        hostId: 'host-2',
        config: () => const ServerSrsConfig(profiles: <String>[kJa, kZh]),
      );
      addTearDown(fresh.stop);
      expect(fresh.isOpening(kJa), isTrue);
      expect(fresh.defaultMiningProfile, kJa);
      expect(fresh.isOpening('01928c3e-0000-7000-8000-00000000dead'), isFalse);
      // 没有 Anki、也没有一份打开好：仍当没接线（404），手机的待发队列据此留着卡重发。
      expect(
        ServerRemoteMiningService(
          srs: fresh,
          srsConfig: () => const ServerSrsConfig(profiles: <String>[kJa]),
        ).miningAvailable,
        isFalse,
      );
    });

    test('改配置、同步、制卡乱序交错：点名的卡只会进点名的那份', () async {
      final Random random = Random(6484);
      int zhCards = 0;
      for (int round = 0; round < 6; round++) {
        final List<Future<void> Function()> ops = <Future<void> Function()>[
          () {
            config = const ServerSrsConfig(profiles: <String>[kJa, kZh]);
            return srs.applyConfig();
          },
          () => srs.syncNow(),
          for (int i = 0; i < 3; i++)
            () async {
              final Map<String, dynamic> r = await mine(
                '吃 $round-$i',
                target: <String, Object?>{'kind': 'review', 'profile': kZh},
              );
              if (!config.profiles.contains(kZh)) return;
              expect(r.containsKey('targetUnavailable'), isFalse, reason: '$r');
              if (r['result'] == 'success') zhCards++;
            },
        ]..shuffle(random);
        // 中文那份先进配置（还没打开），再乱序放行其余操作。
        config = const ServerSrsConfig(profiles: <String>[kJa, kZh]);
        await Future.wait(<Future<void>>[
          srs.applyConfig(),
          for (final Future<void> Function() op in ops) op(),
        ]);
        config = const ServerSrsConfig(profiles: <String>[kJa]);
        await srs.applyConfig();
      }
      config = const ServerSrsConfig(profiles: <String>[kJa, kZh]);
      await srs.applyConfig();
      await srs.syncNow();
      expect(await notes(kJa), 0);
      expect(await notes(kZh), zhCards);
      expect(zhCards, 18);
    });
  });
}
