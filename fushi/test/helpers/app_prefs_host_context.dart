import 'package:fushi/src/prefs/fushi_pref_registry.dart';
import 'package:fushi_core/fushi_core.dart';

/// 带 app 偏好登记表（[kFushiPrefRegistry]）的测试开库上下文。
///
/// 缺省的 `DatabaseHostContext.forTests()` 偏好登记表是空的：路径类偏好键（`PrefKey.pathShape`，
/// 第 3 批 D2）在那样开的库里不做写入 / 读出换算。要验「app 读到的本机路径」的测试（数据根迁移、
/// 备份恢复后的偏好）用本上下文开读回的库，换算与生产宿主（`AppDatabaseHostContext.live`）一致。
DatabaseHostContext appPrefsTestHostContext() =>
    DatabaseHostContext.forTests(prefRegistry: kFushiPrefRegistry);
