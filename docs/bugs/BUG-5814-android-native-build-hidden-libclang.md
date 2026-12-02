## BUG-5814 · Windows 出 Android 包：fushi_music 缺 libclang，Gradle 只报一句笼统的「要 Rust + cargo-ndk + NDK」
- **报告**：2026-12-02（在模拟器上实测大牌组导入、本机出 x86_64 debug APK 时撞上）
- **真实性**：✅ 真 bug，本机复现：没装 LLVM 的 Windows 开发机上 `flutter build apk --target-platform android-x64`
  死在 `:app:ensureFushiAndroidNative`，报错只有「tool/native_libs.ps1 -Android failed (exit 1)… needs Rust + cargo-ndk +
  the NDK」，而 Rust、cargo-ndk、NDK 都在。两处根因：
  - 报错被吞：`fushi/android/app/build.gradle` `ensureFushiAndroidNative` 把脚本输出逐行写进 `logger.lifecycle`，
    `flutter build apk` 不显示 lifecycle 日志，异常消息又是固定的一句，真正的原因（哪个 crate、缺什么）只在 `-v` 下看得见。
    任何 crate 编不过都是这样。
  - 没声明的主机前提：`native/fushi_music` 在 Android 上让 rquickjs-sys 走 bindgen（`native/fushi_music/Cargo.toml` 的
    android 目标依赖），bindgen 要本机 libclang；Windows 版 NDK 不带 libclang（`build_android_so.ps1` 注释原话），
    `docs/agent/build.md` 与各脚本都没写这个前提，缺了要等 cargo 编完一长串依赖后死在 rquickjs-sys 的 build script 里。
- **[x] ① 已修复** — `build.gradle` `ensureFushiAndroidNative` 保留脚本最后 40 行输出，失败时放进 `GradleException`
  消息（每行照常打 lifecycle 日志）；`native/fushi_music/build_android_so.ps1` 在调 cargo 前 `Find-Libclang`：依次查
  `LIBCLANG_PATH`、PATH、`Program Files\LLVM\bin`、VS「C++ Clang 工具」组件的 `VC\Tools\Llvm\x64\bin`（clang-sys 不查这一处，
  找到就设 `LIBCLANG_PATH` 交给它），一份都没有就编译前抛出可照做的说明（`winget install LLVM.LLVM` 或设 `LIBCLANG_PATH`）；
  `docs/agent/build.md` 写明这个前提。
- **[x] ② 已加自动化测试** — `fushi/test/build/android_gradle_runs_in_fresh_checkout_guard_test.dart` 两条：备库失败时
  异常消息带着脚本输出尾部；fushi_music 的 Android 构建脚本在 `& cargo` 之前先找 libclang、报错写明怎么装。
- **备注**：只有 `fushi_music` 用 bindgen（`native/*/Cargo.toml` 里唯一一处）。CI 在 Linux runner 上编，系统自带 libclang，不受影响。
