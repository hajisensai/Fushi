/// 根组件 `FushiReaderApp` 订阅的派生 provider（架构重构 F3 的地基）。
///
/// 根组件以前 `ref.watch(appProvider)`：`AppModel` 的每一次通知（任何偏好写入、任何页面
/// 级状态变化）都重建整个 `MaterialApp`，根 build 里的托盘 / 长按菜单 / 链接调度这些副作用
/// 也跟着每次重跑（BUG-1430、BUG-3353）。现在根组件只 watch [rootAppViewProvider]——它真正
/// 画出来的那几样（主题、语言、字体、界面缩放、焦点导航开关）变了才重建；副作用改成
/// `ref.listen` [rootShellInputsProvider] 与对应的 `prefProvider`。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';

/// 根 build 读到的 `AppModel` 状态的值快照；相等 = 不必重建。
///
/// 启动 / 出错 / 数据根迁移 / 备份导入这些**非稳态**期间返回一个每次都不相等的对象：那几
/// 屏读的是进度对象之类就地变化的状态，照旧每次通知都重建。稳态下才收窄到一条记录。
Object rootAppViewOf(AppModel model) {
  // 备份导入的校验阶段根组件仍画正常界面，但遮罩读的进度是就地变化的，照旧每次重建。
  if (!rootShowsAppShell(model) || model.backupImportActive) return Object();
  return (
    theme: model.themeNotifier.theme,
    darkTheme: model.themeNotifier.darkTheme,
    themeMode: model.themeNotifier.themeMode,
    locale: model.appLocale,
    supportedLocales: model.locales.values
        .map((locale) => locale.toLanguageTag())
        .join(','),
    appFontFamily: model.appFontFamily,
    einkMode: model.themeNotifier.einkMode,
    appUiScale: model.themeNotifier.appUiScale,
    focusNavigation: model.prefsRepo.experimentalFocusNavigationEnabled,
  );
}

/// 根组件唯一 watch 的 provider。
final Provider<Object> rootAppViewProvider = Provider<Object>(
  (Ref<Object> ref) => ref.watch(appProvider.select(rootAppViewOf)),
);

/// 根组件画的是不是正常界面（首页那棵树）。与根 build 里那串提前返回逐条对应：降级 /
/// 库太老、库打不开、数据根不可用、初始化出错、数据根迁移中 / 恢复中、备份导入接管了数据根、还没
/// 初始化完——任何一条成立，根组件画的都是对应的专屏。改根 build 的分支时同步改这里
/// （`root_app_view_test.dart` 逐条钉住）。
bool rootShowsAppShell(AppModel model) =>
    model.downgradeError == null &&
    model.legacySchemaError == null &&
    model.unrecoverableDbError == null &&
    model.dataRootUnavailable == null &&
    model.initError == null &&
    !model.dataRootMigrationActive &&
    !model.dataRootRecoveryActive &&
    !model.backupImportOwnsAppRoot &&
    model.isInitialised;

/// 根组件的壳层副作用（长按图标菜单、托盘菜单、小组件快照、排队的链接落地）依赖的输入：
/// 界面语言、新手引导是否走完、模块开关与顺序。null = 根组件此刻画的不是正常界面
/// （[rootShowsAppShell]）：那时首页没挂载，排队的链接无处落地，副作用不跑；回到正常界面
/// 时由 null 变回一条记录，订阅方据此补跑一次。
Object? rootShellInputsOf(AppModel model) {
  if (!rootShowsAppShell(model)) return null;
  final ModuleVisibility visibility = model.moduleVisibility;
  return (
    locale: model.appLocale,
    onboardingCompleted: model.prefsRepo.onboardingCompleted,
    modules:
        '${(visibility.enabled.map((ModuleId id) => id.name).toList()..sort()).join(',')}'
        '|${visibility.order.map((ModuleId id) => id.name).join(',')}'
        '|${visibility.settingsSlot}',
  );
}

/// 见 [rootShellInputsOf]；根组件 `ref.listen` 它来触发壳层副作用。
final Provider<Object?> rootShellInputsProvider = Provider<Object?>(
  (Ref<Object?> ref) => ref.watch(appProvider.select(rootShellInputsOf)),
);
