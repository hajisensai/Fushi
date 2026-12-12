import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_anki/fushi_anki.dart';

import 'fake_platform_services.dart';
import 'memory_prefs.dart';

/// 制卡落进 [repo] 的 [AppModel]，接线与 `main.dart` 同形。
///
/// app 外制卡入口（覆盖窗桥 / gal 浮窗 / 原生悬浮窗）读的是
/// [AppModel.miningAnkiRepository]，它委托 `ankiRepositoryReader`——生产由 `main.dart`
/// 在根容器建好后注入（指向 `ankiRepositoryProvider` 那条装饰器链），**没有**退回
/// `platformServices.createAnkiRepository()` 的裸后端（0242db7074 起是 `late final`，
/// 没注入就读是装配错误）。只给 `fakePlatformServices(ankiRepositoryFactory: …)` 不注入
/// reader 的话，桥会在 `LateInitializationError` 上走兜底回包，测出来的是兜底而不是被测行为。
///
/// 这里两头都接到同一个 [repo]：按配置视图建仓库的路径（`createAnkiRepository`）与本机
/// 制卡链（`ankiRepositoryReader`）看到的是同一个后端。装饰器链本身由
/// `test/anki/mining_chain_test.dart` 覆盖，这里不重复。
///
/// 偏好也按生产时序接好：`main.dart` 先 `await appModel.initialise()`（偏好装载）、首帧后才
/// `startDesktopLookupSurfaces` 起覆盖窗，所以覆盖窗桥收到制卡消息时 [AppModel.prefsRepo]
/// 必已装载，桥在接所有失败的 try 之前读句子音频格式（09707225aa）。这里接只读出厂值视图
/// （[fixedTestPrefs]）；用例要读写真偏好再自己接内存库。
AppModel appModelMiningTo(BaseAnkiRepository repo) {
  final AppModel model = AppModel(
    fakePlatformServices(
      ankiRepositoryFactory: ({AnkiSettingsStore? settingsStore}) => repo,
    ),
  );
  model.ankiRepositoryReader = () => repo;
  model.wirePreferencesForTesting(fixedTestPrefs());
  return model;
}
