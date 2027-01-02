# 构建与依赖补丁

> [CLAUDE.md](../../CLAUDE.md) 的子文档。构建上手见 [README.md](../../README.md)；这里只补 agent 关心的增量。

拆出去的部分：发布通道 / 版本号 / 默认分支见 [release.md](release.md)，CI 缓存、分层快门与路径门见 [ci.md](ci.md)，原生库登记表与 Rust 本地循环见 [native-libs.md](native-libs.md)。

## 平台与 SDK

5 平台均出包：Android / iOS / macOS / Windows / Linux（`auto` 下五个平台统一走 Material 3，另一档是 Apple（glass）设计系统；隐藏的 Cupertino / macOS 渲染器已于 2026-11-28 整删；桌面 EPUB 渲染：Windows 靠 fork 的 `flutter_inappwebview_windows`，Linux 靠 vendored 的 `packages/flutter_inappwebview_linux`（WPE WebKit，见下「Linux 桌面（源码构建）」）。Android：`compileSdk 36` / `minSdkVersion 26` / `targetSdk 35`。

**macOS 只出 Apple Silicon（arm64），不再支持 Intel Mac（2026-10 起）。** `flutter build macos --release` 默认出 universal，靠 `fushi/macos/Runner.xcodeproj` 工程级 `EXCLUDED_ARCHS = x86_64`（Flutter 把它透传给 xcodebuild；`fushi/macos/Podfile` 的 `post_install` 给 Pods 钉同一份）收成 arm64；`release-desktop.yml` 的「Verify macOS app is arm64-only」门钉住 app 本体恰好是 arm64，随包原生件（`libfushi_p2p.dylib` / `libfushi_fsrs.dylib` / `libfushi_compute.dylib` / `libfushi_torrent_ffi.dylib` / `fushi-anki-sync` / 统一 FFmpeg（`ffmpeg-unified-macos.tar.gz`）/ Mihon `runtime-macos-arm64`）一律只出 arm64，并按 app 本体的 `lipo -archs` 核对。发布资产名随之从 `fushi-<v>-macos.zip` 改为 `fushi-<v>-macos-arm64.zip`：已发出去的旧版（universal，可能跑在 Intel Mac 上）的更新器只认 `-macos.zip`，改名让它们选不中 Intel 上启动不了的 arm64 包，代价是旧版在 Apple Silicon 上也跨不过这一版的应用内自动更新（判「无更新」），需要手动下载一次新版。iOS 模拟器的 x86_64 切片、Windows / Linux / Android 的 x64 不在此列。Intel Mac 上的开发构建同样不再支持（`build_desktop_runtime.sh` / `script/build_and_run.sh` 在 Intel 宿主上直接报错）。

## Linux 桌面（源码构建）

**定位（2026-11-23 起）**：Linux App 与其他四端一样随 `release-desktop.yml` 自动出包发布（下文「Flatpak」一段）：每个通道的 release 带 `fushi-<v>-linux-x86_64.flatpak`（主分发，签名 OSTree 仓库在 GitHub Pages，应用内自更新）与 `fushi-<v>-linux-x64.tar.gz`（便携 bundle，给不用 Flatpak 的发行版；没有应用内安装器，更新器只打开发布页）。PR 上不编 Linux App（`build-multiplatform.yml` 只有 `linux-server`），Linux App 的回归由 `develop` 每次 push 的 `release-desktop.yml` `linux` job 兜住。下面是本地自己编、自己验的全部前提；改动 Linux 相关代码时按「验证」一节在 Docker 里自证。

bundle 布局：`build/linux/x64/<mode>/bundle/{fushi, lib/, data/, mihon_bridge/}`。runner 的 RUNPATH 是 `$ORIGIN/lib`，但它**只管 exe 的直接依赖**——插件 `.so` 的 `DT_NEEDED` 走插件自己的 RUNPATH，Dart VM 发起的 `DynamicLibrary.open` 也不吃 exe 的 RUNPATH。所以：

- 随包库被插件依赖时，插件 RUNPATH 必须带 `$ORIGIN`（`flutter_onnxruntime` 的 Linux 插件曾因此在任何非构建机上让整个 app 起不来；该插件桌面平台已删，ORT 改由 `fushi/linux/onnxruntime.cmake` 装进 `bundle/lib/`，FFI 后端按绝对路径加载）。
- Dart 侧 FFI 库在 Linux 上按 `<exe 目录>/lib/<名>` 绝对路径优先加载（fushidicts / fushi_torrent / pdfium 一致；pdfium_dart 上游本来就这么做）。
- 验证一律在**脱离构建树**的环境里做（bundle 拷进干净容器再 `ldd ./fushi`），在构建机上 ldd 永远是绿的——插件的构建期 RUNPATH 指回构建目录。检查命令：`find bundle/lib -xtype l`（不得有悬空链接）与 `ldd bundle/fushi | grep "not found"`（只允许发行版运行时依赖缺失）。

随包原生库：`libfushidicts_ffi.so`（CMake 同构建）、`libonnxruntime.so.1`（插件下载 1.22.0）、`libpdfium.so` / `libsqlite3.so`（native assets）、`libfushi_torrent_ffi.so`（`native/fushi_torrent/build_linux_so.sh` 静态链，copy-if-present；缺失时下载后端回退外接 qBittorrent）、`mihon_bridge/`（`tool/mihon/build_desktop_runtime.sh` 的 Linux 分支：Corretto 21 linux jlink 出 `runtime/` + M-Extension-Server JAR）。

**WebView = WPE WebKit，运行时可选**：

- runner 只链接薄注册层 `fushi_wpe_loader.cc`（不依赖 WPE），注册时 dlopen 同目录的 `libflutter_inappwebview_linux_wpe.so`。实现库只在构建机有 WPE 开发包时产出；Ubuntu 24.04 官方源**没有** WPE；Debian trixie（WPE 2.48，FDO 后端）/ Fedora / Arch 有。
- 目标机缺 WPE、或不允许非特权 user namespace（WPE 的 bubblewrap 沙箱必需；Docker 默认、Ubuntu 24.04+ 的 AppArmor userns 限制都会触发）时，app 照常启动，WebView 位置显示原因（`LinuxWebViewRuntime` / `LinuxWebViewUnavailablePlaceholder`），headless 抛 `LinuxWebViewUnavailableException`。不做这层时 WebKit 会在第一次建 WebView（启动预热）时 `g_error` 中止整个进程。
- 资源投递走自定义 scheme（与 WKWebView 同路径，判据 `webViewUsesCustomSchemeTransport`）：WPE 没有能拦截 `https://` 的 `shouldInterceptRequest`。

运行时依赖（发行版包，打包时声明）：GTK 3、`libmpv2`（media_kit；音乐模块播放音频 CD 要它带 `cdda` 协议——发行版的 libmpv 编没编 libcdio 各不相同，用 `mpv --list-protocols | grep cdda` 核对，没有就换带 `-Dcdda=enabled` 的构建；另外发行版 mpv 没有 Fushi 的 `cdda-seek-sector-offset.patch`，seek 后会整段提前最多 587 个样本，见 `tool/bluray/forks/README.md`）、`libkeybinder-3.0`（全局快捷键）、`ffmpeg` / `ffprobe` 在 PATH（Linux 不随包 FFmpeg：播放器的发行版 `libmpv2` 与 PATH 上的 ffmpeg 本来就共用系统 FFmpeg，统一 FFmpeg 只覆盖随包的 Windows / macOS / Android / iOS）、`parecord`（录音，PulseAudio / PipeWire-pulse）、可选 WPE WebKit 2.x（Debian：`libwpewebkit-2.0-1 libwpebackend-fdo-1.0-1`；Fedora / Arch：`wpewebkit`；没装时阅读器 / 弹窗 / LNReader 小说源显示安装提示）、可选 Open JTalk（制卡词音频的最后兜底 TTS，能读汉字；Debian / Ubuntu：`open-jtalk open-jtalk-mecab-naist-jdic hts-voice-nitech-jp-atr503-m001`，非标准路径用 `FUSHI_OPEN_JTALK_DIC` / `FUSHI_OPEN_JTALK_VOICE` 指定）或 `espeak-ng`（只读纯假名）。

**单实例**：runner 以 `G_APPLICATION_HANDLES_COMMAND_LINE` 注册到会话 D-Bus（id `app.fushi.reader`），第二次启动（文件关联 / `fushi://` 深链 / 终端 `fushi <路径>`）把第一条非 flag 参数经 `app.fushi/external_video` 交给已开着的实例并前置窗口（`linux/runner/my_application.cc` + `external_open_handoff.cc`）；Dart 处理器注册前到达的参数在 runner 排队，Dart 发 `externalOpenReady` 后冲出，首帧前不前置窗口（BUG-3089）；首实例退出链开始时 Dart 发 `appExiting`，此后它对二次启动回退出码 75、不接管，二次启动方等名字让出后自己按首实例启动（BUG-3087，对应 Windows「窗口不可见 ⇔ 正在退出」）；`--fushi-restarted` 先等旧实例让出名字；设了 `FUSHI_TEST_HIDDEN` / `FUSHI_TEST_ROOT` 的测试实例不参与单实例；没有会话总线时 GLib 自动退化成多实例。系统关联本身靠打包时装的 `.desktop`（`Exec=fushi %u` + `MimeType=x-scheme-handler/fushi;…`），本仓不随带。

构建依赖（Debian trixie 一条龙）：`clang cmake ninja-build make pkg-config g++`（≥ 14，fushidicts 要 `std::expected`）、`libgtk-3-dev liblzma-dev libmpv-dev libsecret-1-dev libkeybinder-3.0-dev`，要 WebView 再加 `libwpewebkit-2.0-dev libwpebackend-fdo-1.0-dev libwpe-1.0-dev libepoxy-dev libwayland-dev`；要 app 外全局查词卡（`fushi_lookup_card`，独立进程，见 [Linux 全局查词卡](../specs/2026-11-05-linux-global-lookup-card.md)）再加 `libwebkit2gtk-4.1-dev libjson-glib-dev libx11-dev libxi-dev`，缺了只是不编这个 helper；`wayland-protocols`（≥ 1.39）让 runner 能读 Wayland 应用里选中的字，缺了只读 X11 PRIMARY；`libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev` 让 Steam Deck 游戏模式的截屏识字能读 Gamescope 的 PipeWire 画面，缺了游戏模式截屏直接报 `capture_failed`。Flutter（3.50.3）用 `CC=clang` 调 CMake，而 Debian 的 clang 配 libstdc++ 时 `std::expected` 不一定可用：在 PATH 前面放两个垫片脚本把 `clang` / `clang++` 指到 `gcc` / `g++`（≥ 14）再 `flutter build linux`。Mihon 运行时：`tool/mihon/build_desktop_runtime.sh bundle/mihon_bridge` 在 Linux 上出宿主架构的 `runtime/` + JAR。

本机没有 Linux：用 Docker Desktop（`debian:trixie` + 按 `fushi/.fvmrc` 安装到 `/opt/flutter` 的 SDK）构建；源码以 `git ls-files -co --exclude-standard` 打包进 docker 卷再编，别直接 bind mount 工作区（`.dart_tool/package_config.json` 会被写成 Linux 路径）。跑 app / 集成测试用 `Xvfb :99` + `dbus-run-session`；容器里没有 user namespace，WebView 相关测试要设 `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1`（**只限容器测试**）。

**一条命令出包（2026-11-03）**：`bash tool/linux/build_in_docker.sh [--skip-native] [--clean]`（Git Bash / Linux / macOS 宿主均可）按上面的做法在 `tool/linux/Dockerfile`（trixie + Flutter 与 Rust 按仓库钉版 + protoc 31.1 + vcpkg）里跑 `tool/linux/build_bundle.sh`，产出 `build/linux-dist/fushi-<版本>-linux-x64.tar.gz`。与 app CMake 的 copy-if-present 不同，**出包时 p2p / fsrs / torrent 一律必需**，并补上 CMake 不管的 `fushi-anki-sync`、`mihon_bridge/`、`fushi_cli`；缺任何一件即失败。缓存放在 `fushi-linux-*` 命名卷里，`--skip-native` 跳过 p2p / torrent 与 bootstrap 的 Rust 重编；容器默认只用一半核心与 12 GB。产物要求 glibc ≥ 2.38（实测）。无头冒烟：`bash tool/linux/smoke_in_docker.sh [秒]` → `build/linux-dist/smoke/{run.log,screen.png}`。悬浮字幕 / 桌面歌词窗（`linux/runner/floating_lyric_window.cc`：X11 override-redirect 置顶窗；Wayland 有 layer-shell 时运行时 dlopen `libgtk-layer-shell.so.0` 走 overlay 层，没有时降级为不置顶、不记位置、拒绝穿透的普通窗）取证：`bash tool/linux/floating_lyric_itest_in_docker.sh` → `build/linux-dist/floating-lyric/{itest.log,ready.png,passthrough.png,xwininfo-*.txt}`。目标机运行库（Ubuntu 26.04 / WSL 实测缺的）：`libsecret-1-0 libsoup-3.0-0 libpulse0 libwayland-server0 libkeybinder-3.0-0 libmpv2 libgles2 libegl1 libgl1-mesa-dri`，外加 PATH 上的 `ffmpeg ffprobe parecord`（`pulseaudio-utils`）；可选 WPE：Debian 13 `libwpewebkit-2.0-1 libwpebackend-fdo-1.0-1 libwpe-1.0-1`、Fedora / Arch `wpewebkit`；查词卡 helper 要 `libwebkit2gtk-4.1-0 libjson-glib-1.0-0 libxi6`（GNOME 49 Flatpak 运行时自带）。**Ubuntu 26.04 的官方源没有 WPE WebKit**（实测 `apt-cache search wpe` 为空），Ubuntu 上阅读器 / 弹窗只显示安装提示——要覆盖 Ubuntu 只能随包 / Flatpak 带 WPE 或改用 WebKitGTK。

**Flatpak（官方 Linux 分发，2026-11-07）**：两层。`tool/linux/flatpak/baseapp/`（`app.fushi.reader.BaseApp`：WPE WebKit、mpv 等 GNOME 49 运行时缺的库，`-g0` 不带调试信息）只在它或 `tool/linux/flatpak/Dockerfile` 变了时重编（数小时）；`app.fushi.reader.yml` 以 `base:` 叠上 Linux bundle（几分钟）。构建脚本只有一份 `tool/linux/flatpak/flatpak_build.sh`（`baseapp` / `app` / `publish`），本机经 `build_flatpak.sh` 在特权 Docker 容器里跑，CI 直接调它。CI：`release-desktop.yml` 的 `flatpak-baseapp` job 经原生产物持久库（名字由 `native-store-names` 的 `flatpak` 平台算）取或编 BaseApp，`linux` job 编 bundle（`FUSHI_BUILD_NAME` / `FUSHI_BUILD_NUMBER` = 通道版本）并按通道提交到 Flatpak branch（debug / beta / stable），`publish` 先把签名的 OSTree 仓库部署到 GitHub Pages（`https://<owner>.github.io/<repo>/repo/`，可用变量 `FLATPAK_REPO_URL` 覆盖），再传 `fushi-<v>-linux-x86_64.flatpak` 资产与清单。应用内自更新（`fushi/lib/src/utils/misc/flatpak_updater.dart`）：版本检查照旧读 GitHub release，安装经 `org.freedesktop.portal.Flatpak` 的 `UpdateMonitor.Update`，重启用 `Spawn` + `LATEST_VERSION`；通道由已装 branch 决定。**一次性设置（2026-11-23 已完成）**：secret `FLATPAK_GPG_PRIVATE_KEY`（ed25519、无口令，指纹 `1A34855921FDA71009C65B9E7066DC128E09FF05`；私钥与公钥备份在维护者本机 `~/.fushi-secrets/`，不入库）；Pages 已开、Source = GitHub Actions。`deploy-pages` 部署时用 publish job 自己的环境（`release-auto` / `release-publish`），不需要 `github-pages` 环境。没有 key 时只出未签名 bundle、不发仓库也不传资产（2026-11-23 之前就是这样，Linux 包从未发出过）。**改 `finish-args` = 已装用户要手动更新一次**：portal 拒绝需要新权限的更新（应用内提示用 `flatpak update app.fushi.reader`）。最近一次：2026-11-23 为应用外查词抓整句加 `--talk-name=org.a11y.Bus` 与 `--filesystem=xdg-run/at-spi:ro`（拍板台 `design-linux-atspi-flatpak`，理由见 `docs/specs/2026-11-05-linux-global-lookup-card.md`），含这两条的第一版起已装用户要手动更新一次。portal 的真实错误名（`portal/flatpak-portal.c`）：新权限 = `org.freedesktop.DBus.Error.NotSupported` 且带 `n_ops`，用户在「更新 Fushi？」对话框点了拒绝 = `AccessDenied`（portal 会记住，之后每次都拒，应用内提示去系统隐私设置放开）。`publish` 镜像线上仓库时用同一把公钥校验每个提交的签名，**换 key 要先清空 Pages 上的旧仓库**，否则镜像校验失败、发布中止。

## Melos

仓库根是 Melos workspace（`fushi_workspace`）。常用：`melos run analyze` / `melos run test` / `melos run build:android`。

## 准备 + 构建

`tool/bootstrap.sh`（Windows：`.\tool\bootstrap.ps1`）一条命令完成：取回不入库的预编译二进制（见「vendored 二进制」）→ `ci/apply-patches.sh`（建补丁包链接 + 本 checkout 的 Flutter SDK 条目，必须在 pub get 之前）→ 用条目里的 `flutter pub get`。`melos bootstrap` 经 pre / post hook 做同样两步，**但新 clone 上 `dart run melos bootstrap` 不能当第一步**：melos 是根 dev_dependency，`dart run melos` 先解析 workspace，这时补丁包的 path override（`.dart_tool/fushi_patched/<包>`）还没有链接，直接报「could not find package … at .dart_tool/fushi_patched/…」，到不了 pre 钩子（2026-11-30 实测）。新 clone 的正确顺序：`bash ci/apply-patches.sh`（或直接 `tool/bootstrap.sh` / `bootstrap.ps1`）→ `dart run melos bootstrap`。装了本仓 git 钩子（`tool/git_hooks/install.sh`）的 `git worktree add` / checkout 会在 post-checkout 里先建好链接（`gen_i18n.sh`），之后 melos 也能直接起。然后：

> **代理**：`pub get` 只认继承来的 `HTTPS_PROXY`/`HTTP_PROXY`，而 agent 每次工具调用都是新 shell —— 上一条命令里设的代理不会留到下一条，这是「`setup_worktree.ps1` 首跑 socket error、带代理重跑就过」的根因。`bootstrap.ps1` 按 `调用方环境变量 > FUSHI_BOOTSTRAP_PROXY > <主 checkout>/tool/bootstrap.local.env`（gitignore，本机私有，一次配好所有 worktree 通用）取代理，三者都没有也照常直连跑（CI 不受影响），只是会先探一次 pub.dev 并在不通时把配法打在前面——**探测只示警不拦路**（实测单次探测会误报：探测 10s 超时失败的同一时刻，`pub get` 自带重试仍 45s 跑通），真判死刑交给 `pub get` 自己，失败时把同一份配法作为报错抛出。代理地址绝不写进入库脚本。

**工具链版本**。本机、CI 和 Linux 出包镜像从同一组文件取版本，升级时改对应源文件。

- Flutter 用 `fushi/.fvmrc`。工作流检出源码后调用 `.github/actions/setup-fushi-flutter`，默认同时缓存 SDK 和 pub，原有仅缓存 pub 的 Windows 任务保留 `cache: false`。升级时还要移植新版本引擎补丁。
- Rust 用根 `rust-toolchain.toml`，只指定主机工具和 rustfmt。交叉编译目标按任务安装。Anki 在 `native/fushi_anki_sync` 下沿用上游单独的 `rust-toolchain.toml`，不要在整个 job 导出 `RUSTUP_TOOLCHAIN`。
- `.github/actions/setup-fushi-rust/pins.sh` 读取根 channel，另保存唯一的 cargo-ndk 版本。持久库命名及安装共享两个值，升级后对应缓存键随之变化。服务端发布旧源码时，仅在缺少根钉版文件时从当前工作流的确切提交取安装动作和根钉版，保留目标源码的 Flutter 和 Anki 版本。

> **Flutter 与 bash 的定位**：`bootstrap.ps1` 按 `fushi/.fvmrc` 的版本号找 Flutter：`FUSHI_FLUTTER`（显式覆盖）> fvm 缓存（`FVM_CACHE_PATH` / `FVM_HOME` / `%LOCALAPPDATA%vm` / `~/fvm`）> 常见安装目录（各固定盘与家目录下的 `flutter_sdk/flutter_<版本>`、`flutter_<版本>`）> PATH 上**自报版本相符**的 flutter；都找不到就报错并列出查过的目录，**不回退到别的版本**。`ci/apply-patches.sh` 用 `git --exec-path` 推导出的 Git for Windows `bash.exe` 跑，不用 PATH 上的裸 `bash`（Windows 上常是 `System32ash.exe` 即 WSL）。

> **Windows 构建先决条件：Visual Studio 的「C++ ATL」组件**（2026-09-09，v101 统一
> 更新提醒引入 `flutter_local_notifications` 之后成为硬要求）。它的 Windows 实现
> `flutter_local_notifications_windows` 直接 `#include <atlbase.h>`，装了 VS 的
> 「使用 C++ 的桌面开发」但没勾 ATL 的机器会在
> `plugin.cpp(5,10): error C1083: Cannot open include file: 'atlbase.h'` 停住——
> 判据是 `<VS>\VC\Tools\MSVC\<ver>\` 下**没有 `atlmfc` 目录**。
> 修法：VS Installer → 修改 → 单个组件 → 勾「适用于最新 v143 生成工具的 C++ ATL
> (x86 和 x64)」。**CI 不受影响**：GitHub 的 `windows-2022` image 自带该组件。

```bash
cd fushi
flutter build apk --release --target-platform android-arm64 --split-per-abi
```

### 多语言代码的编译开销

`dart fushi/tool/gen_i18n.dart` 先运行 Slang，再由 `compactLocaleLiterals` 共享各语言的 getter 和方法，最后格式化并写入戳记。每种语言各有一张常量表，按基类声明顺序分配下标，其他语言按签名填表。静态文案直接取表项。带参数文案仅在所有语言的参数声明和插值顺序（含重复次数）都一致时共享，按原顺序保留 Dart 插值，把各段固定文字分别放入表中。引用、缺译回退和其他复杂表达式保持原样。运行时无需解析模板。

升级 Slang 后若类结构不匹配，生成会报错。同步核对 `test/tools/i18n_literal_table_test.dart` 中的转义、语言差异和各表长度检查。实测用 17 种语言的 16,438 个键对照 Slang 原始代码，展开常量表后 279,446 项的方法签名和返回表达式全部吻合。其中 14,213 个固定文案键、2,151 个带参数的键共享代码，74 个键仍有独立实现。

生成时统计共享键数占基类 String 成员数的比例，低于 90% 直接抛错（实测 99.5%），Slang 输出格式漂移不会悄悄退化回 14 GB 级的编译内存。测试从 `strings.g.dart` 的语法树读表长与下标，不用正则抠源码。

**未验证（待实测）**：Release 的 AOT 体积与 tree-shaking（slang.yaml 已关 flat_map，原本未用到的 getter 可被摇掉；每种语言一张 const 表后全部文案都保留，需对比 Android arm64 与 iOS App.framework 体积）、Windows release gen_snapshot 能否通过（BUG-1589 前科：巨型生成代码致 SSA 构建爆栈）。另外 16GiB Mac 分析 `collection_episode_slot.dart` 仍可能撞 13GiB 上限：本 PR 只缓解；根本方案是按域拆翻译类或自研生成器取代 Slang，需另行拍板。

2026-12-14 在 Windows 上用同一 Flutter SDK 的前端编译器做两组对照。每个版本独立冷编译三次，由 `heavy.dart` 记录峰值和运行时间，表中为中位数。每个入口都遍历 `AppLocale.values`，第一组只读 `action_exit`，第二组还调用 `activity_days_ago(n: 2)`。各组内比较，统计仅覆盖入口和翻译模块。

| 对照 | 生成文件（字节） | 峰值（MiB） | 运行（秒） |
|---|---:|---:|---:|
| 第一组，Slang 原始输出 | 31,950,549 | 1,395 | 11 |
| 第一组，共享固定文案 | 19,777,757 | 716 | 6 |
| 第二组，共享固定文案 | 19,777,757 | 705 | 5 |
| 第二组，再共享同序插值 | 16,851,341 | 554 | 5 |

### 新 worktree 第一次 flutter test（2026-11-20）

初始化卡住时先看 `<检出>/.dart_tool/fushi_setup_steps.jsonl`，或在本仓任何检出里跑 `dart tool/heavy.dart --status`：每一步什么时候开始、慢的时候在等什么（网络、锁、本机编译）、在等哪把锁和谁拿着都写在里面（`tool/setup_steps.ps1` / `setup_steps.sh` 写，`fushi/tool/test_flow/setup_steps.dart` 读，BUG-7125）。新增一步就先调 `Write-SetupStep` / `setup_step`；跑在初始化里的 Dart 工具拿文件锁用 `test_flow/said_lock.dart` 的 `lockSaying`，不直接 `FileLock.blocking*`。初始化里不经 SDK 的启动器（`bin/dart`、`bin/flutter` 和它们的 `.bat`）起 Dart：启动器先抢整份 SDK 的启动锁，全机的检出共用它，抢不到时不出声地一直等。

`tool/setup_worktree.ps1` 在 bootstrap 之后跑 `fushi/tool/worktree_seed.dart` 的两步，都只影响速度，不影响结果；失败时打黄字、退出码原样报出，worktree 照常可用。

- **以前那条「从兄弟 worktree 拷 `fushi/build/test_cache` 的 dill」预热已删除**：它从来没起作用。`test/flutter_test_config.dart` import 了 `package:fushi`，所以任何 fushi 测试编出的 dill 都带源 worktree 绝对路径下的 fushi/lib、packages/*、third_party/*。front_end（Dart 3.13.5 `incremental_compiler.dart` 的 `_initializeFromDill`）发现某个 `package:` 库的路径和本 worktree 的 package_config 对不上，就抛 `PackageChangedError`，被静默吞掉，然后**丢掉整份 dill 冷编**。旧注释里「只重编路径不同的库、复用 SDK 与 pub 部分」的说法是错的；每个 worktree 白拷约 680 MB，首编反而更慢（实测 86 s，冷编 72 s）。
- **hook 下载产物**（`worktree_seed.dart hooks`）：pdfium_dart 0.2.5 和 sqlite3 3.5.2 的 build hook 原来在每个新 worktree 都从 GitHub 重下一遍（pdfium 约 17 s）。现在从全机缓存 `%LOCALAPPDATA%/fushi-heavy/hook-downloads/` 或兄弟 worktree 拷 `.dart_tool/hooks_runner/shared/` 下按内容寻址的文件：`sqlite3/build/download-*/` 和 `pdfium_dart/build/chromium_*/<平台>/`。只拷大于 0 字节、2 分钟内没再写过的文件，先写临时名再改名。input.json、hook.dill、依赖哈希这些写死了绝对路径的东西不拷。拷之前要校验内容：sqlite3 按目录名里的 sha256 前缀校验（它的 hook 自己还会再验一遍全量哈希）。pdfium 的 hook 只看文件存不存在，还是非原子写入，截断的库会一直到加载时才报错，所以**只拷 sha256 与钉值相符的文件**。钉值表在 `fushi/tool/worktree_seed/hook_downloads.dart`，覆盖 chromium_7811 的 13 个平台：先从上游 bblanchon/pdfium-binaries 下发布包，核对 GitHub 列出的 digest，再对包里的库算哈希；本机已有的 4 个平台（win-x64、android-arm/arm64/x64）文件与钉值一致。**pdfium_dart 升级、换了 chromium 版本号之后，钉值表要按同样的方法补**，否则 pdfium 不再复用（只是变慢，不会出错）。
- **第三方库编译 seed**（`worktree_seed.dart kernel`）：全机缓存放在 `%LOCALAPPDATA%/fushi-heavy/test-seed/<key>/`，key 由 Flutter SDK 路径、framework / engine / Dart 版本、`pubspec.lock` 的 sha256、`fushi/pubspec.yaml` 的 version 算出，保留最近 4 个。缓存里有 seed 就**拷贝**（不能用硬链接：flutter test 会原地写回这个文件）成 `fushi/build/test_cache/build/<md5>.cache.dill.track.dill`；worktree 里已经有自己的编译缓存时不动。缓存里没有，就在当前 worktree 生成一份：
  - 生成一个入口，只 import worktree 代码用到的第三方 `package:` 库。仓内包要排除，**依赖仓内包的第三方包也要排除**，例如 marquee 依赖仓内覆盖的 `third_party/fading_edge_scrollview`，带上它 dill 里就会混进 worktree 路径。
  - 入口放在 `fushi/build/test_seed/`，那里没有 `flutter_test_config.dart`，flutter_tools 找配置找到包根就停。
  - 经 `tool/heavy.dart` 用真实的 `flutter test` 编一次。编译参数就是 flutter_tools 自己的，不用手工复刻 frontend_server 参数。
  - 校验 dill 里除入口和 `.dart_tool/` 外不含任何 worktree 路径，才存进缓存；生成期间加 `<key>.lock` 锁防并发。

  正确性由 frontend_server 兜底：它会把 dill 里每个源文件和磁盘逐字节比对，变了的就重编，所以 seed 过期或不全只会慢、不会错。不想做这一步时加 `-SkipTestSeed`。
- **实测**（2026-11-20，本机，同时有别的会话在跑测试，每格只测一两次，绝对秒数有噪声）。单条只 import flutter_test 的测试，新 worktree 第一次 `heavy flutter test -v`：

  | setup 做了什么 | hooks | Compile | heavy 记的 ran |
  |---|---|---|---|
  | 旧版（拷兄弟 dill） | 21.7 s | 81.0 s | 112 s |
  | 只删掉旧预热（冷编） | 23.0 s | 49.2 s | 79 s |
  | 现在（hook 产物 + seed，缓存命中） | 2.6 s | 35.4 s | 46 s |

  只比编译（同一个 worktree 清掉 test_cache 后重跑，hooks 已经是热的）：两个 worktree 各测一轮（第二轮顺序反过来）。只 import flutter_test 的测试：无 seed 43.6 s，有 seed 30.0 s / 29.5 s。import `package:fushi` 的组件测试 `test/widgets/fushi_card_focus_test.dart`：无 seed 42.6 s / 50.2 s，有 seed 30.0 s / 34.4 s。测试全部通过。缓存没命中时，setup 生成一次 seed 约 20～30 s（每个 key 全机只付一次），同时也把 hooks 和 unit_test_assets 跑掉了。
- **没做 / 剩下的**：
  - 剩下约 30 s 编的是 worktree 自己的代码（fushi/lib 约 2700 个库加 packages/*），front_end 按绝对路径认库，这部分跨 worktree 复用不了。要消掉得让 file URI 与 worktree 路径无关（multi-root scheme，要改 flutter_tools），没验证可行性。
  - unit_test_assets 和 impellerc 那 5～11 s 按 mtime 判断新旧，不能跨 worktree 复用。
  - seed 只服务 `fushi/` 的 flutter test，`packages/*` 各自的 `build/test_cache` 没有 seed。

### 排版改动的文件

`bash tool/dart_format.sh fix <文件>...`（路径从仓库根写），不用 `dart format <文件>`：新 worktree 还没装依赖时
后者不报错，按别的语言版本排成另一种风格，到 CI 才红（2026-12-31 两次）。前者会拒绝并给出要跑的命令：
`(cd fushi && dart pub get --offline) && bash tool/pub_get_standalone.sh`。提交钩子对暂存的 Dart 文件做同一个
检查（`tool/git_hooks/dart_format_staged.sh`）：没排版或依赖没装都拒绝提交；只暂存了一部分的文件不查，留给 CI。

## 无头服务端 fushi_server（Linux CLI + WebUI）

- 源码 `packages/fushi_server/`（纯 Dart，依赖 `packages/fushi_engine`）；本机构建 `cd packages/fushi_server && dart build cli`，产物 `build/cli/<os>_<arch>/bundle/`（`bin/` 可执行 + `lib/` native asset）。**不要 `dart compile exe`**：sqlite3 是 native asset，单文件 exe 运行时打不开 DB。
- CI：`build-multiplatform.yml` 的 `linux-server` job（PR 上只覆盖服务端；Linux App 在 `release-desktop.yml` 出包，见上「Linux 桌面」；PR 上按下文「PR 平台 job 的路径门」在服务端的 Dart 依赖闭包或它随包的原生库变动时才开）跑 `dart build cli`，再把两块随包原生库放进 `bundle/lib/`（fushi_p2p 与 fushi-anki-sync 同理随包，见下两节）：① `libfushi_torrent_ffi.so`（`native/fushi_torrent/build_linux_so.sh`：vcpkg manifest **静态链** libtorrent 2.0.11 + boost + openssl，overlay triplet `x64-linux-fpic`，ABI 校验同 `native-torrent-gate.yml`；目标机零运行库依赖）② `libonnxruntime.so` 1.22.0 CPU 版（与 app 的 `fushi/linux/onnxruntime.cmake` 同版本，守卫 `onnx_desktop_ffi_backend_guard_test.dart`；CUDA 用户自换 GPU 包并配 `onnxruntime_library`）。随后用这份 `.so` 跑 `packages/fushi_torrent` 的 FFI 测试，再真进程冒烟：起 `serve`，断言 admin API 报 `backend=embedded` 且 17 语 ASR plan 无 error（= 两块库都真被 dlopen 了）。工件名 `fushi_server-linux-x64`。
- 服务端找随包库与 app 走同一个加载器 `NativeLibraryLoader`（`packages/fushi_ffi_view/lib/src/native_library.dart`）：配置 / 调用方点名的路径只试那一个；否则各库的环境变量（`FUSHI_DICTS_LIB`、`FUSHI_TORRENT_LIB` 等）→ `bundleCandidates`（`<exe 同级>` →（Linux）`<exe>/lib/` →（macOS）`<exe>/../Frameworks/` → `<exe>/../lib/`）→ 裸名走系统搜索路径，不看当前目录（DLL 投毒面）；全部失败抛 `NativeLibraryUnavailableError`（逐候选原因），CLI 总出口以 69 退出。第三方随包库（onnxruntime、PDFium）不是第一方库，只借用 `NativeLibraryLoader.locateBundled` 找随包位置（同一套候选）。
- 发布：Release **落在独立仓 [hajisensai/fushi-server](https://github.com/hajisensai/fushi-server)，不落本仓**（2026-09-14 起）。那边只有 README / LICENSE / 一条薄 workflow `release.yml`（`schedule` 每 30 分钟以 `channel: auto` 调一次，另有 `workflow_dispatch` 可手动指定 channel = debug / beta / formal / auto 与 source_ref），它 `uses: hajisensai/Fushi/.github/workflows/release-server.yml@develop` 调本仓的**可复用 workflow**（`workflow_call`）：Linux（`ubuntu-22.04`，静态 `.so`）+ Windows（vcpkg DLL）两个包，各自真进程冒烟后由 publish job 用调用方的 `GITHUB_TOKEN` 发到 fushi-server 的 GitHub Release，tag `v<version>-beta.<seq>` / `v<version>` / 滚动的 `debug-rolling`（body 记 `source-sha: <sha>`）；release 发出后 docker job 用同一份 Linux 包打 `ghcr.io/hajisensai/fushi-server` 镜像、冒烟后推送（正式版 `latest` / `x.y.z` / `x.y` / `x`，测试版 `beta` / `x.y.z-beta.<seq>`，调试版 `debug` / `debug-<seq>`）。**三通道自动跟 app（2026-11-24 用户拍板）**：跨仓事件要 PAT，所以由 fushi-server 定时轮询，`tool/server_release_plan.py`（测试 `tool/server_release_plan_test.py`，ci-config-gate 跑）每轮按「app 的 `releases/latest` → app 最新 `-beta.<seq>` → develop 新提交（只动 docs / app 自身文件的跳过）」挑一个 fushi-server 还没有的目标；同一目标在最近 10 次失败 run 里失败满 2 次就跳过并告警（job 名带 `[target:<key>]`），修好后手动 dispatch。提交不含 `SERVER_BUILD_FLOOR`（脚本常量，现为 #4722 里给 `packages/fushi_server/tool/build_windows_bundle.ps1` 加 `verify` 子命令的提交 `b3381069b81c`：两个平台都经源码树里的 `build_*_bundle verify` 按源码自己的必备清单校验 bundle（如 PDF 导入要的 PDFium 库）；之前是 #4696 加 `build_windows_bundle.ps1 prepare` 的 `1c843530d082`（补丁包是 pub get 前必须在位的 path override），再之前 #3400 合入点 `283a92028615`）的 app release 直接不当候选（如 v3.3.0，源码根本构建不出服务端包）；workflow 的构建契约不再兼容旧源码时抬高这个下限——下限必须是已带新契约的提交，自己写不进自己，所以放在紧随其后、一起合入的提交里。**备 workspace 这类随源码变的配方写进源码树的脚本（`build_linux_bundle.sh` / `build_windows_bundle.ps1` 的子命令），workflow 只调入口**（`tool/check_release_policy.ps1` 禁止 release-server.yml 里直接跑 `ci/apply-patches.sh`），这样契约再变时新旧源码各自一致。源码 checkout 显式钉 `repository: hajisensai/Fushi`（公开仓，**零 PAT / 零 secret**）。版本与 app 一致，取 `fushi/pubspec.yaml` 的 `version:`（2026-11-24 起；`packages/fushi_server/pubspec.yaml` 的 version 只是包版本），序号仍是 `tool/release_sequence.sh`（在 hibiki checkout 上算）。服务端远程自更新按 `release.json` 的 channel 选源：formal 只看 `releases/latest`，beta 看 beta + formal、不收 `debug-rolling`，debug 三者都收。**本仓自己不能发服务端包**：channel job 断言 `github.repository != hajisensai/Fushi` 直接红——app 稳定通道更新检查走本仓 `releases/latest`，服务端包在本仓成为 Latest 会把五端 app 的更新判成「远端不比本机新」而停更；搬到独立仓后 formal 就是正常的 Latest。`tool/check_release_policy.ps1` 锁：只有 `workflow_call`、有这条断言、每个 checkout 都钉源仓、版本取 app 的、auto 走 plan 脚本、docker job 在 publish 之后。手动发包：`gh workflow run release.yml -R hajisensai/fushi-server -f channel=beta -f source_ref=develop`。没有安装包。安装、systemd、配置、admin API、上传协议见 [packages/fushi_server/README.md](../../packages/fushi_server/README.md)。

## Android JVM 单测（`fushi/android/app/src/test`）

- CI：`main.yml` 的 `build` job 在 PR 改到 Android / 原生 / 插件 / pubspec（与 R8 校验同一个路径门）时跑
  `./gradlew :app:testDebugUnitTest`，红就判红；守卫 `fushi/test/build/android_jvm_unit_tests_ci_guard_test.dart`。
- **新 worktree 里直接能跑（2026-11-20）**：gradle wrapper（`fushi/android/gradlew`、`gradlew.bat`、
  `gradle/wrapper/gradle-wrapper.jar`，取自 Flutter 的 `bin/cache/artifacts/gradle_wrapper`，3.47.6 与 3.50.0 是同一份）入库，不再靠
  `flutter build apk` 现生成；缺库检查（当时是逐库的 `checkFushi{Compute,Rwkv,Music,Corpus}Native`，现在是读登记表的 `checkFushiNativeLibs`）从 `preBuild` 挪到
  `merge<Variant>JniLibFolders`（把 .so 收进包的任务），所以 JVM 单测与纯编译任务不要求本机有 Android 预编译
  `.so`，出 APK / AAB 的任务缺库照旧失败。守卫 `fushi/test/build/android_gradle_runs_in_fresh_checkout_guard_test.dart`
  与 `native_crate_registry_guard_test.dart`。起因与数据见 [heavy-lease.md](heavy-lease.md)。
- **出包任务先让 Android `.so` 对上源码（2026-11-20；2026-11-21 补上 `fushi_web_core`、改成每次都核对）**：缺库检查（`checkFushiNativeLibs`，挂每个变体的 `merge*JniLibFolders`，Debug 也查）之前先跑 `ensureFushiAndroidNative`，在
  Windows 上**每次**都调 `tool/native_libs.ps1 -Android -Abis <本次要出的 ABI>`（check 只看文件在不在，只在缺库时才备会把源码已变的旧 `.so` 静默打进包）：本地戳记 → 本机缓存
  `%LOCALAPPDATA%\fushi-native-cache`（`FUSHI_NATIVE_CACHE` 可改，每个产物留最近 4 棵源码树）→ 兄弟 worktree →
  `build_android_so.ps1` 现编（要 cargo-ndk 与 NDK 28.2.13676358；`fushi_music` 另要本机 libclang——bindgen 生成 QuickJS
  绑定用，Windows 版 NDK 不带——装 LLVM `winget install LLVM.LLVM` 或设 `LIBCLANG_PATH`，脚本编译前先查，缺了直接说，
  BUG-5932），编完进缓存；失败时 gradle 的报错里带着脚本最后 40 行输出（`flutter build apk` 不显示 lifecycle 日志）。同一份 `native/<crate>` 源码一台机器
  只编一次，之后每个新 worktree 是拷贝。也可以手动先跑那条命令。库已齐（CI 出包前自己编）时不做任何事；
  `native/<crate>` 有未提交改动时按工作区源码编、不进缓存；非 Windows 主机不代劳，check 照旧报错说明怎么编。
  只管「缺」不管「旧」：库在但源码之后改过时不会自动重编，手动跑 `tool/native_libs.ps1 -Android` 会按戳记重编。
- 本地定向跑（先在 `fushi/` 下 `flutter pub get` 生成插件注册与 `local.properties`），在 `fushi/android/` 下经 heavy.dart（调度器）：
  `dart ../tool/heavy.dart --check-only -- .\gradlew.bat :app:testDebugUnitTest --tests app.fushi.reader.CrossAppAudioPolicyTest`。
- 测试类路径上的 `android.jar` 全是抛 `Stub!` / "not mocked" 的桩，也没有 Robolectric：要单测的逻辑抽成不碰 Android
  类的纯 Java（例：`CrossAppAudioPolicy`、`AnkiChannelHandler.runsOnMainThread`），别让被测类的静态初始化里出现
  `new Handler(Looper.getMainLooper())` 这类调用。

## vendored 二进制

预编译第三方二进制**不入 git**（2026-11-01 起；此前每次重编 libmpv / FFmpeg 都往历史里塞
20–45 MB）。它们放在 `hajisensai/Fushi` 的 GitHub release **`vendored-binaries`** 里，按原路径
gitignore，消费方（Windows CMake 的 MD5 校验、Gradle、podspec / Makefile、galgame / Mihon 脚本、
单测）一行不改：

- **清单** `tool/vendored_binaries.json`：每项 `path / group / size / sha256 / url`。资产名按内容寻址
  `<sha256 前 16 位>-<basename>`，同一路径的每个版本各占一个资产，旧提交照样取到自己那份字节。
  group：`windows`（mpv-dev 7z、ANGLE.7z、libplacebo DLL）、`galgame`（LunaHook/LunaHost DLL）、
  `mihon`（jogamp 离线 Maven 的两个 jar）、`mihon-build` + `mihon-jdk-{linux-x64,linux-arm64,macos-arm64,windows-x64}`
  （Mihon runtime 离线构建包：Gradle 发行包、Gradle 只读依赖缓存、JDK 归档，见下文「发版构建不现场联网」）、`android`（ffmpeg-kit-next.aar、bluray-menu jar）、
  `ios`（iOS libmpv tar.gz、FFmpegKit xcframework 里的 22 个 Mach-O）、`macos`（两个 tar.gz）。
- **取回** `python3 tool/vendored_binaries.py fetch [--group G ...]`（纯标准库，Windows 入口
  `tool/vendored_binaries.ps1`）：已对上的文件只算一遍 sha256；缺的 / 不一致的先查本机缓存
  （`FUSHI_VENDORED_CACHE`，默认 `%LOCALAPPDATA%\fushi\vendored-binaries` / `~/.cache/fushi/vendored-binaries`，
  所有 worktree 共用），再经 `HTTPS_PROXY` 下载；大小或 sha256 不符直接失败，不落盘。只校验不写用 `check`。
  不带 `--group` 时取 `FUSHI_VENDORED_GROUPS`（空格分隔）里的组，没设才取全部：Linux bundle 容器
  （`tool/linux/build_bundle.sh`）设成 `mihon`，否则 bootstrap 会把它用不到的 ~150 MB iOS / Android /
  Windows 件全拉一遍（2026-11-27 正是其中一个 iOS framework 的 HTTP 500 打红了 Linux 发版）。
  - **网络重试（外部 CDN，允许的有界例外）**：只重试传输层失败——连不上 / 超时 / body 比自己的
    `Content-Length` 短（断流）/ HTTP 5xx，共 `DOWNLOAD_ATTEMPTS = 3` 次、退避 2 s × 次数，**每次失败都打一行**
    `<path>: download attempt N/3 failed (...); retrying in Ns`，用完报错退出。HTTP 4xx 与「完整收到但 size /
    sha256 不符」**一次都不重试**：那是错的资产或错的清单，立刻红。
  - **共享缓存并发**：缓存在同一台机器的所有进程间共享（并行 worktree bootstrap、dist_test 的多个 slot），
    每个缓存项 `<sha256>` 由同目录 `<sha256>.lock` 上的 OS 文件锁（`fcntl.flock` / `msvcrt.locking`，持有者
    进程退出即由 OS 释放，不会留下死锁）保护：持锁者下载到唯一临时名再 `os.replace` 进位，读者也在锁内把缓存
    复制成目标旁的唯一临时名，再原子 `os.replace` 到目标——Windows 上不会再有「一边 replace 一边 copy」的
    共享冲突。等锁超过 `LOCK_TIMEOUT_SECONDS`（30 min）直接报错并点名锁文件，不无限等。`.lock` 文件留在缓存里，
    别删（删掉正被等待的锁文件会让两个进程各锁一个文件）。回归：`tool/vendored_binaries_test.py`（由
    `vendored_binaries_manifest_guard_test.dart` 调起：identity 只出 LF、重试策略、多进程同取只下载一次、等锁超时）。
- **与缓存共用一份数据**（BUG-6948）：归档类文件（`.7z` / `.aar` / `.jar` / `.tar.gz` / `.zip`，约占 95% 的字节）在缓存与检出同一设备时是**硬链接**，十个检出只占一份；跨设备或文件系统不支持时照旧复制。DLL、Mach-O 一类散件仍复制，因为签名、strip、`install_name_tool` 会原地改写它们。`FUSHI_VENDORED_LINK=0` 全部复制，`1` 全部链接。
  - 链接的文件在 Linux / macOS 上是只读的（0444）。**不要原地改写**：换新版先 `rm` 或用 `mv` 覆盖，不用 `cp` 覆盖；脚本用 `vendored_binaries.replacing(<目标>)`（写同目录临时文件再改名）。Windows 上没有只读保护，全靠这一条，提到这些文件的脚本都登记在 `vendored_archive_writers_guard_test.dart`。万一被改了，下次 `fetch` 核 sha256 时会发现，丢掉坏的缓存项重新取。
  - 已有检出自动转换：再跑一次 `fetch`，或 `vendored_binaries.py share [--dry-run] <检出>...`；磁盘清理也会做（[heavy-lease.md](heavy-lease.md#7c-磁盘清理)）。
  - `vendored_binaries.py gc --unused-days N [--dry-run] <检出>...` 删掉缓存里没有任何给定检出的清单还要、也没有检出链接着的旧版本。
- **谁会调它**：`tool/bootstrap.ps1` / `tool/bootstrap.sh`（`setup_worktree.ps1 -SkipBootstrap` 不取，
  之后要构建 / 测试先跑 bootstrap 或 `tool/vendored_binaries.ps1`）；dist_test worker 的
  `fushi/tool/dist_test/worker_prepare.sh`；CI 用 composite action `.github/actions/fetch-vendored-binaries`
  （`groups:` 输入），紧跟 checkout：`main.yml` build / unit-tests、`release.yml` build / tests、
  `build-multiplatform.yml` android / macos / ios / windows、`release-desktop.yml` windows / macos / ios、
  `ci-config-gate.yml` guards、`native-galgame-gate.yml` guards、`release-desktop.yml` linux（`mihon`）。
  新 job 读这些文件就照抄这一步。不挂 `actions/cache`：配额约一小时换一轮（见 [ci.md](ci.md)「CI 缓存配额」）。
  **发版 job 启用 `durable`**（`release-desktop.yml` windows / macos / ios / linux、`release.yml` build，
  守卫钉住）：同一份字节再按内容地址 `vendored-<组>-<digest>`（`vendored_binaries.py digest`）存进原生产物
  持久库，restore 命中就把下载缓存填满、fetch 一个字节都不下；未命中且在 develop / main 上才 save。release 资产
  的 CDN 与 workflow artifact 是 GitHub 的两套后端，一边抖（2026-11-27 release CDN 连续 HTTP 500）另一边还在。
  fetch 仍逐个对清单校验，库里的件喂不进清单没钉的字节。要 `actions: read`。
  native artifact store 的 Mihon / galgame 名字经 `names.sh` 的 `vendored_identity` 折入清单 sha256
  （`git ls-tree` 已看不到这些字节）。
- **从旧分支切回来**：切到仍跟踪这些文件的旧提交再切回，git 会删掉它们，重跑 `fetch` 即可（走缓存，秒级）。
- **release 规则**：`vendored-binaries` 是 prerelease、**永不 Latest**，tag 指向一个只含 README 的无父提交
  （不拖住任何历史，历史重写后仍有效）；发布 workflow 的 `release` 触发只认 `v<数字>` tag，
  `mirror-releases.yml` 不镜像 prerelease。**资产只增不删、不覆盖**——旧提交靠它们构建。

**升级一个二进制**（以 libmpv 为例）：

1. 按原流程构建产物，放到原路径（原来的文件可能是缓存的硬链接：先删掉再放，或用 `mv` 覆盖；同时照旧更新它自己的钉值：CMake `LIBMPV` / `LIBMPV_MD5`、
   `SHA256SUMS`、`VERSION.json`、`sha256.json`、`provenance.json` 等）。
2. `python3 tool/vendored_binaries.py register --group windows <新路径>`：写入 sha256 / size / url。
   路径变了（新文件名）就删掉旧条目，并把 `.gitignore` 末尾那段里的旧路径换成新路径。
3. `python3 tool/vendored_binaries.py publish`（需要 `gh` 已登录、对仓库有写权限）：上传 release 里还没有的
   资产，再逐个下载回来比 sha256。
4. 提交清单 + `.gitignore` + 钉值文件，**不提交二进制本身**。守卫
   `fushi/test/build/vendored_binaries_manifest_guard_test.dart` 会把清单与各消费方钉值逐一对账、要求每条路径
   被 `.gitignore` 精确排除且不被跟踪、`third_party/` 与 `native/**/third_party/` 下不得再跟踪 >1 MiB 的文件
   （白名单只有 `m_extension_server/upstream_src` 的上游字体），并钉住上面每个 CI job 的取回步骤。

### 发版构建不现场联网（2026-11-27）

发版构建只依赖 GitHub（跑构建的平台本身）与 Apple（签名 / 公证 / TestFlight），其余第三方服务器不在构建路径上：

- **Mihon runtime**：三端都先按输入哈希从原生产物持久库取（`names.sh` windows / macos / flatpak 分支的
  `mihon` 键；输入含 `third_party/mihon_build`），命中连 JDK 都不碰；未命中才 `fetch-vendored-binaries`
  `mihon-build mihon-jdk-<平台>`（durable）再由 `tool/mihon/build_desktop_runtime.{sh,ps1}` 离线构建：
  解开 vendored Gradle 发行包直接跑（不走 `gradlew`）、vendored 依赖缓存作 `GRADLE_RO_DEP_CACHE`、全新
  `GRADLE_USER_HOME`、`--offline`，缺坐标当场红。依赖变了按 `third_party/mihon_build/README.md` 重新打包。
  守卫 `fushi/test/build/mihon_offline_build_guard_test.dart`。
- **iOS pod**：trunk pod 只允许从 GitHub 取源码、且不带指向别处的子模块；`onnxruntime-*`（`third_party/onnxruntime_pods`）
  与 `UniversalDetector2`（源码收在 `third_party/universal_detector2_pod`，原先子模块在 gitlab.freedesktop.org）
  已本地化。新增 trunk pod 先审 podspec `source`，守卫 `fushi/test/build/apple_pods_offline_guard_test.dart`。
  仍在路径上的第三方：CocoaPods 的 spec CDN（cdn.cocoapods.org → jsDelivr），只在 Pods 缓存未命中时解析 spec 用。
- **vendored 二进制**：release 资产 + 持久库两个来源（见上）。

## 依赖补丁

Flutter 3.50.3 下部分上游依赖未适配，两种补法并存（对个别包**有重叠**）：

- **vendored**：`network_to_file_image` / `carousel_slider` / `fading_edge_scrollview` / `flutter_inappwebview_android`（在 `third_party/`）与 `flutter_inappwebview_windows` / `gamepads_android_stub`（在 `packages/`），经 `dependency_overrides` 的 `path:` 从仓库内解析。`third_party/` 的 fork 必须整包入库（`.gitignore` 用 `!third_party/**/*.xml` 豁免 res/manifest）；新增时把其 pubspec 的 SDK 上界 bump 到 `<4.0.0`。
- **补丁包（`ci/patches/{hosted,git}/<包-版本>/`）**：**全局 pub cache 永远不改**（2026-11-30：旧做法 `cp` 进全机共用的 pub cache 且不还原，一个分支跑一次就污染同机所有 checkout 与 dist 各 slot）。根 `pubspec.yaml` 对每个补丁包提交 `path: .dart_tool/fushi_patched/<包>` 的 override（git 仓库的包写成 `<仓库>/<子目录>`）；`ci/apply-patches.sh` → `fushi/tool/patched_pub.dart sync` 把「校验过 sha256 的上游归档（钉在 `ci/patches/hosted.sha256`）+ 补丁文件」建成 pub cache 之外按「包-版本-补丁内容哈希」寻址的不可变副本（`%LOCALAPPDATA%\fushi\patched-pub` / `~/.cache/fushi/patched-pub`，`FUSHI_PATCHED_PUB_STORE` 可覆盖），再把 per-checkout 链接指过去（**Windows 上不是链接，是条目的完整副本**：没有 symlink 特权时 Windows 的目录链接就是 junction，而 RedirectionGuard 让开了它的进程拒走非管理员建的 junction、报 errno 448，开不开是每个使用方进程自己的事，wight-win 的 ssh 会话里 pub get 因此全红，BUG-5745 / BUG-5805；一套补丁包约 50 MB；新增建链接的地方由 `windows_junction_sites_guard_test.dart` 守），所以**必须在 `pub get` 之前跑**（bootstrap / melos `pre` / workflow / dist prepare 都已如此；heavy.dart 与 gen-i18n hook 每次补跑 `link`）。`sync` 顺带自愈：旧分支留在 pub cache 里的补丁残留按 pub.dev 原包恢复。升级补丁包版本：改补丁目录名 + `hosted.sha256` 那一行，再 `flutter pub get`；git 仓库的补丁（`ci/patches/git/<仓库>-<sha>/`，地址在 `ci/patches/git.urls`，成员 pubspec 只写 `any`）一律 `dart fushi/tool/bump_git_dep.dart <仓库> <sha>` 升级（连带 Cargo rev / lock / 原生许可证），不手改；守卫 `patched_pub_alignment_guard_test.dart` / `patched_pub_workflow_order_guard_test.dart`。**链接缺失或悬空时的报错**：IDE、直接 `flutter run|test|build` 或 `dart run` 解析时，pub 只会报 `could not find package <包> at ".dart_tool/fushi_patched/<包>"`（它不知道这些链接从哪来，报错文字改不了）；`link` 在 `.dart_tool/fushi_patched/README.txt` 留了说明，修法一律是仓库根跑 `bash ci/apply-patches.sh`（或 bootstrap）再重新解析，`dart fushi/tool/patched_pub.dart check` 列出缺哪条、指向哪个不存在 / 不完整的 store 条目。store 条目由 `sync` 回收：只回收没有已登记 checkout 再链、闲置 14 天的；临时构建目录只在属主进程退出后（OS 文件锁）才清，下载无进展 60 秒即失败，条目写完 `.fushi-patched-entry` 清单才落位，缺清单的条目重建。
- **Flutter SDK 条目（框架补丁 + Windows 补丁引擎，2026-12-06 拍板台 design-flutter-sdk-per-patchset）**：**安装版 Flutter SDK 永远不改**。同一脚本调 `fushi/tool/flutter_sdk_store.dart ensure`，在全机 store（`%LOCALAPPDATA%\fushi\flutter-sdk` / `~/.cache/fushi/flutter-sdk`，`FUSHI_FLUTTER_SDK_STORE` 可覆盖）里按「安装版 SDK 的 git HEAD + `ci/patches/flutter-sdk/<frameworkVersion>/*.patch` + Windows 上 `ci/patches/flutter-engine/<版本>/artifacts.json`」内容寻址建一份打好补丁的 SDK：框架源码是安装版的 `git worktree`、补丁打在它上面，`bin/cache` 大件硬链接到 store 里的缓存快照、stamp 是独立副本，Windows 补丁引擎装进条目自己的 `artifacts/engine`。补丁集不同的分支 / dist 的两个 slot 各用各的条目，可以同时编译测试，谁也不改谁的 SDK；旧条目留给还在用的 checkout，没人记录且闲置 14 天的由 `ensure` 回收（并从安装版 `git worktree prune`）。checkout 记在 `.dart_tool/fushi_flutter_root`；**所有找 Flutter 的入口都按它走**：`heavy.dart`（每次先 `ensure`，再经 `flutter_sdk_executables.dart` 解析，记录的条目排在 `FLUTTER_ROOT` 之前）、sched 本机 runner（没条目就拒跑）、`tool/flutter_sdk_env.{sh,ps1}`（bootstrap、`pub_get_standalone.sh`、dist worker 的 `wp_use_sdk_entry`、`run_windows_itest.ps1`、服务端打包脚本）、pub get 写出的 `package_config.json` `flutterRoot`（git 钩子、Android `local.properties`、Xcode 生成配置）；CI 里 `ensure` 经 `$GITHUB_ENV` / `$GITHUB_PATH` 把后续步骤切到条目。框架补丁**版本不符直接失败**（升 Flutter 时必须回移或删除）。在终端里直接敲 PATH 上的 `flutter` 用的是没打补丁的安装版——要么经 heavy，要么先 `. tool/flutter_sdk_env.sh && fushi_use_sdk_entry .`（PowerShell：`. tool/flutter_sdk_env.ps1; Use-FushiFlutterSdk -RepoRoot .`）。**IDE**：VS Code 在本 worktree 的 `.vscode/settings.json`（不入库）设 `"dart.flutterSdkPath": "<.dart_tool/fushi_flutter_root 里的路径>"`，Android Studio 的 Settings → Languages & Frameworks → Flutter → Flutter SDK path 填同一路径；补丁集变了（`bash ci/apply-patches.sh` 打出新路径）要跟着改。`dart fushi/tool/flutter_sdk_store.dart root` 打印当前条目，`check` 核对它是否仍是本 checkout 补丁集的条目。来历和删除条件见 `ci/patches/flutter-sdk/README.md`；守卫 `fushi/test/build/flutter_sdk_store_guard_test.dart`（不许再有原地改 SDK 的脚本；跑 `ci/apply-patches.sh` 的脚本必须随后切到条目）。

- **Flutter 引擎补丁（Windows）**：`ci/patches/flutter-engine/<版本>/` 是 `flutter_windows.dll` 的源码补丁（flutter 仓库八份按序叠加：`engine-hdr-output` → `engine-underlay-composition` → `engine-impeller-hdr` → `engine-d3d-keyed-mutex`（BUG-3888：外部视频纹理按 keyed mutex 同步，插件见 `FlutterDesktopGpuSurfaceSupportsKeyedMutex` 导出才启用）→ `engine-a11y-tree-hardening`（BUG-4380：无障碍桥从保留的语义数据推出 AXTree、拒收即整树重建，修 Windows UIA 失步崩溃）→ `engine-program-binary-cache`（ANGLE 链好的着色器程序经 `EGL_ANDROID_blob_cache` 落盘，冷启动不再每次把 Impeller 全部管线重编一遍；目录由 runner 经 `FlutterDesktopSetProgramBinaryCacheDirectory` 导出给，`FUSHI_TEST_ROOT` 下落进测试根、否则 `<exe>.ShaderCache` / `%LOCALAPPDATA%\Fushi\ShaderCache\<exe 哈希>`，原版引擎没有该导出就照常编译；守卫 `fushi/test/build/program_binary_cache_engine_guard_test.dart`）→ `engine-resize-before-first-frame`（还没呈现过任何一帧时改窗口尺寸不再在平台线程上干等 100 ms 的 resize 同步超时，冷启动恢复窗口几何 / 最大化就是这条路径；尺寸仍由随后第一帧在 raster 线程落到 surface 上；守卫 `fushi/test/build/resize_before_first_frame_engine_guard_test.dart`）→ `engine-texture-frame-raster-thread`（BUG-5200：外部视频纹理的新帧在生产方线程上直接交给 raster 线程 mark + 重画上一棵层树，不再经平台 / Dart UI 线程和 Animator，主线程忙时视频帧不再被下一帧覆盖丢掉；守卫 `fushi/test/build/texture_frame_raster_thread_engine_guard_test.dart`），外加 ANGLE 一份），让 HDR 视频画在 Flutter 自己的 FP16 scRGB 交换链里（合成器内 HDR，Windows 唯一的 HDR 路径；原版引擎下只能 SDR）。app 全线 Impeller（runner 钉 `ImpellerSwitch::Enabled`），HDR 走的是 Impeller 路径，所以补丁产物必须包含 `engine-impeller-hdr.patch`，否则 HDR 静默退回 SDR。它要重编引擎：`tool/flutter_engine/build_patched_engine.ps1 -Root <工作目录> -PatchVersion <名>`（sync → patch → build → stage → pack；gclient 同步几十 GB、三种模式各编一遍）。产物发 release 后写进 `artifacts.json`，Windows 上的 SDK 条目（本机与 CI 同一条路径）建条目时下载、校验 SHA-256 并装进条目自己的 `bin/cache`（见上一条）；试本机刚编的 stage 目录用 `FUSHI_FLUTTER_ENGINE_ARTIFACT_DIR=<目录>` 跑 `bash ci/apply-patches.sh`（另成一个条目）。`artifacts.json` 不存在时条目用原版引擎——app 照常跑，runner 运行期报告「合成器 HDR 不可用」、HDR 视频只能 SDR 输出（mpv 色调映射；宿主窗已于 2026-10-18 删除）。升级 Flutter 时补丁要重新对齐基线（守卫 `fushi/test/build/compositor_hdr_engine_guard_test.dart` 要求补丁目录与 `.fvmrc` 同版本），细节见该目录 `README.md`。
- **Flutter 引擎补丁（Android，BUG-6484）**：`ci/patches/flutter-engine/<版本>/android/*.patch`，只换 `libflutter.so`；目前一份，回移上游 #196255（带网页视图的页面改窗口尺寸时主线程与 raster 线程互等）。只能在 Linux 上编：手动触发 `flutter-engine-android.yml`（脚本 `tool/flutter_engine/build_patched_android_engine.sh`），它发 release 并给出 `artifacts.json`，**提交到该目录后才生效**，没有这个文件时用官方引擎。Gradle 按 Maven 坐标取引擎、不看 SDK 条目，所以它不进条目：`fushi/android/gradle/flutter_engine_patched.gradle` 解析依赖时换成带补丁名的版本，经 `flutter_sdk_store.dart android-engine` 只下载、校验本次用到的那个模块（共用同一个 store）。改这段 Gradle 后跑 `gradle/engine-routing-test`（命令在它的文件头）。来历、删除条件见该目录 `README.md`；守卫 `fushi/test/build/android_engine_patch_guard_test.dart`。

> `carousel_slider` / `fading_edge_scrollview` / `network_to_file_image` 两边都有：`dependency_overrides` 生效，pub-cache 同名补丁因版本对不上被自动跳过，以 vendored 为准。

移动端 / Apple 的 libmpv（jar / xcframework 归档；字节在 `vendored-binaries` release，见「vendored 二进制」）在两个 fork 里构建，**CI 都跑在私有镜像仓**：Android `hajisensai/libmpv-android-video-build` → `hajisensai/libmpv-android-build-fushi`（原 fork 的 Actions 被 GitHub 停用，任何触发回 422），Darwin `hajisensai/libmpv-darwin-build` → `hajisensai/libmpv-darwin-build-fushi`（2026-10-24 DVD 重编起，同一做法）。fork 仓保留源码分支与统一 FFmpeg 的 Release（`unified-ffmpeg-9.0.1-r<N>`），构建在镜像仓手动 dispatch；产物来源记在各自 `provenance.json`，当前 fork 补丁与顺序见 `tool/dvd/forks/README.md`。

第三种（native 依赖）：**vcpkg overlay ports**。`native/fushi_torrent/vcpkg-ports/` 是 libtorrent 2.0.11 port 的原样拷贝 + 本仓补丁（DHT 混合代理豁免，P2P 代理混合档依赖它），三个构建脚本（`build_windows_dll.ps1` / `build_android_so.ps1` / `build_android_so.sh`，含 CI）都用 `-DVCPKG_OVERLAY_PORTS` 挂上；overlay 无条件优先于 registry。补丁存在性/引用/挂载由 `fushi/test/torrent/download_http_client_proxy_test.dart` E 组守卫钉住，动机与清理条件见 `native/fushi_torrent/vcpkg-ports/README.md`。

## galgame 引擎-hook 注入器 helper（同仓源码，隔离二进制随 Windows 主包）

galgame 一键制卡的引擎-hook 注入器（injector.exe + hook.dll + vendored LunaHook/Host DLL）含
`CreateRemoteThread`/`WriteProcessMemory`。**源码在本仓 `native/galgame_hook/`**（与
`native/fushidicts/`、`native/fushi_torrent/` 同级）。helper 绝不链接进 `fushi.exe`，运行时仍是
隔离子进程/DLL；但两架构产物在**构建期**就解压进 Windows 主包的 `voice_hook/<arch>/`（BUG-1449），
从而离线首装可用、运行期零网络。

> 历史：这套组件曾整体迁到独立仓库 `hajisensai/hibiki-hook`。迁出的真正根因是 CI——主仓库那份
> workflow 不在默认分支，GitHub 不暴露 `workflow_dispatch` 入口，release 从没被产出过；合仓后
> workflow 就在默认分支 `develop` 上，该问题不复存在。另一条写在红线里的理由「必被杀软报毒」
> 自 C.1 起从未被验证过，**实测已证伪**：Windows Defender（签名 1.455.357.0、实时保护开启、
> runner 全盘排除项已解除）对 helper 全部 13 个文件与两个 zip 零检出，同一轮 EICAR 阳性对照
> 正常报出 `Virus:DOS/EICAR_Test_File`，证明扫描器确实在工作（hibiki-hook#8 的 av-selfscan；证据留在
> `native/galgame_hook/docs/av-selfscan-evidence.md`，该 workflow 已于 2026-08-11 删除，不再复跑）。
> 国产杀软（360/火绒等）未验证，若被拦按误报处理。

- **没有独立的 helper 发布通道了**（2026-08-11 起）：helper 只由 Windows 主包的两个 workflow
  顺带构建并随包落地，不再单独发 release。原先的 `.github/workflows/voice-hook-helper.yml`
  （upsert 固定 tag `voice-hook-helper` 的 prerelease）与 `av-selfscan.yml`（Defender 实扫该
  release 资产）**已一并删除**，`voice-hook-helper` release 本体也已删除。删除的前提是
  `8cd11846fe`（helper/Magpie 全部随包零网络）+ `fb2e2ed685`（BUG-1449 构建期解压随包）之后
  app 侧**再无任何联网取 helper 的代码路径**——`galgame_helper_installer.dart` 里一个 http 都没有。
  - ⚠️ **代价是已知且被接受的**：2026-07-20（`3eb73c880c` 引入按需下载）到 2026-07-26 之间
    发布的 Windows debug 包既没有随包 helper（离线随包 `a3d741778c` 是 07-27 才落地），又把
    `kGalgameHelperRepo = 'hajisensai/hibiki'` 编进了常量（该仓已改名，URL 重定向到
    `hajisensai/Fushi`）。这批包里**没更新过的**用户开 galgame 会撞 404「引擎组件下载失败」，
    症状同 BUG-961，唯一恢复手段是更新到新版。用户 2026-08-11 明确拍板接受此破坏。
  - 更早的一批客户端把 `hajisensai/hibiki-hook` 编进常量，**那个仓库早已不存在**，与本次删除无关。
- **构建入口**：`native/galgame_hook/tools/build_distribution.ps1 -RunTests` 是唯一组包入口，
  cmake 编 x64（`-A x64`）+ x86（`-A Win32`），每架构打 `voice_hook_<arch>.zip`（injector/hook/
  LunaHook/LunaHost，x86 另带 Locale Emulator）+ `.sha256` 侧车，并写入当前 helper 构建输入的
  `voice_hook_source.sha256` 指纹。`build-multiplatform.yml` 与
  `release-desktop.yml` 的 windows job 经 `_build-windows.yml` 和 `build-galgame-helper` 调它（`pull_request`/`push` + paths 含 `native/**`），
  所以**双架构编译与 ctest 是 PR 门**；`native-galgame-gate.yml` 另跑那 7 条平台无关的静态守卫。
  产物由 `tools/install_into_bundle.ps1` 校验 archive SHA 与源码指纹后，在构建期解压进 bundle 的
  `voice_hook/<arch>/`，
  Inno Setup 的 `recursesubdirs` 将其纳入安装器。`check_release_policy.ps1` 守卫这条链，禁止
  后续“构建仍绿但安装器漏带 helper”。
- **app 端运行**：正式 Windows 主包已经直接携带 exe 同级 `voice_hook/<arch>/` 普通文件，
  `GalgameHelperInstaller`（`fushi/lib/src/mining/galgame_helper_installer.dart`）只校验必需文件是否齐全；
  注入前 `GalgameHookRuntimeStage` 再按文件内容分版复制到 app data 下的 `voice_hook_runtime/`，避免游戏
  长期持有安装目录 DLL。开发构建若没有当前源码对应的 dist，会在 CMake 安装阶段主动清掉增量 bundle
  中的旧 helper 并明确提示不可用，**不回退网络，也不继续注入旧件**；已安装版本没有后台自更新。
- **Magpie 同样随包唯一来源**（BUG-1292）：两个 Windows workflow 用
  `tools/build_magpie_slim.ps1` 生成 `Magpie-hibiki-slim-x64.zip` + `.sha256`，放进
  `magpie_bundle/`。`MagpieInstaller` 校验后换入 `magpie/`；ARM64 Windows 走系统 x64 模拟。
  缺包、损坏和旧构建会直接报告“安装包不完整/内置组件校验失败”，没有下载确认、镜像兜底
  或后台自更新；正式 Windows 包出现该错误即属于打包或安装损坏。
  与 helper 同款，`fushi/windows/CMakeLists.txt` 有一条 `install(FILES ... OPTIONAL)`
  从仓库根 `dist/` 把归档拷进 bundle，**开发构建也能拿到**（先跑一次
  `pwsh -File tools/build_magpie_slim.ps1`）；`tool/check_release_policy.ps1` 守住两个
  Windows workflow 的组包步骤、`magpie_bundle/` 载荷目录和 sha256 侧车。
