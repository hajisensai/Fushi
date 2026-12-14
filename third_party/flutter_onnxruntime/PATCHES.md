# flutter_onnxruntime (Fushi vendored fork) — mobile only

Vendored from pub.dev `flutter_onnxruntime` **1.8.3**. Referenced via
`dependency_overrides` (`path: third_party/flutter_onnxruntime`) in the root
`pubspec.yaml`.

## Scope: Android and iOS only

Desktop (Windows / Linux / macOS) does **not** use this plugin. Since
2026-12 (BUG-5667, decision board `design-arch-L3`) the app runs ONNX on the
three desktop platforms through the dart:ffi backend `fushi_asr_onnx_ffi`
(`hajisensai/fushi-subtitles`, `packages/asr_onnx_ffi`) — the same backend the
headless server uses — so there is one desktop implementation of the
`OnnxSession` abstraction instead of two. The `linux` / `macos` / `windows`
plugin platforms were dropped from `pubspec.yaml` and their native trees
deleted, together with every Windows / Linux / macOS delta:

| removed delta | what it did | where it lives now (`asr_onnx_ffi`) |
|---|---|---|
| 3 | macOS podspec floor 14.0 -> 13.4 | no macOS plugin; `onnxruntime-c/objc` pods stay in `fushi/macos/Podfile` and FFI binds them through process symbols |
| 6 | Windows DirectML provider | `FfiOnnxSessionFactory._appendDirectMl` + `DirectMlRuntime` |
| 7 | UTF-8 normalised Windows error replies | `readNativeCString` (malformed bytes -> U+FFFD) |
| 8 | `freeDimensionOverrides` -> `AddFreeDimensionOverrideByName` | `FfiOnnxSessionFactory` (tested: `inputShapes` after override) |
| 9 / 11 | ORT work off the UI thread; GPU queue + per-CPU-session queues | `FfiOnnxSession` `RunAsync` + per-isolate GPU queue / per-session queues |
| 10 / 16 | DXGI budget, CUDA-LUID adapter pick | `queryGpuDeviceMemory` / `pickGpuMemoryAdapter` |
| 12 / 17 (linux) | Linux ORT bundling from NuGet | `fushi/linux/onnxruntime.cmake` |
| 13 | bundled CPU core, DirectML core selection, `probeCuda`, CUDA plugin EP | `fushi/windows/onnxruntime.cmake`, `OrtRuntime.selectCore` / `runtimeInfo` (process-level), `CudaDriver.probe`, `CudaPluginEp.register` |
| 18 | CUDA idle release | `CudaPluginEp` idle watcher (`ASR_ORT_CUDA_IDLE_MS`) |

The Dart API halves of those deltas (`getDeviceMemoryInfo`, `probeCuda`,
`registerCudaRuntime`, `releaseCudaRuntime`, `selectRuntime`,
`getRuntimeInfo`, `OrtSessionOptions.freeDimensionOverrides`) were removed
from `lib/` as well: no mobile platform implements them. Guard:
`fushi/test/onnx/onnx_desktop_ffi_backend_guard_test.dart` keeps the plugin
mobile-only and keeps app code from reaching it on desktop.

## Delta vs upstream 1.8.3

1. Deleted `ios/flutter_onnxruntime/Package.swift`. With no Swift package
   manifest, Flutter falls back to the podspec, avoiding the
   `onnxruntime-swift-package-manager` SwiftPM floor. (Upstream's macOS
   manifest went with the whole macOS tree.)
2. `ios/flutter_onnxruntime.podspec`: `s.platform = :ios, '16.0'` -> `'15.1'`
   — the real floor of the `onnxruntime-objc` 1.23.0 pod it depends on.
4. Deleted the `example/` and `doc/` folders (build-irrelevant, reduce vendored
   size).
5. `environment.sdk` widened `^3.7.0` -> `>=3.5.0 <4.0.0` to match the Fushi
   workspace floor (per the other `third_party/` vendored packages).

14. Android ORT `1.23.0` -> **`1.28.0`**, and every Android session gets
    `mlas.disable_kleidiai=1` (`android/build.gradle`,
    `FlutterOnnxruntimePlugin.kt` `createSession`; BUG-3636). iOS/macOS stay on
    `onnxruntime-objc` 1.23.0.

    - 1.23.x MLAS picks KleidiAI's **SME2** kernels whenever the CPU reports
      SME. Snapdragon 8 Elite Gen 5 (Oryon) has SME but not SME2, so
      `OrtSession.run` died with SIGILL ILL_ILLOPC. Measured on the release
      aar (BuildId `34a68042…`): the crash PC is `whilelt pn8.h, x11, x24,
      vlx2` right after `smstart` — predicate-as-counter is SME2-only. The
      1.23.0 binary ships only `_sme2_mopa` f32 matmul kernels; 1.28.0 ships
      `_sme_mopa` and `_sme2_mopa` variants and dispatches between them
      (microsoft/onnxruntime#26377, fixed by #27403).
    - 1.28.0, not newer: sherpa-onnx measured 1.27.0 miscomputing on the same
      SoC with 1.28.0 correct, and from 1.29 the official Android package sends
      telemetry by default (#27379 / #29872). Upstream plugin PR #79 picked
      1.28.0 for the same reason.
    - KleidiAI stays off on Android even after the upgrade: it only engages on
      SME phones, and there it still keeps per-thread MatMul buffers sized for
      the largest input shape and never returns them (#29538, reproduced on
      1.28.0 at GB scale; OCR inputs are dynamic-shape). The key exists from
      ORT 1.25. Every Android device therefore runs the same NEON MLAS path
      non-SME phones always ran. Remove the entry only once #29538 is fixed and
      KleidiAI is verified on an SME-only device.
    - Same 12 JNI `FindClass` descriptors and still `classes.jar`-only (no
      consumer ProGuard rules) — `fushi/android/app/proguard-rules.pro` keeps
      them unchanged. Guard: `fushi/test/ocr/onnxruntime_android_kleidiai_guard_test.dart`.

15. `lib/src/ort_provider.dart` + `lib/src/onnxruntime.dart`:
    `getAvailableProviders()` no longer throws on a provider name the Dart enum
    does not know (feedback eEnV5gBn1K).

    - Upstream matched native names against `OrtProvider.name` exactly and threw
      `ArgumentError('Provider X is not a valid OrtProvider.')` otherwise. Android
      passes the Java `OrtProvider` enum name through, and since delta #14 the
      1.28.0 aar's Java enum contains `WEBGPU` (`javap` on
      `ai/onnxruntime/OrtProvider.class`: CPU, CUDA, DNNL, OPEN_VINO, VITIS_AI,
      TENSOR_RT, NNAPI, RK_NPU, DIRECT_ML, MI_GRAPH_X, ACL, ROCM, CORE_ML,
      XNNPACK, AZURE, QNN, WEBGPU). The Dart spelling is `WEB_GPU`, so every
      Android probe failed and the ASR sheet showed the raw `ArgumentError`.
    - The Dart enum gains the Java names upstream lacked (`MI_GRAPH_X`,
      `RK_NPU`, `VITIS_AI`). `ortProviderFromNativeName` is the one normaliser:
      exact enum name, then aliases for every spelling a native side reports —
      Java `WEBGPU`, the Windows/Linux tables' `MIGRAPHX`, and raw ORT C names
      (`XxxExecutionProvider`), which Windows/Linux/Apple pass through when
      unmapped. Native code is unchanged.
    - A name with no `OrtProvider` value is left out of the list and logged
      under `flutter_onnxruntime`: it cannot be requested through
      `OrtSessionOptions.providers` anyway, so it is correctly absent from the
      "providers you can request" result rather than an error of the probe.
    - Test: `fushi/test/onnx/onnxruntime_provider_names_test.dart` (through the
      real method channel).

17. `android/build.gradle`: buildscript pins follow the app's Flutter 3.50 /
    AGP 9 toolchain (AGP 9.3.1, Kotlin 2.4.20 since BUG-5148; the 3.50 Flutter Gradle plugin
    requires Gradle >= 9.3.1, AGP >= 9.1.1, KGP >= 2.4.10). The module already
    uses `kotlin { compilerOptions { } }`, so no DSL change was needed.

19. `android/src/main/cpp/` (new) + `android/build.gradle` + `android/consumer-rules.pro`
    (new) + `android/.../NativeTensorMemory.kt` (new) + `FlutterOnnxruntimePlugin.kt`
    + `lib/src/native_tensor_memory*.dart` (new) + `lib/src/ort_value.dart` /
    platform interface / method channel: **Android tensor data crosses as an
    address, not as a list** (BUG-5508).

    - On Android `ByteBuffer.allocateDirect` is a Java-heap array. Upstream's
      list path kept every tensor in the 256 MB app heap several times over: the
      codec decodes a Dart `Float32List` into a `FloatArray`, ORT copies that into
      a direct buffer that lives as long as the tensor, and each read-back is
      `getFloatBuffer()` copy + `FloatArray` + a doubling `ByteArrayOutputStream`
      + the reply buffer. Under OCR / ASR load the app died with
      `OutOfMemoryError` in `OrtUtil.prepareBuffer` (9 MB) / `StandardMessageCodec.writeFloat`
      (4 MB), and the full heap then took down unrelated channels too.
    - Inputs: `OrtValue.fromList` (float32 / int32 / int64 / uint8 typed data)
      mallocs the bytes in Dart and calls `createOrtValueFromAddress`; the plugin
      wraps the block with JNI `NewDirectByteBuffer` and ORT uses it zero-copy
      (`OrtUtil.prepareBuffer` keeps direct buffers). The `OrtValue` owns the
      block and frees it only after `releaseOrtValue` returned.
    - Outputs: `asFlattenedList` / `asList` (float32 / int32 / int64 / uint8 /
      int8) call `getOrtValueAddress`, which returns the address of ORT's own
      tensor memory (private `OnnxTensor.getBuffer()` by reflection, kept by
      the consumer rules, then JNI `GetDirectBufferAddress`); Dart copies it into
      a typed list before the value is disposed.
    - float16 / bool / string and `convertOrtValue` keep the codec path (no
      caller sends large tensors of those). iOS keeps the codec path too: its
      native heap has no such cap.
    - The address path is chosen by the real host OS (`Platform.isAndroid` in
      `native_tensor_memory_ffi.dart`), not by `defaultTargetPlatform`: a desktop
      debug run that overrides the UI target platform still talks to the desktop
      plugin. Tests flip it with `debugNativeTensorMemoryHostOverride`.
    - `OrtValue.dispose()` waits for reads in flight before releasing the tensor
      (a native read copies out of ORT's own memory) and later reads throw
      `StateError`, so a caller that disposes without awaiting a read cannot make
      Dart copy from freed memory.
    - Guard: `fushi/test/onnx/onnxruntime_android_native_tensor_memory_test.dart`.

## Deployment targets this fork requires

- `fushi/ios/Podfile` — `platform :ios, '15.1'`
- `fushi/ios/Runner.xcodeproj` — `IPHONEOS_DEPLOYMENT_TARGET = 15.1` (3 configs)

Guard: `fushi/test/tools/onnxruntime_apple_gate_guard_test.dart` pins those
plus the podspec floor. (macOS keeps 13.4 because `fushi/macos/Podfile` still
links the `onnxruntime-objc` 1.23.0 pod directly.)

## Re-vendoring on upgrade

Copy the new upstream version over this folder, delete its `linux/`,
`macos/` and `windows/` trees and their `pubspec.yaml` platform entries, then
re-apply the deltas above. Before bumping the `onnxruntime-objc` pin, check
the new version's podspec platforms (`pod spec cat onnxruntime-objc
--version=X.Y.Z`).
