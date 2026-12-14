## BUG-5635 · mobile-native-prebuilt-staleness
- **报告**：2026-11-30（#4692 复审：主机 prebuilt 过期同一类问题在移动端的两处）
- **真实性**：✅ 真 bug（沿代码路径确认，未在本 PR 修）。主机 prebuilt 已由 #4692 收口（`host-stale` 戳记核对，入口按类走 heavy / `ensure_native_libs.dart --`），移动端两条出包路径仍只看「文件在不在」，源码变了旧库照样打进包 / 链进 app：
  - Android：`fushi/android/app/build.gradle:488` `checkFushiNativeLibs` 只判 `new File(lib.dir, "${abi}/${lib.artifact}").isFile()`；能按戳记重备的 `ensureFushiAndroidNative` 在 `fushi/android/app/build.gradle:545` 遇到非 Windows 主机直接 `return`，Linux / macOS 本机 `flutter build apk` 会把源码已变的旧 `.so` 静默打进包（戳记在 `prebuilt/android-stamps/`，`tool/native_crates.py stamp-check` 已能判，只是没人在这条路上调）。
  - iOS：`fushi/ios/check_native_libs.sh:30` 只判伞形静态库 `native/fushi_ios_umbrella/prebuilt/ios/<sdk>/libfushi_ios_umbrella.a` 存在且导出 ABI 符号；`build_ios_staticlib.sh` 不写戳记，Runner 编译前没有任何「它是不是当前源码编的」核对，改了成员 crate（fushi_fsrs 等）后不重编伞形库，app 链的就是旧内核。
- **[ ] ① 未修复** — 根本方案：把 `host-stale` 的口径推广到移动端产物——伞形库按成员 crate 的源码键（`key` 的并集）写戳记，Android `.so` 用现有 android-stamps；`checkFushiNativeLibs` / `check_native_libs.sh` 改调 `native_crates.py` 的同一个核对（不在 Gradle / sh 里另写判定），对不上时 Windows / Linux / macOS 统一调 `native_libs.*` 备库，备不了就失败。
- **[ ] ② 未加自动化测试** — 计划：`tool/native_crates_test.py` 加移动端戳记过期用例；结构守卫钉住 `checkFushiNativeLibs` / `check_native_libs.sh` 经 `native_crates.py` 核对、不再只判存在。
- **备注**：不在 #4692 范围内（复审要求单独登记）。
