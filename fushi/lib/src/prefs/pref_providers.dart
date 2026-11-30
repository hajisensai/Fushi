/// 偏好的 Riverpod 入口（架构重构 F3 的地基）。
///
/// 以前偏好只有一个粒度：整个 `PreferencesRepository` 一个 Listenable，再被 `AppModel` 转成
/// 全局通知——任何一次写入都让每个 `ref.watch(appProvider)` 的页面跟着重建，于是高频设置
/// 只能在 setter 里「刻意不通知」、读取方自带刷新。[prefProvider] 给出按键的粒度：
///
/// ```dart
/// final bool closeToTray = ref.watch(prefProvider(kDesktopCloseToTrayPref));
/// ref.listen(prefProvider(kSomePref), (prev, next) => …);   // 副作用
/// ```
///
/// 只在这个键的**生效值**变了时通知（单键写入、整表重载、作品叠加层进出都算）。页面逐页从
/// `ref.watch(appProvider)` 迁过来；迁完之前全局广播仍在，两者并存不冲突。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/prefs_core_access.dart';

/// 本进程的偏好缓存。偏好只在 `AppModel` 初始化完成后读：没装载就读抛（与
/// `AppModel.prefsRepo` 同一判据），不给默认值。
@throwsUntilLoaded
final Provider<PrefsCore> prefsCoreProvider = Provider<PrefsCore>(
  (Ref<PrefsCore> ref) =>
      ref.watch(appProvider.select((AppModel model) => model.prefsRepo.core)),
);

/// 一个键的生效原始编码值（没有这一行 = null）；这个键的生效值变了才重算。
/// [prefProvider] 建在它上面。
@throwsUntilLoaded
final ProviderFamily<String?, String> prefRawProvider =
    Provider.family<String?, String>((Ref<String?> ref, String key) {
      final PrefsCore core = ref.watch(prefsCoreProvider);
      void onChanged() => ref.invalidateSelf();
      core.addKeyListener(key, onChanged);
      ref.onDispose(() => core.removeKeyListener(key, onChanged));
      return core.rawOf(key);
    });

/// [key] 的类型化生效值（没有这一行 = [PrefKey.defaultValue]）。
@throwsUntilLoaded
ProviderListenable<T> prefProvider<T>(PrefKey<T> key) =>
    prefRawProvider(key.name).select(key.decode);

/// 来源为某个 [PrefsSnapshotCause] 的「偏好快照替换」在本进程发生过几次。
///
/// 由偏好派生、又不在偏好缓存里的 Riverpod 状态（Anki 仓库装饰链、配置视图模型……）
/// `ref.watch` 它来随快照替换失效，不再由切换方手写 `ref.invalidate` 名单。
final ProviderFamily<int, PrefsSnapshotCause> prefsSnapshotEpochProvider =
    Provider.family<int, PrefsSnapshotCause>((
      Ref<int> ref,
      PrefsSnapshotCause cause,
    ) {
      final epoch = prefsSnapshotEpoch(cause);
      void onChanged() => ref.invalidateSelf();
      epoch.addListener(onChanged);
      ref.onDispose(() => epoch.removeListener(onChanged));
      return epoch.value;
    });
