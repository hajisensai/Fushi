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
  if (!_prefsWired(app)) {
    db = await openLoadedMemoryDb(tester: tester);
    await wireMemoryPrefs(app, tester: tester, db: db);
  }
  if (!MediaSource.hasDatabase) {
    await useMemoryMediaSourceDb(tester: tester, db: db);
  }
}

/// [app] 已经接了偏好没有。生产没有这个问法（偏好只在初始化完成后读、没装载就读抛），
/// 测试夹具在这里按「读一下抛不抛」判，不在 AppModel 上留测试用的判据。
bool _prefsWired(AppModel app) {
  try {
    app.prefsRepo;
    return true;
  } on StateError {
    return false;
  }
}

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
