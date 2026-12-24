// 排除名单一变就删服务端旧内容（srs_donation_exclusions.dart，BUG-6489）：牌组 / 逐卡 / 撤销都删、离线补做、
// 改名单期间的并发不漏删，以及唯一写入口的守卫。
import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/app_model.dart'
    show preferencesRepositoryProvider;
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/srs/donation/srs_donation_client.dart';
import 'package:fushi/src/srs/donation/srs_donation_content_recipient.dart';
import 'package:fushi/src/srs/donation/srs_donation_eligibility.dart';
import 'package:fushi/src/srs/donation/srs_donation_exclusions.dart';
import 'package:fushi/src/srs/donation/srs_donation_flow.dart';
import 'package:fushi/src/srs/donation/srs_donation_providers.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;
import 'package:fushi_engine/srs/apkg/srs_donation_export.dart';
import 'package:fushi_engine/srs/srs_browse_ops.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../srs_test_support.dart';

const String _donated =
    '{"donated":true,"reviews":10,"cards":3,"updatedAt":1000,"format":"revlog"}';

void main() {
  late Directory tmp;
  late Directory pending;
  late List<http.Request> seen;
  late Future<http.Response> Function(http.Request r) respond;
  late int changes;
  final ({String donorId, String donorKey}) id = srsDonationIdentity('p1');

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('srs_donation_exclusions_');
    pending = Directory('${tmp.path}/pending');
    seen = <http.Request>[];
    respond = (_) async => http.Response(_donated, 200);
    changes = 0;
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  SrsDonationClient client() => SrsDonationClient(
    clientFactory: () => MockClient((http.Request r) {
      seen.add(r);
      return respond(r);
    }),
  );
  Future<Directory> pendingRoot() async => pending;
  SrsDonationExclusions make() => SrsDonationExclusions(
    client: client,
    pendingRoot: () => pendingRoot,
    onPendingChanged: () => changes++,
  );

  void expectDelete(http.Request r, ({String donorId, String donorKey}) who) {
    expect(r.method, 'DELETE');
    expect(r.url.path, '/v1/srs-donations/${who.donorId}/content');
    expect(r.headers['Authorization'], 'Bearer ${who.donorKey}');
  }

  test('换排除牌组：写完名单才删服务端旧内容，连同待补传的旧密文', () async {
    pending.createSync();
    final File stale = File('${pending.path}/${id.donorId}-1000-3.content.age')
      ..writeAsStringSync('old');
    final SrsDonationExclusions ex = make();
    bool written = false;
    respond = (_) async {
      expect(written, isTrue);
      return http.Response(_donated, 200);
    };
    await ex.changeDecks('p1', () async => written = true);
    expect(await ex.flush(), isTrue);
    expect(seen, hasLength(1));
    expectDelete(seen.single, id);
    expect(stale.existsSync(), isFalse);
    expect(await ex.isPending(id.donorId), isFalse);
    expect(changes, greaterThanOrEqualTo(2));
  });

  test('离线：待办落盘，换一个进程实例也能补做；没有待办不联网', () async {
    respond = (_) async => throw const SocketException('offline');
    final SrsDonationExclusions ex = make();
    await ex.changeDecks('p1', () async {});
    expect(await ex.flush(), isFalse);
    expect(await ex.isPending(id.donorId), isTrue);
    expect(await ex.isPending(srsDonationIdentity('p2').donorId), isFalse);

    seen.clear();
    respond = (_) async => http.Response(_donated, 200);
    final SrsDonationExclusions restarted = make();
    expect(await restarted.flush(), isTrue);
    expect(seen, hasLength(1));
    expectDelete(seen.single, id);
    expect(await restarted.flush(), isTrue);
    expect(seen, hasLength(1));
  });

  test('服务端 5xx 留着再试；403（不是本机这份捐赠）不再试', () async {
    final SrsDonationExclusions ex = make();
    respond = (_) async => http.Response('down', 503);
    await ex.changeDecks('p1', () async {});
    expect(await ex.flush(), isFalse);
    respond = (_) async => http.Response('no', 403);
    expect(await ex.flush(), isTrue);
    expect(await ex.isPending(id.donorId), isFalse);
  });

  test('删除在途时又改名单：后一次照样再删', () async {
    final SrsDonationExclusions ex = make();
    final Completer<http.Response> first = Completer<http.Response>();
    respond = (_) => seen.length == 1
        ? first.future
        : Future<http.Response>.value(http.Response(_donated, 200));
    await ex.changeDecks('p1', () async {});
    while (seen.isEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
    await ex.changeDecks('p1', () async {});
    first.complete(http.Response(_donated, 200));
    expect(await ex.flush(), isTrue);
    expect(seen, hasLength(2));
  });

  test('写名单失败：错误照抛，待办留着（宁可多删一次）', () async {
    final SrsDonationExclusions ex = make();
    await expectLater(
      ex.changeDecks('p1', () async => throw StateError('disk')),
      throwsStateError,
    );
    expect(await ex.isPending(id.donorId), isTrue);
  });

  test('捐赠上传成功划掉旧待办；上传期间又改过名单的再删一次；上传失败留着', () async {
    respond = (_) async => throw const SocketException('offline');
    final SrsDonationExclusions ex = make();
    await ex.changeDecks('p1', () async {});
    expect(await ex.flush(), isFalse);
    await expectLater(
      ex.supersede<void>('p1', () async => throw StateError('upload')),
      throwsStateError,
    );
    expect(await ex.isPending(id.donorId), isTrue);

    respond = (_) async => http.Response(_donated, 200);
    seen.clear();
    await ex.supersede<void>('p1', () async {});
    expect(await ex.flush(), isTrue);
    expect(seen, isEmpty, reason: '.revlog 重传已丢掉旧内容');

    await ex.supersede<void>('p1', () async {
      await ex.changeDecks('p1', () async {});
      expect(seen, isEmpty, reason: '上传途中不删');
    });
    expect(await ex.flush(), isTrue);
    expect(seen, hasLength(1));
  });

  group('真复习库', () {
    late SrsDbStore store;
    late PreferencesRepository prefs;
    late String note;
    late String card;

    setUp(() async {
      final (FushiDatabase db, SrsDbStore s) = await openSrsTestStore();
      addTearDown(db.close);
      store = s;
      prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      note = await s.createNote(
        noteTypeId: s.lapisNoteTypeId,
        fieldsById: <String, String>{
          srsLapisFieldId(kSrsTestProfile, 'Expression'): '食べる',
        },
      );
      card = (await s.cardsOfNote(note)).single.id;
    });

    test('逐卡排除 / 撤销 / 清空都删旧内容；没有实际变化不删', () async {
      final ({String donorId, String donorKey}) own = srsDonationIdentity(
        store.profileUid,
      );
      final SrsDonationExclusions ex = make();
      final SrsBatchOutcome out = await ex.excludeCards(store, <String>[card]);
      expect(out.changed, 1);
      expect(await ex.flush(), isTrue);
      expect(seen, hasLength(1));
      expectDelete(seen.single, own);

      final SrsBatchOutcome again = await ex.excludeCards(store, <String>[
        card,
      ]);
      expect(again.changed, 0);
      expect(await ex.flush(), isTrue);
      expect(seen, hasLength(1));

      await out.revert!(store);
      expect(await store.donationExcludedCardNotes(), isEmpty);
      expect(await ex.flush(), isTrue);
      expect(seen, hasLength(2));

      await ex.excludeCards(store, <String>[card]);
      await ex.flush();
      await ex.clearCards(store, <String>{card});
      expect(await store.donationExcludedCardNotes(), isEmpty);
      expect(await ex.flush(), isTrue);
      expect(seen, hasLength(4));
    });

    test('导出 / 上传途中又排除了牌组：按旧名单加密的那份不再上传', () async {
      await store.answer(card, 3);
      final String deck = (await store.cardsOfNote(note)).single.deckId;
      for (final bool changed in <bool>[false, true]) {
        seen.clear();
        List<String> decks = const <String>[];
        respond = (http.Request r) async {
          // .revlog 已收下、内容文件还没传：用户这时又排除了一个牌组。
          if (changed) decks = <String>[deck];
          return http.Response(_donated, 200);
        };
        await runSrsDonation(
          store: store,
          client: client(),
          appVersion: '1.0.0',
          onPhase: (_) {},
          tempRoot: () async => tmp,
          pendingRoot: pendingRoot,
          content: (
            recipient: kSrsDonationContentRecipient,
            excludedDeckIds: decks,
            currentExcludedDeckIds: () => decks,
          ),
        );
        expect(
          seen.where((http.Request r) => r.url.path.endsWith('/content')),
          hasLength(changed ? 0 : 1),
        );
      }
    });

    test('查捐赠状态：先补删再 GET；删掉后状态跟着变成没有内容', () async {
      const String withContent =
          '{"donated":true,"reviews":10,"cards":3,"updatedAt":1000,'
          '"format":"revlog","contentBytes":5,"contentUpdatedAt":1006}';
      bool deleted = false;
      respond = (http.Request r) async {
        if (r.method == 'DELETE') deleted = true;
        return http.Response(deleted ? _donated : withContent, 200);
      };
      final ProviderContainer c = ProviderContainer(
        overrides: <Override>[
          srsStoreProvider.overrideWith((Ref ref) async => store),
          srsDonationPendingRootProvider.overrideWithValue(pendingRoot),
          srsDonationClientProvider.overrideWithValue(client()),
          srsDonationPrefsProvider.overrideWithValue(
            const SrsDonationPrefsState(),
          ),
          preferencesRepositoryProvider.overrideWithValue(prefs),
        ],
      );
      addTearDown(c.dispose);
      // 状态没人看过：改名单只发 DELETE，不为它多发 GET。
      final SrsDonationExclusions ex = c.read(srsDonationExclusionsProvider);
      respond = (_) async => throw const SocketException('offline');
      await ex.excludeCards(store, <String>[card]);
      expect(await ex.flush(), isFalse);
      expect(seen.map((http.Request r) => r.method).toSet(), <String>{
        'DELETE',
      });
      expect(await c.read(srsDonationPurgePendingProvider.future), isTrue);

      seen.clear();
      respond = (http.Request r) async {
        if (r.method == 'DELETE') deleted = true;
        return http.Response(deleted ? _donated : withContent, 200);
      };
      final SrsDonationStatus? status = await c.read(
        srsDonationStatusProvider.future,
      );
      expect(seen.map((http.Request r) => r.method), <String>['DELETE', 'GET']);
      expect(status!.hasContent, isFalse);
      expect(await c.read(srsDonationPurgePendingProvider.future), isFalse);

      // 状态已经取到、服务端又有内容时改名单：状态随删除结果更新。
      deleted = false;
      c.invalidate(srsDonationStatusProvider);
      expect(
        (await c.read(srsDonationStatusProvider.future))!.hasContent,
        isTrue,
      );
      await ex.clearCards(store, <String>{card});
      expect(await ex.flush(), isTrue);
      expect(
        c.read(srsDonationStatusProvider).requireValue!.hasContent,
        isFalse,
      );
    });
  });

  test('守卫：名单只经 SrsDonationExclusions 改', () {
    final Map<RegExp, Set<String>> rules = <RegExp, Set<String>>{
      RegExp(r'\bsrsBatchExcludeFromDonation\('): <String>{
        'lib/src/srs/donation/srs_donation_exclusions.dart',
      },
      RegExp(r'\.clearDonationExclusions\('): <String>{
        'lib/src/srs/donation/srs_donation_exclusions.dart',
      },
    };
    final Map<String, String> sources = <String, String>{
      for (final FileSystemEntity e in Directory(
        'lib',
      ).listSync(recursive: true))
        if (e is File && e.path.endsWith('.dart'))
          e.path.replaceAll(r'\', '/'): e.readAsStringSync(),
    };
    rules.forEach((RegExp call, Set<String> allowed) {
      expect(
        <String>{
          for (final MapEntry<String, String> f in sources.entries)
            if (call.hasMatch(f.value)) f.key,
        },
        allowed,
        reason: '${call.pattern} 绕过了「名单一变就删旧内容」',
      );
    });
    final Map<String, String> decks = <String, String>{
      for (final MapEntry<String, String> f in sources.entries)
        if (f.value.contains('.setContentExcludedDecks(')) f.key: f.value,
    };
    expect(decks.keys, <String>['lib/src/srs/donation/srs_donation_page.dart']);
    expect(
      RegExp(
        r'\.changeDecks\([\s\S]{0,300}?\.setContentExcludedDecks\(',
      ).hasMatch(decks.values.single),
      isTrue,
    );
    expect(
      '.setContentExcludedDecks('.allMatches(decks.values.single),
      hasLength(1),
    );
  });
}
