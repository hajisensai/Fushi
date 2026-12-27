import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/media/manga/mihon/mihon_models.dart';
import 'package:fushi/src/media/online/online_source_exception.dart';
import 'package:fushi/src/media/manga/mihon/mihon_runtime.dart';
import 'package:fushi_core/fushi_core.dart';

import '../../sync/temp_dir_cleanup.dart';

void main() {
  late Directory root;
  late FushiDatabase database;
  late _InstallRuntime runtime;
  late MihonManager manager;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('fushi-mihon-manager-');
    database = FushiDatabase.forTesting(NativeDatabase.memory());
    runtime = _InstallRuntime();
    manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: runtime,
    );
    await manager.initialise();
  });

  tearDown(() async {
    manager.dispose();
    await database.close();
    await cleanupTempDir(root);
  });

  test('first local install exposes signer trust decision', () async {
    final File apk = await _fixtureApk(root, 'first.apk', <int>[1, 2, 3]);
    runtime.inspection = _inspection(versionCode: 1, signer: 'AA:BB');

    final MihonInstallProposal untrusted = await manager.prepareLocalInstall(
      apk.path,
    );
    expect(untrusted.signerTrusted, isFalse);
    expect(untrusted.inspection.signerSha256, 'AA:BB');
    // 提案占着包名，放弃后才能再拿同一个包的提案。
    await manager.discardProposal(untrusted);

    await database.trustMangaSigner(
      MangaTrustedSignersCompanion.insert(
        fingerprint: 'aabb',
        label: 'Fixture signer',
        origin: 'local',
        trustedAt: 1,
      ),
    );
    final File second = await _fixtureApk(root, 'second.apk', <int>[3, 2, 1]);
    final MihonInstallProposal trusted = await manager.prepareLocalInstall(
      second.path,
    );
    expect(trusted.signerTrusted, isTrue);
  });

  Future<MangaExtensionRow> installedFixture() async {
    runtime.twoSources = true;
    final File apk = await _fixtureApk(root, 'clear.apk', <int>[4, 5, 6]);
    final MihonInstallProposal proposal = await manager.prepareLocalInstall(
      apk.path,
    );
    await manager.commitInstall(proposal, trustSigner: true);
    final MangaExtensionRow row = manager.installed.single;
    for (final MangaOnlineSourceRow source in manager.sources) {
      await database
          .upsertMangaSourcePreferences(<MangaSourcePreferencesCompanion>[
            MangaSourcePreferencesCompanion.insert(
              extensionPackage: row.packageName,
              sourceId: source.sourceId,
              preferenceKey: 'key',
              preferenceType: 'text',
              valueJson: '"fixture"',
              updatedAt: 1,
            ),
          ]);
    }
    return row;
  }

  for (final bool clear in <bool>[false, true]) {
    test('卸载逐源清宿主并按用户选择保留快照 clearData=$clear', () async {
      final MangaExtensionRow row = await installedFixture();
      final List<String> ids = manager.sources
          .map((MangaOnlineSourceRow source) => source.sourceId)
          .toList();
      expect(ids, hasLength(2));
      await manager.updateSourceSettings(manager.sources.first, enabled: false);
      runtime.failListSources = true;
      await manager.uninstallExtension(row, clearData: clear);
      expect(runtime.removal.last, 'uninstall');
      expect(
        runtime.removal.take(runtime.removal.length - 1),
        unorderedEquals(clear ? ids : <String>[]),
      );
      expect(manager.installed, isEmpty);
      for (final String id in ids) {
        expect(
          await database.getMangaSourcePreferences(row.packageName, id),
          clear ? isEmpty : hasLength(1),
        );
      }
    });
  }

  test('其他包共用源 ID 时不清共享宿主，也不部分卸载', () async {
    final MangaExtensionRow row = await installedFixture();
    await database.replaceMangaOnlineSources(
      'other.package',
      <MangaOnlineSourcesCompanion>[
        MangaOnlineSourcesCompanion.insert(
          extensionPackage: 'other.package',
          sourceId: '42',
          name: 'Other',
          language: 'en',
        ),
      ],
    );
    await expectLater(
      manager.uninstallExtension(row, clearData: true),
      throwsA(
        isA<MihonRuntimeException>().having(
          (MihonRuntimeException e) => e.code,
          'code',
          'SHARED_SOURCE_DATA',
        ),
      ),
    );
    expect(runtime.removal, isEmpty);
    expect(manager.installed.single.packageName, row.packageName);
  });

  test('宿主清理失败时保留安装和库快照，可再次卸载', () async {
    final MangaExtensionRow row = await installedFixture();
    runtime.failClear = true;
    await expectLater(
      manager.uninstallExtension(row, clearData: true),
      throwsStateError,
    );
    expect(runtime.removal, isNot(contains('uninstall')));
    expect(manager.installed.single.packageName, row.packageName);
    expect(
      await database.getMangaSourcePreferences(
        row.packageName,
        manager.sources.first.sourceId,
      ),
      hasLength(1),
    );
    runtime.failClear = false;
    await manager.uninstallExtension(row, clearData: true);
    expect(manager.installed, isEmpty);
  });

  // 复审：占用以前由调用方「先查 isExtensionBusy 再卸」，两步之间有 await；扩展页
  // 的卸载入口根本没占。现在由 uninstallExtension 自己原子地占，被占时什么都不动。
  test('卸载原子地占住扩展：正被安装 / 预览占着时抛 ExtensionBusyException，不碰运行时', () async {
    final File apk = await _fixtureApk(root, 'busy.apk', <int>[4, 5, 6]);
    runtime.inspection = _inspection(versionCode: 1, signer: 'AA:BB');
    final MihonInstallProposal proposal = await manager.prepareLocalInstall(
      apk.path,
    );
    await manager.commitInstall(proposal, trustSigner: true);
    final MangaExtensionRow row = manager.installed.single;

    expect(manager.tryBeginExtensionAction(row.packageName), isTrue);
    // 占用失败时不能走到运行时卸载。
    await expectLater(
      manager.uninstallExtension(row),
      throwsA(
        isA<ExtensionBusyException>().having(
          (ExtensionBusyException e) => e.id,
          'id',
          row.packageName,
        ),
      ),
    );
    expect(manager.installed.single.packageName, row.packageName);
    expect(manager.isExtensionBusy(row.packageName), isTrue);
    manager.endExtensionAction(row.packageName);
    expect(manager.isExtensionBusy(row.packageName), isFalse);
  });

  // 复审 nit：契约写「占用由宿主入口原子地拿」，但两步安装以前由调用方经
  // tryBeginExtensionAction 占。现在提案一产出就占着包名，commit（无论成败）/
  // discard 释放，与卸载同一语义；通用调用方照契约写不会漏占。
  test('安装提案占住包名：同包再拿提案抛 ExtensionBusyException，discard / commit 释放', () async {
    runtime.inspection = _inspection(versionCode: 1, signer: 'AA:BB');
    final MihonInstallProposal first = await manager.prepareLocalInstall(
      (await _fixtureApk(root, 'claim-a.apk', <int>[7, 7, 1])).path,
    );
    final String packageName = first.inspection.packageName;
    expect(manager.isExtensionBusy(packageName), isTrue);

    final File other = await _fixtureApk(root, 'claim-b.apk', <int>[7, 7, 2]);
    await expectLater(
      manager.prepareLocalInstall(other.path),
      throwsA(isA<ExtensionBusyException>()),
    );
    // 撞占用的那份已落地的包当场删掉，不留残骸。
    expect(
      Directory('${root.path}${Platform.pathSeparator}tmp')
          .listSync()
          .whereType<File>()
          .where((File f) => f.path != first.tempPath),
      isEmpty,
    );
    expect(manager.isExtensionBusy(packageName), isTrue);

    await manager.discardProposal(first);
    expect(manager.isExtensionBusy(packageName), isFalse);

    final MihonInstallProposal second = await manager.prepareLocalInstall(
      other.path,
    );
    expect(manager.isExtensionBusy(packageName), isTrue);
    // 签名没信任又不给 trustSigner：commit 失败，提案作废，照样释放。
    await expectLater(
      manager.commitInstall(second, trustSigner: false),
      throwsA(isA<MihonRuntimeException>()),
    );
    expect(manager.isExtensionBusy(packageName), isFalse);
    await manager.discardProposal(second);

    final MihonInstallProposal third = await manager.prepareLocalInstall(
      other.path,
    );
    await manager.commitInstall(third, trustSigner: true);
    expect(manager.isExtensionBusy(packageName), isFalse);
    expect(manager.installed.single.packageName, packageName);
  });

  // 第 3 轮复审：ops 拿到提案后、进入 commit / discard 之前解析参数抛了 400，提案
  // 就一直占着包名（之后安装 / 卸载全是 409，要重启）。现在提案只经作用域拿：
  // 作用域里抛什么，提案都会被结清——占用放掉、暂存包删掉。
  test('提案作用域：body 在 commit 之前抛出时提案被丢弃，占用放掉、暂存包删掉', () async {
    runtime.inspection = _inspection(versionCode: 1, signer: 'AA:BB');
    final File apk = await _fixtureApk(root, 'scope.apk', <int>[8, 8, 1]);
    MihonInstallProposal? seen;
    final StateError failure = StateError('trustSigner 不是布尔值');

    await expectLater(
      manager.withLocalInstallProposal(apk.path, (
        MihonInstallProposal proposal,
      ) async {
        seen = proposal;
        expect(
          manager.isExtensionBusy(proposal.inspection.packageName),
          isTrue,
        );
        throw failure;
      }),
      throwsA(same(failure)),
    );

    expect(manager.isExtensionBusy(seen!.inspection.packageName), isFalse);
    expect(File(seen!.tempPath).existsSync(), isFalse);
    expect(manager.installed, isEmpty);
  });

  test('提案作用域：commit 失败即结清（暂存包当场删），作用域收尾的丢弃是空操作', () async {
    runtime.inspection = _inspection(versionCode: 1, signer: 'AA:BB');
    final File apk = await _fixtureApk(root, 'scope-commit.apk', <int>[
      8,
      8,
      2,
    ]);
    MihonInstallProposal? seen;

    await expectLater(
      manager.withLocalInstallProposal(apk.path, (
        MihonInstallProposal proposal,
      ) async {
        seen = proposal;
        // 签名没信任又不给 trustSigner：commit 失败。
        await manager.commitInstall(proposal, trustSigner: false);
      }),
      throwsA(isA<MihonRuntimeException>()),
    );
    expect(manager.isExtensionBusy(seen!.inspection.packageName), isFalse);
    expect(File(seen!.tempPath).existsSync(), isFalse);

    // 已结清的提案上丢弃是空操作：同一份字节的新提案落在同一个暂存路径上，
    // 旧提案的丢弃不能把它删掉、也不能放掉它的占用。
    final MihonInstallProposal next = await manager.prepareLocalInstall(
      apk.path,
    );
    expect(next.tempPath, seen!.tempPath);
    await manager.discardProposal(seen!);
    expect(File(next.tempPath).existsSync(), isTrue);
    expect(manager.isExtensionBusy(next.inspection.packageName), isTrue);
    await manager.discardProposal(next);
    expect(manager.isExtensionBusy(next.inspection.packageName), isFalse);
  });

  test(
    'cold start restores an embedded repository catalogue without stale validators',
    () async {
      await database.upsertMangaExtensionStore(
        MangaExtensionStoresCompanion.insert(
          indexUrl: 'https://repo.example/index.json',
          name: 'Fixture repository',
          format: MihonStoreFormat.currentJson.name,
          signingKey: const Value<String?>('aabb'),
          etag: const Value<String?>('"stale-etag"'),
          lastModified: const Value<String?>('Wed, 29 Jul 2026 00:00:00 GMT'),
        ),
      );
      manager.dispose();

      bool sentConditionalValidator = false;
      final MockClient httpClient = MockClient((http.Request request) async {
        sentConditionalValidator =
            request.headers.containsKey(HttpHeaders.ifNoneMatchHeader) ||
            request.headers.containsKey(HttpHeaders.ifModifiedSinceHeader);
        if (sentConditionalValidator) {
          return http.Response('', HttpStatus.notModified);
        }
        return http.Response(
          jsonEncode(<String, Object?>{
            'name': 'Fixture repository',
            'badgeLabel': 'Fixture',
            'signingKey': 'aabb',
            'extensionList': <String, Object?>{
              'extensions': <Object?>[
                <String, Object?>{
                  'name': 'Restored extension',
                  'packageName': 'org.example.restored',
                  'resources': <String, Object?>{
                    'apkUrl': 'apk/restored.apk',
                    'iconUrl': 'icons/restored.png',
                  },
                  'extensionLib': '1.6',
                  'versionCode': 8,
                  'versionName': '1.6.8',
                  'contentWarning': 'CONTENT_WARNING_SAFE',
                  'sources': <Object?>[],
                },
              ],
            },
          }),
          HttpStatus.ok,
          headers: <String, String>{HttpHeaders.etagHeader: '"fresh-etag"'},
        );
      });
      manager = MihonManager(
        database: database,
        rootDirectory: root,
        runtime: runtime,
        storeClient: MihonExtensionStoreClient(client: httpClient),
      );

      await manager.initialise();

      expect(sentConditionalValidator, isFalse);
      expect(manager.available, hasLength(1));
      expect(manager.available.single.packageName, 'org.example.restored');
      expect(
        (await database.getMangaExtensionStores()).single.etag,
        '"fresh-etag"',
      );
    },
  );

  test('rejects downgrade and update signer discontinuity', () async {
    await _seedInstalled(database, versionCode: 5, signer: 'aabb');

    runtime.inspection = _inspection(versionCode: 4, signer: 'aabb');
    final File downgrade = await _fixtureApk(root, 'downgrade.apk', <int>[4]);
    await expectLater(
      manager.prepareLocalInstall(downgrade.path),
      throwsA(
        isA<MihonRuntimeException>().having(
          (MihonRuntimeException error) => error.code,
          'code',
          'DOWNGRADE_REJECTED',
        ),
      ),
    );

    runtime.inspection = _inspection(versionCode: 6, signer: 'ccdd');
    final File changedSigner = await _fixtureApk(root, 'changed.apk', <int>[6]);
    await expectLater(
      manager.prepareLocalInstall(changedSigner.path),
      throwsA(
        isA<MihonRuntimeException>().having(
          (MihonRuntimeException error) => error.code,
          'code',
          'SIGNATURE_CHANGED',
        ),
      ),
    );
  });

  test(
    'desktop load failure rolls back the previous extension atomically',
    () async {
      await _seedInstalled(database, versionCode: 5, signer: 'aabb');
      await database.trustMangaSigner(
        MangaTrustedSignersCompanion.insert(
          fingerprint: 'aabb',
          label: 'Fixture signer',
          origin: 'local',
          trustedAt: 1,
        ),
      );
      final Directory extensionDirectory = Directory(
        '${root.path}${Platform.pathSeparator}extensions',
      );
      final File installed = File(
        '${extensionDirectory.path}${Platform.pathSeparator}'
        'org.example.fixture.apk',
      );
      await installed.writeAsBytes(<int>[5], flush: true);
      runtime.inspection = _inspection(versionCode: 6, signer: 'aabb');
      runtime.failListSources = true;
      final File update = await _fixtureApk(root, 'update.apk', <int>[6]);
      final MihonInstallProposal proposal = await manager.prepareLocalInstall(
        update.path,
      );

      await expectLater(
        manager.commitInstall(proposal, trustSigner: false),
        throwsA(
          isA<MihonRuntimeException>().having(
            (MihonRuntimeException error) => error.code,
            'code',
            'LOAD_FAILED',
          ),
        ),
      );

      expect(await installed.readAsBytes(), <int>[5]);
      expect(
        (await database.getMangaExtension('org.example.fixture'))!.versionCode,
        5,
      );
    },
    skip: !(Platform.isWindows || Platform.isMacOS),
  );

  test('BUG-5449：源列表写不进去时扩展行一起回滚，库里不留「行已是新版、源还是旧版」', () async {
    await _seedInstalled(database, versionCode: 5, signer: 'aabb');
    await database.trustMangaSigner(
      MangaTrustedSignersCompanion.insert(
        fingerprint: 'aabb',
        label: 'Fixture signer',
        origin: 'local',
        trustedAt: 1,
      ),
    );
    final File installed = File(
      '${root.path}${Platform.pathSeparator}extensions'
      '${Platform.pathSeparator}org.example.fixture.apk',
    );
    await installed.parent.create(recursive: true);
    await installed.writeAsBytes(<int>[5], flush: true);
    runtime.inspection = _inspection(versionCode: 6, signer: 'aabb');
    // 同一扩展报出两个同 id 的源：写源列表撞主键，发生在扩展行 upsert 之后。
    runtime.duplicateSourceIds = true;
    final File update = await _fixtureApk(root, 'update.apk', <int>[6]);
    final MihonInstallProposal proposal = await manager.prepareLocalInstall(
      update.path,
    );

    await expectLater(
      manager.commitInstall(proposal, trustSigner: false),
      throwsA(anything),
    );

    expect(await installed.readAsBytes(), <int>[5]);
    expect(
      (await database.getMangaExtension('org.example.fixture'))!.versionCode,
      5,
    );
  }, skip: !(Platform.isWindows || Platform.isMacOS));

  // BUG-1709：`available` 是索引的内存快照，而快照里的 apkUrl 指向 GitHub release
  // 资产——上游只保留最近 7 个 release，旧 tag 连同资产一起删。进程在后台活几天再点
  // 安装，快照里每一条直链都指向已删除的 tag（`STORE_HTTP_404`）。安装必须以当次
  // 索引为准，而不是快照。
  test('store install downloads from a freshly resolved index', () async {
    await database.upsertMangaExtensionStore(
      MangaExtensionStoresCompanion.insert(
        indexUrl: 'https://repo.example/index.json',
        name: 'Fixture repository',
        format: MihonStoreFormat.currentJson.name,
        signingKey: const Value<String?>('aabb'),
      ),
    );
    manager.dispose();

    final List<String> requested = <String>[];
    final MockClient httpClient = MockClient((http.Request request) async {
      requested.add(request.url.toString());
      if (request.url.path.endsWith('/index.json')) {
        return http.Response(
          jsonEncode(<String, Object?>{
            'name': 'Fixture repository',
            'badgeLabel': 'Fixture',
            'signingKey': 'aabb',
            'extensionList': <String, Object?>{
              'extensions': <Object?>[
                <String, Object?>{
                  'name': 'Fixture extension',
                  'packageName': 'org.example.fixture',
                  'resources': <String, Object?>{
                    'apkUrl': 'apk/fresh.apk',
                    'iconUrl': 'icons/fixture.png',
                  },
                  'extensionLib': '1.6',
                  'versionCode': 9,
                  'versionName': '1.6.9',
                  'contentWarning': 'CONTENT_WARNING_SAFE',
                  'sources': <Object?>[],
                },
              ],
            },
          }),
          HttpStatus.ok,
        );
      }
      if (request.url.path.endsWith('/apk/fresh.apk')) {
        // ZIP 本地文件头魔数：下载器现在会拒收非 APK 的响应（公共镜像限流时
        // 回的 200 + HTML 错误页），fixture 也得是个合法归档。
        return http.Response.bytes(<int>[
          0x50,
          0x4b,
          0x03,
          0x04,
          9,
        ], HttpStatus.ok);
      }
      // 上游已经删掉的旧 release 资产。
      return http.Response('', HttpStatus.notFound);
    });
    manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: runtime,
      storeClient: MihonExtensionStoreClient(client: httpClient),
    );
    await manager.initialise();
    runtime.inspection = _inspection(versionCode: 9, signer: 'aabb');

    // 几天前那份快照：直链指向已被删除的 tag，版本号也停在旧值。
    const MihonAvailableExtension stale = MihonAvailableExtension(
      storeUrl: 'https://repo.example/index.json',
      name: 'Fixture extension',
      packageName: 'org.example.fixture',
      apkUrl: 'https://repo.example/apk/deleted-release.apk',
      iconUrl: 'https://repo.example/icons/fixture.png',
      libVersion: '1.6',
      extensionVersionCode: 8,
      versionName: '1.6.8',
      language: 'en',
      contentWarning: 1,
      sources: <MihonAvailableSource>[],
    );

    final MihonInstallProposal proposal = await manager.prepareStoreInstall(
      stale,
    );

    expect(
      requested,
      isNot(contains('https://repo.example/apk/deleted-release.apk')),
    );
    expect(requested, contains('https://repo.example/apk/fresh.apk'));
    expect(proposal.expected!.apkUrl, 'https://repo.example/apk/fresh.apk');
    expect(proposal.expected!.extensionVersionCode, 9);
  });

  // BUG-1996：keiyoushi 的真实形状（2026-09-01 直连 `repo/index.pb` 实测，gzip 解压
  // 688322 字节 + protobuf raw decode）——索引 field 5 与 APK manifest 的
  // android:versionCode **是同一个量**，逐字相同：SamuraiScan 两侧都是 104069、
  // Manga Mura 两侧都是 104005，versionName 分别是 '1.4.69' / '1.4.5'。上游
  // `ExtensionPlugin.kt` 把同一个 `androidVersionCodeProvider` 同时喂给 APK output
  // 与索引元数据，构造上不可能分叉。
  //
  // ⚠️ 本文档/注释第一版声称「索引是裸的 69、APK 是 104069、两侧不同尺度」——那是
  // **臆测，已被上面的实测证伪**，别再照它推理（见 docs/bugs/BUG-1996-*.md）。
  //
  // 这条用例真正锁的是**编码**而不是尺度：`index.json` 是 protobuf-JSON，int64 按
  // 规范编成**字符串**（`"versionCode": "104069"`），裸 `as num?` 会当场抛 TypeError
  // 把整份仓库索引炸掉。旧 fixture 用裸数字造索引，结构上测不到这条。
  test('BUG-1996: index.json encodes int64 versionCode as a STRING; it parses '
      'and matches the APK versionCode exactly', () async {
    await database.upsertMangaExtensionStore(
      MangaExtensionStoresCompanion.insert(
        indexUrl: 'https://repo.example/index.json',
        name: 'Fixture repository',
        format: MihonStoreFormat.currentJson.name,
        signingKey: const Value<String?>('aabb'),
      ),
    );
    manager.dispose();

    final MockClient httpClient = MockClient((http.Request request) async {
      if (request.url.path.endsWith('/index.json')) {
        return http.Response(
          jsonEncode(<String, Object?>{
            'name': 'Fixture repository',
            'badgeLabel': 'Fixture',
            'signingKey': 'aabb',
            'extensionList': <String, Object?>{
              'extensions': <Object?>[
                <String, Object?>{
                  'name': 'Fixture extension',
                  'packageName': 'org.example.fixture',
                  'resources': <String, Object?>{
                    'apkUrl': 'apk/fresh.apk',
                    'iconUrl': 'icons/fixture.png',
                  },
                  'extensionLib': '1.4',
                  // 索引侧：**字符串**编码的 int64（protobuf-JSON 规范），
                  // 值与下面 APK 的 android:versionCode 完全相同。
                  'versionCode': '104069',
                  'versionName': '1.4.69',
                  'contentWarning': 'CONTENT_WARNING_SAFE',
                  'sources': <Object?>[],
                },
              ],
            },
          }),
          HttpStatus.ok,
        );
      }
      if (request.url.path.endsWith('/apk/fresh.apk')) {
        return http.Response.bytes(<int>[
          0x50,
          0x4b,
          0x03,
          0x04,
          69,
        ], HttpStatus.ok);
      }
      return http.Response('', HttpStatus.notFound);
    });
    manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: runtime,
      storeClient: MihonExtensionStoreClient(client: httpClient),
    );
    await manager.initialise();
    // APK 侧：android:versionCode，与索引同值（不是「另一个尺度」）。
    runtime.inspection = _inspection(
      versionCode: 104069,
      signer: 'aabb',
      versionName: '1.4.69',
      libVersion: '1.4',
    );

    final MihonAvailableExtension available = MihonAvailableExtension(
      storeUrl: 'https://repo.example/index.json',
      name: 'Fixture extension',
      packageName: 'org.example.fixture',
      apkUrl: 'https://repo.example/apk/fresh.apk',
      iconUrl: 'https://repo.example/icons/fixture.png',
      libVersion: '1.4',
      extensionVersionCode: 104069,
      versionName: '1.4.69',
      language: 'en',
      contentWarning: 1,
      sources: const <MihonAvailableSource>[],
    );

    // 修复前：`json['versionCode'] as num?` 对字符串抛 TypeError，索引解析整个失败。
    final MihonInstallProposal proposal = await manager.prepareStoreInstall(
      available,
    );

    expect(
      proposal.expected!.extensionVersionCode,
      104069,
      reason: '字符串编码的 int64 必须解析成数，裸 as num? 会抛 TypeError',
    );
    expect(
      proposal.inspection.apkVersionCode,
      proposal.expected!.extensionVersionCode,
      reason: '索引与 APK 的 versionCode 是同一个量，身份门比的就是它',
    );
    expect(proposal.inspection.versionName, proposal.expected!.versionName);
  });

  // 身份门补上 versionName 之后（versionCode 判据**保留**，不是放宽），必须证明新加
  // 的那一条真的会拒：versionCode 两侧同为 104070、只有 versionName 不同仍要拒，且
  // 异常 message 要带上两侧实际值（这条 bug 暴露的真缺口是可诊断性）。
  test('BUG-1996: a mismatched versionName is still rejected', () async {
    await database.upsertMangaExtensionStore(
      MangaExtensionStoresCompanion.insert(
        indexUrl: 'https://repo.example/index.json',
        name: 'Fixture repository',
        format: MihonStoreFormat.currentJson.name,
        signingKey: const Value<String?>('aabb'),
      ),
    );
    manager.dispose();

    final MockClient httpClient = MockClient((http.Request request) async {
      if (request.url.path.endsWith('/index.json')) {
        return http.Response(
          jsonEncode(<String, Object?>{
            'name': 'Fixture repository',
            'badgeLabel': 'Fixture',
            'signingKey': 'aabb',
            'extensionList': <String, Object?>{
              'extensions': <Object?>[
                <String, Object?>{
                  'name': 'Fixture extension',
                  'packageName': 'org.example.fixture',
                  'resources': <String, Object?>{
                    'apkUrl': 'apk/fresh.apk',
                    'iconUrl': 'icons/fixture.png',
                  },
                  'extensionLib': '1.4',
                  'versionCode': '104070',
                  'versionName': '1.4.69',
                  'contentWarning': 'CONTENT_WARNING_SAFE',
                  'sources': <Object?>[],
                },
              ],
            },
          }),
          HttpStatus.ok,
        );
      }
      if (request.url.path.endsWith('/apk/fresh.apk')) {
        return http.Response.bytes(<int>[
          0x50,
          0x4b,
          0x03,
          0x04,
          70,
        ], HttpStatus.ok);
      }
      return http.Response('', HttpStatus.notFound);
    });
    manager = MihonManager(
      database: database,
      rootDirectory: root,
      runtime: runtime,
      storeClient: MihonExtensionStoreClient(client: httpClient),
    );
    await manager.initialise();
    // 索引说 1.4.69，APK 却是 1.4.70：不是我点的那一个。
    runtime.inspection = _inspection(
      versionCode: 104070,
      signer: 'aabb',
      versionName: '1.4.70',
      libVersion: '1.4',
    );

    final MihonAvailableExtension available = MihonAvailableExtension(
      storeUrl: 'https://repo.example/index.json',
      name: 'Fixture extension',
      packageName: 'org.example.fixture',
      apkUrl: 'https://repo.example/apk/fresh.apk',
      iconUrl: 'https://repo.example/icons/fixture.png',
      libVersion: '1.4',
      // versionCode 与 APK 侧**相同**（104070），只有 versionName 不同：
      // 证明 versionName 这条判据独立生效，不是被 versionCode 顺带拦下的。
      extensionVersionCode: 104070,
      versionName: '1.4.69',
      language: 'en',
      contentWarning: 1,
      sources: const <MihonAvailableSource>[],
    );

    await expectLater(
      manager.prepareStoreInstall(available),
      throwsA(
        isA<MihonRuntimeException>()
            .having(
              (MihonRuntimeException e) => e.code,
              'code',
              'METADATA_MISMATCH',
            )
            .having(
              (MihonRuntimeException e) => e.message,
              'message',
              allOf(contains('1.4.69'), contains('1.4.70')),
            ),
      ),
      reason: '异常必须带上两侧实际值，否则下一份用户报告依然不可诊断',
    );
  });

  group('installMany', () {
    late List<String> requested;
    late MockClient httpClient;
    late int apkInFlight;
    late int maxApkInFlight;

    Future<void> useBulkRepository({
      int count = 3,
      Set<String> brokenApks = const <String>{},
      Duration apkLatency = Duration.zero,
    }) async {
      await database.upsertMangaExtensionStore(
        MangaExtensionStoresCompanion.insert(
          indexUrl: 'https://repo.example/index.json',
          name: 'Fixture repository',
          format: MihonStoreFormat.currentJson.name,
          signingKey: const Value<String?>('aabb'),
        ),
      );
      manager.dispose();
      requested = <String>[];
      apkInFlight = 0;
      maxApkInFlight = 0;
      httpClient = MockClient((http.Request request) async {
        requested.add(request.url.toString());
        if (request.url.path.endsWith('/index.json')) {
          return http.Response(_bulkIndexJson(count), HttpStatus.ok);
        }
        for (final String broken in brokenApks) {
          if (request.url.path.endsWith(broken)) {
            return http.Response('', HttpStatus.notFound);
          }
        }
        final RegExp apkPattern = RegExp(r'/apk/bulk(\d+)\.apk$');
        final RegExpMatch? match = apkPattern.firstMatch(request.url.path);
        if (match != null) {
          final int index = int.parse(match.group(1)!);
          // 量同时在下的条数：让每条下载真的「在途」一小段时间，串行实现
          // 的峰值就是 1。
          apkInFlight++;
          if (apkInFlight > maxApkInFlight) maxApkInFlight = apkInFlight;
          await Future<void>.delayed(apkLatency);
          apkInFlight--;
          // 每条的字节都不同：内容相同会算出同一个 sha，整批共用一个
          // `extension-<sha>.apk.part`，测的就不是批量了。末字节就是序号，
          // inspect 的 fake 靠它还原身份（下载是并发的，不能靠「刚下的是哪条」）。
          return http.Response.bytes(<int>[
            0x50,
            0x4b,
            0x03,
            0x04,
            index,
          ], HttpStatus.ok);
        }
        return http.Response('', HttpStatus.notFound);
      });
      manager = MihonManager(
        database: database,
        rootDirectory: root,
        runtime: runtime,
        storeClient: MihonExtensionStoreClient(client: httpClient),
      );
      await manager.initialise();
      runtime.inspectionResolver = (String apkPath) {
        final int index = File(apkPath).readAsBytesSync().last;
        return MihonExtensionInspection(
          packageName: 'org.example.bulk$index',
          name: 'Bulk $index',
          apkVersionCode: 9,
          versionName: '1.6.9',
          libVersion: '1.6',
          signerSha256: 'aabb',
          sourceClasses: const <String>['FixtureSource'],
        );
      };
    }

    test('每个仓库只解析一次索引，整批只让 runtime 失效一次', () async {
      await useBulkRepository(count: 3);
      // 索引在 initialise 的 _refreshStores 里已经拉过一次，只数安装期间的。
      final int before = requested
          .where((String url) => url.endsWith('/index.json'))
          .length;

      final ExtensionBulkReport report = await manager.installMany(
        <MihonAvailableExtension>[
          _bulkSnapshot(0),
          _bulkSnapshot(1),
          _bulkSnapshot(2),
        ],
        trustSigner: true,
      );

      expect(report.installed, hasLength(3));
      expect(report.failed, isEmpty);
      // 逐条安装会重解析 3 次（每条一次）；批量只准多解析 1 次。
      expect(
        requested.where((String url) => url.endsWith('/index.json')).length -
            before,
        1,
      );
      // 桌面端每次失效都要重启 Java sidecar：整批只准重启一次。
      expect(runtime.invalidatedBatches, hasLength(1));
      expect(runtime.invalidatedBatches.single, <String>[
        'org.example.bulk0',
        'org.example.bulk1',
        'org.example.bulk2',
      ]);
      expect(
        (await database.getMangaExtensions())
            .map((MangaExtensionRow row) => row.packageName)
            .toList()
          ..sort(),
        <String>['org.example.bulk0', 'org.example.bulk1', 'org.example.bulk2'],
      );
    });

    test('已经装过的跳过，不当成升级重装', () async {
      await useBulkRepository(count: 2);
      await manager.installMany(<MihonAvailableExtension>[
        _bulkSnapshot(0),
      ], trustSigner: true);
      runtime.invalidatedBatches.clear();

      final ExtensionBulkReport report = await manager.installMany(
        <MihonAvailableExtension>[_bulkSnapshot(0), _bulkSnapshot(1)],
        trustSigner: true,
      );

      expect(report.skipped, <String>['org.example.bulk0']);
      expect(report.installed, <String>['org.example.bulk1']);
    });

    test('upgrade 模式（一键更新，BUG-2481）：只动已装且仓库更新的，没装的跳过，整批一次失效', () async {
      await useBulkRepository(count: 3);
      // bulk0 已装旧版（versionCode 1 < 仓库的 9）→ 该更新；bulk1 已装同版 → 跳；
      // bulk2 没装 → 升级模式下也跳（升级不顺手首装）。
      for (final (int index, int versionCode) in <(int, int)>[(0, 1), (1, 9)]) {
        await database.upsertMangaExtension(
          MangaExtensionsCompanion.insert(
            packageName: 'org.example.bulk$index',
            name: 'Bulk $index',
            versionCode: versionCode,
            versionName: '1.6.$versionCode',
            libVersion: '1.6',
            language: 'ja',
            apkPath: 'extensions/org.example.bulk$index.apk',
            apkSha256: 'old$index',
            signerSha256: 'aabb',
            installedAt: 1,
          ),
        );
      }
      // 已装扩展的签名在当初安装时就信任过了；一键更新不再顺手信任新签名。
      await database.trustMangaSigner(
        MangaTrustedSignersCompanion.insert(
          fingerprint: 'aabb',
          label: 'Bulk',
          origin: 'https://repo.example/index.json',
          trustedAt: 1,
        ),
      );
      await manager.reload();
      runtime.invalidatedBatches.clear();

      final ExtensionBulkReport report = await manager.installMany(
        <MihonAvailableExtension>[
          _bulkSnapshot(0),
          _bulkSnapshot(1),
          _bulkSnapshot(2),
        ],
        trustSigner: false,
        upgrade: true,
      );
      expect(report.failed, isEmpty, reason: '${report.failed}');

      expect(report.installed, <String>['org.example.bulk0']);
      expect(report.skipped, <String>[
        'org.example.bulk1',
        'org.example.bulk2',
      ]);
      expect(report.failed, isEmpty);
      expect(runtime.invalidatedBatches, hasLength(1));
      expect(runtime.invalidatedBatches.single, <String>['org.example.bulk0']);
      final MangaExtensionRow updated = (await database.getMangaExtensions())
          .firstWhere(
            (MangaExtensionRow row) => row.packageName == 'org.example.bulk0',
          );
      expect(updated.versionCode, 9);
    });

    test(
      '后台自动更新口径（upgrade + trustSigner:false）：同签名装上，换签名进 failed 且带 SIGNATURE_CHANGED 码',
      () async {
        await useBulkRepository(count: 2);
        // bulk0 已装旧版、签名与仓库一致 → 该装上；bulk1 已装旧版但当初的签名是
        // ccdd，仓库新版换成了 aabb → 必须失败，旧版原样保留。
        for (final (int index, String signer) in <(int, String)>[
          (0, 'aabb'),
          (1, 'ccdd'),
        ]) {
          await database.upsertMangaExtension(
            MangaExtensionsCompanion.insert(
              packageName: 'org.example.bulk$index',
              name: 'Bulk $index',
              versionCode: 1,
              versionName: '1.6.1',
              libVersion: '1.6',
              language: 'ja',
              apkPath: 'extensions/org.example.bulk$index.apk',
              apkSha256: 'old$index',
              signerSha256: signer,
              installedAt: 1,
            ),
          );
        }
        for (final String fingerprint in <String>['aabb', 'ccdd']) {
          await database.trustMangaSigner(
            MangaTrustedSignersCompanion.insert(
              fingerprint: fingerprint,
              label: 'Bulk',
              origin: 'https://repo.example/index.json',
              trustedAt: 1,
            ),
          );
        }
        await manager.reload();
        runtime.invalidatedBatches.clear();

        final ExtensionBulkReport report = await manager.installMany(
          <MihonAvailableExtension>[_bulkSnapshot(0), _bulkSnapshot(1)],
          trustSigner: false,
          upgrade: true,
        );

        expect(report.installed, <String>['org.example.bulk0']);
        expect(report.failed.keys, <String>['org.example.bulk1']);
        expect(report.failureCodes, <String, String>{
          'org.example.bulk1': 'SIGNATURE_CHANGED',
        });
        expect(runtime.invalidatedBatches.single, <String>[
          'org.example.bulk0',
        ]);
        final Map<String, MangaExtensionRow> rows = <String, MangaExtensionRow>{
          for (final MangaExtensionRow row
              in await database.getMangaExtensions())
            row.packageName: row,
        };
        expect(rows['org.example.bulk0']!.versionCode, 9);
        expect(
          rows['org.example.bulk1']!.versionCode,
          1,
          reason: '换了签名的那条不能被后台装上',
        );
        expect(rows['org.example.bulk1']!.signerSha256, 'ccdd');
      },
    );

    test('单条失败不中断整批，失败原因逐条留在报告里', () async {
      await useBulkRepository(count: 3, brokenApks: <String>{'/apk/bulk1.apk'});

      final ExtensionBulkReport report = await manager.installMany(
        <MihonAvailableExtension>[
          _bulkSnapshot(0),
          _bulkSnapshot(1),
          _bulkSnapshot(2),
        ],
        trustSigner: true,
      );

      expect(report.installed, <String>[
        'org.example.bulk0',
        'org.example.bulk2',
      ]);
      expect(report.failed.keys, <String>['org.example.bulk1']);
      expect(report.failed['org.example.bulk1'], contains('404'));
      // 失败那条的 staged APK 当场删掉，不留到下次启动才清。
      final Directory tmp = Directory('${root.path}/tmp');
      final List<FileSystemEntity> staged = tmp.existsSync()
          ? tmp
                .listSync()
                .where(
                  (FileSystemEntity entity) =>
                      entity.path.endsWith('.apk.part'),
                )
                .toList()
          : <FileSystemEntity>[];
      expect(staged, isEmpty);
    });

    test('取消之后不再开始新的安装', () async {
      await useBulkRepository(count: 3);
      int seen = 0;

      final ExtensionBulkReport report = await manager.installMany(
        <MihonAvailableExtension>[
          _bulkSnapshot(0),
          _bulkSnapshot(1),
          _bulkSnapshot(2),
        ],
        trustSigner: true,
        onProgress: (int done, int total, MihonAvailableExtension current) {
          seen++;
        },
        // 第一条报完进度就取消：第二条根本不该开始。
        isCancelled: () => seen >= 1,
      );

      expect(seen, 1);
      expect(report.installed, <String>['org.example.bulk0']);
      expect(report.attempted, 1);
      // 并发窗口里已经开下的 bulk1 / bulk2 被丢弃：不装、互斥放掉、不留残骸。
      expect(
        (await database.getMangaExtensions())
            .map((MangaExtensionRow row) => row.packageName)
            .toList(),
        <String>['org.example.bulk0'],
      );
      for (int index = 0; index < 3; index++) {
        expect(
          manager.isExtensionBusy('org.example.bulk$index'),
          isFalse,
          reason: 'bulk$index 的互斥必须在 installMany 返回前放掉',
        );
      }
      final Directory tmp = Directory('${root.path}/tmp');
      expect(
        tmp.existsSync()
            ? tmp
                  .listSync()
                  .where((FileSystemEntity e) => e.path.endsWith('.apk.part'))
                  .toList()
            : <FileSystemEntity>[],
        isEmpty,
      );
    });

    test('APK 有限并发下载：同时在下的不超过上限，安装仍按请求顺序串行', () async {
      await useBulkRepository(
        count: 7,
        apkLatency: const Duration(milliseconds: 30),
      );
      final List<String> progressOrder = <String>[];

      final ExtensionBulkReport report = await manager.installMany(
        <MihonAvailableExtension>[
          for (int index = 0; index < 7; index++) _bulkSnapshot(index),
        ],
        trustSigner: true,
        onProgress: (int done, int total, MihonAvailableExtension current) =>
            progressOrder.add(current.packageName),
      );

      expect(report.failed, isEmpty, reason: '${report.failed}');
      final List<String> expected = <String>[
        for (int index = 0; index < 7; index++) 'org.example.bulk$index',
      ];
      expect(report.installed, expected);
      expect(progressOrder, expected);
      expect(
        maxApkInFlight,
        mihonBulkDownloadConcurrency,
        reason: '逐个串行下载时峰值是 1；并发窗口必须真的打满、且不越界',
      );
      expect(runtime.invalidatedBatches, <List<String>>[expected]);
      for (int index = 0; index < 7; index++) {
        expect(manager.isExtensionBusy('org.example.bulk$index'), isFalse);
      }
    });
  });

  test(
    'store install reports an extension pulled from the repository',
    () async {
      await database.upsertMangaExtensionStore(
        MangaExtensionStoresCompanion.insert(
          indexUrl: 'https://repo.example/index.json',
          name: 'Fixture repository',
          format: MihonStoreFormat.currentJson.name,
          signingKey: const Value<String?>('aabb'),
        ),
      );
      manager.dispose();

      final MockClient httpClient = MockClient((http.Request request) async {
        if (request.url.path.endsWith('/index.json')) {
          return http.Response(
            jsonEncode(<String, Object?>{
              'name': 'Fixture repository',
              'badgeLabel': 'Fixture',
              'signingKey': 'aabb',
              'extensionList': <String, Object?>{'extensions': <Object?>[]},
            }),
            HttpStatus.ok,
          );
        }
        return http.Response('', HttpStatus.notFound);
      });
      manager = MihonManager(
        database: database,
        rootDirectory: root,
        runtime: runtime,
        storeClient: MihonExtensionStoreClient(client: httpClient),
      );
      await manager.initialise();

      const MihonAvailableExtension stale = MihonAvailableExtension(
        storeUrl: 'https://repo.example/index.json',
        name: 'Fixture extension',
        packageName: 'org.example.fixture',
        apkUrl: 'https://repo.example/apk/deleted-release.apk',
        iconUrl: 'https://repo.example/icons/fixture.png',
        libVersion: '1.6',
        extensionVersionCode: 8,
        versionName: '1.6.8',
        language: 'en',
        contentWarning: 1,
        sources: <MihonAvailableSource>[],
      );

      await expectLater(
        manager.prepareStoreInstall(stale),
        throwsA(
          isA<MihonRuntimeException>().having(
            (MihonRuntimeException error) => error.code,
            'code',
            'EXTENSION_GONE',
          ),
        ),
      );
    },
  );
}

Future<File> _fixtureApk(Directory root, String name, List<int> bytes) async {
  final File file = File('${root.path}${Platform.pathSeparator}$name');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

/// [versionCode] 是 **APK 尺度**（`android:versionCode`）。
///
/// [versionName] 可单独指定：真实的 keiyoushi APK 里 versionCode 带 libVersion
/// 前缀（`104069`）而 versionName 不带（`1.4.69`），两者**不是**一个数的两种写法。
/// 默认值仍按旧的「同源」形状，只为不动既有用例；BUG-1996 的用例必须显式传两个。
MihonExtensionInspection _inspection({
  required int versionCode,
  required String signer,
  String? versionName,
  String libVersion = '1.6',
}) => MihonExtensionInspection(
  packageName: 'org.example.fixture',
  name: 'Fixture extension',
  apkVersionCode: versionCode,
  versionName: versionName ?? '1.6.$versionCode',
  libVersion: libVersion,
  signerSha256: signer,
  sourceClasses: const <String>['FixtureSource'],
);

Future<void> _seedInstalled(
  FushiDatabase database, {
  required int versionCode,
  required String signer,
}) => database.upsertMangaExtension(
  MangaExtensionsCompanion.insert(
    packageName: 'org.example.fixture',
    name: 'Fixture extension',
    versionCode: versionCode,
    versionName: '1.6.$versionCode',
    libVersion: '1.6',
    language: 'en',
    apkPath: 'extensions/org.example.fixture.apk',
    apkSha256: 'old',
    signerSha256: signer,
    installedAt: 1,
  ),
);

/// 批量安装用的仓库索引：`count` 个扩展，包名 `org.example.bulk<N>`。
String _bulkIndexJson(int count) => jsonEncode(<String, Object?>{
  'name': 'Fixture repository',
  'badgeLabel': 'Fixture',
  'signingKey': 'aabb',
  'extensionList': <String, Object?>{
    'extensions': <Object?>[
      for (int index = 0; index < count; index++)
        <String, Object?>{
          'name': 'Bulk $index',
          'packageName': 'org.example.bulk$index',
          'resources': <String, Object?>{
            'apkUrl': 'apk/bulk$index.apk',
            'iconUrl': 'icons/bulk$index.png',
          },
          'extensionLib': '1.6',
          'versionCode': 9,
          'versionName': '1.6.9',
          'contentWarning': 'CONTENT_WARNING_SAFE',
          'sources': <Object?>[],
        },
    ],
  },
});

MihonAvailableExtension _bulkSnapshot(int index) => MihonAvailableExtension(
  storeUrl: 'https://repo.example/index.json',
  name: 'Bulk $index',
  packageName: 'org.example.bulk$index',
  apkUrl: 'https://repo.example/apk/bulk$index.apk',
  iconUrl: 'https://repo.example/icons/bulk$index.png',
  libVersion: '1.6',
  extensionVersionCode: 9,
  versionName: '1.6.9',
  language: 'ja',
  contentWarning: 0,
  sources: const <MihonAvailableSource>[],
);

class _InstallRuntime extends Fake implements MihonRuntime {
  MihonExtensionInspection inspection = _inspection(
    versionCode: 1,
    signer: 'aabb',
  );
  bool failListSources = false;
  bool duplicateSourceIds = false;
  bool twoSources = false;
  bool failClear = false;
  final List<String> removal = <String>[];

  @override
  Future<void> clearSourceData(
    MihonExtensionRef extension,
    MihonSource source,
  ) async {
    removal.add(source.id);
    if (failClear) throw StateError('failed to clear');
  }

  @override
  Future<void> uninstallPrivateExtension(String packageName) async {
    removal.add('uninstall');
  }

  /// 批量安装要给不同扩展返回不同的 inspection（元数据三全等是逐个校验的），
  /// 单条用例仍用固定的 [inspection]。
  MihonExtensionInspection Function(String apkPath)? inspectionResolver;

  @override
  Future<MihonExtensionInspection> inspectExtension(String apkPath) async =>
      inspectionResolver?.call(apkPath) ?? inspection;

  @override
  Future<String> installPrivateExtension(String apkPath) async => apkPath;

  @override
  Future<List<MihonSource>> listSources(
    MihonExtensionRef extension, {
    List<MihonPreference> preferences = const <MihonPreference>[],
  }) async {
    if (failListSources) {
      throw const MihonRuntimeException('LOAD_FAILED', 'Fixture load failed');
    }
    return <MihonSource>[
      MihonSource(
        extensionPackage: extension.packageName,
        id: '9223372036854775807',
        name: 'Fixture source',
        language: 'en',
        baseUrl: 'https://source.example',
      ),
      if (twoSources)
        MihonSource(
          extensionPackage: extension.packageName,
          id: '42',
          name: 'Second',
          language: 'en',
          baseUrl: 'https://second.example',
        ),
      if (duplicateSourceIds)
        MihonSource(
          extensionPackage: extension.packageName,
          id: '9223372036854775807',
          name: 'Duplicate source',
          language: 'en',
          baseUrl: 'https://source.example',
        ),
    ];
  }

  final List<String> invalidatedPackages = <String>[];
  final List<List<String>> invalidatedBatches = <List<String>>[];

  @override
  Future<void> invalidateExtension(String packageName) async {
    invalidatedPackages.add(packageName);
  }

  @override
  Future<void> invalidateExtensions(Iterable<String> packageNames) async {
    invalidatedBatches.add(packageNames.toList(growable: false));
    invalidatedPackages.addAll(packageNames);
  }

  @override
  Future<void> dispose() async {}
}
