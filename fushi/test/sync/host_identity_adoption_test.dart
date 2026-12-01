import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/profile/profile_repository.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/profile/profile_document.dart'
    show kProfileSettingCategoryRemoteDictionaryMeta;
import 'package:fushi_engine/sync/host_identity.dart'
    show HostIdentity, HostIdentityBook;
import 'package:fushi_engine/sync/interconnect_source_share.dart'
    show kSourceShareLedgerPrefKey;
import 'package:fushi_engine/sync/sync_channel_scope.dart' show remoteScopedKey;

import '../helpers/fake_anki_repository.dart';

/// 批 3 B5：老 host（学不到 hostId，按凭据作用域记账）第一次报出真实 hostId 时，
/// 配对列表的写口（`SyncRepository.updateFushiClientUrls`）在同一个库事务里把按旧身份
/// 记账的状态搬到 hostId 名下：服务器词典目录行、各配置快照的词典配置键、同步基线的
/// 凭据作用域槽、来源共享账本。不自造 id：没报出 hostId 之前什么都不搬。
void main() {
  const String oldKey = 'http://old:8765';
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

  Future<Map<String, int>> catalogRows() async => <String, int>{
    for (final RemoteDictionaryMetaRow r
        in await db.getAllRemoteDictionaryMetadata())
      '${r.hostId}/${r.name}': r.order,
  };

  Future<Map<String, String>> profileKeys() async => <String, String>{
    for (final ProfileSettingRow r in await db.getProfileSettings(profile))
      if (r.category == kProfileSettingCategoryRemoteDictionaryMeta)
        r.key: r.value,
  };

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    final ProfileRepository profiles = ProfileRepository(
      db,
      FakeAnkiRepository(),
    );
    await profiles.ensureDefaultProfile();
    profile = await profiles.getActiveProfileId();
    sync = SyncRepository(db);
    await sync.setFushiClientToken('global');
    // 同一台老 host 的两条地址，共用它签发的凭据；第一条是它的身份键。
    await sync.setFushiClientUrls(const <FushiClientUrl>[
      FushiClientUrl(url: 'http://old:8765/', token: 'tk'),
      FushiClientUrl(url: 'http://old-ddns:8765', token: 'tk'),
    ]);
    await catalog(oldKey, 'Kojien', 2);
    await catalog(oldKey, 'Dup', 3);
    await catalog(hostId, 'Dup', 0);
    await profileKey('$oldKey/Kojien', 2);
    await profileKey('$oldKey/Dup', 3);
    await profileKey('$hostId/Dup', 0);
    await db.setSyncBaseline('book-1', credSlot, 5);
    await db.setSyncBaseline('book-2', credSlot, 7);
    await db.setSyncBaseline('book-2', hostSlot, 8);
    await db.setPref(
      kSourceShareLedgerPrefKey,
      jsonEncode(<String, Object>{
        oldKey: <String, Object>{'seen': 1},
      }),
    );
  });

  tearDown(() => db.close());

  Future<void> learnHostId() => sync.updateFushiClientUrls(
    (List<FushiClientUrl> current) => <FushiClientUrl>[
      for (final FushiClientUrl u in current)
        u.url == 'http://old:8765/' ? u.copyWith(hostId: hostId) : u,
    ],
  );

  test('学到 hostId 之前：按旧身份记账，什么都不搬', () async {
    final HostIdentityBook<FushiClientUrl> book = await sync
        .getHostIdentityBook();
    expect(book.hosts.map((HostIdentity h) => h.key), <String>[
      oldKey,
    ], reason: '同一份凭据的两条老地址归一台，键是第一条的地址伪 id');
    expect((await catalogRows()).keys, contains('$oldKey/Kojien'));
    expect(await db.getSyncBaselinesForDimension(credSlot), hasLength(2));
  });

  test('学到真实 hostId：四类状态在一个事务里搬到 hostId 名下', () async {
    await learnHostId();

    final HostIdentityBook<FushiClientUrl> book = await sync
        .getHostIdentityBook();
    expect(book.hosts, <HostIdentity>[
      const HostIdentity.hostId(hostId),
    ], reason: '另一条老地址凭同一份凭据认领到这台');

    // 目录行：伪 id 的行改挂 hostId；hostId 名下已有同名行时以它为准。
    expect(await catalogRows(), <String, int>{
      '$hostId/Kojien': 2,
      '$hostId/Dup': 0,
    });

    // 配置快照：键改名；目标键已存在时以它为准。
    final Map<String, String> keys = await profileKeys();
    expect(keys.keys.toSet(), <String>{'$hostId/Kojien', '$hostId/Dup'});
    expect(jsonDecode(keys['$hostId/Dup']!), <String, Object>{
      'order': 0,
      'hidden': false,
    });

    // 基线：凭据槽并入 hostId 槽（目标没有 → 照搬；两边不同 → 都删）。
    expect(await db.getSyncBaselinesForDimension(credSlot), isEmpty);
    expect(await db.getSyncBaselinesForDimension(hostSlot), <String, int>{
      'book-1': 5,
    });

    // 来源共享账本：分账键改名。
    expect(
      jsonDecode((await db.getPref(kSourceShareLedgerPrefKey))!),
      <String, Object>{
        hostId: <String, Object>{'seen': 1},
      },
    );
  });

  test('再写一遍是空操作', () async {
    await learnHostId();
    final Map<String, int> catalogOnce = await catalogRows();
    final Map<String, String> keysOnce = await profileKeys();
    final Map<String, int> baselinesOnce = await db
        .getSyncBaselinesForDimension(hostSlot);
    final String? ledgerOnce = await db.getPref(kSourceShareLedgerPrefKey);

    await learnHostId();
    await sync.setFushiClientUrls(await sync.getFushiClientUrls());

    expect(await catalogRows(), catalogOnce);
    expect(await profileKeys(), keysOnce);
    expect(await db.getSyncBaselinesForDimension(hostSlot), baselinesOnce);
    expect(await db.getPref(kSourceShareLedgerPrefKey), ledgerOnce);
  });

  test('配对列表本身是事务的一部分：领养失败则列表也不落盘', () async {
    // 账本写成坏 JSON 不会让领养失败（跳过）；用一张被删掉的表制造失败。
    await db.customStatement('DROP TABLE remote_dictionary_metadata');
    await expectLater(learnHostId(), throwsA(anything));
    final List<FushiClientUrl> stored = await sync.getFushiClientUrls();
    expect(
      stored.map((FushiClientUrl u) => u.hostId),
      everyElement(isNull),
      reason: '事务回滚：hostId 没落盘，下次学到时重来',
    );
    expect(await db.getSyncBaselinesForDimension(credSlot), hasLength(2));
  });
}
