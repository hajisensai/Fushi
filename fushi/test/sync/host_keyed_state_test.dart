import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/sync/hidden_remote_book.dart';
import 'package:fushi/src/sync/host_keyed_scope.dart';
import 'package:fushi/src/sync/host_keyed_state.dart';
import 'package:fushi/src/sync/remote_audiobook_revision.dart';
import 'package:fushi/src/sync/remote_library_source.dart'
    show kInterconnectRemoteLibrarySourceId;
import 'package:fushi/src/sync/source_share_ledger.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/profile/profile_document.dart'
    show kProfileSettingCategoryRemoteDictionaryMeta;
import 'package:fushi_engine/sync/fushi_library_host_service.dart'
    show RemoteBookInfo;
import 'package:fushi_engine/sync/host_identity.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart' show remoteScopedKey;

import '../helpers/fake_anki_repository.dart';

/// 批 3 B5：按 host 记账的状态（`kHostKeyedStates`）跟着配对列表的键归并走。
///
/// - 升级当下：被认领到 hostId 的老地址（DDNS）、同一份凭据下的第 2 条以后的老地址，
///   它们按旧口径（各自的地址伪 id / 原样地址）落库的状态在启动时（`settleHostKeys`）并进规范键；
/// - 写入时：学到 hostId、删掉规范键那条老地址，都在写配对列表的同一个事务里并；
/// - 幂等；任何一步失败整个事务回滚；偏好缓存里的行（隐藏清单）随后按行重读。
void main() {
  const String hostId = 'H-real';
  const String logical = 'progress__fushiServer';
  final String credSlot = remoteScopedKey(
    logical,
    HostIdentity.credentialTagOf('tk'),
  );
  final String hostSlot = remoteScopedKey(
    logical,
    const HostIdentity.hostId(hostId).baselineTag,
  );

  late FushiDatabase db;
  late SyncRepository sync;
  late int profile;

  Future<void> catalog(String host, String name, int order) =>
      db.upsertRemoteDictionaryCatalog(
        RemoteDictionaryMetadataCompanion(
          hostId: Value<String>(host),
          name: Value<String>(name),
          type: const Value<String>('term'),
          lastSeenAt: const Value<int>(1),
          order: Value<int>(order),
        ),
      );

  Future<void> profileKey(String key, int order) => db.upsertProfileSetting(
    ProfileSettingsCompanion.insert(
      profileId: profile,
      category: kProfileSettingCategoryRemoteDictionaryMeta,
      key: key,
      value: jsonEncode(<String, Object>{'order': order, 'hidden': false}),
    ),
  );

  Future<void> ledger(Map<String, String> hostToDigest) async {
    for (final MapEntry<String, String> e in hostToDigest.entries) {
      await SourceShareLedger.updateHost(
        HostKeyedScope.forTesting(db, e.key),
        (Map<String, SourceShareLedgerEntry> entries) =>
            entries['kind/${e.value}'] = SourceShareLedgerEntry(e.value),
      );
    }
  }

  Future<void> hidden(List<String> hosts) => db.setPrefTyped<String>(
    kHiddenRemoteBooksPrefKey,
    encodeHiddenRemoteBooks(<HiddenRemoteBook>[
      for (final String h in hosts)
        HiddenRemoteBook(
          sourceId: kInterconnectRemoteLibrarySourceId,
          remoteId: 'book-$h',
          title: 'T',
          sourceHost: h,
        ),
    ]),
  );

  Future<void> revisions(Map<String, String> bookToHost) => db.setPref(
    kInterconnectAudiobookRevisionsPrefKey,
    encodeRemoteAudiobookRevisions(<String, RemoteAudiobookRevisionRecord>{
      for (final MapEntry<String, String> e in bookToHost.entries)
        e.key: RemoteAudiobookRevisionRecord(
          sourceId: '$kInterconnectRemoteLibrarySourceId|${e.value}',
          revision: 'r',
        ),
    }),
  );

  Future<Map<String, int>> catalogRows() async => <String, int>{
    for (final RemoteDictionaryMetaRow r
        in await db.getAllRemoteDictionaryMetadata())
      '${r.hostId}/${r.name}': r.order,
  };

  Future<Set<String>> profileKeys() async => <String>{
    for (final ProfileSettingRow r in await db.getProfileSettings(profile))
      if (r.category == kProfileSettingCategoryRemoteDictionaryMeta) r.key,
  };

  Future<Set<String>> ledgerHosts() async =>
      (await SourceShareLedger.load(db)).hosts.keys.toSet();

  Future<Set<String?>> hiddenHosts() async => <String?>{
    for (final HiddenRemoteBook b in decodeHiddenRemoteBooks(
      await db.getPrefTyped<String>(kHiddenRemoteBooksPrefKey, ''),
    ))
      b.sourceHost,
  };

  Future<Map<String, String>> revisionSources() async => <String, String>{
    for (final MapEntry<String, RemoteAudiobookRevisionRecord> e
        in decodeRemoteAudiobookRevisions(
          await db.getPref(kInterconnectAudiobookRevisionsPrefKey) ?? '',
        ).entries)
      e.key: e.value.sourceId,
  };

  /// 在 [key] 名下把六类合并型状态各种一份。
  Future<void> seedAll(String key, {String raw = ''}) async {
    await catalog(key, 'Kojien', 2);
    await profileKey('$key/Kojien', 2);
    await ledger(<String, String>{key: 'd1'});
    await hidden(<String>[raw.isEmpty ? key : raw]);
    await revisions(<String, String>{'book:1': raw.isEmpty ? key : raw});
  }

  Future<void> expectAllUnder(String key) async {
    expect((await catalogRows()).keys, <String>['$key/Kojien']);
    expect(await profileKeys(), <String>{'$key/Kojien'});
    expect(await ledgerHosts(), <String>{key});
    expect(await hiddenHosts(), <String?>{key});
    expect(await revisionSources(), <String, String>{
      'book:1': '$kInterconnectRemoteLibrarySourceId|$key',
    });
  }

  /// 直接写库（模拟升级前的旧版本落下的配对列表），绕开写口的归并。
  Future<void> rawPairing(List<FushiClientUrl> rows) => db.setPref(
    'sync_hibiki_client_urls',
    jsonEncode(rows.map((FushiClientUrl u) => u.toJson()).toList()),
  );

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final ProfileRepository profiles = ProfileRepository(
      db,
      FakeAnkiRepository(),
    );
    await profiles.ensureDefaultProfile();
    profile = await profiles.getActiveProfileId();
    sync = SyncRepository(db);
  });

  tearDown(() => db.close());

  group('升级当下（启动时归并 settleHostKeys）', () {
    test('(a) 被认领到 hostId 的 DDNS 老地址：旧键并进 hostId', () async {
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
        FushiClientUrl(url: 'http://ddns:8765/', token: 'tk'),
      ]);
      await seedAll('http://ddns:8765', raw: 'http://ddns:8765/');
      await db.setSyncBaseline('book-1', credSlot, 5);

      await sync.settleHostKeys();
      final HostIdentityBook<FushiClientUrl> book = await sync
          .getHostIdentityBook();
      expect(book.hosts, <HostIdentity>[const HostIdentity.hostId(hostId)]);
      await expectAllUnder(hostId);
      expect(await db.getSyncBaselinesForDimension(hostSlot), <String, int>{
        'book-1': 5,
      });
      expect(await db.getSyncBaselinesForDimension(credSlot), isEmpty);
    });

    test('(b) 同一份凭据的第 2 条老地址：并进字典序最小那条', () async {
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'http://wan:8765', token: 'tk'),
        FushiClientUrl(url: 'http://lan:8765', token: 'tk'),
      ]);
      await seedAll('http://wan:8765');

      await sync.settleHostKeys();
      final HostIdentityBook<FushiClientUrl> book = await sync
          .getHostIdentityBook();
      expect(book.hosts.single.key, 'http://lan:8765');
      await expectAllUnder('http://lan:8765');
    });

    test('规范键与列表顺序无关：只有一条老地址的 host 升级前后同一个键', () async {
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'http://only:8765/', token: 'tk'),
      ]);
      await seedAll('http://only:8765');
      await sync.settleHostKeys();
      final HostIdentityBook<FushiClientUrl> book = await sync
          .getHostIdentityBook();
      expect(book.hosts.single.key, 'http://only:8765');
      await expectAllUnder('http://only:8765');
    });
  });

  group('写入时归并', () {
    setUp(() async {
      await sync.setFushiClientUrls(const <FushiClientUrl>[
        FushiClientUrl(url: 'http://a:8765', token: 'tk'),
        FushiClientUrl(url: 'http://b:8765', token: 'tk'),
      ]);
    });

    test('删掉规范键那条老地址：状态并到新规范键，不丢', () async {
      await seedAll('http://a:8765');
      await sync.updateFushiClientUrls(
        (List<FushiClientUrl> current) => <FushiClientUrl>[
          for (final FushiClientUrl u in current)
            if (u.url != 'http://a:8765') u,
        ],
      );
      expect(
        (await sync.getHostIdentityBook()).hosts.single.key,
        'http://b:8765',
      );
      await expectAllUnder('http://b:8765');
    });

    test('学到 hostId：六类状态与基线在一个事务里搬到 hostId 名下', () async {
      await seedAll('http://a:8765');
      await catalog(hostId, 'Kojien', 0);
      await db.setSyncBaseline('book-1', credSlot, 5);
      await db.setSyncBaseline('book-2', credSlot, 7);
      await db.setSyncBaseline('book-2', hostSlot, 8);

      await sync.updateFushiClientUrls(
        (List<FushiClientUrl> current) => <FushiClientUrl>[
          for (final FushiClientUrl u in current)
            u.url == 'http://b:8765' ? u.copyWith(hostId: hostId) : u,
        ],
      );

      expect((await sync.getHostIdentityBook()).hosts, <HostIdentity>[
        const HostIdentity.hostId(hostId),
      ], reason: '另一条老地址凭同一份凭据认领到这台');
      expect(await catalogRows(), <String, int>{
        '$hostId/Kojien': 0,
      }, reason: 'hostId 名下已有同名目录行时以它为准');
      expect(await profileKeys(), <String>{'$hostId/Kojien'});
      expect(await ledgerHosts(), <String>{hostId});
      expect(await hiddenHosts(), <String?>{hostId});
      expect((await revisionSources()).values.single, endsWith('|$hostId'));
      expect(await db.getSyncBaselinesForDimension(credSlot), isEmpty);
      expect(await db.getSyncBaselinesForDimension(hostSlot), <String, int>{
        'book-1': 5,
      });
    });

    test('再写一遍是空操作', () async {
      await seedAll('http://a:8765');
      Future<void> learn() => sync.updateFushiClientUrls(
        (List<FushiClientUrl> current) => <FushiClientUrl>[
          for (final FushiClientUrl u in current) u.copyWith(hostId: hostId),
        ],
      );
      await learn();
      final Map<String, int> catalogOnce = await catalogRows();
      final Set<String> keysOnce = await profileKeys();
      final String ledgerOnce = await db.getPrefTyped<String>(
        SourceShareLedger.prefKey,
        '',
      );
      final String hiddenOnce = await db.getPrefTyped<String>(
        kHiddenRemoteBooksPrefKey,
        '',
      );

      await learn();
      await sync.setFushiClientUrls(await sync.getFushiClientUrls());
      await sync.settleHostKeys();

      expect(await catalogRows(), catalogOnce);
      expect(await profileKeys(), keysOnce);
      expect(
        await db.getPrefTyped<String>(SourceShareLedger.prefKey, ''),
        ledgerOnce,
      );
      expect(
        await db.getPrefTyped<String>(kHiddenRemoteBooksPrefKey, ''),
        hiddenOnce,
      );
    });

    test('配对列表本身是事务的一部分：归并失败则列表也不落盘', () async {
      await seedAll('http://a:8765');
      await db.customStatement('DROP TABLE remote_dictionary_metadata');
      await expectLater(
        sync.updateFushiClientUrls(
          (List<FushiClientUrl> current) => <FushiClientUrl>[
            for (final FushiClientUrl u in current) u.copyWith(hostId: hostId),
          ],
        ),
        throwsA(anything),
      );
      expect(
        (await sync.getFushiClientUrls()).map(HostIdentity.ownHostIdOf),
        everyElement(isNull),
        reason: '事务回滚：hostId 没落盘，下次学到时重来',
      );
      expect(await ledgerHosts(), <String>{'http://a:8765'});
    });

    test('全局凭据的写入走同一条路径：换凭据后状态跟到新作用域', () async {
      await sync.setFushiClientUrls(const <FushiClientUrl>[
        FushiClientUrl(url: 'http://g:8765'),
      ]);
      await sync.setFushiClientToken('g1');
      await seedAll('http://g:8765');
      await sync.setFushiClientToken('g2');
      await sync.updateFushiClientUrls(
        (List<FushiClientUrl> current) => <FushiClientUrl>[
          for (final FushiClientUrl u in current) u.copyWith(hostId: hostId),
        ],
      );
      await expectAllUnder(hostId);
    });
  });

  test('归并改的偏好行经提交报告进同一份偏好缓存，读改写拿库里的当前清单', () async {
    final PreferencesRepository prefs = PreferencesRepository(db);
    await rawPairing(const <FushiClientUrl>[
      FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
      FushiClientUrl(url: 'http://ddns:8765', token: 'tk'),
    ]);
    await hidden(<String>['http://ddns:8765']);
    await prefs.loadFromDb();
    expect(
      prefs.hiddenRemoteBooks.map((HiddenRemoteBook b) => b.sourceHost),
      <String?>['http://ddns:8765'],
    );

    await sync.settleHostKeys();
    expect(
      prefs.hiddenRemoteBooks.map((HiddenRemoteBook b) => b.sourceHost),
      <String?>[hostId],
      reason: '不需要谁再按行重读：归并的写和偏好仓库读的是同一份缓存',
    );

    // 写入方拿着会话里的旧键（已被并走）新增：入口按配对账本规范化后才记。
    final HiddenRemoteBook? added = await prefs.hideRemoteBook(
      sourceId: kInterconnectRemoteLibrarySourceId,
      book: const RemoteBookInfo(title: 'book-2', hasContent: true),
      hostKey: 'http://ddns:8765',
    );
    expect(added?.sourceHost, hostId);
    expect(await hiddenHosts(), <String?>{hostId});
    expect(prefs.hiddenRemoteBooks, hasLength(2));

    // 删除方拿着归并前的条目（来源 host 还是旧键）：同样规范化后比对，删得到。
    await prefs.removeHiddenRemoteBooks(<HiddenRemoteBook>[
      const HiddenRemoteBook(
        sourceId: kInterconnectRemoteLibrarySourceId,
        remoteId: 'book-http://ddns:8765',
        title: 'T',
        sourceHost: 'http://ddns:8765',
      ),
    ]);
    expect(
      prefs.hiddenRemoteBooks.map((HiddenRemoteBook b) => b.remoteId),
      <String>['book-2'],
    );

    // 已被忘记的 host：不记。
    expect(
      await prefs.hideRemoteBook(
        sourceId: kInterconnectRemoteLibrarySourceId,
        book: const RemoteBookInfo(title: 'book-3', hasContent: true),
        hostKey: 'https://gone:8765',
      ),
      isNull,
    );
    expect(prefs.hiddenRemoteBooks, hasLength(1));

    await prefs.clearHiddenRemoteBooks();
    expect(prefs.hiddenRemoteBooks, isEmpty);
  });

  test('登记表：合并型都有搬键实现，transient / pending 都写明理由', () {
    final Set<String> names = <String>{};
    for (final HostKeyedState s in kHostKeyedStates) {
      expect(names.add(s.name), isTrue, reason: '状态名重复：${s.name}');
      switch (s.handling) {
        case HostKeyedStateHandling.merged:
          expect(s.merge, isNotNull, reason: s.name);
        case HostKeyedStateHandling.transient:
        case HostKeyedStateHandling.pending:
          expect(s.note, isNotEmpty, reason: s.name);
      }
    }
  });
}
