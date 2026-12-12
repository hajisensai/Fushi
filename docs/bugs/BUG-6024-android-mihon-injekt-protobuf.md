## BUG-6024 · android-mihon-injekt-protobuf
- **报告**：2026-12-10（应用内反馈 BFmPfkQzDz / NARapoxx6J / FKXgwc9LJX）
- **真实性**：✅ 真 bug。Android 宿主 `MihonChannelHandler` 的 Injekt 模块只注册 Application / NetworkHelper / Json（develop `fushi/android/app/src/main/kotlin/app/fushi/reader/mihon/MihonChannelHandler.kt` init 块），protobuf 系扩展在静态初始化里 `Injekt.get<ProtoBuf>()` 抛 InjektionException，包成 ExceptionInInitializerError 从协程线程冒出杀进程。桌面 sidecar 同类问题已由 BUG-2445 修在 `AppModule.kt`，Android 是第二份手写注册表、没跟上。
- **[x] ① 已修复** — PR #5065：注册集合抽到 `fushi/android/app/src/main/kotlin/app/fushi/reader/mihon/MihonInjektModule.kt`（`MihonInjektModule` + 与框架无关的 `MihonSerializerInjektModule`），补 `addSingletonFactory<ProtoBuf> { ProtoBuf }`（显式类型实参，否则注册在 ProtoBuf.Default 键下）。
- **[x] ② 已加自动化测试** — `fushi/android/app/src/test/kotlin/app/fushi/reader/mihon/MihonInjektModuleTest.kt`（JVM 单测按扩展的取法真解析 Json / ProtoBuf 类型键）；`fushi/test/media/manga/mihon_injekt_registration_parity_guard_test.dart`（两宿主注册类型集合一致）。
- **备注**：非阻塞的后续改进（未做）：
  1. 两宿主仍是两份手写注册表，只靠文本对齐守卫同步；守卫正则只认 `addSingletonFactory`，`addSingleton(x)` / `addFactory` / `addPerThreadFactory` 等其它注册形式不进集合，桌面以后用这些形式加的类型不会被比对。要么扩正则覆盖全部 `add*` 形式，要么让桌面 sidecar 与 Android 共享一份注册源。
  2. 未核对上游 Mihon app 的 AppModule 是否还注册了扩展会取的其它类型（如 xmlutil 的 `XML`）；若有扩展依赖，两宿主都会同样闪退。需对照上游 Mihon / keiyoushi 扩展实际 `Injekt.get` 用法盘点一次。
  3. `MihonChannelHandler` 每次构造都重置全局 `Injekt`；扩展类已在旧 scope 下完成静态初始化的不受影响，但若 handler 在进程内重建、新 scope 漏注册，只有新加载的扩展会炸——与本 bug 无关，记录待查。
