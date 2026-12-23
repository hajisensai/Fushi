// 复习库安全重建的 app 侧（拍板 pr5320-ask2，`srs_rebuild_app.dart` / `srs_rebuild_section.dart` / `srs_kept_libraries.dart`）：
// 真内核库 + 真文件夹位置。界面按 MD3 与 Apple 两套各走一遍；焦点驱动（Enter 确认、Esc 稍后）。
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/pages/implementations/srs/srs_rebuild_section.dart';
import 'package:fushi/src/srs/srs_action_error_text.dart';
import 'package:fushi/src/srs/srs_kept_libraries.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_rebuild_app.dart';
import 'package:fushi/src/srs/srs_sync_scheduler.dart';
import 'package:fushi/src/sync/sync_auto_trigger.dart';
import 'package:fushi/src/sync/sync_repository.dart';
import 'package:fushi/src/utils/adaptive/adaptive_platform.dart';
import 'package:fushi/src/utils/adaptive/fushi_theme_factory.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_scope.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/srs/srs_builtin.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_library_rebuild.dart';
import 'package:fushi_engine/srs/srs_rebuild_service.dart';
import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/sync/sync_backend_type.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsReplacedLibraryException;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../helpers/pump_real_until.dart';
import 'srs_test_support.dart';

const String _kFolder = 'f1';

/// 一台设备：库、偏好、调度器、重建控制器；共用同一个文件夹位置。
class _Device {
  _Device(this.db, this.store, this.prefs, Directory cloud, {this.canAsk}) {
    sync = SrsSyncScheduler(
      readStore: () async => store,
      channels: (_) async => (ran: 0, errors: const <Object>[]),
      directoryKeyOf: (_) async => null,
      folderLocations: () async => <SrsFolderLocation>[
        SrsFolderLocation(
          id: _kFolder,
          path: cloud.path,
          sync: true,
          media: false,
          archive: false,
        ),
      ],
      onDataChanged: () => changed++,
      onNotice: (_) {},
      onLocationSynced: (String id, location, SrsDbStore s) =>
          rebuild.look(id, location, s),
    );
    rebuild = SrsRebuildController(
      readStore: () async => store,
      readMediaRoot: () async => null,
      sync: () => sync,
      channels: () async => const <SrsRebuildLocation>[],
      profileName: (_) async => '日语',
      prefs: () => prefs,
      dialogContext: () => navigator.currentContext,
      canAsk: canAsk ?? () => true,
      onLibrariesChanged: () => container?.invalidate(srsRebuildStateProvider),
      exclusive: <T>(Future<T> Function() body) => body(),
      lookEvery: Duration.zero,
    );
  }

  final FushiDatabase db;
  final SrsDbStore store;
  final PreferencesRepository prefs;
  final bool Function()? canAsk;
  final GlobalKey<NavigatorState> navigator = GlobalKey<NavigatorState>();
  ProviderContainer? container;
  late final SrsSyncScheduler sync;
  late final SrsRebuildController rebuild;
  int changed = 0;

  Future<void> addNote(String text) => store.createNote(
    noteTypeId: store.lapisNoteTypeId,
    fieldsById: <String, String>{
      srsLapisFieldId(store.profileUid, 'Expression'): text,
    },
  );

  Future<SrsRebuildEnd> rebuildNow() =>
      rebuild.service.start(srsRebuildTargetOf(store));

  Future<String> collection() async =>
      (await srsRebuildState(store)).own.collection;
}

Future<_Device> _device(
  String id,
  Directory cloud, {
  bool Function()? canAsk,
}) async {
  final (FushiDatabase db, SrsDbStore store) = await openSrsTestStore(
    deviceId: id,
  );
  final PreferencesRepository prefs = PreferencesRepository(db);
  await prefs.loadFromDb();
  return _Device(db, store, prefs, cloud, canAsk: canAsk);
}

Future<void> _mount(
  WidgetTester tester,
  _Device d, {
  required bool apple,
}) async {
  tester.view.physicalSize = const Size(1100, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        srsStoreProvider.overrideWith((Ref ref) async => d.store),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          navigatorKey: d.navigator,
          theme: buildFushiThemeData(
            scheme: ColorScheme.fromSeed(seedColor: Colors.teal),
            textTheme: Typography.material2021().black,
            glass: FushiGlassMaterial.off,
            glassDesign: apple,
          ),
          builder: (BuildContext context, Widget? child) =>
              FushiGlassScope(child: child!),
          home: Scaffold(
            body: Consumer(
              builder: (BuildContext context, WidgetRef ref, Widget? _) {
                d.container = ProviderScope.containerOf(context);
                return SingleChildScrollView(
                  child: SrsRebuildSection(
                    controller: d.rebuild,
                    state: ref.watch(srsRebuildStateProvider).valueOrNull,
                    onStateChanged: () =>
                        ref.invalidate(srsRebuildStateProvider),
                    locationTitle: (String id) => id,
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
  await _until(tester, find.byKey(const ValueKey<String>('srs_rebuild_start')));
}

Future<void> _until(WidgetTester tester, Finder f, {bool gone = false}) =>
    pumpRealUntil(
      tester,
      () => gone ? f.evaluate().isEmpty : f.evaluate().isNotEmpty,
      what: '$f${gone ? ' 消失' : ''}',
      pumpStep: const Duration(milliseconds: 60),
    );

/// 界面挂着时跑 [body]：界面自己的读库在 fake zone 里排着队，只 `runAsync` 会和它互等，两边一起推进。
Future<T> _drive<T>(WidgetTester tester, Future<T> Function() body) async {
  T? out;
  bool done = false;
  Object? failed;
  body().then(
    (T v) {
      out = v;
      done = true;
    },
    onError: (Object e) {
      failed = e;
      done = true;
    },
  );
  await pumpRealUntil(
    tester,
    () => done,
    what: '库操作做完',
    pumpStep: const Duration(milliseconds: 20),
  );
  if (failed != null) fail('$failed');
  return out as T;
}

/// 让 [f] 那一行持焦并按 Enter。
Future<void> _activate(WidgetTester tester, Finder f) async {
  final FocusNode node = Focus.of(
    tester.element(find.descendant(of: f, matching: find.byType(Text)).first),
  );
  node.requestFocus();
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump(const Duration(milliseconds: 60));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory cloud;

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    cloud = Directory.systemTemp.createTempSync('fushi_rebuild_app_');
    addTearDown(() {
      debugSyncChannelsOverride = null;
      try {
        cloud.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 句柄晚释放：留给系统清理。
      }
    });
  });

  test('重建走过用户加的文件夹；换好之后别处重读、清单在，旧库保留到明确删除', () async {
    final _Device a = await _device('a', cloud);
    addTearDown(a.db.close);
    await a.addNote('猫');
    await a.sync.syncFolderLocations();
    final String old = await a.collection();
    a.changed = 0;

    final SrsRebuildEnd end = await a.rebuildNow();
    expect(
      end,
      isA<SrsRebuildEnded>().having(
        (SrsRebuildEnded e) => e.outcome,
        'outcome',
        isA<SrsRebuildSwitched>(),
      ),
    );
    expect(a.changed, 1);
    expect(await a.collection(), isNot(old));
    expect(
      Directory(p.join(cloud.path, '__fushi_srs_rebuilt__')).existsSync(),
      isTrue,
    );
    final SrsRebuildState s = await srsRebuildState(a.store);
    expect(s.retained.single.collection, old);

    await a.rebuild.revert(srsRebuildTargetOf(a.store), old);
    expect(await a.collection(), old);
    final SrsRebuildState after = await srsRebuildState(a.store);
    expect(
      await a.rebuild.discard(after.target, <String>[
        after.retained.single.collection,
      ]),
      1,
    );
    expect((await srsRebuildState(a.store)).retained, isEmpty);
  });

  test('确认之后、拿到同步锁之前换了配置：重建 / 换回 / 删除 / 丢掉都不落到另一份库上', () async {
    final _Device a = await _device('a', cloud);
    final _Device b = await _device('b', cloud);
    addTearDown(a.db.close);
    addTearDown(b.db.close);
    await b.addNote('猫');
    await b.sync.syncFolderLocations();
    await b.rebuildNow();
    final SrsRebuildState kept = await srsRebuildState(b.store);
    // 确认的是 a 的那份库，执行时开着的是 b。
    final SrsRebuildTarget seen = srsRebuildTargetOf(a.store);
    final SrsRebuildController c = b.rebuild;
    expect(
      await c.service.start(seen),
      isA<SrsRebuildFailed>().having(
        (SrsRebuildFailed e) => e.error,
        'error',
        isA<SrsRebuildChanged>(),
      ),
    );
    final String old = kept.retained.single.collection;
    for (final Future<void> Function() act in <Future<void> Function()>[
      () => c.revert(seen, old),
      () => c.clearPending(seen, reviewed: 'x'),
      () => c.keepPending(seen, reviewed: 'x'),
      () => c.discard(seen, <String>[old]),
      () => c.cancel(seen),
    ]) {
      await expectLater(act(), throwsA(isA<SrsRebuildChanged>()));
    }
    final SrsRebuildState now = await srsRebuildState(b.store);
    expect(now.own, kept.own);
    expect(now.retained.single.collection, old);
    // 名单里有一份不是保留着的：一份都不删。
    await expectLater(
      c.discard(kept.target, <String>[old, kept.own.collection]),
      throwsA(isA<Exception>()),
    );
    expect((await srsRebuildState(b.store)).retained.single.collection, old);
  });

  test('保留的旧库里待处理的条数写在设置的副标题里，没有就不写', () {
    SrsRetainedLibrary lib(int pending) => SrsRetainedLibrary(
      collection: 'c$pending',
      dir: 'd',
      notes: 3,
      bytes: 10,
      revertable: true,
      pending: pending,
      review: pending == 0 ? null : 'code',
    );
    expect(
      srsKeptLibrariesText(<SrsRetainedLibrary>[lib(0), lib(7)]),
      contains(t.srs_rebuild_pending_status(count: 7)),
    );
    expect(
      srsKeptLibrariesText(<SrsRetainedLibrary>[lib(0)]),
      isNot(contains(t.srs_rebuild_pending_status(count: 0))),
    );
  });

  test('重建之前的备份导不进去时告诉用户怎么办', () {
    expect(
      srsFushiSrsImportFailureText(
        const SrsReplacedLibraryException(-1, 'was replaced'),
      ),
      t.srs_timeline_import_replaced,
    );
  });

  test('配置过却连不上的同步通道算进去、拦下重建；没配置过的与用户关掉的不算', () async {
    final _Device a = await _device('a', cloud);
    addTearDown(a.db.close);
    final SyncRepository repo = SyncRepository(a.db);
    await repo.setCloudSyncEnabled(true);
    await repo.setBackendType(SyncBackendType.webDav);
    Future<List<SrsRebuildLocation>> list({
      Set<String> off = const <String>{},
    }) => srsRebuildChannelLocations(
      repo,
      disabled: off.contains,
      keyOf: (_) => null,
      typeLabel: (SyncBackendType type) => type.name,
    );
    expect(await list(), isEmpty, reason: '没配置过');

    await repo.setWebDavUrl('http://127.0.0.1:9/dav');
    final List<SrsRebuildLocation> found = await list();
    expect(found, hasLength(1));
    if (found.single.id.startsWith(kSrsUnreachableChannelPrefix)) {
      await expectLater(found.single.open(), throwsA(isA<Exception>()));
    } else {
      expect(await list(off: <String>{found.single.id}), isEmpty);
    }
  });

  for (final bool apple in <bool>[false, true]) {
    testWidgets('设置里确认后重建，之后能换回旧库（${apple ? 'Apple' : 'MD3'}）', (
      WidgetTester tester,
    ) async {
      final _Device a = (await tester.runAsync(() async {
        final _Device d = await _device('a', cloud);
        await d.addNote('猫');
        await d.sync.syncFolderLocations();
        return d;
      }))!;
      addTearDown(() => tester.runAsync(a.db.close));
      await _mount(tester, a, apple: apple);
      final Finder start = find.byKey(
        const ValueKey<String>('srs_rebuild_start'),
      );
      // 取消确认：什么都不做。
      await _activate(tester, start);
      await _until(tester, find.text(t.srs_rebuild_confirm_body));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _until(tester, find.text(t.srs_rebuild_confirm_body), gone: true);
      expect(a.rebuild.service.job.running, isFalse);

      await _activate(tester, start);
      await _until(tester, find.text(t.srs_rebuild_confirm_body));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _until(tester, find.text(t.srs_rebuild_revert));
      expect(
        a.rebuild.service.job.end,
        isA<SrsRebuildEnded>().having(
          (SrsRebuildEnded e) => e.outcome,
          'outcome',
          isA<SrsRebuildSwitched>(),
        ),
      );
      final List<SrsRetainedLibrary> kept = await _drive(
        tester,
        () async => (await srsRebuildState(a.store)).retained,
      );
      expect(srsKeptLibrariesText(kept), contains('1'));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  }

  testWidgets('发现别的设备重建好的：弹一次；稍后不再弹，设置里仍能切换；本机独有的先报数再确认', (
    WidgetTester tester,
  ) async {
    bool idle = false;
    late _Device a;
    late _Device b;
    await tester.runAsync(() async {
      a = await _device('a', cloud);
      b = await _device('b', cloud, canAsk: () => idle);
      await a.addNote('猫');
      for (final _Device d in <_Device>[a, b, a, b]) {
        await d.sync.syncFolderLocations();
      }
      await b.addNote('只在 b');
      await a.rebuildNow();
    });
    addTearDown(
      () => tester.runAsync(() async {
        await a.db.close();
        await b.db.close();
      }),
    );
    await _mount(tester, b, apple: false);
    // 正在答题 / 不在复习页：只记下来，不打断。
    await _drive(tester, b.sync.syncFolderLocations);
    await tester.pump();
    expect(b.rebuild.service.found, isNotNull);
    expect(find.text(t.srs_rebuild_found_body), findsNothing);

    idle = true;
    b.rebuild.maybeAsk();
    await _until(tester, find.textContaining(t.srs_rebuild_found_body));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _until(
      tester,
      find.textContaining(t.srs_rebuild_found_body),
      gone: true,
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    b.rebuild.maybeAsk();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining(t.srs_rebuild_found_body), findsNothing);

    await _activate(
      tester,
      find.byKey(const ValueKey<String>('srs_rebuild_found')),
    );
    await _until(tester, find.textContaining(t.srs_rebuild_found_body));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    // 本机独有 1 条笔记：报数，还没换。
    await _until(tester, find.text(t.srs_rebuild_review_action));
    final SrsRebuildReview r = b.rebuild.service.review!;
    expect(r.missing['notes'], 1);
    expect(find.text(srsRebuildReviewText(r)), findsOneWidget);
    final String target = b.rebuild.service.found!.collection;
    expect(await _drive(tester, b.collection), isNot(target));

    // 会丢下本机内容的确认是破坏性的，不自动持焦：走到确认按钮再按。
    Focus.of(
      tester.element(find.text(t.srs_rebuild_review_action)),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _until(tester, find.text(t.srs_rebuild_revert));
    expect(await _drive(tester, b.collection), target);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  test('加密密钥的位置原样带进重建：缺密钥的位置拦下，不写明文', () async {
    final _Device a = await _device('a', cloud);
    addTearDown(a.db.close);
    await a.addNote('猫');
    final SrsLocationKey key = await srsDeriveLocationKey(
      a.store,
      'pass',
      pendingEnable: true,
    );
    final SrsSyncScheduler sealed = SrsSyncScheduler(
      readStore: () async => a.store,
      channels: (_) async => (ran: 0, errors: const <Object>[]),
      directoryKeyOf: (_) async => null,
      folderLocations: () async => <SrsFolderLocation>[
        SrsFolderLocation(
          id: _kFolder,
          path: cloud.path,
          sync: true,
          media: false,
          archive: false,
        ),
      ],
      locationKey: (_) => key,
      onDataChanged: () {},
      onNotice: (_) {},
    );
    await sealed.syncFolderLocations();
    // [a] 的调度器没有这把密钥。
    final SrsRebuildEnd end = await a.rebuildNow();
    final SrsRebuildWaiting w =
        (end as SrsRebuildEnded).outcome as SrsRebuildWaiting;
    expect(w.blocked.single.reason, SrsRebuildBlock.needsKey);
    expect(
      Directory(p.join(cloud.path, '__fushi_srs_rebuilt__')).existsSync()
          ? Directory(
              p.join(cloud.path, '__fushi_srs_rebuilt__'),
            ).listSync(recursive: true).whereType<File>()
          : const <File>[],
      isEmpty,
    );
  });
}
