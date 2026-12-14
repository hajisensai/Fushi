# P4 · Rust 动态库合并评估：Windows x64 先行（2026-12-12）

**建议保留四端分库，生产切换另行拍板。** 这次只在 Windows x64 做了受控实验。单 DLL 比现有七库合计小 10.82 MiB（22.30%）。全用时载入加握手的中位数少 2.07 ms，只用 compute 时多 0.85 ms。缺少实际启动路径、其他三端和局部改动重编数据，现阶段不足以确认全平台净收益。

依据为[总方案 P4](2026-11-28-architecture-redesign.md)与[原生审计的核验修正版](../reviews/2026-11-28-architecture-audit/native-rust-ffi.md#single-native-cdylib)。测量基线为 `746b88c0282a8a4d53d8211de44d6ba457180f80`。

## 当前范围

[登记表](../../native/crates.json)里有 Dart 绑定的七个 Rust crate 在 Windows、Linux、macOS、Android 均为 `always`。审计时部分库在 Debug 可缺省的前提已经改变。只比较这七个库，排除 C/C++ 库、安装器组件、独立可执行文件和 Flutter 运行时。保留现有 Dart 端逐库 ABI 版本，合库本身不会把七份 ABI 契约变成一份。

| 平台 | 当前形态 | 本轮证据与后续验证 |
|---|---|---|
| Windows x64 | 七个 DLL | 实测下表中的文件大小、Cargo 编译和新进程载入。未测签名、安装包压缩、Flutter 首帧和业务吞吐 |
| Linux x64 | 七个 .so | 仅核对登记与接线。要测目标发行环境的动态依赖、dlopen、压缩包和服务端独立子集 |
| macOS arm64 | 七个 .dylib | 仅核对登记与接线。要测 strip、install name、签名后加载与实际启动 |
| Android | arm64-v8a、armeabi-v7a、x86_64 各七个 .so | 仅核对登记与接线。按 ABI 分别测 NDK 链接、QuickJS bindgen、JNI 库打包及真机载入，不能把三份文件总和当成单台设备收益 |
| iOS | 伞形 staticlib 链入 Runner | 只借用重导出与构建参数。静态链避免 Rust 重复符号，且音乐插件关闭，不作四端动态库的性能样本 |

## Windows 实测

Windows 11 10.0.26200，Ryzen 7 9800X3D（8 核 16 线程），Python 3.13.9 x64，Rust / Cargo 1.95.0，目标 `x86_64-pc-windows-msvc`。按登记顺序串行构建七库，再构建伞库。每次用空 target、已缓存的依赖源码、默认功能和 `--release --frozen`。沿用各库 Windows 构建命令，RWKV 只出 cdylib，其他拆库按各自清单编译。表中只统计最终 DLL，计时包含对应 Cargo 命令的全部产物。依赖求解准备、调度、ABI 检查和打包不计时。

| 产物 | 字节 | 冷编秒数 | 绑定符号 |
|---|---:|---:|---:|
| fushi_compute | 8,459,776 | 113.010 | 180 |
| fushi_fsrs | 17,356,800 | 347.753 | 36 |
| fushi_web_core | 5,571,072 | 100.696 | 29 |
| fushi_rwkv | 1,507,840 | 89.329 | 31 |
| fushi_music | 7,494,144 | 135.755 | 42 |
| fushi_corpus | 325,632 | 4.576 | 14 |
| fushi_p2p | 10,176,000 | 131.531 | 14 |
| **独立七库合计** | **50,891,264** | **922.650** | **346** |
| **实验单 DLL** | **39,541,248** | **729.520** | **346** |

每项冷编只跑一次，未隔离其他进程负载，不代表 CI 并行墙钟时间、缓存命中或改一行后的重建时长。本次伞库冷编少 193.130 秒（20.93%）。伞库构建过程中 Cargo 仍按各成员原有 crate-type 生成七个中间 DLL，耗时已计入，大小不计入交付文件。它们与伞库共用锁文件及根 profile，合计 49,968,128 字节。在这组条件下，单 DLL 仍小 10,426,880 字节（20.87%）。

独立七库、中间七库和最终单 DLL 均找到全部 346 个绑定符号，按上表顺序七个 ABI 版本分别为 5、8、1、8、5、2、1。另跑了 FSRS 的 `verify_raw_sql.sh` 和 `verify_id_audit.sh`，独立 FSRS 与单 DLL 均通过 `absent` 检查。编译保留现有 FSRS 警告，伞库还报告 FSRS 与 P2P 对 `ABI_VERSION` 的 Rust 通配重导出重名。C 侧版本函数各用独立前缀，已分别调用，未验证其余函数的业务语义。

### 载入计时

先用 [native_crates.py](../../tool/native_crates.py) 的 `abi_expected_set` 从绑定取期望集，分别查两组 DLL 的导出，并比较同名握手返回值。随后每个样本启新 Python 进程，四种场景每轮轮换起点，各 40 次。子进程只计绝对路径 `ctypes.CDLL` 载入和随后查找并调用 ABI 函数的耗时。表内单位为微秒，总计含载入，P95 取升序第 38 项。

| 场景 | 载入中位数 | 载入 P95 | 含握手中位数 | 含握手 P95 |
|---|---:|---:|---:|---:|
| 七库全用 | 3,369.00 | 4,113.90 | 3,464.50 | 4,487.60 |
| 单 DLL 全用 | 1,323.75 | 2,005.80 | 1,396.60 | 2,103.50 |
| 分库只用首个成员（compute） | 455.95 | 1,002.60 | 500.85 | 1,044.30 |
| 单 DLL 只用首个成员（compute） | 1,305.60 | 1,727.00 | 1,352.30 | 1,765.00 |

只用首个成员时（登记表顺序，当时是 compute）两组都只调 `ffc_abi_version`，全用时都调七个版本函数。父进程已读过 DLL，系统文件缓存可能命中。新进程首次打开库不等同于磁盘冷读，也不包含启动 Python、Dart 路径探测、函数绑定全集或业务初始化。两种场景的差值方向相反。决定是否切换时应按真实启动阶段用到的模块组合测量，不能直接把全用场景的差值当成应用启动提速。

## 依赖、缓存与许可边界

- **依赖和优化参数**。实验复制 [iOS 伞库](../../native/fushi_ios_umbrella/Cargo.toml) 到临时目录，改出 cdylib，恢复音乐的默认 `plugin`（QuickJS），保留 P2P 默认 `dht`。实验锁文件在 iOS 锁基础上补入 26 个包。按 Windows `cargo tree --edges normal` 含根节点、每棵树按包名加版本去重，拆库合计 755 项、并集 489 项，伞库含自身 462 项。这些数字不能当作最终链接进 DLL 的包数。拆库的 `serde_json` 1.0.151 和 1.0.154 在伞库统一为 1.0.151，`encoding_rs` 0.8.42 和 0.8.44 统一为 0.8.42。原各自的 release profile 由伞库根的 `opt-level = "s"` 和局部覆盖接管，和拆库的 3 / s / z 不同。两组是同一源码提交的两套构建方案，差值包含依赖和优化变化，不能全部归因于 std 或代码去重。迁移前需确认锁版本、特性并集和各热点性能。
- **缓存粒度**。[source_paths](../../tool/native_crates.py) 与 [本机备库](../../tool/native_libs.ps1) 按库生成源码键。只改 corpus 源码时其他六个 DLL 仍可复用。改 compute 的 `legacy_text.rs` 还涉及 music，改 `fushi_ffi_core` 涉及 compute、RWKV、music、corpus。合为一个最终文件后，这三种改动都会使整件失效，需要重新链接，未变依赖的 Cargo 缓存仍有机会复用。[CI 的 P2P 持久件](../../.github/actions/native-store-names/names.sh)目前独立命中。新件需覆盖所有输入、特性组合、目标和工具链。还要隔离 FSRS 的 `raw_sql` / `id_audit` 测试变体，防止测试能力进入发布件。未测增量重编与缓存命中率。
- **分发组成**。以各 crate 的 Cargo.toml 声明为准，compute、FSRS、music、corpus 是 GPL-3.0-only，web_core 是 MPL-2.0，P2P 是 MIT OR Apache-2.0，[RWKV](../../native/fushi_rwkv/Cargo.toml) 是 AGPL-3.0-or-later。合库会让这些代码进入同一份二进制，无法再单独替换或分发其中一件。[现有仓库说明](../agent/build.md)已讨论四端动态加载 RWKV 的许可影响。切换前应针对实际应用、服务端和再分发方式复核许可文本、源码提供和网络使用要求。本报告只记录组成变化，不作法律结论。
- **服务端不共用全量实验件**。[服务端构建](../../packages/fushi_server/tool/build_linux_bundle.sh)所依据的 `server: true` 在这七个 Rust 库中是 compute、FSRS、RWKV、P2P，已经含 RWKV。直接复用全量件会额外带入 web_core、music、corpus。若决定合库，应从登记表派生各消费者的成员与功能集，逐个验证对应的绑定、缺库行为和测试特性，不能按旧审计假定服务端排除 RWKV。

## 复现

准备上述 Windows 工具链、MSVC、Flutter 3.50.0、已完成初始化的独立工作树及本机 Cargo 源码缓存。在仓库的 `fushi/` 目录运行下列命令。

```powershell
dart tool/heavy.dart --here -- python -u ../tool/native_cdylib_eval.py
```

[测量脚本](../../tool/native_cdylib_eval.py) 在仓库根的 `build/p4-*/` 下隔离各 target 和实验清单。输出 `build.json`（耗时、字节、锁文件摘要）、`probe.json`（原始样本、分位数、符号数、版本和依赖差集），以及各库的编译日志。使用同一份产物复测加载可在命令末尾追加 `--probe <输出目录绝对路径>`。调度器预备的测试 prebuilt 不进入样本。离线补锁可能随本机 Cargo 缓存变化，本次实验锁的 SHA-256 为 `f1cadc5534f44cce3cc6d505d9b51a80871523a3b853ec57d44acdee30b6408e`，复测须核对。未改生产清单、锁文件、加载器和打包路径。脚本的成员与伞库都从 [native/crates.json](../../native/crates.json) 派生（伞库清单按登记表生成，不手写 crate 名），七库统一用 `cargo rustc --lib --crate-type cdylib` 编译。上表的冷编耗时是脚本改成统一命令之前测的（当时 RWKV 以外用 `cargo build`，会多出 staticlib 与 rlib 产物），字节数和载入计时不受影响；冷编耗时在采信前需用新版脚本重测。
