import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/media_source.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_core/fushi_core.dart';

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

/// 给 [app] 接一份装载好的内存库偏好仓库（[AppModel.wirePreferencesForTesting]）。
/// [db] 给了就用它（须已装载或由这里装载），否则新开一份。
Future<PreferencesRepository> wireMemoryPrefs(
  AppModel app, {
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
  app.wirePreferencesForTesting(prefs);
  return prefs;
}

/// 页面测试把 [app] 挂上去之前调：偏好没接的接一份装载好的内存库偏好（[wireMemoryPrefs]），
/// 来源偏好没接库的也接到同一份库上（[useMemoryMediaSourceDb]）。已经接好的不动。生产里
/// 两者都由初始化接好，页面只在那之后才可达。
Future<void> ensureMemoryPrefs(AppModel app, {WidgetTester? tester}) async {
  FushiDatabase? db;
  if (!app.isPreferencesReady) {
    db = await openLoadedMemoryDb(tester: tester);
    await wireMemoryPrefs(app, tester: tester, db: db);
  }
  if (!MediaSource.hasDatabase) {
    await useMemoryMediaSourceDb(tester: tester, db: db);
  }
}

/// 让来源偏好（`MediaSource` 的 getPreference / 覆盖标题等）读写一份装载好的内存库；
/// 测试结束撤掉引用。[db] 给了就用它。
Future<FushiDatabase> useMemoryMediaSourceDb({
  WidgetTester? tester,
  FushiDatabase? db,
}) async {
  final FushiDatabase target = db ?? await openLoadedMemoryDb(tester: tester);
  MediaSource.setDatabase(target);
  addTearDown(() => MediaSource.clearDatabase(target));
  return target;
}
