# Flutter 3.50.3 Android 引擎补丁

只换 `libflutter.so`。Java 嵌入层（`flutter_embedding_*`）、`gen_snapshot` 与 Dart SDK 都用官方产物。
Windows 的补丁引擎是另一套（上一级目录），两边的补丁互不包含。

## 基线

flutter/flutter tag 3.50.3 = `493b58a7f990b9f69491a0116208c713946ece77`，引擎版本
（`bin/internal/engine.version`）`95122026668d749d712dbdb069255e7385e5029f`。

## 补丁（按文件名顺序打，全部 `git apply` 在 flutter 仓库根目录）

每份补丁头部有一行 `Fushi-verify-symbol: <符号>`，构建脚本用它核对产物里真有这份补丁。

### `engine-hybrid-composition-resize-deadlock.patch`（BUG-6484）

上游 `48f037491753a4df5bbe870e4afb825cdf5e18a9`（flutter/flutter#196255）原样回移，含上游单测；对 3.50.3 零冲突。

原版里，窗口尺寸变化时 raster 线程在 `AndroidExternalViewEmbedder::PrepareFlutterView → DestroySurfaces`
（`external_view_embedder.cc:251` → `:304`）等主线程销毁旧的 overlay 表面；主线程此刻在
`PlatformViewAndroid::NotifyChanged`（`platform_view_android.cc:247`）等 raster 线程处理 `surfaceChanged`。
两边互等，直到系统判 ANR。凡是显示过网页视图（hybrid composition）的页面都会碰到。补丁让 raster 线程自己释放
GPU 表面，Java 侧的 `ImageReader` 异步交给主线程销毁，不再等。

**删除条件**：`fushi/.fvmrc` 升到含该提交的版本（3.52 起；3.52.0-0.1.pre 已含）。守卫
`fushi/test/build/android_engine_patch_guard_test.dart` 到时会红。`android/` 下没有别的补丁时，
`tool/flutter_engine/build_patched_android_engine.sh`、`.github/workflows/flutter-engine-android.yml`、
`fushi/android/gradle/flutter_engine_patched.gradle`（含 routing-test 里对应的一段）与
`flutter_sdk_store.dart` 的 `android-engine` 一并删掉。

## 当前产物

**还没有。** 本目录没有 `artifacts.json`，Android 包现在用的仍是官方引擎，死锁还在。生效要两步：

1. `gh workflow run flutter-engine-android.yml --ref develop -f patch_version=hc-resize-1`
   （Linux 托管机，九个模块各一个 job；workflow 文件要先在默认分支上才能手动触发）。
   它发 release `flutter-engine-android-3.50.3-hc-resize-1`，并给出 `artifacts.json`。
2. 把那份 `artifacts.json` 提交到本目录。之后本机与 CI 的 Android 构建自动用它。

改了补丁：换一个 `patch_version` 重跑，再更新 `artifacts.json`；旧 release 留着给旧提交复现。

## 构建

`tool/flutter_engine/build_patched_android_engine.sh`（sync → patch → build → stage；`manifest` 汇总成
`artifacts.json`）。只能在 Linux x64 上跑：引擎 DEPS 的 `download_android_deps` 只给 Linux / macOS 主机下
Android 工具链，Windows 上没有。源码树几十 GB，每个 ABI × 模式各编一遍，参数与官方产物一致。

发布前本地试：`--steps manifest --base-url file://<stage 目录>`，再带
`FUSHI_FLUTTER_ANDROID_ENGINE_ARTIFACTS=<artifacts.json>` 打 APK。

## 怎么用上

Gradle 按 Maven 坐标取引擎：`io.flutter:<abi>_<模式>:1.0.0-<引擎版本>`，不看 SDK 条目里的 `bin/cache`。所以
补丁引擎不进 SDK 条目，由 `fushi/android/gradle/flutter_engine_patched.gradle` 在解析依赖时把
`artifacts.json` 列出的模块换成 `1.0.0-<引擎版本>-<patch_version>`，并只取这次构建真正用到的那个模块
（arm64 release 约 43 MB，全部九个约 700 MB）：`flutter_sdk_store.dart android-engine` 下载到全机 store 的
`engines/<sha>`、校验 SHA-256，再硬链接进本 checkout 的 `.dart_tool/fushi_flutter_engine/`。构建日志有一行
`Flutter engine: io.flutter:… -> …`。

- 没有 `artifacts.json`，或带 `-Plocal-engine-repo`：什么都不做，用官方引擎。
- `artifacts.json` 没列的模块：用官方的。
- 引擎版本与 SDK 不符、下载失败、校验和不符：构建失败，不会悄悄退回官方引擎。

## 崩溃符号

jar 里的 `libflutter.so` 没 strip（带 `.symtab` 与 `.debug_info`，打进 APK 时由 AGP 去掉），还原栈直接用它。
