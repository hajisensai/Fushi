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
- **[ ] ① 未修复** — 架构重构 arch/ocr-pipeline 这一轮只做完 L2（OCR 整卷流水线 / 引擎登记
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
- **[ ] ② 未加自动化测试** — 迁移时加「app 不再 import flutter_onnxruntime（桌面）」的守卫，
  以及 FFI 后端的 provider 回退等价测试。
- **备注**：涉及上游 fushi-subtitles 的改动（如 FFI 层要补的回退语义）按规则去上游改再升 sha。
