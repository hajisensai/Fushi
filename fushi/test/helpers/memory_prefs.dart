import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/platform/platform_providers.dart';
import 'package:fushi/src/platform/platform_services.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/media_history_repository.dart';
import 'package:fushi/src/models/theme_notifier.dart';

import 'test_platform_services.dart';

/// 测试显式注入的内存偏好（生产代码没有「偏好没装载就读默认值」「来源没接库就落到进程
/// 内存」的回退：`AppModel` 的偏好 getter 装载前抛，`MediaSource` 没接库就读写也抛）。
///
/// 只接了部分子系统的页面测试用这里的两个口把偏好接到一份装载好的内存库上，测试结束随
/// [addTearDown] 关库 / 撤引用。widget 测试传 [tester]：drift 的真实 IO 放进
/// `tester.runAsync`，不在 fake async 里挂住。

/// 一份内存库，偏好已装载（随 [addTearDown] 关）。
Future<FushiDatabase> openLoadedMemoryDb({WidgetTester? tester}) async {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  if (tester != null) {
    await tester.runAsync(db.prefsCore.load);
  } else {
    await db.prefsCore.load();
  }
  return db;
}

/// 一份装载好的偏好仓库，落在内存库上。[db] 给了就用它（须已装载或由这里装载），否则
/// 新开一份（随 [addTearDown] 关）。
Future<PreferencesRepository> openMemoryPrefs({
  WidgetTester? tester,
  FushiDatabase? db,
}) async {
  final FushiDatabase target = db ?? await openLoadedMemoryDb(tester: tester);
  final PreferencesRepository prefs = PreferencesRepository(target);
  if (tester != null) {
    await tester.runAsync(prefs.loadFromDb);
  } else {
    await prefs.loadFromDb();
  }
  return prefs;
}

/// 给 [app] 接一份装载好的内存库偏好仓库（[AppModel.wirePreferencesForTesting]）。
/// [db] 给了就用它（须已装载或由这里装载），否则新开一份。
Future<PreferencesRepository> wireMemoryPrefs(
  AppModel app, {
  WidgetTester? tester,
  FushiDatabase? db,
}) async {
  final PreferencesRepository prefs = await openMemoryPrefs(
    tester: tester,
    db: db,
  );
  app.wirePreferencesForTesting(prefs);
  return prefs;
}

/// 「初始化完成后」的宿主资源：一份装载好的内存库，和落在它上面、已装载的偏好仓库与
/// 查词历史仓库，以及书库根目录（一份临时目录）。页面 / 会话只在初始化完成后可达，那时这些都在；测试经 [wireMemoryHost]
/// 显式接进 [AppModel]，生产代码里不留「没初始化就给默认值」的分支。
final class MemoryHost {
  MemoryHost._(
    this.db,
    this.prefs,
    this.history,
    this.theme,
    this.appDirectory,
  );

  final FushiDatabase db;
  final PreferencesRepository prefs;
  final MediaHistoryRepository history;

  /// 载入过偏好的主题（载入期归一的那次写已落盘，用例里不再有在飞的写）。
  final ThemeNotifier theme;

  /// 书库根目录（生产由 `initialise` 定）：一份空的临时目录，随 [addTearDown] 删。
  final Directory appDirectory;
}

/// 开一份 [MemoryHost]（库随 [addTearDown] 关）。在 `setUp` 里开不用传 [tester]。
Future<MemoryHost> openMemoryHost({WidgetTester? tester}) async {
  final FushiDatabase db = await openLoadedMemoryDb(tester: tester);
  final PreferencesRepository prefs = await openMemoryPrefs(
    tester: tester,
    db: db,
  );
  final MediaHistoryRepository history = MediaHistoryRepository(db);
  final ThemeNotifier theme = ThemeNotifier(db, () => const TextTheme())
    ..onPreferencesLoaded();
  Future<void> settle() async {
    await history.loadFromDb();
    await db.prefsCore.settled;
  }

  if (tester != null) {
    await tester.runAsync(settle);
  } else {
    await settle();
  }
  final Directory appDirectory = Directory.systemTemp.createTempSync(
    'fushi_memory_host',
  );
  addTearDown(() {
    if (appDirectory.existsSync()) appDirectory.deleteSync(recursive: true);
  });
  return MemoryHost._(db, prefs, history, theme, appDirectory);
}

/// 把 [host] 接进 [app]，按生产初始化的同一组接线：库（会话接线，来源偏好随之接上）、
/// 偏好、主题（载入偏好后的）、查词历史、书库根目录。已经接了库 / 偏好的不动。
void wireMemoryHost(AppModel app, MemoryHost host) {
  if (app.databaseSessionForTesting == null) {
    app.wireDatabaseForTesting(host.db);
  }
  if (!_prefsWired(app)) app.wirePreferencesForTesting(host.prefs);
  app.wireThemeForTesting(host.theme);
  app.mediaHistoryRepo = host.history;
  app.wireAppDirectoryForTesting(host.appDirectory);
}

/// 一个接好 [MemoryHost] 的 [AppModel]：给只在初始化完成后才跑的子系统（galgame
/// 会话控制器等）与页面当宿主。
Future<AppModel> memoryPrefsAppModel({
  PlatformServices? services,
  WidgetTester? tester,
}) async {
  final AppModel app = AppModel(services ?? testPlatformServices());
  wireMemoryHost(app, await openMemoryHost(tester: tester));
  return app;
}

/// 用真实 `appProvider` 构造（读当前作用域的 `platformServicesProvider`）的页面测试：
/// 把 [host] 接进那个 [AppModel]。页面只在初始化完成后可达。
Override memoryHostAppOverride(MemoryHost host) =>
    appProvider.overrideWith((Ref ref) {
      final AppModel app = AppModel(ref.read(platformServicesProvider));
      wireMemoryHost(app, host);
      return app;
    });

/// 页面测试把 [app] 挂上去之前调：偏好没接的接一份装载好的内存库偏好（[wireMemoryPrefs]），
/// 来源偏好没接库的也接到同一份库上（[useMemoryMediaSourceDb]）。已经接好的不动。生产里
/// 两者都由初始化接好，页面只在那之后才可达。
Future<void> ensureMemoryPrefs(AppModel app, {WidgetTester? tester}) async {
  FushiDatabase? db;
  if (!_prefsWired(app)) {
    db = await openLoadedMemoryDb(tester: tester);
    await wireMemoryPrefs(app, tester: tester, db: db);
  }
  if (!MediaSource.hasDatabase) {
    await useMemoryMediaSourceDb(tester: tester, db: db);
  }
}

/// 在 [ensureMemoryPrefs] 之上再接「初始化完成后」的词典仓库：[app] 还没有库会话就在同一份内存库
/// 上开一代（会话一开就建词典仓库，[AppModel.wireDatabaseForTesting]），然后装载它——生产在初始化
/// 完成前装载，装载前读词典派生数据抛（BUG-5637）。渲染查词卡 / 释义面的页面测试用。
Future<void> ensureMemoryDictionaries(
  AppModel app, {
  WidgetTester? tester,
}) async {
  if (app.databaseSessionForTesting == null) {
    final FushiDatabase db = await openLoadedMemoryDb(tester: tester);
    app.wireDatabaseForTesting(db);
    if (!_prefsWired(app)) await wireMemoryPrefs(app, tester: tester, db: db);
  }
  await ensureMemoryPrefs(app, tester: tester);
  if (tester != null) {
    await tester.runAsync(app.dictRepo.loadFromDb);
  } else {
    await app.dictRepo.loadFromDb();
  }
}

/// 下载入口的页面测试用的根作用域：AppModel 接好内存宿主，两种下载说明（P2P / 游戏资源）都已勾过
/// 「不再提示」。生产里下载入口只在初始化完成后的界面里、宿主必有 `ProviderScope`
/// （`confirmDownloadNotice` 取不到就抛）；说明框本身的行为由 download_notice 的测试管。
Future<Widget> downloadNoticeDismissedScope(
  WidgetTester tester,
  Widget child,
) async {
  final AppModel app = await memoryPrefsAppModel(tester: tester);
  await tester.runAsync(() async {
    await app.prefsRepo.setP2pDownloadNoticeDismissed();
    await app.prefsRepo.setGameResourceNoticeDismissed();
  });
  return ProviderScope(
    overrides: <Override>[
      platformServicesProvider.overrideWithValue(testPlatformServices()),
      appProvider.overrideWith((Ref ref) => app),
    ],
    child: child,
  );
}

/// 给 [app] 接一个空的临时书库根目录（生产由 `initialise` 定，[AppModel.appDirectory] 之前读即
/// `late` 未初始化），随 [addTearDown] 删。查词弹窗的字体白名单、广告拦截规则目录等都从它派生。
Directory wireTempAppDirectory(AppModel app) {
  final Directory dir = Directory.systemTemp.createTempSync('fushi_app_dir');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  app.wireAppDirectoryForTesting(dir);
  return dir;
}

/// [app] 已经接了偏好没有。生产没有这个问法（偏好只在初始化完成后读、没装载就读抛），
/// 测试夹具在这里按「读一下抛不抛」判，不在 AppModel 上留测试用的判据。
bool _prefsWired(AppModel app) {
  try {
    // 替身在构造里先接的只读出厂值视图（[fixedTestPrefs]）不算接好：用例要的是真偏好。
    return !app.prefsRepo.isReadOnlySnapshot;
  } on StateError {
    return false;
  }
}

/// 没接库的只读出厂值偏好，同步可得。覆写个别偏好 getter 的 [AppModel] 测试替身在构造里
/// 先接它上面的覆写版（`PreferencesRepository.sharing`），用例之后再接真偏好时，替身覆写的
/// `wirePreferencesForTesting` 把真偏好也包成同一个覆写版：覆写的 getter 始终生效，其余读写
/// 落到当下接着的那份偏好上。只读视图上的写入抛 [UnsupportedError]。
PreferencesRepository fixedTestPrefs() =>
    PreferencesRepository.readOnlySnapshot(
      _unopenedTestDb,
      const <String, String>{},
    );

/// 永不打开的底库：给没接库会话的用例里那些只覆写个别成员、不查库的域服务替身当构造实参
/// （例如 `DictionaryRepository` 的覆写版）。读写真库的用例要自己接 [openMemoryHost] 或
/// 内存库。
FushiDatabase unwiredTestDatabase() => _unopenedTestDb;

/// [fixedTestPrefs] 的底库：只读视图不查库（路径类键的换算也不碰连接），永不打开。
final FushiDatabase _unopenedTestDb = FushiDatabase.forTesting(
  NativeDatabase.memory(),
);

/// 在当前 group 声明：每条用例前给来源偏好接一份新的、装载好的内存库，用例结束撤掉并关库。
///
/// 用声明式 `setUp` / `tearDown` 而不是 [addTearDown]：在 group 开头调，它的 tearDown 排在
/// 本 group 后声明的 tearDown（停控制器、关会话……）**之后**才跑（package:test 按声明逆序
/// 收尾，而 setUp 里 [addTearDown] 的回调排在全部声明式 tearDown 之前），收尾途中还在读来源
/// 偏好的异步链不会撞上已撤的库。
void declareMemoryMediaSourceDb() {
  FushiDatabase? db;
  setUp(() async {
    final FushiDatabase opened = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    await opened.prefsCore.load();
    MediaSource.setDatabase(opened);
    db = opened;
  });
  tearDown(() async {
    final FushiDatabase? opened = db;
    db = null;
    if (opened == null) return;
    MediaSource.clearDatabase(opened);
    await opened.close();
  });
}

/// 让来源偏好（`MediaSource` 的 getPreference / 覆盖标题等）读写一份装载好的内存库；
/// 测试结束撤掉引用。[db] 给了就用它。用例中途才接的用这个，整组都要的用
/// [declareMemoryMediaSourceDb]。
Future<FushiDatabase> useMemoryMediaSourceDb({
  WidgetTester? tester,
  FushiDatabase? db,
}) async {
  final FushiDatabase target = db ?? await openLoadedMemoryDb(tester: tester);
  MediaSource.setDatabase(target);
  addTearDown(() => MediaSource.clearDatabase(target));
  return target;
}

/// 只挂了页面、没挂宿主的 widget 测试：包一层根 `ProviderScope`（平台服务用测试替身，
/// AppModel 接 [host]）。生产里页面都在根作用域之内、初始化完成后才可达。
Widget memoryHostScope(MemoryHost host, Widget child) => ProviderScope(
  overrides: <Override>[
    platformServicesProvider.overrideWithValue(testPlatformServices()),
    memoryHostAppOverride(host),
  ],
  child: child,
);

/// 切配置对偏好的那一步：新配置的行先进库、偏好缓存再整表重读
/// （`ProfileViewModel` → [PrefsSnapshotCause.profileSwitch]）。不经写口，页面只能靠自己的
/// 订阅跟上。[values] 是没编码的值；[db] 是 [prefs] 底下那份库。
Future<void> switchProfilePrefs(
  PreferencesRepository prefs,
  FushiDatabase db,
  Map<String, Object> values, {
  WidgetTester? tester,
}) async {
  Future<void> run() async {
    for (final MapEntry<String, Object> e in values.entries) {
      await db.setPref(e.key, PrefCodec.encode(e.value));
    }
    await prefs.refreshFromDb(PrefsSnapshotCause.profileSwitch);
  }

  if (tester != null) {
    await tester.runAsync(run);
  } else {
    await run();
  }
}
