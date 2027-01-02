# 原生库（Rust / 登记表 / 本地循环）

> [CLAUDE.md](../../CLAUDE.md) 的子文档，从 [build.md](build.md) 拆出。加 / 改 `native/fushi_*`、它们的随包规则或本地编译循环时读。

## 原生库登记表 `native/crates.json`（2026-11-28）

- 「有哪些原生库、各平台出不出产物、产物叫什么、缺了是致命还是可降级（`required`: always / release / optional + `fallback`）、ABI 握手符号、是否进 iOS 伞形库、构建入口、源码键的输入（目录 + `external_sources` + `key_extra_inputs`）」只写在这一份；还有「随不随无头服务端 bundle」（`server`）与主机测试库的 cargo feature（`test_features` / `id_audit`）。读它的唯一实现是 `tool/native_crates.py`（`list` / `get` / `paths` / `key` / `tree-key` / `bundle` / `artifacts` / `build-env` / `ios-checks` / `check` / `wiring`）；登记表里写了认不得的键直接报错。
- **字段都是通用的，由 `check` 核对消费方真的认**：`test_features` / `id_audit` 经 `build-env` 变成 `<CRATE>_FEATURES` / `<CRATE>_ID_AUDIT_VARIANT`（变量名由 crate 名派生，bootstrap.sh / native_libs.ps1 / dist worker 都不写任何 crate 的变量名），`check` 逐个构建脚本查它确实读这个变量、Cargo.toml 确实声明了 feature；主机测试库的 Dart 加载器必须认 `<CRATE>_LIB`（`<CRATE>` 是 crate 名大写；变量名早于登记表、已对外写进文档的库用 `env_prefix` 点名前缀，目前只有 fushidicts 的 `FUSHI_DICTS`）；带 Dart 绑定包的 Rust crate 必须有期望集自动取的 `verify_abi.sh`、`build_android_so.sh` 必须有 `.ps1` 孪生。iOS 上经伞形库链入的成员一律 `required: always`（伞形库无条件链入，没有「optional 的成员」），编译前核对的范围 = 有 `abi_symbol` 的成员。
- **「必需」只写在登记表里（2026-11-28，拍板台 design-arch-b1-native-hard-deps）**：`required` 三档的定义只有一处（`tool/native_crates.py` 的 `REQUIRED_MODES`）——`always` = 缺库时每种构建（**Debug 也算**）都失败，本机与 dist worker 事先备好；`release` = Debug 只告警、Profile / Release 失败；`optional` = 有则随包，`fallback` 写明运行期降级成什么。**带 Dart 绑定包的 Rust 库没有第二份 Dart 实现，只能是 `always`**（写成别的档登记表加载期就报错，所有消费方一起拒绝）：`fushi_compute` / `fushi_fsrs` / `fushi_web_core` / `fushi_rwkv` / `fushi_music` / `fushi_corpus` / `fushi_p2p` 在 Windows / Linux / macOS / Android / iOS 全是必需。`fushi_fsrs`、`fushi_p2p` 以前是「有就拷、没有就跳过」，`fushi_web_core` 以前桌面 Debug 只告警、Android 只查 Release 变体，都已收掉。仍然不是 `always` 的只有确实可选的三个：C++ 的 `fushi_torrent`（缺库回退外接 qBittorrent；Windows 是 `release`，其余 `optional`）、只由安装器注册的 `fushi_shell_thumbs`、galgame helper dist。本机 / dist worker 备哪些库由 `required` 派生：`list --host-local <平台>` = flutter test 加载的（`host_test_lib`）∪ 本平台 `always` 且随 app 打包的 Rust 库；`list --android-local` = gradle 会查的 Rust 库（Android 上 `always` 或 `release`；非 Rust 库在 Android 上要么 `optional`，要么由本次 gradle 构建从源码编——`bundled_by` 不写 `fushi/android/app/build.gradle` 而写编它的构建文件，例如蓝光 `fushi_aacs` 随 `native/fushidicts/CMakeLists.txt` 的 externalNativeBuild 编出 `libfushi_aacs.so`，没有要事先备的东西，gradle 在 `merge<Variant>NativeLibs` 之后核对它进了每个 ABI；`check` 核对那个构建文件确实引用了该目录）。所以**新 worktree 的 bootstrap 现在也编 `fushi_p2p`**（iroh，冷编几分钟；`tool/native_libs.ps1` 会复用兄弟 worktree 的同源码产物），没备齐时 `flutter build <平台>` 的 Debug 构建直接失败。**运行期同样没有降级（2026-11-28，拍板台 design-arch-b1-native-no-fallback 与 -rest）**：登记表里 `always` 的库，Dart 侧加载失败一律抛带库名与逐条候选路径原因的错误（统一的 `NativeLibraryUnavailableError`，`package:fushi_ffi_view/native_library.dart`），没有 `tryLoad` / `isAvailable` / 可空句柄，也没有「判不可用、界面置灰、服务照常起」的分支；`fushi_p2p` 是主机测试库，`flutter test` 宿主加载的也是真库。登记表没列的平台不加载（判据只读登记表）。结构守卫 `fushi/test/build/native_always_no_fallback_guard_test.dart` 从登记表派生加载入口 / 句柄类型 / 加载异常三个全集，挡住这类写法长回来。
- **从它派生**（不再手写 crate 名单）：`tool/native_libs.ps1`（主机 `--host-local <平台>`、`-Android` 用 `--android-local`）、`tool/native_libs.sh`（`tool/bootstrap.sh` 调它；`--host-local`，出发布包 `FUSHI_RELEASE_NATIVE=1` 时 `--release` 取 `--host-build`）、Android gradle（`fushi/android/app/build.gradle` 读 `crates.json`：`jniLibs.srcDirs` 取每个有 Android 产物的库，缺库检查一档一个任务——`checkFushiNativeLibs` 查 `always`、挂每个变体的 `merge*JniLibFolders`，`checkFushiReleaseNativeLibs` 查 `release`、Debug 不挂）、CI 的 Android 备库 action（`.github/actions/android-native-libs`，按 `--android-local` 逐个交叉编，已在位的不重编）、CI 的主机测试库 action（`.github/actions/host-test-libs`：`host-test-libs` 给清单与库路径、`build-env` 给测试构建参数、`host-test-env` 给 `<CRATE>_LIB` / `<CRATE>_ID_AUDIT`，与 bootstrap / native_libs.ps1 同一套定义；producer job 传 `upload-artifact`、分片传 `from-artifact`）。**主机测试库不只有 Rust**：C++ 的词典引擎 fushidicts 也登记成 `host_test_lib`（2026-11-29），与 Rust 库走同一条路——构建脚本取登记表 `build.<平台>`（`native/fushidicts/build_windows_dll.ps1` / `build_linux_so.sh` / `build_macos_dylib.sh`，CMake），产物名取 `platforms.<平台>.artifact`（`native_libs.ps1` 不再按 `<crate>.dll` 拼名字），落 `native/fushidicts/prebuilt/<平台>/`；Dart 加载器（`fushidicts_ffi_bindings.dart`）按「显式路径 → `FUSHI_DICTS_LIB` → 测试宿主向上找本仓 prebuilt → 随包位置 / 裸名」定位，`packages/fushi_dictionary/test/*_native_test.dart` 与服务端的词典测试缺库直接红、不 skip。工具链：Windows 要 CMake + VS 2022 C++，macOS 要 CMake + Xcode，Linux 要 cmake + ninja + g++ ≥ 14（脚本在 CC / CXX 未设时自动用 gcc-14 / g++-14；CI 的 action 在 Linux 上装它）。**主机测试库 ≠ 随包产物**：`list --host-build <平台>` 只列 app 构建直接打包其 prebuilt 的库（`bundled_by: app` 且 `required: always`，目前全是 Rust crate），`list --host-local <平台>` 再加上全部 `host_test_lib`；fushidicts 进包的那份由 app 的 CMake（`add_subdirectory`）/ Xcode 阶段从源码编，它的 prebuilt 只给测试宿主加载，所以只在 `--host-local` 里——出发布包的 `tool/linux/build_bundle.sh`（经 `bootstrap.sh` 的发布模式）取 `--host-build`，不再多编一份不进包的 fushidicts。**库文件名只写在登记表**（`platforms.<平台>.artifact`）：Dart 加载器读不到登记表、只能把名字再写一遍，`check` 逐平台核对带 `dart_package` 的库的加载器里确有登记表的那个字面量；fushidicts 在 Dart 侧只有加载器 spec `kFushiDictsSpec` 一处（服务端经同一个加载器定位随包库），Windows 安装包门禁的 DLL 名由 `windows_installer_payload_guard_test.dart` 对到登记表。还有 dist worker（`worker_prepare.sh` 用 `--host-local`、`worker_build.sh` 用 `--android-local`）、原生产物库命名（`names.sh` 的 crate 输入与源码键）、Windows / Linux CMake（`native/fushi_native_libs.cmake`，`string(JSON)`，需 CMake 3.19+；登记表进 `CMAKE_CONFIGURE_DEPENDS`，改它会重配）、Linux app 出包核对（`tool/linux/build_bundle.sh`）、无头服务端 bundle 的 Rust crate 清单 / 拷贝 / 出包核对（`packages/fushi_server/tool/build_linux_bundle.sh`，读 `server: true`）、macOS「Bundle native libraries」阶段（`fushi/macos/bundle_native_libs.sh`）、iOS「Check native libraries (iOS umbrella)」阶段（`fushi/ios/check_native_libs.sh`）。
- **本机加载 prebuilt 前先核对戳记（2026-11-30）**：`tool/native_libs.ps1` / `tool/native_libs.sh` 备的每个库旁有 `<产物>.source` 戳记（源码键 + 大小 + mtime 的 .NET ticks；Python 写的与 PowerShell `LastWriteTimeUtc.Ticks` 写的互认，`native_crates_test.py` 在 Windows 上实测）。**入口按类收口**：`heavy.dart` 对本机执行的命令**一律先核对**，只放行明确不加载 / 不打包主机 prebuilt 的（`heavyCommandSkipsHostNativeLibs`：analyze、gradle / Xcode、`flutter build apk|appbundle|aar|ios|ipa|web`、`pub` / `format`）；`pre_push_check.dart` 的 app / 包 / golden 测试、`flutter_test_failures.dart`、`comprehensive_test_runner.dart`、dist_test 本机 worker 自己调；不经 heavy 自己起 Flutter 的脚本（`run_windows_itest.ps1`、`design_preview/render_previews.*`、melos 的 `test` / `dev`）写成 `dart fushi/tool/ensure_native_libs.dart [--wait-max-min=N] [--env=K=V] -- <命令>`：核对（必要时备库）和命令在**同一把** worktree 锁下（`runWithHostNativeLibs`；`--env` 只给命令，itest 隔离的 USERPROFILE / TEMP 不影响 cargo 找工具链）；构建容器里的 `tool/linux/floating_lyric_itest_in_docker.sh` 起测试前跑 `bash tool/native_libs.sh`（容器卷没有 .git、没有源码键，`native_libs.sh` 这时全部重编、不写戳记）。守卫 `fushi/test/tools/host_native_libs_entry_guard_test.dart` 扫 `*.ps1` / `*.sh` / `*.py` / `*.mjs` / `fushi/tool`、`tool`、`packages/*/tool` 下的 Dart 与 pubspec：起 `flutter test|drive|run` 的那一句不经 heavy、不是上面的形式、Dart 工具不真调 `ensureHostNativeLibs` / `runWithHostNativeLibs`、又不在台账里写明理由，就红（认真实调用，注释里提一句不算）。**流程**（`fushi/tool/test_flow/host_native_libs.dart`）：`native_libs.ps1 -Check` / `native_libs.sh --check`（= `native_crates.py host-stale`，退出码恒 0，结论只看首行 `status\t<fresh|prepare|dirty|external|blocked>`，Dart 只读这个词）→ 对不上就拿本 checkout 的 worktree 锁（等待上限跟 heavy 的 `--wait-max-min` / pre_push 的 `--gate-timeout-min`，超时报 `gives up`、heavy 退 75）（与本 checkout 的测试互斥、不占内存额度：测试正加载库时不换库，两个入口不同时备库）→ 锁内再核对 → 不带参数跑一次备库（戳记一致跳过 / 本机仓或兄弟 worktree 拷 / 否则编）→ 再核对，仍对不上或备不了就报错退出（heavy 退 69），heavy 拿到租约（已持 worktree 锁）后再只读核对一次，等队期间被别的入口换了库就重新备或拒跑；不拿旧库跑（起因：#4690 改了 fushi_fsrs 内核，本机 11-29 的旧 DLL 让 engine / server 包测试成片报 `caches: missing defaultDeck` 伪红；反过来也会把 Rust 回归掩成假绿）。有未提交改动（.md 不算，与源码键同一个过滤）的 crate 戳记担保不了，每次交给 native_libs 按工作区源码增量编；`native_libs.sh` 只把 `key --require-clean` 的退出码 3 当「有未提交改动」，其它失败立即退出。**CI 不靠猜**：`host-test-env`（CI 的 `host-test-libs` action 导出）除了各 `<CRATE>_LIB` 还写 `FUSHI_HOST_LIBS_BUILT=server|all`，声明「这个范围的库由调用方按本次源码编好」，`host-stale` 见到它（且该范围的 `<CRATE>_LIB` 全设了，缺一个直接报错）答 `external`、不核对不备库——服务端门只编 5 个服务端库也照样是 external，不会退回去全编。**`<CRATE>_LIB` 覆盖**：设了就由调用方负责、不核对，但一律打出来（`override` 行，fresh 也打）；它只替代测试宿主加载的那一份（如 fushi_fsrs 的审计版），同一 crate 要随包的 prebuilt 照常核对。外包到 dist 的 run 由 worker 按快照源码编库（`worker_prepare.sh`，同一个 `key --features`）。戳记的位置 / 格式 / 判定只在 `native_crates.py`（`stamp-check` / `stamp-write` / `place` / `host-stale`）。**库和戳记一起换**（BUG-6898）：拷兄弟 worktree、取 / 存本机仓都走 `native_crates.py place`，拷贝保留来源 mtime，核对拷到的那一份，再在 `native/<crate>/prebuilt/.placing.lock` 的锁里把库与戳记一次换完；两个备库脚本自己不拷、不改名、不写戳记。编译期间源码变了的产物不写戳记、不进本机仓（BUG-7106）。`heavy.dart` 的绿结果缓存键随之升到 v3，丢掉旧库可能跑出的绿。**产物落位一律原子**：各 crate 的 `build_windows_dll.ps1` 经 `tool/native_atomic.ps1` 的 `Install-NativeArtifact`（同目录唯一临时名 + 一次 POSIX 语义改名），`build_linux_so.sh` / `build_macos_dylib.sh` 先 `cp` 到 `<产物>.$$.tmp`、后处理 / 核对完再 `mv -f`；不再 `rm -rf` 可能正被加载的 `id_audit/` 目录（守卫 `fushi/test/build/native_artifact_atomic_install_guard_test.dart`）。**fushi_fsrs 两份各用各的 target 目录**（审计那份 `target/id_audit/`）：共用一个时 feature 集来回切，每次都重编本 crate、重做 fat LTO——2026-11-30 Windows 实测，源码没动，普通 → 审计 → 普通，每次 201～202 秒；分开后没变的那份 0 秒（cargo Fresh）。
- **本机仓：同一份源码在一台机器上只编一次（2026-12-25，BUG-6492）**：`tool/native_libs.*` 备主机库与 Android 库都按「戳记一致跳过 → 本机仓拷 → 兄弟 worktree 拷 → 编」走，编完、拷完、甚至发现已在位时都补进仓。仓在 `%LOCALAPPDATA%\fushi-native-cache`（Windows）/ `~/.cache/fushi-native-cache`（Linux / macOS），`FUSHI_NATIVE_CACHE` 可改；布局 `<产物所在目录>/<源码键>/<文件名>`，每个目录留最近用过的 16 棵。以前主机库只能从还在的兄弟 worktree 拷：编过它的 worktree 一删，或两个新 worktree 同时开，就重编。**同一个键同一时刻只有一个 worktree 在编**（仓下 `building/` 的文件锁，进程没了系统自动放），别的等它编完再拷。**要编的 crate 不止一个就同时编**：互不依赖、各用各的 target。`-Crates a,b`（ps1）只备点名的。有未提交改动的 crate 没有键，不进仓、也不从仓取。源码键含整个 crate 目录（去掉 `.md`），所以只改 `tests/` 或别的平台的构建脚本也会换键、重编一次。
- **`fushi_fsrs` 的普通版与 `id_audit` 版同时编**：两份的 feature 集不同，共用 target 会互相覆盖同名 cdylib、每次重做 fat LTO，所以各用各的目录；时间几乎全在单线程的 fat LTO 上，三个平台的构建脚本都让两份 cargo 同时跑。
- **编译进调度器**：`tool/native_libs.*`、`tool/rust_test.sh`、`tool/cpp_test.sh` 有东西要编时自己进（[heavy-lease.md](heavy-lease.md) §1）。要编的库同时开始，各自经 `tool/compile_slot.py` 向调度器领编译线程，与别的 worktree、手敲的 cargo 共用整机一份（[编译线程](heavy-lease.md#编译线程)）；构建脚本里不要写死 `-j` / `--parallel`，否则会绕过它。sccache 的服务由 `native_libs.ps1` 在调度器作业之外起：在作业里起的会随作业结束被杀，别的 worktree 正用着它的编译跟着失败。
- **源码键只有一个实现**：`native_crates.py key <crate>` = sha256(`git ls-tree -r HEAD -- <paths>` 去掉 .md)。本机戳记、dist worker、CI 产物库（names.sh 在它上面再折进 runner 身份）都调这一个函数（`tool/native_crates_test.py` 用临时仓库核对各入口确实接到它，含 `native_libs.ps1 -PrintKeys`；这是接线核对，不是两份实现对拍）。`#[path]` 编进 crate 外源码时把文件加进登记表的 `external_sources`（BUG-4988）。
- **CI 路由认登记表**：凡是（直接或经 action / 脚本 / `flutter build`）读登记表的 workflow，`paths` 过滤必须放行 `native/crates.json` 与 `tool/native_crates.py`（跑 `flutter build windows` 的还要 `native/fushi_native_libs.cmake`）；`build-multiplatform.yml` 的 changes 路由同理。判据是「读登记表的文件」的传递闭包（`fushi/test/helpers/native_registry.dart`），不靠人记——守卫 `native_crate_registry_guard_test.dart`、`multiplatform_pr_gating_guard_test.dart`。
- **还在手写、由守卫对照登记表**（`fushi/test/build/native_crate_registry_guard_test.dart`）：构建 app 的 job（`flutter build windows|macos`、`flutter build apk`、模拟器上的 appSmoke）必须备齐该平台 `always` 的每个 Rust 库（逐 job 判定，覆盖全部 workflow；Android 用 `android-native-libs` 即满足）、iOS 伞形 crate 的 `[dependencies]` / `extern crate` / 导出符号阈值清单、CI workflow 的构建与出包核对（Windows / macOS / Android / iOS / 无头服务端）。跑 `flutter test` 的 job 不在这一类里了：每个都用 `.github/actions/host-test-libs`（只测无头服务端的带 `server: 'true'`；拿随包产物跑测试的 `linux-server` 把 `<CRATE>_LIB` 指向 bundle 里的库），守卫按这一条规则逐 job 判，没有例外表；用它的 job 不出桌面包 / 服务端发布 bundle（它备的库带测试 feature）。
- **手写接线只减不增**（棘轮 `native/crates_wiring_baseline.json`，`native_crates.py check` 判定）：逐 crate 复制的文件清单（各 crate 的 `build_*` / `verify_abi.sh`、逐 crate action、`native-*-gate.yml`）、点名两个以上原生库的文件及其点名集合（workflow、gradle、伞形库、CMake 里的 C/C++ 块……）、每个文件的 `verify_abi.sh` 调用点数。多一个就红（意思是：先把那一处改成读登记表）；少了要跑 `python tool/native_crates.py wiring --shrink` 收紧基线（有增长时它拒绝写）。
- **后续批次要迁的**（现在都被上面的棘轮卡着）：7 份 `verify_abi.sh` 与约 90 个调用点合成一个读登记表的驱动；`native-*-gate.yml` 合成一个由 plan job 出矩阵的 workflow；约 45 份 `build_*` 换参数化驱动；伞形 crate 的依赖段 / `extern crate` 生成；Windows / Linux CMake 里 fushi_torrent / fushidicts / aacs 的手写块；出包 job 里拿随包库跑 `dart test` 的步骤（`build-multiplatform.yml`、`release-server.yml`、`native-cache-warm.yml`、`native-compute-gate.yml`）仍逐步手写 `<CRATE>_LIB`，守卫的「跑测试的 job」规则只认 `flutter test`（它们测的是要发出去的库，不能用带测试 feature 的 `host-test-libs`；等出包步骤改成读登记表的驱动时，环境变量一并由 `host-test-env` 同源导出）。fushidicts（C++）已不在此列：它登记成 `host_test_lib`，与 Rust 库同走 `host-test-libs` action，测试 job 的 `FUSHI_DICTS_LIB` 由 `host-test-env` 导出，专用的 `fushidicts-linux` action 与 `main.yml` / `release.yml` 里的专用 job、手写变量已删（见上面「从它派生」）；拿随包库跑测试的出包 job（`build-multiplatform.yml` 的 linux-server）仍属前一项，照旧手写。
- **`host-test-libs` 还没量过的两件事**（2026-11-28，改动后尚无真实 runner 数据，第一次全量 CI 后回填或调整）：`golden-tests.yml/goldens`（windows-latest）与 `ci-config-gate.yml/guards` 不挂 rust-cache，各自冷编全部主机测试库（SRS 内核编两份），两个 job 的 `timeout-minutes` 都是 45，冷编耗时离它多远没有实测；`main.yml` / `release.yml` 的生产者 job 用一个 rust-cache 条目装所有主机测试库的 target 目录，体积比原来只缓存 SRS 内核时大，`workflow_cache_quota_guard_test.dart` 不覆盖 rust-cache。
- 新增一个原生库：登记表加一项 → `python tool/native_crates.py check` → 按守卫与棘轮报的缺口处理（棘轮红 = 那一处该先迁成读登记表，不是往基线里加）。下面各节里「逐端接线」的描述以登记表为准。

## 互联 P2P 隧道原生库 fushi_p2p（Rust / iroh）

- 源码 `native/fushi_p2p/`（Rust crate，C ABI）+ 纯 Dart FFI 包 `packages/fushi_p2p/`。每端一个构建脚本，产物落 `native/fushi_p2p/prebuilt/<平台>/`（不入库）：`build_windows_dll.ps1` / `build_android_so.{ps1,sh}` / `build_linux_so.sh` / `build_macos_dylib.sh`（只出 arm64）/ `build_ios_staticlib.sh`（staticlib + xcconfig 片段）。
- **五端都是硬依赖（登记表 `required: always`，2026-11-28 起；以前是「prebuilt 有则随包」）**：缺 prebuilt 时 Windows / Linux CMake 配置期 `FATAL_ERROR`、macOS Runner 构建阶段 `fushi/macos/bundle_native_libs.sh` `exit 1`、Android `checkFushiNativeLibs`（挂每个变体的 `merge*JniLibFolders`）失败、iOS 编译前 `fushi/ios/check_native_libs.sh` 失败，Debug 构建也一样；`tool/bootstrap.*` / dist worker 事先备好（见上「原生库登记表」）。iOS 链的是伞形静态库 `native/fushi_ios_umbrella`（登记表里 `via: fushi_ios_umbrella` 的成员合一、Rust std 只有一份；多份单独 .a 同时 `-force_load` 会撞重复 std 符号），经 `fushi/ios/Flutter/*.xcconfig` 的 `#include?` 引它生成的 xcconfig 给 `OTHER_LDFLAGS` 加 `$(FUSHI_IOS_NATIVE_LDFLAGS)`（`-force_load` 静态库，Dart 侧 `DynamicLibrary.process()`）。没装 Rust 的机器出不了包（bootstrap 缺 cargo 直接失败）。Dart 侧没有「库加载失败 → 能力不可用」的分支（2026-11-29，拍板台 design-arch-b1-native-no-fallback）：登记表 `always` 的库加载不了一律抛带库名与候选路径的错误（统一的 `NativeLibraryUnavailableError`），`fushi_p2p` 也是主机测试库；结构守卫 `fushi/test/build/native_always_no_fallback_guard_test.dart` 挡可空加载入口与吞加载异常。
- **发布包的保证在 CI**：`release.yml`（Android arm64-v8a / armeabi-v7a / x86_64）、`release-desktop.yml`（Windows / macOS arm64 / iOS device）、`release-server.yml`（Linux / Windows）都在出包前跑 Rust 构建，**失败即 job 失败**（与 libtorrent 同口径），出包后再核对库真的进了包（APK 每个带 `libflutter.so` 的 ABI、Windows bundle、macOS Frameworks 里的 dylib 恰好是 arm64、iOS Runner 导出 `fp2p_*`、服务端拿 bundle 里那份跑真隧道测试）。PR 上 `build-multiplatform.yml` 覆盖 Windows / macOS / iOS 三个 app 端与 Linux 服务端 bundle（`linux-server`；Linux、Windows 还跑 `packages/fushi_p2p` 真隧道测试；改到 `native/fushi_p2p/**` 或 `packages/fushi_p2p/**` 时路径门四个 job 全开），`native-p2p-gate.yml` 补 Android 三 ABI 交叉编译。工具链版本见上文「工具链版本」。
- 真隧道测试在库加载失败时**直接红**（`NativeLibraryUnavailableError`），CI 以退出码为判据；`native/fushi_p2p/verify_abi.sh` 按 Dart 绑定 lookup 的 `fp2p_*` 名核对导出表。细节见 [native/fushi_p2p/README.md](../../native/fushi_p2p/README.md)。

## SRS 排程内核原生库 fushi_fsrs（Rust / fsrs-rs）

- 源码 `native/fushi_fsrs/`（Rust crate，C ABI）+ 纯 Dart FFI 在 `packages/fushi_srs/lib/src/ffi/`。构建脚本与 fushi_p2p 同形：`build_windows_dll.ps1` / `build_android_so.{ps1,sh}` / `build_linux_so.sh` / `build_macos_dylib.sh`（只出 arm64），产物落 `native/fushi_fsrs/prebuilt/<平台>/`（不入库）。
- **硬依赖（登记表 `required: always`，2026-11-28 起；以前是 copy-if-present）**：Windows / Linux CMake、Android `checkFushiNativeLibs`（挂每个变体的 `merge*JniLibFolders`）、macOS Runner 构建阶段 `fushi/macos/bundle_native_libs.sh`、iOS 编译前的 `fushi/ios/check_native_libs.sh` 缺库即构建失败（Debug 也一样），与 fushi_compute 同一口径。
- **iOS 经伞形库链入**：两份 Rust staticlib 同时 `-force_load` 会撞重复的 Rust std 符号，所以 iOS 链的是伞形库 `native/fushi_ios_umbrella/`（`fp2p_*` + `ffsrs_*` + 其余成员合一，登记表 `via: fushi_ios_umbrella`），Runner 编译前由 `fushi/ios/check_native_libs.sh` 核对伞形库在位且导出 `ffsrs_abi_version`（细节见 [native/fushi_fsrs/README.md](../../native/fushi_fsrs/README.md)「iOS」）。
- **发布包的保证在 CI**（同 fushi_p2p 口径）：`release.yml`（Android 三 ABI）、`release-desktop.yml`（Windows / macOS arm64）、`release-server.yml`（Linux / Windows）出包前跑 Rust 构建，**失败即 job 失败**，出包后核对库进了包（APK 每个带 `libflutter.so` 的 ABI 都有 `libfushi_fsrs.so`、Windows bundle 有 `fushi_fsrs.dll`、macOS Frameworks 里的 dylib 恰好是 arm64 且导出 `ffsrs_*`）。fushi_fsrs **不进原生产物持久库**（冷编便宜），只靠 `Swatinem/rust-cache`；Rust / cargo-ndk 版本读 `native-store-names` 的 `p2p_rust` / `cargo_ndk`，与 fushi_p2p 同源。PR 上 `build-multiplatform.yml` 覆盖 Windows / macOS / iOS（伞形库）/ `linux-server`，`native-fsrs-gate.yml` 补 Android 三 ABI 与 `cargo test`。

## 计算内核原生库 fushi_compute（Rust：哈希 / 图像 / 文本）—— **硬依赖**

- 源码 `native/fushi_compute/`（Rust crate，C ABI `ffc_*`，`opt-level = 3`）+ 纯 Dart FFI 包 `packages/fushi_compute/`（各域绑定在 `lib/src/<域>/`）。构建脚本与 fushi_fsrs 同形：`build_windows_dll.ps1` / `build_android_so.{ps1,sh}` / `build_linux_so.sh` / `build_macos_dylib.sh`（只出 arm64，部署目标 13.4）；iOS 不单独出件，只进伞形库。产物落 `native/fushi_compute/prebuilt/<平台>/`（不入库）。`verify_abi.sh` 只用 nm 抽导出名、交给 `python tool/native_crates.py abi-verify fushi_compute` 按集合求差（不在 shell 里 sort / comm：sort 按 locale 排，macOS 上会把导出了的符号报成缺失）；期望集只在那里派生（`abi-expected` 输出同一个集合：绑定 `lib/` 下所有 `NativeFn('ffc_…', …)` 声明与 spec 的 `abiSymbol`（绑定只经 `NativeFn` 查符号，报错标签也取自它，裸 lookup / 非字面量符号名 `check` 判红，BUG-5776）∪ NativeCalls 用插值查的 `ffc_free_bytes` / `_free_string` / `_last_error` ∪ 登记表 `linked_symbols` 的 `fcp_*`），新增域自动跟上；`native_crates.py check` 拿同一个集合核对 Rust 源码。
- **Kindle 电子书**（`src/kindle/`，`ffc_kindle_unpack` / `ffc_kindle_inspect`）：mobi / azw / azw3（KF7、KF8、混合文件；PalmDOC 与 HUFF/CDIC）是 EPUB 的另一种**容器**，Rust 一次展开成解开的 EPUB 目录树，之后与 `.epub` 走同一条管线。Dart 侧的扩展名登记源是 `packages/fushi_engine/lib/epub/epub_container.dart`（各入口都从它派生，守卫 `fushi/test/media/import/book_format_whitelist_sync_guard_test.dart` 挡住再单写 `== '.epub'`），容器种类按内容认。有加密的只报错、不解密；解出的一切都从同一份预算（`budget.rs`）里扣，区间重叠 / 乱序按坏文件拒；KFX / Topaz / 印刷复刻版不支持。样本与生成法见 `testdata/kindle/README.md`。
- **缺库 = 构建失败**（所有者拍板：不维护 Dart 与 Rust 两份实现，没有 Dart 回退）。Windows / Linux CMake 配置期 `FATAL_ERROR`；macOS Runner 构建阶段 `fushi/macos/bundle_native_libs.sh` `exit 1`；iOS Runner 在编译前跑 `fushi/ios/check_native_libs.sh`（伞形库缺失、`FUSHI_IOS_NATIVE_LDFLAGS` 为空或 `.a` 不导出 `ffc_abi_version` 都失败——注意这让 iOS 构建从此必须先编伞形库，fushi_p2p / fushi_fsrs 也随之一起到位）；Android `checkFushiNativeLibs`（挂每个变体的 `merge*JniLibFolders`）按 Flutter 传的 `target-platform` 逐 ABI 查登记表里 `always` 的每个 `.so`；无头服务端 bundle 由 `release-server.yml` 硬拷贝。守卫 `fushi/test/build/native_crate_registry_guard_test.dart`。
- **本地前提**：要装 Rust（cargo）。`tool/setup_worktree.ps1` → `tool/bootstrap.ps1` 在 pub get 之后按主机平台编一次（Windows `build_windows_dll.ps1`，Linux / macOS 对应 sh；`tool/bootstrap.sh` 同理），没有 cargo 直接报错失败；显式跳过用 `-SkipNativeCompute` / `FUSHI_BOOTSTRAP_SKIP_NATIVE_COMPUTE=1`。编 Android 包另需 NDK + `cargo install cargo-ndk`，先跑 `build_android_so.ps1 -Abis <要出的 ABI>`。`flutter test` / `dart test` 由 `FUSHI_COMPUTE_LIB`（绝对路径）或加载器在测试宿主下向上找 `native/fushi_compute/prebuilt/<平台>/` 定位。
- **CI**：跑 Dart / Flutter 测试的 job（`main.yml` build / unit-tests / affected-tests、`release.yml` tests、`server-gate.yml`、`golden-tests.yml`、`ci-config-gate.yml`）一律经 composite action `.github/actions/host-test-libs` 备齐登记表里全部主机测试库并导出 `<CRATE>_LIB`（清单、测试 feature、环境变量名都读登记表，workflow 里不列库名；导出前按 `tool/native_crates.py host-test-checks` 逐库逐 feature 跑 crate 自己的 `verify_<feature>.sh <库> absent|present` 做产物级核对，自己编的与从 artifact 下载的都查；`main.yml` / `release.yml` 由 `host-test-libs` job 编一次、以 artifact 交给各分片；工具链经 `setup-fushi-rust` 读根 `rust-toolchain.toml`）。出 APK 的 job 的 Android `.so` 由 `.github/actions/android-native-libs` 按 ABI 交叉编。出包 job（`release.yml` Android 三 ABI、`release-desktop.yml` Windows / macOS / iOS、`release-server.yml` Linux / Windows、`build-multiplatform.yml` 四端）各自带 rust-cache 构建，失败即 job 失败，出包后硬核对（APK 每个 ABI、Windows bundle、macOS Frameworks 的 install name / arm64 / 符号 / ctypes 调 `ffc_abi_version` == 1、iOS Runner 导出 `ffc_*`），Windows 与 Linux 服务端再拿真库跑 `packages/fushi_compute` 整个 test 目录（缺库直接红，退出码就是判据）。PR 上 `native-compute-gate.yml` 补 Android 三 ABI 与 `cargo test --release --locked`。

## RWKV-Instant 排程推理原生库 fushi_rwkv（Rust，AGPL-3.0-or-later）—— **硬依赖**

- 源码 `native/fushi_rwkv/`（C ABI `frwkv_*`，`opt-level = 3` + LTO，`panic = "unwind"`）+ Dart FFI 包 `packages/fushi_rwkv/`（`FushiRwkv.load`，环境变量 `FUSHI_RWKV_LIB`）。接线**逐项照抄 fushi_compute**：同名构建脚本 `build_windows_dll.ps1` / `build_android_so.{ps1,sh}` / `build_linux_so.sh` / `build_macos_dylib.sh`（arm64，部署目标 13.4，`/usr/bin/strip -x` + dlopen 冒烟），产物落 `native/fushi_rwkv/prebuilt/<平台>/`；iOS 只进伞形库 `native/fushi_ios_umbrella`（`IOS_NATIVE` 持久库件名随之带上 `native/fushi_rwkv`）。`verify_abi.sh` 经 `python tool/native_crates.py abi-verify fushi_rwkv` 核对，期望集 = `abi-expected fushi_rwkv`（绑定 `lib/` 下的 `NativeFn('frwkv_…', …)` 声明与 spec 的 `abiSymbol`；`check` 核对它们都是 `src/` 的导出）；也认 Windows PE（取 `llvm-nm` 同目录的 `llvm-readobj` 读导出表）。
- 缺库 = 构建失败：Windows / Linux CMake `FATAL_ERROR`（`FUSHI_RWKV_DLL` / `FUSHI_RWKV_SO`）、macOS `fushi/macos/bundle_native_libs.sh` `exit 1`、iOS 编译前 `fushi/ios/check_native_libs.sh`（伞形库不导出 `frwkv_abi_version` 即失败）、Android `checkFushiNativeLibs`（挂每个变体的 `merge*JniLibFolders`，不挂 `preBuild`）。本地 `tool/bootstrap.ps1` / `bootstrap.sh` 按登记表与其它 Rust 库一起备，`-SkipNativeCompute` 整批跳过。守卫 `fushi/test/build/native_crate_registry_guard_test.dart`。
- **CI**：测试 job 经 `.github/actions/host-test-libs`（读登记表，与 fushi_compute 等一起备并导出 `FUSHI_RWKV_LIB`）、出 APK 的 job 经 `.github/actions/android-native-libs`；出包 job 与 fushi_compute 同处各带 rust-cache 构建并出包后核对（APK 每个 ABI、Windows bundle、macOS Frameworks、iOS Runner 导出 `frwkv_*`、服务端 Linux / Windows bundle），dlopen 冒烟比对的 ABI 版本从 `src/lib.rs` 的 `ABI_VERSION` 读、不写死。PR 上 `native-rwkv-gate.yml` 跑三种 CPU 内核的 `cargo test --release`（权重与小模型包按 `fetch_model.sh` 钉的两个 SHA-256 缓存）+ Android 三 ABI 真编与符号核对。
- **许可**：fushi_rwkv 是 AGPL-3.0-or-later（推理核心搬自 kuma3-anki-core，所有者 2026-10-19 拍板接受，见 `native/fushi_rwkv/UPSTREAM.md`）。动态加载它的四端 app 与静态链它的 iOS 伞形库 / Runner 都随之受 AGPL 约束（GPL-3.0 第 13 条允许与 AGPL-3.0 合并分发）。

## Windows 资源管理器封面缩略图 fushi_shell_thumbs（Rust，只随安装包）

- 源码 `native/fushi_shell_thumbs/`（拍板台 WoAtPpuvwm）：资源管理器里 epub / cbz / cbr / cb7 / pdf 显示封面。两个产物：`fushi_shell_thumbs.dll`（COM 进程内服务器，`IInitializeWithFile` + `IThumbnailProvider`）和 `fushi_shell_thumbs_host.exe`（每张缩略图一次性的宿主进程）。设计与边界见该目录 `README.md`。
- **不是 app 进程的依赖**：不进 CMake bundle、不进 `tool/native_libs.ps1`；只由 `_build-windows.yml` 的「Build and bundle fushi_shell_thumbs」步（`build_windows_dll.ps1 -InstallDirectory <Release>`，签名之前）放进 Release 目录，`fushi.iss` 的 `bookassoc` 任务按用户（`HKCU64`）注册。
- **为什么进程内 + 自己的宿主进程**：系统缩略图隔离进程（COM Surrogate）激活不到 HKCU 注册的 CLSID（2026-11-16 实测 `REGDB_E_CLASSNOTREG`），本安装器又是 `PrivilegesRequired=lowest`，所以 `DisableProcessIsolation=1`。explorer 里的 DLL 不解析文件，只把路径交给宿主进程（job 对象限 1 GiB、15 秒超时、普通优先级——低优先级在满载机器上会被饿到超时），宿主用 `{app}\7za\7z.dll`（rar / 7z）和 `{app}\pdfium.dll`（pdf）。升级时被 explorer 占着的旧 DLL 由 `[Code] FushiSetAsideThumbnailHandler` 改名挪开。
- 本地：`cargo test --profile quick`（端到端测试要 `FUSHI_TEST_7Z_DIR` / `FUSHI_TEST_PDFIUM_DLL`，没给就 SKIP 那几条）；`examples/probe.rs` 对真实文件出 PNG。PR 上 `native-shell-thumbs-gate.yml` 用钉死 SHA-256 的真 7z.dll / pdfium.dll 跑 `cargo test --release --locked`（`FUSHI_THUMBS_REQUIRE_DEPS=1`，缺依赖判红）。

## Rust 本地开发循环（quick profile）

- **改 Rust 时的「编译—测试」循环一律用 `quick` profile，不用 `--release`**：在 `native/<crate>/` 下
  `cargo test --profile quick --lib <过滤>`。带 feature 的照加（fushi_fsrs 的 `--features id_audit`）；有 `tests/*.rs`
  集成测试的 crate（fushi_music / fushi_rwkv / fushi_corpus）按需去掉 `--lib` 或写 `--test <名>`。profile 定义在仓库根
  `.cargo/config.toml`（cargo 从工作目录逐级向上找，所以在仓库任意子目录、或从根目录带 `--manifest-path` 都生效）。
- **为什么**：各 crate 的 `[profile.release]` 是出包配置（`lto = true` + `codegen-units = 1`）——改一行就把整个 crate 连同全部
  依赖重新做一遍 fat LTO，而且基本单线程；`cargo test --release` 还要把库本体（cdylib + staticlib）和测试可执行文件各做一遍。
  `quick` 继承 release（优化级别、各包 `opt-level` 覆盖、`panic`、不开 `debug-assertions` / `overflow-checks` 都不变，测试的
  运行语义与 CI 的 `cargo test --release` 相同），只改编译方式：不做 LTO、256 个 codegen unit、增量编译、不 strip（panic 回溯
  带函数名）。
- **实测**（2026-11-11，i5-12600KF，fushi_fsrs 6.8 万行，机器同时有其他会话在编）：

  | | `--release` | `--profile quick --lib` |
  |---|---|---|
  | 改一行后重编到可跑测试 | 7～15 分钟 | **8～9 秒** |
  | 全新 target 冷编（含依赖） | 约 15 分钟 | 2.5～5.5 分钟（看机器负载） |
  | 一轮「test + `id_audit` test + build」 | 约 40 分钟 | —— |
  | 全量 384 个测试（同负载背靠背） | `cargo test` 16 线程 263～301 秒 | `tool/rust_test.sh` 12 进程 **133 秒** |

- **`--lib`**：不带它，`cargo test` 会把库本体与测试可执行文件各编一遍；测试都写在 crate 内（`#[cfg(test)]`）的 crate
  （fushi_fsrs / fushi_compute / fushi_web_core）加 `--lib` 只编测试那一份，doctest 也跳过。
- **`--release` 只在三种时候用**：① 出产物（`build_*` 脚本、`tool/native_libs.ps1`，给 app 与 `flutter test` 用的库必须是
  release）；② 量性能（基准、README 里的耗时——`quick` 没有跨 crate 内联，**不要在 `quick` 下量性能**）；③ 复核只在 LTO /
  单 codegen unit 下才出现的问题。全量 `cargo test --release --locked` 由 PR CI 的 `native-*-gate.yml` 跑，本地不拿它当循环，
  一个分支至多 push 前跑一次。
- **整套原生测试直接敲**：`bash tool/rust_test.sh <crate>`、`bash tool/cpp_test.sh`（词典引擎的 ctest）。有空闲的云端 Linux 机器就在那边
  编、跑，日志和退出码回到这里；没有就立即在本机跑。带名字过滤的几条测试始终在本机直接跑。Windows 专有的结果就用带名字过滤的几条在本机验。
- **一个 worktree 一个 target 目录（默认的 `native/<crate>/target/` 就是），不必另设 `CARGO_TARGET_DIR`**。跨 worktree
  共用一个目录曾经会静默拿错产物：cargo 给工作区内 crate 算单元哈希用的是相对工作区的路径，不同 worktree 的 `fushi_fsrs`
  是**同一个哈希**，新鲜度只比源文件 mtime——实测 B 侧加了一个必挂的测试，`cargo test` 0.3 秒报 6 passed、exit 0，用的是
  A 侧的产物。现在有两半接线防它：仓库根 `.cargo/config.toml` 的 `[env]` 把本 worktree 根目录放进 `FUSHI_WORKTREE_ROOT`
  （`relative = true`），每个 crate 的入口文件 `option_env!` 读它一次，cargo 把值记进新鲜度指纹，换 worktree 就判 dirty 重编
  本仓 crate（依赖不重编；值不进产物）。新加 crate 必须带上入口文件里那一行，守卫
  `fushi/test/build/native_crate_worktree_fingerprint_guard_test.dart`。仍然不建议共用：并发构建互相等目录锁，来回切换每次
  都要重编本仓 crate；**还没合到这份接线的旧分支共用目录照旧会拿错产物**。同一个 worktree 里的多个子代理共用它是对的。
- **跑一大批测试用 `bash tool/rust_test.sh <crate> [过滤...]`**（`--features <f>`、`--jobs <n>`、`-- <libtest 参数>`）：用
  `quick` 编一次，再把测试分给多个**进程**跑，退出码 0 = 全部通过且报告的测试数等于选中的数。fushi_fsrs 的测试在同一个进程
  里多线程跑不快（16 个测试单线程 7 秒，16 线程反而 11～18 秒；分到 8 个进程则 8 倍工作量只多三成时间）。同负载背靠背
  实测全量 384 个测试：`cargo test` 16 线程 263～301 秒，本脚本 12 进程 133 秒（机器闲时 85 秒）。跑个别测试直接
  `cargo test --profile quick --lib <过滤>` 即可。
- **为什么进程内多线程不快**：SQLite 的内存统计（`SQLITE_DEFAULT_MEMSTATUS`，默认开）让进程内每一次 SQLite 分配 / 释放都过
  同一把全局锁，而测试是多线程同时建库、建表、预编译语句，分配极密。对照实验：用 `-DSQLITE_DEFAULT_MEMSTATUS=0` 重编后
  同一批 16 个测试 1 / 4 / 16 线程是 7 / 3 / 3 秒，全量 16 线程 149～209 秒（开着是 337 秒，同负载背靠背）。已排除的：
  SQLite 全局页缓存（`SQLITE_ENABLE_MEMORY_MANAGEMENT`）、Rust 堆分配器。**生产构建没有关它**：`ffsrs_store_diag_counts`
  靠它报 SQLite 堆用量与高水位（移动端内存耗尽闪退的取证，BUG-4075，`store::ffi::tests::diag_counts_*` 钉着），而只读查询受
  这把锁的影响不大——K 条只读连接各跑同样多的「取行 + JSON 取值 + 排序 + 分组」查询，吞吐开 / 关分别是 2 条 1.54× / 2.02×、
  4 条 2.47× / 2.84×、8 条 2.52× / 2.63×。要在生产关掉它，得先给诊断换一个不靠全局统计的读数（例如按连接的
  `sqlite3_db_status`）。分进程跑时每个进程各有一把锁，所以脚本不改被测对象就拿到了并行。
- **循环里不跑两遍全量**：fushi_fsrs 的 `--features id_audit` 给 Dart 桥的 query / exec 路径加了 ID 绑定审计
  （`ids::audit::take`），默认构建没有；CI 两种都跑。本地按改动选一种——动了桥、ID 绑定或经桥执行的 SQL 就带
  `--features id_audit`，否则跑默认构建——两遍都跑留给 CI。
- **测试可执行文件的全局分配器只在量内存时记账**（`native/fushi_fsrs/src/store/sync2/mem_bench.rs`）：它原先对每次分配 / 释放
  都写同一条缓存行上的两个原子量，16 个测试线程互相抢，CPU 时间放大 27 倍（同一批测试单线程 6 秒、16 线程 170 秒）。给测试
  加全局状态（分配器、计数器、全局锁）前先想清楚它在 16 个线程下的代价。
- **sccache（可选）**：`tool/native_libs.ps1` 发现装了就自动挂上。实测只对冷编有用且有限：换一个 target 目录后 146 次可缓存编译只命中 26 次
  （带 build script 的依赖把 `OUT_DIR`——在 target 目录下——编进产物，下游跟着失配），冷编 153 秒 → 92 秒；对「改一行重编」
  没有帮助（工作区 crate 开了增量，sccache 不缓存增量编译）。缓存目录用 sccache 自己的配置文件指定（打算放
  `D:\dev-cache\sccache`、别落 C 盘；**2026-11-17 核对时 Windows 开发机没有配置文件**，用的是默认的
  `%LOCALAPPDATA%\Mozilla\sccache\cache`，约 6.7 GB）。
  **它也缓存 C 编译**：cc crate（`cc-rs`）见到 `RUSTC_WRAPPER` 的文件名是 `sccache` 就把 C 编译器也包进去
  （cc 1.10.0 `src/lib.rs` `rustc_wrapper_fallback`），所以 zstd-sys / libsqlite3-sys 的 `.o` 也进同一个缓存。C 的缓存键
  不含 target 目录：换一个 `CARGO_TARGET_DIR` 冷编 zstd-sys，25 个 C 编译全部命中（2026-11-17 实测）。手敲的
  `cargo build` / `cargo test --profile quick` 不设 `RUSTC_WRAPPER`，不经过 sccache。
- **本机故障：zstd-sys 报 `LNK1106: invalid file or disk full: cannot seek to 0x250E`（2026-11-17）**。表现：
  `setup_worktree` / `tool/native_libs.ps1` 编 fushi_fsrs 时 zstd-sys 的 build script 失败，lib.exe 打 `libzstd.a` 报
  `4f97f2375d6aa471-entropy_common.o : fatal error LNK1106`；删掉 build 目录、换 worktree 重编都一样；手敲
  `cargo build --profile quick` 却能过。PR #3563 / #3577 / #3579 的 worktree 都撞过。
  - **根因（本机环境，不是仓库脚本）**：sccache 缓存里 entropy_common.c 那一项存的是一个被截断的 COFF 对象。证据：
    00:01～03:27 之间 24 次失败（14 个不同 worktree、4 个 workflow）报的都是同一个文件、同一个偏移 `0x250E`，
    而正常的 entropy_common.o 是 10591 字节（`0x295F`），偏移 0x250E 落在文件内——每次读到的是同一份更短的字节，不是随机写坏；
    24 次全都开着 sccache（日志里有「rustc 编译缓存：sccache」）；C 缓存键不含 target 目录（见上一条），所以删 build 目录、
    换 worktree 都拿回同一份坏对象；quick profile 能过是因为手敲的命令没挂 sccache，不是因为 profile。03:43 起同样的
    构建全部恢复（缓存项被重写过），之后再没复现：2026-11-17 13:03 起在新 worktree 里经 sccache 冷编 zstd-sys 与
    `build_windows_dll.ps1 -IdAudit` 都过了 lib.exe 这一步；把缓存里 720 个 C 对象逐个按 COFF 头核对，没有截断的。
    坏项当初怎么写进去的没能还原（事后没有现场）；同一时段本机的提交内存（commit charge）顶着上限（见下一条），这是最可能的诱因，
    但没有直接证据。已排除：磁盘满（D: 剩 296 GB、C: 剩 309 GB）、路径长度（报错的是 out 目录里的相对文件名，
    其他 worktree 同长度路径能过）、cc 选错工具链（本机 PATH 上没有 gcc / clang / cc，日志里调的是 MSVC 的
    `HostX64\x64\lib.exe`）、多个构建并发写同一 target（每个 worktree 各有 target，cargo 对同一 target 加锁）。
  - **处置**：同一个 `.o` 反复报 LNK1106 / 「invalid file」、删 build 目录不管用时，带 `SCCACHE_RECACHE=1` 重编一次——
    sccache 对这次构建的每个编译都不读缓存、重编并覆盖缓存项（实测 zstd-sys 26 个编译全部「Forced recaches」）：
    `$env:SCCACHE_RECACHE = '1'; powershell -ExecutionPolicy Bypass -File native/fushi_fsrs/build_windows_dll.ps1 -IdAudit; Remove-Item Env:SCCACHE_RECACHE`。
    要彻底清就 `sccache --stop-server` 后删缓存目录。不要拿 `-SkipNativeCompute` 绕过去（测试会跑在旧的原生库上），
    也不要在脚本里加失败重试——坏项在缓存里，重试只会再拿到它。
- **本机故障：编 fushi_fsrs 时 rustc 报 `memory allocation of N bytes failed`（`STATUS_STACK_BUFFER_OVERRUN`，2026-11-17）**：
  是整机提交内存耗尽，不是 rustc 或仓库的问题。实测：13:05～13:19 连续两次 `build_windows_dll.ps1 -IdAudit` 在第二份
  （id_audit）库上报分配 2 MB / 50 MB 失败，当时空闲物理内存还有 20 GB 以上；同期采样提交内存 161.8 / 162.8 GB（页面文件
  系统托管、上限随用随涨），单个 rustc 只占约 1.5 GB，大头是别的进程（一个与本仓无关的 Python 推理进程 46 GB、58 个
  claude 进程合计 26 GB）。第三次同样的命令在负载回落后两份库都编过了。处置：先看任务管理器「性能 → 内存 → 已提交」，
  离上限近就等其他重负载结束或调大页面文件再编；同样不加重试。
- **改一行重编的时间花在哪**（2026-11-17，rustc 1.95，fushi_fsrs `cargo test --profile quick --lib --no-run`，
  `RUSTC_WORKSPACE_WRAPPER` 给本 crate 加 `-Ztime-passes`，依赖不受影响；机器上同时有别的会话占满 CPU）：rustc 本体每次
  15～17 秒，其中宏展开（`expand_crate`，整个 crate 每次重做、不走增量）3.3～4.4 秒、codegen 约 2.8 秒、写增量缓存
  （`serialize_dep_graph`）1.7～2.6 秒、链接（`run_linker`）link.exe 2.0～3.0 秒 / rust-lld 0.9～2.0 秒，其余是类型检查等
  查询。cargo 自身的空跑开销 0.4～0.5 秒。**端到端计时在这台机器上不可信**：同一操作在别的会话占满 CPU 时 14～50 秒乱跳，
  比任何配置差异都大，比较配置要看 `-Ztime-passes` 的分项。
  - **链接器不换**：rust-lld 每次省约 1 秒（约 6%），但链接器只能按 target 配，不能只给 `quick`——会连带改掉出包的
    cdylib / staticlib 和 CI 的 Windows 构建，收益配不上这个风险。
  - **Defender 实时扫描在本机是关的，但卡巴斯基（Kaspersky Internet Security 21.x，服务 `AVP21.26`）开着**，它的文件过滤
    驱动对每次开文件都生效（增量缓存、`.rlib`、链接产物都在其中）。排除目录要在卡巴斯基界面里由机主手动加
    （worktree 根、`~/.cargo`、`~/.rustup`、各 target 目录），命令行改不了；加了以后用上面的分项方法复测
    `serialize_dep_graph` / `run_linker` 再下结论。
- 旧分支 / 还没合到这份配置的 worktree：本机 `~/.cargo/config.toml` 里放同一段 `[profile.quick]` 即可（Windows 开发机
  2026-11-17 补上——此前文档写「已放」，实际文件不存在，旧分支上 `--profile quick` 会直接报找不到 profile）；
  `[env]` 那一段只能跟仓库走（要按 worktree 解析路径），旧分支没有。
