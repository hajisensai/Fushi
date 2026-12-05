import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/manga/mihon/mihon_extension_store_client.dart';
import 'package:fushi/src/media/manga/mihon/mihon_extension_updates.dart';
import 'package:fushi/src/media/manga/mihon/mihon_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/online/host/online_host_usage.dart';
import 'package:fushi/src/media/online/host/online_source_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/updates/update_check_scheduler.dart';
import 'package:fushi/src/updates/update_feed_service.dart';
import 'package:fushi/src/updates/update_probes.dart';
import 'package:fushi_engine/updates/update_feed_kind.dart';

/// 扩展后台检查 + 后台自动更新（反馈 tp0HM4UhRg）：真 in-memory DB + 真
/// `UpdateFeedService`，安装动作换成可编排的假实现（真实 `installMany` 的签名门
/// 由 `mihon_manager_install_test.dart` 覆盖）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FushiDatabase db;
  late PreferencesRepository prefs;
  late UpdateFeedService feed;
  late List<List<String>> installCalls;

  setUp(() async {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    feed = UpdateFeedService(database: db, prefs: prefs);
    installCalls = <List<String>>[];
  });

  tearDown(() => db.close());

  final List<MangaExtensionRow> installed = <MangaExtensionRow>[
    _installedRow('org.example.same'),
    _installedRow('org.example.resigned'),
  ];
  final List<MihonAvailableExtension> available = <MihonAvailableExtension>[
    _available('org.example.same'),
    _available('org.example.resigned'),
  ];

  /// 假安装：same 装上，resigned 以「换了签名」失败——与真 `installMany` 在
  /// `upgrade: true, trustSigner: false` 下的结局一致。
  Future<ExtensionBulkReport> fakeInstall(
    Set<String> targets,
    bool Function() isCancelled,
  ) async {
    installCalls.add(targets.toList());
    final Set<String> asked = targets;
    return ExtensionBulkReport(
      installed: <String>[
        if (asked.contains('org.example.same')) 'org.example.same',
      ],
      skipped: const <String>[],
      failed: <String, String>{
        if (asked.contains('org.example.resigned'))
          'org.example.resigned':
              'MihonRuntimeException(SIGNATURE_CHANGED): Extension update '
              'signer does not match the installed version',
      },
      failureCodes: <String, String>{
        if (asked.contains('org.example.resigned'))
          'org.example.resigned': 'SIGNATURE_CHANGED',
      },
    );
  }

  Future<int> probe({
    ExtensionAutoUpdater? autoUpdate,
    UpdateFeedKind kind = UpdateFeedKind.mangaExtension,
  }) => runExtensionUpdateProbe<MihonAvailableExtension, MangaExtensionRow>(
    feed: feed,
    host: _FakeHost(kind, <ExtensionCatalogEntry<MihonAvailableExtension>>[
      for (final MihonExtensionUpdate update in mihonExtensionUpdates(
        available: available,
        installed: installed,
      ))
        mihonCatalogEntry(update.available),
    ]),
    autoUpdate: autoUpdate,
  );

  Future<Map<String, UpdateFeedEntryRow>> entriesById() async =>
      <String, UpdateFeedEntryRow>{
        for (final UpdateFeedEntryRow row in await feed.entries())
          row.entryId: row,
      };

  String availableId(
    String pkg, [
    UpdateFeedKind kind = UpdateFeedKind.mangaExtension,
  ]) => updateFeedEntryId(
    kind,
    extensionTargetKey(extensionId: pkg, versionKey: '9'),
  );
  String outcomeId(String pkg, ExtensionAutoUpdateOutcome outcome) =>
      updateFeedEntryId(
        UpdateFeedKind.mangaExtension,
        extensionAutoUpdateTargetKey(
          extensionId: pkg,
          versionKey: '9',
          outcome: outcome,
        ),
      );

  test('自动更新关着（autoUpdate = null）：不装，只投递「有新版」', () async {
    expect(await probe(), 2);
    expect(installCalls, isEmpty);
    final Map<String, UpdateFeedEntryRow> rows = await entriesById();
    expect(rows.keys.toSet(), <String>{
      availableId('org.example.same'),
      availableId('org.example.resigned'),
    });
  });

  test('开着且空闲：同签名的装上并留「已自动更新」记录，换签名的进「需手动处理」', () async {
    await probe(
      autoUpdate: ExtensionAutoUpdater(
        isIdle: () => true,
        install: fakeInstall,
      ),
    );

    expect(installCalls, <List<String>>[
      <String>['org.example.same', 'org.example.resigned'],
    ]);
    final Map<String, UpdateFeedEntryRow> rows = await entriesById();
    final UpdateFeedEntryRow done =
        rows[outcomeId(
          'org.example.same',
          ExtensionAutoUpdateOutcome.installed,
        )]!;
    expect(jsonDecode(done.detailJson!)['autoUpdate'], 'installed');
    final UpdateFeedEntryRow failed =
        rows[outcomeId(
          'org.example.resigned',
          ExtensionAutoUpdateOutcome.failed,
        )]!;
    final Map<String, Object?> detail =
        (jsonDecode(failed.detailJson!) as Map<Object?, Object?>)
            .cast<String, Object?>();
    expect(detail['autoUpdate'], 'failed');
    expect(detail['reasonCode'], 'SIGNATURE_CHANGED');
    expect(detail['manual'], isTrue);
    expect(failed.seenAt, isNull, reason: '需手动处理的条目必须是未读，用户才看得到');
  });

  test('结果条目取代先前投递过的「有新版」：那条被标已读', () async {
    await probe(); // 自动更新关着时先投递过「有新版」
    await probe(
      autoUpdate: ExtensionAutoUpdater(
        isIdle: () => true,
        install: fakeInstall,
      ),
    );
    final Map<String, UpdateFeedEntryRow> rows = await entriesById();
    expect(rows[availableId('org.example.same')]!.seenAt, isNotNull);
    expect(rows[availableId('org.example.resigned')]!.seenAt, isNotNull);
  });

  test('正在使用在线源（不空闲）：一个都不装，照旧投递「有新版」', () async {
    await probe(
      autoUpdate: ExtensionAutoUpdater(
        isIdle: () => false,
        install: fakeInstall,
      ),
    );
    expect(installCalls, isEmpty);
    final Map<String, UpdateFeedEntryRow> rows = await entriesById();
    expect(rows.keys.toSet(), <String>{
      availableId('org.example.same'),
      availableId('org.example.resigned'),
    });
  });

  test('「在用」按运行时登记：取过小说宿主后小说插件自动更新推迟，漫画扩展照装', () async {
    // 复审 high：以前「在用」是只有 Mihon getter 会写的全局布尔，只读在线小说时
    // 周期探针照样把正在用的 LNReader 插件卸掉重装。
    final OnlineHostUsage usage = OnlineHostUsage();
    ExtensionAutoUpdater updaterFor(OnlineHostRuntime runtime) =>
        ExtensionAutoUpdater(
          isIdle: () => usage.isIdle(runtime),
          install: fakeInstall,
        );

    usage.markInUse(
      OnlineHostRuntime.lnReader,
    ); // = 取了 OnlineSourcesHost.lnReaderManager
    await probe(
      kind: UpdateFeedKind.novelExtension,
      autoUpdate: updaterFor(OnlineHostRuntime.lnReader),
    );
    expect(installCalls, isEmpty, reason: '小说插件正在用，自动更新必须推迟');
    expect(
      (await entriesById()).keys,
      contains(availableId('org.example.same', UpdateFeedKind.novelExtension)),
      reason: '推迟时照旧投递「有新版」',
    );

    await probe(autoUpdate: updaterFor(OnlineHostRuntime.mihon));
    expect(installCalls, hasLength(1), reason: 'Mihon 运行时没被碰过，照常自动装');

    usage.markInUse(OnlineHostRuntime.mihon);
    installCalls.clear();
    await probe(
      kind: UpdateFeedKind.animeExtension,
      autoUpdate: updaterFor(OnlineHostRuntime.mihon),
    );
    expect(installCalls, isEmpty, reason: '漫画与视频共用一个 Mihon 运行时');
  });

  test('换签名失败过的同一版本，下一轮不再重下重撞', () async {
    final ExtensionAutoUpdater updater = ExtensionAutoUpdater(
      isIdle: () => true,
      install: fakeInstall,
    );
    await probe(autoUpdate: updater);
    installCalls.clear();

    await probe(autoUpdate: updater);

    expect(
      installCalls,
      <List<String>>[
        <String>['org.example.same'],
      ],
      reason:
          'resigned 这一版已记为需手动处理，不再重试；same 仍在（快照是固定的'
          '假数据，真实场景装上后 installed 已是新版、不会再出现）',
    );
  });

  test('视频扩展域：投递落 animeExtension，不混进漫画扩展域', () async {
    await probe(kind: UpdateFeedKind.animeExtension);
    final Map<String, UpdateFeedEntryRow> rows = await entriesById();
    expect(rows.keys.toSet(), <String>{
      availableId('org.example.same', UpdateFeedKind.animeExtension),
      availableId('org.example.resigned', UpdateFeedKind.animeExtension),
    });
    expect(rows.values.map((UpdateFeedEntryRow r) => r.kind).toSet(), <String>{
      'animeExtension',
    });
  });

  test('小说插件域：投递落 novelExtension，身份用版本号串', () async {
    final LnReaderRepoPlugin plugin =
        LnReaderRepoPlugin.tryParse(<String, Object?>{
          'id': 'yomou.syosetu',
          'name': 'Syosetu',
          'site': 'https://yomou.syosetu.com/',
          'lang': '日本語',
          'version': '1.2.0',
          'url': 'https://example.invalid/Syosetu.js',
          'iconUrl': '',
        }, storeUrl: 'https://example.invalid/plugins.min.json')!;
    final int count =
        await runExtensionUpdateProbe<LnReaderRepoPlugin, Object?>(
          feed: feed,
          host: _FakeNovelHost(<ExtensionCatalogEntry<LnReaderRepoPlugin>>[
            lnReaderCatalogEntry(plugin),
          ]),
        );
    expect(count, 1);
    final Map<String, UpdateFeedEntryRow> rows = await entriesById();
    expect(rows.keys.toSet(), <String>{
      updateFeedEntryId(
        UpdateFeedKind.novelExtension,
        extensionTargetKey(extensionId: 'yomou.syosetu', versionKey: '1.2.0'),
      ),
    });
    expect(rows.values.single.kind, 'novelExtension');
  });

  test('调度器 dueOnStart：间隔内的扩展域在启动这一轮照查一次，之后回到间隔', () async {
    DateTime clock = DateTime.utc(2026, 10, 16, 8);
    await db.setUpdateFeedLastCheckedAt(
      UpdateFeedKind.mangaExtension.dbValue,
      clock.millisecondsSinceEpoch,
    );
    int calls = 0;
    final UpdateCheckScheduler scheduler = UpdateCheckScheduler(
      db: db,
      isKindEnabled: (_) => true,
      probes: <UpdateFeedKind, UpdateProbe>{
        UpdateFeedKind.mangaExtension: () async => calls++,
      },
      dueOnStart: const <UpdateFeedKind>{UpdateFeedKind.mangaExtension},
      now: () => clock,
    );
    clock = clock.add(const Duration(hours: 1));
    await scheduler.runDue();
    expect(calls, 1, reason: '启动这一轮无视 24 小时间隔');
    clock = clock.add(const Duration(hours: 1));
    await scheduler.runDue();
    expect(calls, 1, reason: '豁免只有一次');
  });
}

MangaExtensionRow _installedRow(String packageName) => MangaExtensionRow(
  mediaKind: 'manga',
  packageName: packageName,
  storeUrl: 'https://repo.example/index.json',
  name: packageName,
  versionCode: 1,
  versionName: '1.6.1',
  libVersion: '1.6',
  language: 'ja',
  contentWarning: 0,
  apkPath: '$packageName.apk',
  apkSha256: 'x',
  signerSha256: 'aabb',
  enabled: true,
  installedAt: 0,
);

MihonAvailableExtension _available(String packageName) =>
    MihonAvailableExtension(
      storeUrl: 'https://repo.example/index.json',
      name: packageName,
      packageName: packageName,
      apkUrl: 'https://repo.example/apk/$packageName.apk',
      iconUrl: 'https://repo.example/icons/$packageName.png',
      libVersion: '1.6',
      extensionVersionCode: 9,
      versionName: '1.6.9',
      language: 'ja',
      contentWarning: 0,
      sources: const <MihonAvailableSource>[],
    );

/// 只给探针用到的两样（域 + 可更新清单）；刷新是空操作。其余契约成员探针不碰。
class _FakeHost extends ChangeNotifier
    implements
        DirectInstallSourceHost<MihonAvailableExtension, MangaExtensionRow> {
  _FakeHost(this.updateFeedKind, this.extensionUpdates);

  @override
  final UpdateFeedKind updateFeedKind;

  @override
  final List<ExtensionCatalogEntry<MihonAvailableExtension>> extensionUpdates;

  @override
  Future<void> refreshStores() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeNovelHost extends ChangeNotifier
    implements DirectInstallSourceHost<LnReaderRepoPlugin, Object?> {
  _FakeNovelHost(this.extensionUpdates);

  @override
  UpdateFeedKind get updateFeedKind => UpdateFeedKind.novelExtension;

  @override
  final List<ExtensionCatalogEntry<LnReaderRepoPlugin>> extensionUpdates;

  @override
  Future<void> refreshStores() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
