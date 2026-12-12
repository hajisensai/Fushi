## BUG-5667 · app 的 ONNX 推理仍走带补丁栈的 MethodChannel 插件，与服务端的 dart:ffi 后端两套并存
- **报告**：2026-12-01（用户：架构审计 manga-ocr `onnx-two-backends-plugin-patch-stack`，方案 L3）
- **真实性**：✅ 真问题（结构性，非单点崩溃）。`fushi/pubspec.yaml:233` 依赖 vendored
  `flutter_onnxruntime`（`third_party/flutter_onnxruntime/PATCHES.md` 记 19 个 delta），app 的
  `fushi/lib/src/onnx/onnx_inference_ort.dart` 是它的薄封装；服务端走 fushi-subtitles 的
  `fushi_asr_onnx_ffi`（`packages/fushi_server/lib/src/ocr_session_factory.dart`）。同一个
  `OnnxSession` 抽象两份实现：输入名对齐（插件的 `resolveInputs` 钩子 / 服务端的
  `OcrInputResolvingSessionFactory` 装饰器）、provider 回退、DirectML 错误码各补一遍；
  BUG-5508（Android 张量经 StandardMessageCodec 在 Java 堆存多份 OOM）的修法是在插件里
  手工补一条 JNI 地址通路。
- **[x] ① 已修复（桌面三端；待上游 fushi-subtitles PR 合入后升 sha）** — 分支 `arch/onnx-ffi-backend`：
  上游 `packages/asr_onnx_ffi` 补齐 DXGI 适配器 / 显存预算（`queryGpuDeviceMemory`，CUDA 注册时按
  LUID 再按厂商号挑卡）、`nvcuda` 探测（`CudaDriver`）、CUDA 插件 EP 注册（`CudaPluginEp`：
  `RegisterExecutionProviderLibrary` / `GetEpDevices` / `SessionOptionsAppendExecutionProvider_V2`）、
  进程级 core 选择（`OrtRuntime.selectCore` / `runtimeInfo`，Windows 上经命名映射跨 isolate 共享）、
  空闲显存回收（`ASR_ORT_CUDA_IDLE_MS`）与 `RunAsync` 推理（替代插件 delta 9/11 的工作队列），各有
  等价测试；本仓桌面三端经 `fushi/lib/src/onnx/onnx_backend.dart` 切到 FFI，OCR 输入名对齐收进共享
  工厂的 `resolveInputs`（服务端装饰器已删），插件删桌面平台与 delta 3/6–13/16–18，app CMake
  （`fushi/{windows,linux}/onnxruntime.cmake`）接手随包 ORT。移动端仍走插件（下面第 2 期）。
  原记录：架构重构 arch/ocr-pipeline 这一轮只做完 L2（OCR 整卷流水线 / 引擎登记
  源），L3 未动。按审计「修正后的方案」分两期：
  1. 桌面（Windows / Linux / macOS）app 切到 `fushi_asr_onnx_ffi`：workspace 已经整体解析到
     它（根 pubspec 的 archive override 已在），Dart 侧可直接依赖；要做的是 `asr_host.dart` /
     `gpu_acceleration.dart` 的运行时库定位改用 FFI 的 `OrtRuntime` / `ort_provisioning` /
     `directml_runtime`（与 app 现有的 GPU 运行时下载仓对齐），输入名对齐收进共享工厂并删服务端
     装饰器，逐条核对 BUG-1149 / 1163 / 1968 / 2034 / 2050 的 DirectML 探测、回退、错误码与
     UTF-8 在 FFI 层已有等价实现，然后从插件 pubspec 摘掉三个桌面平台、删 Windows 树上的
     delta 6–11 / 13 / 16 与对应 `onnxruntime_*_guard_test`；Windows / macOS / Linux 打包脚本
     改为随包放 ORT 动态库（或按 FFI 的按需下载）。需要 Windows release 构建 + DirectML / CUDA
     真机验证，macOS / Linux 构建本机做不了。
  2. 移动端（Android NNAPI / iOS CoreML）先实测包体、App Store 合规与 EP 可用性，再决定迁不迁；
     验证通过前保留插件。
- **[x] ② 已加自动化测试** — `fushi/test/onnx/onnx_desktop_ffi_backend_guard_test.dart`（桌面
  工厂是 FFI、lib/ 只有移动端后端文件能 import 插件、后端工厂只在 `onnx_backend.dart` 构造、插件不声明
  桌面平台且桌面注册表里没有它、Windows / Linux CMake 随包 ORT 落在 FFI 候选路径、macOS pod、服务端 OCR
  用同一挂点）；`fushi/test/tools/onnxruntime_apple_gate_guard_test.dart` 改为钉「插件只服务移动端」；
  上游 `gpu_adapter_selection_test` / `cuda_driver_test` / `cuda_plugin_ep_test` /
  `ort_process_state_test` / `ffi_onnx_session_async_test` / `ffi_onnx_session_test` 覆盖补上的能力。
  真机 DirectML / CUDA 验证按规则取消（缺口：本轮未在 N 卡 / 非 N 卡 Windows 与 macOS / Linux 上跑
  `onnx_cuda_plugin_ep_itest` / `asr_cuda_vram_release_itest`）。
- **备注**：涉及上游 fushi-subtitles 的改动（如 FFI 层要补的回退语义）按规则去上游改再升 sha。
- **2026-12-01 第 1 轮返修复核（为什么不在 arch/ocr-pipeline 里顺手切）**：真机验证取消后，
  阻塞点仍不在「验证」，而在 FFI 层本身缺 app 桌面端正在用的能力，切过去会静默退化，
  且缺口都在上游 fushi-subtitles 的 `packages/asr_onnx_ffi`（规则：去上游改再升 sha，
  不在本仓 `ci/patches` 用整文件覆盖顶替上游功能）。逐条（上游路径相对
  `.dart_tool/fushi_patched/fushi-subtitles/packages/asr_onnx_ffi/lib/src/`）：
  1. 显卡探测：`ffi_onnx_session_factory.dart:476` `deviceMemoryBudgetBytes()` 恒回 null
     （DXGI 未接）；app 的 `fushi/lib/src/asr_host/gpu_acceleration.dart:189-191`
     `detectGpu` 正是用插件的 `getDeviceMemoryInfo()` 判「有硬件适配器」来自动选
     DirectML——直接切 FFI，所有非 N 卡 Windows 用户自动档会落回 CPU。
  2. CUDA 驱动探测：插件 `probeCuda`（只加载 `nvcuda.dll`）在 FFI 层没有等价物；
     `gpu_acceleration.dart:180` 靠它判 CUDA 13 资格。
  3. CUDA 环境：app 的 CUDA 是运行时注册官方 plugin EP（`registerCudaRuntime`，
     `gpu_acceleration.dart:428`，ORT `RegisterExecutionProviderLibrary` +
     `GetEpDevices` + `SessionOptionsAppendExecutionProvider_V2`）；FFI 的
     `_appendCuda`（`ffi_onnx_session_factory.dart:400-410`）走旧的
     `SessionOptionsAppendExecutionProvider_CUDA_V2`，没有注册入口（绑定表里有这三个
     函数指针，Dart 侧没接）。
  4. core 选择：插件的 `selectRuntime` / `getRuntimeInfo`（进程级，含 `loaded` /
     `selectedPath`）对应 FFI 的 `OrtRuntime.instance(libraryPathOverride:)`，但后者是
     **每 isolate 一份静态**，整卷 OCR / 转录的后台 isolate 要显式带同一路径；
     `manga_upscale_controller.dart:143-147` 也按插件回报的 `selectedPath` 找 core。
  5. 打包：Windows 随包的 `onnxruntime.dll` 由
     `third_party/flutter_onnxruntime/windows/CMakeLists.txt:37-80` 从 NuGet 拉取并装进
     bundle；摘掉插件的 Windows 平台后要由 app 的 `windows/CMakeLists.txt` 接手（或改为
     FFI 的 `ensureOrtRuntime` 按需下载），Linux 同理；要 `flutter build windows` 验。
  6. 显存回收：`fushi/test/onnx/cuda_idle_release_guard_test.dart` 守的是插件里的空闲
     释放逻辑，FFI 会话没有对应实现。
  建议拆成独立流 `arch/onnx-ffi-backend`：先在 fushi-subtitles 补 1–4、6（DXGI / nvcuda /
  plugin EP 注册 / 进程级 core 选择 / 空闲释放，与插件逐条等价测试），升 sha 后本仓
  一次切桌面三端、删 Windows / Linux / macOS 插件树与对应 delta、守卫换成「桌面端不得
  import flutter_onnxruntime」，打包脚本同批改。范围变更待委托方 / 用户拍板。
- **2026-12-01 第 2 轮返修：上拍板台 `design-arch-L3`**：两个根本方案（a 拆独立流先补上游
  再切 / b 留在 #4728 等上游一起合）写进拍板台，集成方按用户「根本性做完」的授权定了 a：
  L3 从 PR #4728（arch/ocr-pipeline）拆出，开独立流 `arch/onnx-ffi-backend`，按上面 1–6
  一次做完（上游 fushi-subtitles 补齐 → 本仓升 sha → 桌面三端切 FFI → 删插件桌面平台、
  delta 6–11/13/16、`onnxruntime_*_guard_test` 与服务端 `OcrInputResolvingSessionFactory`
  → app CMake 接手打包 → Windows 构建验证），不在 #4728 里做半套。#4728 只按 L2 审。
  方案 `docs/specs/2026-11-28-architecture-redesign.md` §5 的 L3 状态行由集成方同步改为
  「拆出 → arch/onnx-ffi-backend」（该文件在方案分支上，不在本分支）。
