/// 偏好的 Riverpod 入口（架构重构 F3 的地基）。
///
/// 以前偏好只有一个粒度：整个 `PreferencesRepository` 一个 Listenable，再被 `AppModel` 转成
/// 全局通知——任何一次写入都让整体订阅 AppModel 的页面跟着重建，于是高频设置
/// 只能在 setter 里「刻意不通知」、读取方自带刷新。[prefProvider] 给出按键的粒度：
///
/// ```dart
/// final bool closeToTray = ref.watch(prefProvider(kDesktopCloseToTrayPref));
/// ref.listen(prefProvider(kSomePref), (prev, next) => …);   // 副作用
/// ```
///
/// 只在这个键的**生效值**变了时通知（单键写入、整表重载、作品叠加层进出都算）。页面订
/// 多项状态时用 `AppModelScope.select`（`pages/base_page.dart`），全局广播是它的触发源。
library;

import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/app_state_read_audit.dart';
import 'package:fushi/src/models/prefs_core_access.dart';

/// 本进程的偏好缓存。偏好只在 `AppModel` 初始化完成后读：没装载就读抛（与
/// `AppModel.prefsRepo` 同一判据），不给默认值。
final Provider<PrefsCore> prefsCoreProvider = Provider<PrefsCore>(
  (Ref<PrefsCore> ref) =>
      ref.watch(appProvider.select((AppModel model) => model.prefsRepo.core)),
);

/// 一个键的生效原始编码值（没有这一行 = null）；这个键的生效值变了才重算。
/// [prefProvider] 建在它上面。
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

/// 偏好缓存，[keys] 认下的键里任何一个的**生效值**变了就通知依赖方。写口经不经
/// `PreferencesRepository`、发不发广播都一样（媒体源的偏好、刻意不广播的高频设置）。
AuditedServiceProvider<PrefsCore> prefChangesProvider(
  bool Function(String key) keys,
) => AuditedServiceProvider<PrefsCore>((Ref<PrefsCore> ref) {
  final PrefsCore core = ref.watch(prefsCoreProvider);
  bool disposed = false;
  void notify() {
    if (!disposed) ref.notifyListeners();
  }

  void onChanged(Set<String> changed) {
    if (!changed.any(keys)) return;
    // 读取期迁移（旧显示名键就地改写）会在 build 里写偏好：那时不能标脏，隔一个微任务。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      scheduleMicrotask(notify);
    } else {
      notify();
    }
  }

  core.addChangeListener(onChanged);
  ref.onDispose(() {
    disposed = true;
    core.removeChangeListener(onChanged);
  });
  return core;
}, carries: keys);

/// 任何偏好变了就通知。只给画面就是偏好本身的页面（设置）。
final AuditedServiceProvider<PrefsCore> anyPrefChangeProvider =
    prefChangesProvider(DeclaredReads.anyPref);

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

/// 激活配置的统计历法（「今日」从几点开始 + 一周从星期几开始）。界面与装配方取激活配置
/// 历法的**唯一** Riverpod 入口：只在这两个键的生效值变了时重算（[StatCalendar] 按值
/// 相等，依赖方只在历法真变了时跟着变）。偏好没装载就读抛，与 [prefsCoreProvider] 同一
/// 判据。非激活配置（钉到别的配置的小组件）从那份配置的设置视图取，不走这里。
final Provider<StatCalendar> activeStatCalendarProvider =
    Provider<StatCalendar>((Ref<StatCalendar> ref) {
      for (final String key in StatCalendar.prefKeys) {
        ref.watch(prefRawProvider(key));
      }
      return StatCalendar.fromPrefs(ref.watch(prefsCoreProvider));
    });

/// 长寿回调（学习时钟的段 dateKey、会话控制器）用的激活配置统计历法读取器：绑在
/// [container] 上、每次现取（用户中途改日界，下一段即按新的），页面卸载后时钟收尾
/// flush 照样能调——不经 `WidgetRef`（卸载后不能再读）。
StatCalendar Function() activeStatCalendarReader(ProviderContainer container) =>
    () => container.read(activeStatCalendarProvider);
