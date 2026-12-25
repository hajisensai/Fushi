## BUG-6786 · Android：带设置项的 Mihon 漫画源全部 InjektionException（宿主没注册 Context）
- **报告**：2026-12-23（用户：最新 develop 的 Android 版，包子漫画点进设置报 `Mihon invoke/preferencesManga failed: InjektionException`）
- **真实性**：✅ 真 bug，BUG-6270（PR #5379）引入的回归。那次把 Android 钉的 Mihon commit 升到 `2e4a8e036c`（`fushi/android/app/build.gradle:12`），其 source-api 的 `ConfigurableSource.getSourcePreferences()` 从 `Injekt.get<Application>()` 换成了 `Injekt.get<Context>()`。Injekt 按精确类型键取、不认父子类，而 `fushi/android/app/src/main/kotlin/app/fushi/reader/mihon/MihonInjektModule.kt` 只注册了 Application。
- **[x] ① 已修复** — 两个宿主的注册表都把 Application 同时注册在 `Application` 与 `Context` 两个键下（与 Mihon 自己的 `MetroInjektRegistrar` 一致），值注册一律写出类型实参。
- **[x] ② 已加自动化测试** — Android JVM 单测 `MihonHostInjektRequestsTest`（真跑钉住的 source-api 取偏好；扫描编译产物，宿主里每处 `Injekt.get<T>()` / `injectLazy<T>()` 要的类型都必须注册过）；sidecar `AppModuleTest.applicationIsResolvableUnderBothTypesMihonServes`；Dart 守卫 `mihon_injekt_registration_parity_guard_test.dart`（认全部注册形式，值注册必须写类型实参）。
- **备注**：

### 影响范围

不只是设置页。`MihonChannelHandler.invoke` 在分派任何方法之前先 `applyPreferences`，而 `MihonPreferenceBridge.applySnapshot` 第一步就求值 `source.getSourcePreferences()`，所以这些源的热门 / 搜索 / 详情 / 章节 / 页图也全部失败。2026-12-17 的 1743 个 keiyoushi APK 里有 558 个引用 `ConfigurableSource`。桌面 sidecar 用自己的偏好取法，不受影响；视频源的 `ConfigurableAnimeSource` 取的仍是 Application，也不受影响。

### 为什么之前没拦住

source-api 在构建时按 commit 下载，不在仓库里，文本守卫看不到它向 Injekt 要什么；原来的对齐守卫只比两份注册表，两边一起缺就是绿的，而且正则不认 `addSingleton(x)`。现在对编译产物核对，以后升 commit 再换类型，JVM 单测直接红。

### 未做

Mihon 还向扩展提供 `XML`（xmlutil）与 `JavaScriptEngine`。Android 宿主两者都没有，桌面缺 `XML`。上述 1743 个 APK 里没有一个向 Injekt 要这两个类型，因此不加依赖。

### 真机验证

Galaxy S23 Ultra（Android 17，arm64），本分支的 release 构建（换 applicationId 与原 app 并存安装），keiyoushi 的包子漫画 1.6.34：来源偏好能打开，改镜像站点保存后重开仍在，热门列表、详情（198 章）、第 1 话页图都能加载，不再有 InjektionException。默认镜像 `cn.baozimh.com` 返回 HTTP 403 `challenge_required`，电脑上直接请求同样如此，是站点自己的验证，与本 bug 无关；换 `cn.webmota.com` 正常。
