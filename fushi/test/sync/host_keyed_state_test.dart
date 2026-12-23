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
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart'
    show SrsKdf, SrsLocationKey;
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
    bookToHost.entries
        .fold(
          RemoteAudiobookRevisionTable(),
          (RemoteAudiobookRevisionTable table, MapEntry<String, String> e) =>
              table..put(
                e.key,
                RemoteAudiobookRevisionRecord(
                  sourceId: '$kInterconnectRemoteLibrarySourceId|${e.value}',
                  revision: 'r',
                  localRevision: 'l',
                  conflictRevision: 'c',
                ),
              ),
        )
        .encode(),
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

  Future<Map<String, Map<String, Object?>>> revisionJson() async {
    final Object? raw = jsonDecode(
      await db.getPref(kInterconnectAudiobookRevisionsPrefKey) ?? '{}',
    );
    return <String, Map<String, Object?>>{
      for (final MapEntry<String, dynamic> e
          in (raw as Map<String, dynamic>).entries)
        e.key: (e.value as Map<String, dynamic>).cast<String, Object?>(),
    };
  }

  Future<Map<String, String>> revisionSources() async => <String, String>{
    for (final MapEntry<String, Map<String, Object?>> e
        in (await revisionJson()).entries)
      e.key: e.value['source']! as String,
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
    // 换来源时整条记录原样保留（BUG-6374：本机版本、冲突一个都不能丢）。
    final RemoteAudiobookRevisionRecord record =
        RemoteAudiobookRevisionRecord.fromJson(
          (await revisionJson())['book:1'],
        )!;
    expect(record.revision, 'r');
    expect(record.localRevision, 'l');
    expect(record.conflictRevision, 'c');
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
    test('(a) v185 认领实体化的 DDNS 老地址：旧键并进 hostId，标记清掉', () async {
      // v185 把认领写成行上 hostId 并打 aliasMergePending：它按地址伪 id 记账的旧状态
      // 由启动归并并进 hostId。
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
        FushiClientUrl(
          url: 'http://ddns:8765/',
          hostId: hostId,
          token: 'tk',
          aliasMergePending: true,
        ),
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
      expect(
        (await sync.getFushiClientUrls()).map(
          (FushiClientUrl u) => u.aliasMergePending,
        ),
        everyElement(isFalse),
      );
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
      bool renamed = false;
      bindSrsDirectoryRenamer(db, (Map<String, String> _) async {
        renamed = true;
      });
      await db.customStatement('DROP TABLE remote_dictionary_metadata');
      await expectLater(
        sync.updateFushiClientUrls(
          (List<FushiClientUrl> current) => <FushiClientUrl>[
            for (final FushiClientUrl u in current) u.copyWith(hostId: hostId),
          ],
        ),
        throwsA(anything),
      );
      expect(renamed, isFalse);
      expect(
        (await sync.getFushiClientUrls()).map(HostIdentity.ownHostIdOf),
        everyElement(isNull),
        reason: '事务回滚：hostId 没落盘，下次学到时重来',
      );
      expect(await ledgerHosts(), <String>{'http://a:8765'});
    });

    test('手贴凭据的写入走同一条路径：换凭据后状态跟到新作用域', () async {
      await sync.setFushiClientUrls(const <FushiClientUrl>[
        FushiClientUrl(url: 'http://g:8765'),
      ]);
      await sync.applyManualFushiClientToken('g1');
      await seedAll('http://g:8765');
      await sync.applyManualFushiClientToken('g2');
      await sync.updateFushiClientUrls(
        (List<FushiClientUrl> current) => <FushiClientUrl>[
          for (final FushiClientUrl u in current) u.copyWith(hostId: hostId),
        ],
      );
      await expectAllUnder(hostId);
    });
  });

  group('链接配对', () {
    const String m1Lan = 'http://192.168.1.10:8765';
    const String m1Wan = 'http://m1.ddns.net:8765';
    const String xUrl = 'https://192.168.1.20:8766';
    final String t1Slot = remoteScopedKey(
      logical,
      HostIdentity.credentialTagOf('T1'),
    );

    test('老 host 的状态与基线槽不并进新 host，老行仍用原凭据', () async {
      // 老配置：M1 两条明文老地址，都带 T1（v185 前借全局键的已实体化成行内凭据）。
      await sync.setFushiClientUrls(const <FushiClientUrl>[
        FushiClientUrl(url: m1Lan, token: 'T1'),
        FushiClientUrl(url: m1Wan, token: 'T1'),
      ]);
      await seedAll(m1Lan);
      await db.setSyncBaseline('book-1', t1Slot, 5);

      // 用链接配对另一台 host X（hostId Hx、https 带指纹、行内 T2）。
      await sync.addFushiClientUrl(xUrl, fingerprint: 'aa:bb');
      await sync.setFushiClientTokenForUrl(xUrl, 'T2', hostId: 'Hx');

      final List<FushiClientUrl> rows = await sync.getFushiClientUrls();
      expect(
        <String, String?>{for (final FushiClientUrl u in rows) u.url: u.token},
        <String, String?>{m1Lan: 'T1', m1Wan: 'T1', xUrl: 'T2'},
      );
      final HostIdentityBook<FushiClientUrl> book = await sync
          .getHostIdentityBook();
      expect(book.identityOf(rows[0])!.key, m1Lan, reason: '老 host 身份不变');
      expect(book.identityOf(rows[2]), const HostIdentity.hostId('Hx'));
      await expectAllUnder(m1Lan);
      expect(await db.getSyncBaselinesForDimension(t1Slot), <String, int>{
        'book-1': 5,
      }, reason: 'M1 的基线槽不搬去 Hx');
      expect(
        await db.getSyncBaselinesForDimension(
          remoteScopedKey(logical, const HostIdentity.hostId('Hx').baselineTag),
        ),
        isEmpty,
      );
    });

    test('重配同一台 host：被认领的备用地址换上新凭据，身份仍是这台', () async {
      // S1：LAN 行带 hostId、行内 T1；WAN 是手填地址、带同一份 T1（v185 前借全局键）：
      // 写口按行内凭据相等把它的认领实体化成 hostId。
      const String lan = 'https://192.168.1.10:8766';
      const String wan = 'http://m1.ddns.net:8765';
      await sync.setFushiClientUrls(const <FushiClientUrl>[
        FushiClientUrl(
          url: lan,
          hostId: hostId,
          fingerprintSha256: 'aa:bb',
          token: 'T1',
        ),
        FushiClientUrl(url: wan, token: 'T1'),
      ]);
      await seedAll(hostId);
      expect(
        (await sync.getHostIdentityBook()).identityOf(
          (await sync.getFushiClientUrls())[1],
        ),
        const HostIdentity.hostId(hostId),
      );

      await sync.setFushiClientTokenForUrl(lan, 'T2', hostId: hostId);

      final List<FushiClientUrl> rows = await sync.getFushiClientUrls();
      expect(
        <String, String?>{for (final FushiClientUrl u in rows) u.url: u.token},
        <String, String?>{lan: 'T2', wan: 'T2'},
        reason: 'host 重新配对即作废 T1：备用地址不能还拿着它',
      );
      final HostIdentityBook<FushiClientUrl> book = await sync
          .getHostIdentityBook();
      expect(book.identityOf(rows[1]), const HostIdentity.hostId(hostId));
      expect(book.hosts, <HostIdentity>[const HostIdentity.hostId(hostId)]);
      await expectAllUnder(hostId);
    });

    for (final bool proven in <bool>[false, true]) {
      test(
        proven
            ? 'host 证明了自己是 S 的签发者：其余老地址换新凭据、写上 hostId，S 名下状态并进来'
            : '没有 host 一侧的证据：锚点归新身份，同作用域的其余老地址与状态不跟过去',
        () async {
          // 两条老地址都带行内凭据 S（一个凭据作用域，规范键是字典序最小那条）。行内凭据只
          // 说明这条地址当初连的是 S 的签发者；DHCP 改分给另一台后照样带着，说明不了此刻
          // 在它上面应答的还是那台（T6）。只有配对时取到 host 一侧的证据才并组（BUG-5758，
          // 拍板台 design-b5-host-repair-evidence）。
          const String lan = 'http://a-lan:8765';
          const String wan = 'http://b-wan:8765';
          final String sSlot = remoteScopedKey(
            logical,
            HostIdentity.credentialTagOf('S'),
          );
          await sync.setFushiClientUrls(const <FushiClientUrl>[
            FushiClientUrl(url: lan, token: 'S'),
            FushiClientUrl(url: wan, token: 'S'),
          ]);
          await seedAll(lan);
          await db.setSyncBaseline('book-1', sSlot, 7);

          await sync.setFushiClientTokenForUrl(
            lan,
            'T2',
            hostId: hostId,
            evidence: proven ? const IssuedCredentialEvidence('S') : null,
          );

          final List<FushiClientUrl> rows = await sync.getFushiClientUrls();
          final HostIdentityBook<FushiClientUrl> book = await sync
              .getHostIdentityBook();
          expect(
            <String, String?>{
              for (final FushiClientUrl u in rows) u.url: u.token,
            },
            <String, String?>{lan: 'T2', wan: proven ? 'T2' : 'S'},
          );
          expect(book.identityOf(rows[0]), const HostIdentity.hostId(hostId));
          if (proven) {
            expect(book.identityOf(rows[1]), const HostIdentity.hostId(hostId));
            await expectAllUnder(hostId);
            expect(
              await db.getSyncBaselinesForDimension(hostSlot),
              <String, int>{'book-1': 7},
            );
            expect(await db.getSyncBaselinesForDimension(sSlot), isEmpty);
          } else {
            expect(book.identityOf(rows[1])!.key, wan);
            await expectAllUnder(wan);
            expect(await db.getSyncBaselinesForDimension(sSlot), <String, int>{
              'book-1': 7,
            });
            expect(await db.getSyncBaselinesForDimension(hostSlot), isEmpty);
          }
        },
      );
    }

    test('手贴凭据是显式覆盖：同一次写入写到每一行', () async {
      await sync.setFushiClientUrls(const <FushiClientUrl>[
        FushiClientUrl(url: m1Lan, token: 'row'),
      ]);
      await sync.applyManualFushiClientToken('pasted');
      expect((await sync.getFushiClientUrls()).single.token, 'pasted');
      expect(await db.getPref('sync_hibiki_client_token'), isNull);
    });
  });

  test('来源账本：别名下拒收、规范键下同一条未拒收 → 归并后仍拒收', () async {
    await SourceShareLedger.updateHost(
      HostKeyedScope.forTesting(db, 'http://a:8765'),
      (Map<String, SourceShareLedgerEntry> entries) => entries['kind/x'] =
          const SourceShareLedgerEntry('d-old', declined: true),
    );
    await SourceShareLedger.updateHost(
      HostKeyedScope.forTesting(db, 'http://b:8765'),
      (Map<String, SourceShareLedgerEntry> entries) =>
          entries['kind/x'] = const SourceShareLedgerEntry('d-new'),
    );
    await SourceShareLedger.mergeKeys(
      db,
      from: <String>{'http://a:8765'},
      into: 'http://b:8765',
    );
    expect(
      (await SourceShareLedger.load(db)).hosts,
      <String, Map<String, SourceShareLedgerEntry>>{
        'http://b:8765': <String, SourceShareLedgerEntry>{
          'kind/x': const SourceShareLedgerEntry('d-new', declined: true),
        },
      },
    );
  });

  group('复习同步位置的设备本地偏好（srsLocationPrefs）', () {
    Future<Set<String>> disabled() async => <String>{
      for (final Object? e
          in jsonDecode(
                await db.getPrefTyped<String>(kSrsDisabledLocationsPrefKey, ''),
              )
              as List<Object?>)
        e! as String,
    };

    Future<Map<String, Object?>> locationKeys() async =>
        (jsonDecode(await db.getPrefTyped<String>(kSrsLocationKeysPrefKey, ''))
                as Map<Object?, Object?>)
            .cast<String, Object?>();

    test('被认领的老地址：关掉的位置与加密密钥跟到 hostId 的位置身份', () async {
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
        FushiClientUrl(
          url: 'http://ddns:8765',
          hostId: hostId,
          token: 'tk',
          aliasMergePending: true,
        ),
      ]);
      await db.setPrefTyped<String>(
        kSrsDisabledLocationsPrefKey,
        jsonEncode(<String>['interconnect:http://ddns:8765', 'folder:x']),
      );
      await db.setPrefTyped<String>(
        kSrsLocationKeysPrefKey,
        jsonEncode(<String, Object?>{
          'obfuscated:interconnect:http://ddns:8765': <String, Object?>{
            'k': 'secret',
          },
          'folder:x': <String, Object?>{'k': 'f'},
        }),
      );

      await sync.settleHostKeys();

      expect(await disabled(), <String>{'interconnect:$hostId', 'folder:x'});
      expect(await locationKeys(), <String, Object?>{
        'obfuscated:interconnect:$hostId': <String, Object?>{'k': 'secret'},
        'folder:x': <String, Object?>{'k': 'f'},
      });
    });

    test('新旧位置身份并存且密钥不同：不搬也不删，旧条目原样留着', () async {
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
        FushiClientUrl(
          url: 'http://ddns:8765',
          hostId: hostId,
          token: 'tk',
          aliasMergePending: true,
        ),
      ]);
      await db.setPrefTyped<String>(
        kSrsLocationKeysPrefKey,
        jsonEncode(<String, Object?>{
          'interconnect:http://ddns:8765': <String, Object?>{'k': 'old'},
          'interconnect:$hostId': <String, Object?>{'k': 'canonical'},
        }),
      );

      await sync.settleHostKeys();

      expect(await locationKeys(), <String, Object?>{
        'interconnect:http://ddns:8765': <String, Object?>{'k': 'old'},
        'interconnect:$hostId': <String, Object?>{'k': 'canonical'},
      }, reason: '密钥是设备本地凭据，删了就找不回来');
    });

    test('新旧位置身份下是同一把密钥：旧条目并掉', () async {
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
        FushiClientUrl(
          url: 'http://ddns:8765',
          hostId: hostId,
          token: 'tk',
          aliasMergePending: true,
        ),
      ]);
      await db.setPrefTyped<String>(
        kSrsLocationKeysPrefKey,
        jsonEncode(<String, Object?>{
          'interconnect:http://ddns:8765': <String, Object?>{'k': 'same'},
          'interconnect:$hostId': <String, Object?>{'k': 'same'},
        }),
      );

      await sync.settleHostKeys();

      expect(await locationKeys(), <String, Object?>{
        'interconnect:$hostId': <String, Object?>{'k': 'same'},
      });
    });

    test('多个旧键的密钥彼此不同：来源不可考，不搬也不删', () async {
      // b 的旧口径别名有两个：原样地址（带结尾 /）与地址伪 id。
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'http://b:8765/', token: 'tk'),
        FushiClientUrl(url: 'http://a:8765', token: 'tk'),
      ]);
      await db.setPrefTyped<String>(
        kSrsLocationKeysPrefKey,
        jsonEncode(<String, Object?>{
          'interconnect:http://b:8765': <String, Object?>{'k': 'one'},
          'interconnect:http://b:8765/': <String, Object?>{'k': 'two'},
        }),
      );
      await db.setPrefTyped<String>(
        kSrsDisabledLocationsPrefKey,
        jsonEncode(<String>['interconnect:http://b:8765']),
      );

      await sync.settleHostKeys();

      expect(await locationKeys(), <String, Object?>{
        'interconnect:http://b:8765': <String, Object?>{'k': 'one'},
        'interconnect:http://b:8765/': <String, Object?>{'k': 'two'},
      });
      expect(await disabled(), <String>{'interconnect:http://a:8765'});
    });

    SrsLocationKey key(String hex, {bool pending = false}) => SrsLocationKey(
      keyHex: hex,
      kdf: SrsKdf(saltHex: '00' * 16),
      pendingEnable: pending,
    );

    Future<Map<String, SrsLocationKey>> storedKeys() async {
      final PreferencesRepository fresh = PreferencesRepository(db);
      await fresh.loadFromDb();
      return fresh.srsLocationKeys;
    }

    test('写入方拿着已被并走的位置身份：开关与密钥落到规范键下', () async {
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
        FushiClientUrl(
          url: 'http://ddns:8765',
          hostId: hostId,
          token: 'tk',
          aliasMergePending: true,
        ),
      ]);
      await sync.settleHostKeys();

      // 复习页 / 调度器在归并前算好的位置身份（DDNS 老地址的地址伪 id）。
      await prefs.setSrsLocationEnabled('interconnect:http://ddns:8765', false);
      await prefs.setSrsLocationKey(
        'obfuscated:interconnect:http://ddns:8765',
        key('aa', pending: true),
      );

      expect(await disabled(), <String>{'interconnect:$hostId'});
      expect(prefs.srsDisabledLocations, <String>{'interconnect:$hostId'});
      expect((await storedKeys()).keys, <String>[
        'obfuscated:interconnect:$hostId',
      ]);

      await prefs.setSrsLocationEnabled('interconnect:http://ddns:8765', true);
      expect(await disabled(), isEmpty);
    });

    test('标「已生效」只认库里现存的同一把密钥', () async {
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
        FushiClientUrl(
          url: 'http://ddns:8765',
          hostId: hostId,
          token: 'tk',
          aliasMergePending: true,
        ),
      ]);
      await prefs.setSrsLocationKey('interconnect:$hostId', key('bb'));

      // 调度器一轮开头读到的是另一把（旧位置身份下的 aa），回报时规范键下已是 bb。
      await prefs.markSrsLocationKeyEnabled(
        'interconnect:http://ddns:8765',
        key('aa').enabled(),
      );
      expect((await storedKeys())['interconnect:$hostId']?.keyHex, 'bb');

      await prefs.setSrsLocationKey(
        'interconnect:$hostId',
        key('bb', pending: true),
      );
      await prefs.markSrsLocationKeyEnabled(
        'interconnect:http://ddns:8765',
        key('bb').enabled(),
      );
      final SrsLocationKey? now = (await storedKeys())['interconnect:$hostId'];
      expect(now?.keyHex, 'bb');
      expect(now?.pendingEnable, isFalse);
    });

    test('已不在配对列表里的 host 不写；文件夹与本机目录照常写', () async {
      final PreferencesRepository prefs = PreferencesRepository(db);
      await prefs.loadFromDb();
      await rawPairing(const <FushiClientUrl>[
        FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
      ]);
      final String self = await sync.getOrCreateDeviceId();

      await prefs.setSrsLocationEnabled('interconnect:gone-host', false);
      await prefs.setSrsLocationKey('interconnect:gone-host', key('cc'));
      expect(
        await db.getPrefTyped<String>(kSrsDisabledLocationsPrefKey, ''),
        isEmpty,
      );
      expect(await storedKeys(), isEmpty);

      await prefs.setSrsLocationEnabled('folder:x', false);
      await prefs.setSrsLocationEnabled('interconnect:$self', false);
      await prefs.setSrsLocationKey('interconnect:$self', key('dd'));
      expect(await disabled(), <String>{'folder:x', 'interconnect:$self'});
      expect((await storedKeys()).keys, <String>['interconnect:$self']);
    });

    test('密钥表里类型不对的坏项只丢它自己', () async {
      final String salt = '00' * 16;
      await db.setPrefTyped<String>(
        kSrsLocationKeysPrefKey,
        jsonEncode(<String, Object?>{
          'folder:good': <String, Object?>{
            'key': 'aa',
            'kdf': <String, Object?>{'salt': salt},
          },
          'folder:key-number': <String, Object?>{
            'key': 42,
            'kdf': <String, Object?>{'salt': salt},
          },
          'folder:pending-string': <String, Object?>{
            'key': 'bb',
            'kdf': <String, Object?>{'salt': salt},
            'pending': 'yes',
          },
          'folder:kdf-list': <String, Object?>{
            'key': 'cc',
            'kdf': <Object?>[salt],
          },
        }),
      );
      final Map<String, SrsLocationKey> keys = await storedKeys();
      expect(keys.keys, <String>['folder:good']);
      expect(keys['folder:good']?.keyHex, 'aa');
    });
  });

  test('归并改的偏好行经提交报告进同一份偏好缓存，读改写拿库里的当前清单', () async {
    final PreferencesRepository prefs = PreferencesRepository(db);
    await rawPairing(const <FushiClientUrl>[
      FushiClientUrl(url: 'https://lan:8765', hostId: hostId, token: 'tk'),
      FushiClientUrl(
        url: 'http://ddns:8765',
        hostId: hostId,
        token: 'tk',
        aliasMergePending: true,
      ),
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

  Future<Map<String, Object?>> afterCommitPending() async {
    final String raw = await db.getPrefTyped<String>(
      kHostKeyAfterCommitPendingPrefKey,
      '',
    );
    return raw.isEmpty
        ? <String, Object?>{}
        : (jsonDecode(raw) as Map<String, Object?>);
  }

  test('BUG-5720 认领提交后整批迁移明文 / 混淆目录；复习库失败时配对照样生效，待办在启动时重放', () async {
    const String url = 'http://ddns:8765';
    await rawPairing(const <FushiClientUrl>[
      FushiClientUrl(url: url, token: 'tk'),
    ]);
    final List<Map<String, String>> batches = <Map<String, String>>[];
    bindSrsDirectoryRenamer(db, (Map<String, String> locations) async {
      batches.add(locations);
      expect((await sync.getFushiClientUrls()).single.hostId, hostId);
      if (batches.length == 1) throw StateError('store unavailable');
    });
    // 主库已经提交：复习库改名失败不能让配对写入看起来失败。
    final List<FushiClientUrl> written = await SyncRepository(db)
        .updateFushiClientUrls(
          (List<FushiClientUrl> rows) => <FushiClientUrl>[
            rows.single.copyWith(hostId: hostId),
          ],
        );
    expect(written.single.hostId, hostId);
    expect(written.single.aliasMergePending, isFalse);
    expect((await afterCommitPending())['srsSyncDirectory'], isNotEmpty);

    await sync.settleHostKeys();
    expect(await afterCommitPending(), isEmpty);
    await sync.settleHostKeys();
    expect(batches, hasLength(2), reason: '做完的待办摘掉后不再重放');
    for (final Map<String, String> batch in batches) {
      expect(batch['interconnect:$url'], 'interconnect:$hostId');
      expect(
        batch['obfuscated:interconnect:$url'],
        'obfuscated:interconnect:$hostId',
      );
    }
  });

  test('本进程没装配复习库改名器：待办不当成功，留给装配了的进程消费', () async {
    const String url = 'http://ddns:8765';
    await rawPairing(const <FushiClientUrl>[
      FushiClientUrl(url: url, token: 'tk'),
    ]);
    await sync.updateFushiClientUrls(
      (List<FushiClientUrl> rows) => <FushiClientUrl>[
        rows.single.copyWith(hostId: hostId),
      ],
    );
    expect(
      (await afterCommitPending())['srsSyncDirectory'],
      containsPair(url, hostId),
    );

    final List<Map<String, String>> batches = <Map<String, String>>[];
    bindSrsDirectoryRenamer(db, (Map<String, String> locations) async {
      batches.add(locations);
    });
    await sync.settleHostKeys();
    expect(batches.single['interconnect:$url'], 'interconnect:$hostId');
    expect(await afterCommitPending(), isEmpty);
  });

  test('提交后待办：多次归并复合成一张映射', () {
    expect(
      composeHostKeyRenames(
        const <String, String>{'a': 'b'},
        const <String, String>{'b': 'c', 'x': 'y'},
      ),
      const <String, String>{'a': 'c', 'b': 'c', 'x': 'y'},
    );
    expect(
      composeHostKeyRenames(
        const <String, String>{'a': 'b'},
        const <String, String>{'b': 'a'},
      ),
      const <String, String>{'b': 'a'},
      reason: '绕回原键的项是空操作',
    );
  });

  test('登记表：合并型都有搬键实现，transient 写明理由', () {
    final Set<String> names = <String>{};
    for (final HostKeyedState s in kHostKeyedStates) {
      expect(names.add(s.name), isTrue, reason: '状态名重复：${s.name}');
      switch (s.handling) {
        case HostKeyedStateHandling.merged:
          expect(s.merge, isNotNull, reason: s.name);
        case HostKeyedStateHandling.afterCommit:
          expect(s.afterCommit, isNotNull, reason: s.name);
        case HostKeyedStateHandling.transient:
          expect(s.note, isNotEmpty, reason: s.name);
      }
    }
  });
}
