# fushi_torrent — 内置 libtorrent 引擎 C ABI bridge（阶段1b）

番剧下载「内置 libtorrent 引擎」epic 的 native 层。阶段1a 证明了
`libtorrent 2.x 构建 → 自写 C ABI → ffigen/Dart FFI` 在 Windows 端到端打通；
阶段1b（当前）实现真实下载管线：**磁力 → 元数据 → 顺序下载 → 进度 → 完成**，
外加边下边播原语（sequential + `set_piece_deadline` + 首尾 piece 提优）与
本地做种/测试支撑（`make_torrent` / `connect_peer`）。

选型（已定）：libtorrent 2.x（BSD-3）+ 自写 C ABI（不被 GPL/非 BSD 依赖传染）
+ Dart FFI + ffigen，照本仓库 `native/fushidicts` 那套 C++ FFI 范式。

## 结构

```
native/fushi_torrent/
  CMakeLists.txt                       # find_package(LibtorrentRasterbar) + SHARED lib
  fushi_torrent_ffi.cpp               # C ABI 实现（无自有状态；JSON 出参）
  fushi_torrent_include/
    fushi_torrent.h                   # C ABI 头（ffigen 入口；各函数契约见注释）
packages/fushi_torrent/               # Dart 侧
  ffigen.yaml                          # 从上面头文件生成绑定
  lib/src/ffi/fushi_torrent_bindings.dart   # 绑定
  lib/src/embedded_torrent_engine.dart        # EmbeddedTorrentEngine + EmbeddedTorrentSession
  lib/src/testing/local_seed_rig.dart         # 本地做种 rig（确定性测试脚手架）
  tool/version_harness.dart            # 工具链证明 harness（1a）
  tool/download_harness.dart           # 真实网络手动冒烟（真机验收用）
  test/ffi_smoke_test.dart             # 冒烟测试（无库则 skip）
  test/embedded_pipeline_test.dart     # 端到端管线测试（本地 rig，零外网）
fushi/lib/src/media/torrent/
  embedded_torrent_backend.dart        # EmbeddedTorrentBackend implements TorrentBackend
```

## C ABI 一览

会话：`ht_session_create(listen_interfaces, enable_dht)` /
`ht_session_destroy` / `ht_session_listen_port` / `ht_session_set_rate_limits`。
种子：`ht_add_magnet` / `ht_add_torrent_file` / `ht_make_torrent` /
`ht_connect_peer` / `ht_list_torrents` / `ht_torrent_files` /
`ht_torrent_pieces` / `ht_poll_piece_events` / `ht_set_piece_deadline` /
`ht_apply_first_last_priority` / `ht_remove_torrent`。
持久化（TODO-1961-a）：`ht_save_resume_data` / `ht_load_resume_dir`。
存储整理（TODO-1961-c）：`ht_rename_file` / `ht_move_storage`（都是同步等回执的
封装；改名/移动由引擎自己做，故做种不断）。
任务详情（TODO-2482）：`ht_torrent_trackers` / `ht_get_file_priorities` /
`ht_set_file_priority` / `ht_session_status`（非阻塞：post 统计请求后只收割
已到的 alert，首轮 dht_nodes/速率为 -1）；`ht_list_torrents` 补
num_seeds/num_connections/num_complete/num_incomplete/is_paused/三个
duration，`ht_torrent_peers` 补 flags/source 稳定位掩码（与 libtorrent 内部
位值解耦，契约钉在头文件注释里）。用户暂停的跨会话持久**不在 native**：
宿主把用户暂停集落盘 `<resumeDir>/user_paused.json`（`ht_load_resume_dir`
「加回来即开始跑」契约不动，引擎旗标也分不清用户暂停与策略暂停）。
出参 JSON 一律 `ht_free_string` 释放；详细契约见 `fushi_torrent.h` 注释。

### 关键语义（踩过的坑，别再踩）

- **不监听 = 连不出去**：libtorrent 的出站连接绑定在 listen socket 上，
  `listen_interfaces` 传空的 session 无法连接任何 peer（1a 空壳/探测专用）。
  要下载必须给监听接口（本地测试 `127.0.0.1:0`，端口 0 = 系统分配）。
- **add 即启动**：libtorrent 默认 add 旗标带 `paused`，起始瞬间会丢弃
  `connect_peer` 且无 tracker/DHT 时无从再发现 peer；bridge 在 add 时清
  `paused`。手动 connect_peer 的调用方仍应在轮询里重试（幂等）。
- **Windows 依赖 DLL 搜索**：`DynamicLibrary.open` 不把目标 DLL 所在目录
  纳入其依赖搜索路径；`EmbeddedTorrentEngine.open` 会先预载同目录的
  vcpkg applocal 依赖（torrent-rasterbar/ssl/crypto）再开主库。
- **alert 只有一个收割点**：`pop_alerts` 是破坏性的（取走即从 libtorrent 消失）。
  bridge 内 `ht_session_ctx` 持有分派后的队列，**唯一**的收割入口是
  `drain_alerts`，各 poll 函数只读自己的队列。新增任何需要 alert 的能力时，
  往 `drain_alerts` 里加一个分支，**绝不要**再写第二处 `pop_alerts` ——
  两个消费者会静默吃掉彼此的事件。
- **alert 队列有上限，溢出静默丢**：libtorrent 按 `alert_queue_size`（默认
  2000；high 档 2 倍、critical 档 3 倍）截断，超出的 alert 直接丢、只留一条
  `alerts_dropped_alert`。要靠回执收尾的批量请求（如 `ht_save_resume_data`）
  必须开局先 `drain_alerts` 腾空、把在飞请求数钉在队列容量以内、并处理
  `alerts_dropped_alert`，不能一口气发 N 个再干等（BUG-5158：>2000 颗种子时
  resume 一颗都存不下）。
- **改名 / 移动必须走引擎**：libtorrent 按自己记的 save_path + 种子内相对路径
  读盘上传。在引擎之外动文件（资源管理器改名、脚本 mv）= 当场掐断做种，且
  **无法补救**（引擎收不到通知）。`ht_move_storage` 用 `fail_if_exist`：目标
  已有同名文件就整体失败，绝不覆盖用户数据、也绝不留下搬了一半的目录。
- **resume data 只对已有元数据的种子有意义**：磁力刚加时没有 info dict，
  `ht_save_resume_data` 会跳过这类种子（存了也重建不出来）。保存时带
  `save_info_dict`，故恢复后无需再向 DHT/peer 取元数据。
- **firstLastPiecePrio 无 add 期开关**：元数据未就绪无从提优；
  `ht_apply_first_last_priority` 在元数据就绪后调用（返回 0 = 未就绪，
  轮询重试；`EmbeddedTorrentBackend` 已在 listTorrents 轮询里补应用）。

## Windows 构建（standalone，不经 flutter windows runner）

libtorrent 经 **vcpkg** 提供，版本由本目录 `vcpkg.json` 钉死
（manifest + `overrides` = **libtorrent 2.0.11**）。

> **不要再手动 `vcpkg install libtorrent`。** classic 模式装的是你那份 vcpkg
> 修订当下的 ports 版本 —— 2026-08 上游把 libtorrent 升到 2.1（API 大改），
> Windows 4 个 DLL 和 Android `.so` 当场一起编不出来，Windows 正式包直接断供
> （BUG-1772）。现在依赖由 cmake configure 时的 vcpkg 工具链按 `vcpkg.json` 装。
>
> 前提：**vcpkg checkout 不能旧于 `vcpkg.json` 的 `builtin-baseline`**。baseline
> 里的版本条目来自工作区 `versions/` 目录（跟着 HEAD 走），落后的 checkout 里
> 没有它们，vcpkg 会报 `path 'versions/baseline.json' exists on disk, but not in ...`。
> 构建脚本的 `Assert-VcpkgBaseline` 会先检查并直接告诉你跑 `git -C <vcpkg> pull`。

```bash
# 1) 准备 vcpkg（不用装 libtorrent，下一步会按 vcpkg.json 自动装）
git clone https://github.com/microsoft/vcpkg <vcpkg>
<vcpkg>/bootstrap-vcpkg.bat -disableMetrics

# 2) 配置 + 构建 bridge DLL（首次会源码编 boost+openssl+libtorrent，约 20~40min）
cd native/fushi_torrent
cmake -B build -S . -A x64 \
  -DCMAKE_TOOLCHAIN_FILE=<vcpkg>/scripts/buildsystems/vcpkg.cmake \
  -DVCPKG_TARGET_TRIPLET=x64-windows
cmake --build build --config Release
# 产物：build/Release/fushi_torrent_ffi.dll（+ vcpkg applocal 部署的
# torrent-rasterbar/boost/openssl 依赖 DLL）
```

## 测试

```bash
cd packages/fushi_torrent && dart pub get
# 端到端管线（本地 rig 做种，零外网、确定性；缺 DLL 整组 skip）：
FUSHI_TORRENT_LIB=<绝对路径>/fushi_torrent_ffi.dll dart test
# app 侧 TorrentBackend 契约（在 fushi/ 下）：
FUSHI_TORRENT_LIB=... flutter test test/media/torrent/embedded_torrent_backend_test.dart
# 真实网络手动冒烟（真机验收）：
dart run tool/download_harness.dart <dll> "<magnet>" <saveDir>
```

### CI 覆盖（2026-09-08 起）

需要真 DLL/.so 的用例（`packages/fushi_torrent/test/*`）现在在两条 PR 门上都跑：
`build-multiplatform.yml` 的 windows job 用 vcpkg 刚编出的 DLL，linux job 用
`build_linux_so.sh` 刚编出的静态 `.so`（`FUSHI_TORRENT_LIB` 指过去）。真单测门
（`release.yml` 的 *Run unit tests*）仍不含这个包——它跑在没有原生产物的环境。
**任何必须守住的不变量仍不能只靠要 DLL 的用例**（例：`pruneResumeFiles` 的守卫
`fushi/test/media/torrent/resume_prune_guard_test.dart`，无 DLL 也跑）。

## ffigen 重生成绑定

`lib/src/ffi/fushi_torrent_bindings.dart` 由 `ffigen.yaml` 对 `fushi_torrent.h`
生成。本机需装 LLVM/libclang：

```bash
cd packages/fushi_torrent
dart run ffigen --config ffigen.yaml
```

无 libclang 的机器上，已入库的手写绑定与 ffigen 输出等价。

## 阶段2/3 已接线（app 侧）

- **后端选择**：`QbConnectionConfig` 加 `backend` 字段（`qbittorrent` /
  `embedded`；历史配置无此字段回退 qb）。设置→视频→番剧下载新增后端二选一
  分段控件，选内置时隐藏 qb 连接字段。
- **`EmbeddedTorrentBackend implements TorrentBackend`**：分类=保存子目录、
  magnet/.torrent 文件（http URL 拒绝）、firstLastPiecePrio 在 listTorrents
  轮询期补应用。`closesSession` 区分 standalone（自持会话）与 app 共享会话。
- **`EmbeddedTorrentHost`**（app 侧宿主）：拥有常驻引擎 + 单 session，派发
  短命 `backendView()` 给下载管线等调用方用（视图 close 不连累会话）。
  第一次真要用后端时 `AppModel._ensureEmbeddedTorrentHost` 懒建，DLL 缺失回退 qb；
  维护节拍（做种策略 / 反吸血 / resume 落盘）是 `EmbeddedTorrentMaintenanceTicker`，
  app 与无头服务端共用。
- **共享 IP 名单**：`ht_set_upload_blocklist` 整份替换「不给上传」名单，与
  `ht_set_torrent_upload_blocked` 共用上传闸：命中的 peer 保持 choke、请求被拒绝，
  不断开，仍可从它下载。名单由 `UploadBlocklistFeed` 订阅下发，不落盘在 native 侧。
- **反吸血（阶段3）**：`ht_torrent_peers` 导出 peer_info、`ht_apply_ip_filter`
  执行封禁；`EmbeddedTorrentHost.sweepAntiLeech` 每 tick 把所有种子 peer 喂
  `AntiLeechEngine`，新增封段全量重建 libtorrent ip_filter。服务 tick 加
  `onTick` 钩子（早于 pending 门控，做种期也封）。ip_filter 生效性有测试
  验证（封回环段 → 元数据死等；清空 → 秒连）。

## 阶段4 — Windows DLL 随包（已接 flutter runner）

**分布决策：vendored 预编译**（在「vcpkg 预装 / FetchContent 现编 / vendored
预编译」三选一里选它）。理由：libtorrent 经 vcpkg 首次源码编译约 40min
（boost+openssl+libtorrent），不能强制每台构建机 / CI 都装 vcpkg 并现编；
flutter windows 构建也不便注入 vcpkg 工具链文件。故：

1. **产出**：`native/fushi_torrent/build_windows_dll.ps1 -VcpkgRoot <vcpkg>`
   编 bridge 并把 4 个运行时 DLL（`fushi_torrent_ffi` + `torrent-rasterbar`
   + `libssl-3-x64` + `libcrypto-3-x64`，共 ~11MB）收拢到
   `prebuilt/windows-x64/`（git 忽略，不入库——repo 不放二进制，构建/发布
   流程各自现产或从 release 拉取）。
2. **随包**：`fushi/windows/CMakeLists.txt` 在 fushidicts 之后加了
   **copy-if-present** 块——`prebuilt/windows-x64/*.dll` 存在则 `install` 到
   `fushi.exe` 旁，不存在则跳过。因此 `flutter build windows` **不依赖
   vcpkg/libtorrent**：没跑过产出脚本的机器照常构建，只是 app 运行期
   `EmbeddedTorrentHost.open` 因 DLL 缺失返回 null → 自动回退外接 qb。
3. **加载**：`EmbeddedTorrentEngine._openByPlatformDefault` 用
   `DynamicLibrary.open('fushi_torrent_ffi.dll')`，DLL 与 exe 同目录即命中；
   运行时依赖（torrent-rasterbar/ssl/crypto）也在同目录，被隐式加载。

发布流程接入：CI/release workflow 在打 Windows 包前跑一次
`build_windows_dll.ps1`（需缓存 vcpkg libtorrent，避免每次 40min），或从
预先发布的 release 资产下载这 4 个 DLL 放进 `prebuilt/windows-x64/`。

## 用户可调资源限制（速率 + 连接数）

`QbConnectionConfig` 加 `downloadLimitKbps` / `uploadLimitKbps`（KB/s，0=不限）
+ `maxConnections`（0=引擎默认）；设置→视频→番剧下载在**选内置引擎时**显示
三个数字输入。native `ht_apply_limits(download_bps, upload_bps,
connections_limit)` 一次应用（`connections_limit<=0` 保持 libtorrent 默认，
不会把"不限"误设成禁连）。`EmbeddedTorrentHost.applyLimits`（KB/s→bps）在
宿主创建时铺一次、用户改设置时即时重应用（`AppModel.setQbConnectionConfig`）。

### 限速与局域网 peer（`ht_apply_limits_ex`）

libtorrent 的 `download_rate_limit`/`upload_rate_limit` 是 **session 全局**上限，
**默认不约束局域网 peer**——官方文档原话：*"By default peers on the local network
are not rate limited. For fine grained control over rate limits, including making
them apply to local peers, see peer-classes."* 局域网/链路本地/回环地址被
libtorrent 归进内置的 **local peer class**（class id 2），该 class 不吃全局上限。
`settings_pack` 里的 `local_upload_rate_limit` / `ignore_limits_on_local_network`
在 2.x 已废弃，**peer class 是唯一正规入口**。

因此新增 `ht_apply_limits_ex(session, download_bps, upload_bps,
connections_limit, limit_local_peers)`：`limit_local_peers` 非 0 时把同一组上限
写进 local peer class，为 0 时把该 class 的上限写回 0（= 不限，libtorrent 出厂
默认），使"关掉开关"能真正还原而不是留着上次的限速。

- **向后兼容**：`ht_apply_limits` 签名与语义**一字未改**，等价于
  `ht_apply_limits_ex(..., 0)`（两者共用同一实现，避免行为漂移）。
- **`set_peer_class` 是整体覆盖**（无单字段更新），所以实现里必须先
  `get_peer_class` 拿现值、只改两个 rate 字段再写回，否则会连带抹掉 local class
  的 `ignore_unchoke_slots` / `connection_limit_factor` 默认值。
- **语义注意**：local class 的上限与全局上限是**两个独立的桶**（局域网 peer 不在
  global class 里），所以开启后是"局域网这一路也被限到同样的数值"，不是"广域网
  + 局域网合起来不超过这个数值"。
- **符号可能不存在**：随包 DLL 是 vendored 预编译产物，Dart 侧
  `FushiTorrentBindings.hasApplyLimitsEx` 会先探符号，缺失时降级走
  `ht_apply_limits` 并让 `applyLimits(limitLocalPeers: true)` 返回 false，
  绝不崩。CI 的 windows job 每次都用 vcpkg 现编 DLL，故发布产物总是有该符号。

app 侧开关：`QbConnectionConfig.limitLocalPeers`（默认 false，老配置缺字段读成
false），设置 → 下载 限速输入框下方。

## 为什么不支持 wss:// tracker

libtorrent 2.x **无 WebSocket/WebRTC/WebTorrent tracker 能力**（头文件里
`websocket`/`wss` 零命中）。wss 是浏览器 WebTorrent（WebRTC data channel）
生态，给 libtorrent 加它等于塞进整套 WebRTC 栈，是另一个量级的项目。番剧
种子（Nyaa）用标准 `udp://`/`http://` tracker + DHT，不依赖 wss——所以这
不是"用户用不了"的短板。真实下载走标准 tracker + DHT 即可。

## 阶段5 — Android .so 随包（jniLibs copy-if-present）

与 Windows 阶段4 同一套「vendored 预编译」决策，产物形态更简单：vcpkg 的
android triplet 默认**静态链接**，libtorrent/boost/openssl 全部链进单个
`libfushi_torrent_ffi.so`，没有 Windows 那 4 个运行时 DLL 的收拢/预载问题。

1. **产出**：`build_android_so.ps1`（本机 Windows）/ `build_android_so.sh`
   （CI Linux）——libtorrent 版本同样由 `vcpkg.json` 钉死（见上方 Windows 一节），
   cmake configure 时自动装；triplet 走 arm64-v8a→arm64-android 等，
   **必须把 `-DVCPKG_OVERLAY_TRIPLETS=vcpkg-triplets/` 传给 cmake**（manifest
   模式下装依赖的是工具链而非命令行，只传给 `vcpkg install` 的话 overlay 根本
   不参与）：vcpkg 自带 android triplet
   钉 API 28，boost.asio 会引用 API 28 才进 libc 的 `aligned_alloc`，bridge 按
   android-24 链接直接 undefined symbol——依赖与 bridge 必须同一 API level，
   overlay 统一钉 24），cmake 用 vcpkg 工具链 chainload NDK 工具链
   （`ANDROID_PLATFORM=android-24` 对齐 minSdk，`ANDROID_STL=c++_static` 把 libc++ 私有链入——BUG-3284：不依赖 APK 里由 pickFirst 挑中的那份 libc++_shared，产物须过 `.github/scripts/verify_android_cxx_self_contained.sh`，16KB page 对齐见 CMakeLists），产物 strip 后落
   `prebuilt/android/<abi>/`。已在 Android 模拟器（API 34 x86_64）实测：
   `fushi/integration_test/embedded_torrent_engine_smoke_test.dart` 两用例全过
   （加载 + 版本串 + session + make_torrent）。
2. **随包**：`fushi/android/app/build.gradle` 把 `prebuilt/android` 加进
   `jniLibs.srcDirs`——目录存在则随包，不存在则 Gradle 静默跳过。因此
   `flutter build apk` **不依赖 vcpkg/NDK 交叉编译**：没跑过产出脚本的机器
   照常构建，只是运行期 `EmbeddedTorrentHost.open` 因 `.so` 缺失返回 null
   → 自动回退外接 qb（与 Windows 缺 DLL 完全同一条路径）。
3. **加载**：`EmbeddedTorrentEngine._openByPlatformDefault` 按
   `libfushi_torrent_ffi.so` 名 `DynamicLibrary.open`，命中 app 的
   nativeLibraryDir，无需路径解析。
4. **CI**：`release.yml` 出 APK 前跑 `build_android_so.sh`，**只编 arm64-v8a**
   （真机主力）；armeabi-v7a / x86_64 包按上述回退路径落外接 qb，不是静默破坏。
   vcpkg 二进制/distfile 双层缓存姿势照抄 build-multiplatform.yml（TODO-2668）。

平台门控随之放开：`AppModel._supportsEmbeddedTorrent()` = 桌面 + Android；
`resolveBackend(embeddedSupported:)`（原 `isDesktop`，参数已正名）只在 iOS
规约回 qb。

## 阶段6 — Linux 静态 .so 随无头服务端包

无头服务端 `packages/fushi_server` 在 Linux 上也要内置引擎，且用户不该被逼着
`apt install libtorrent-rasterbar2.0` 或退到外接 qBittorrent。所以 Linux 走与
Android 同一决策——**vcpkg manifest 静态链**：

1. **产出**：`build_linux_so.sh <vcpkg-root>`，overlay triplet
   `vcpkg-triplets/x64-linux-fpic.cmake`（= vcpkg 自带 x64-linux + 显式 `-fPIC`：
   静态归档要链进共享库，boost/openssl 不一定自己设 PIC，漏一个就是
   relocation R_X86_64_32 链接错）。CMakeLists 的 Linux 分支再加
   `-static-libstdc++ -static-libgcc -Wl,--exclude-libs,ALL`（老发行版的
   libstdc++ 可能比构建机旧；静态进来的 libtorrent/boost/openssl 符号不导出）。
   产物 `prebuilt/linux-x64/libfushi_torrent_ffi.so`，脚本自检 `ldd` 里不得出现
   `torrent-rasterbar / libssl / libcrypto / libboost`。只剩 glibc 是动态的：
   发布用 `ubuntu-22.04` runner（glibc 2.35）。
2. **随包**：CI（`build-multiplatform.yml` linux job、`release-server.yml`）把它放进
   服务端 bundle 的 `lib/`，服务端按 `<exe>/../lib/libfushi_torrent_ffi.so` 定位
   （唯一加载器 `NativeLibraryLoader.locateBundled`，`packages/fushi_ffi_view/lib/src/native_library.dart`），`torrent.engine: auto` 即
   内置。Linux **桌面版 Fushi**：`fushi/linux/CMakeLists.txt` copy-if-present 同一份
   `.so` 进 `bundle/lib/`，`EmbeddedTorrentEngine` 在 Linux 先按 `<exe>/lib/` 绝对路径
   加载；缺了回退外接 qBittorrent。只覆盖本机构建——CI / 发布不构建 Linux app
   （所有者 2026-09-30 拍板）。
3. **缓存**：与 Android job 同款双层 vcpkg 缓存，key 带 runner ImageVersion。

## 阶段7 — macOS 静态 dylib 随桌面包（BUG-2865；2026-10 起只出 arm64）

在此之前 macOS 从没编过这个库：app 早把 macOS 算作支持内置引擎的平台
（`AppModel._supportsEmbeddedTorrent`），`EmbeddedTorrentEngine.open` 找不到库后内置
引擎判不可用，用户只能退到外接 qBittorrent。与 Android / Linux 同一决策——**vcpkg
manifest 静态链**：

1. **产出**：`build_macos_dylib.sh <vcpkg-root>`，overlay triplet
   `vcpkg-triplets/arm64-osx-fushi.cmake`（= vcpkg 自带 osx triplet + 部署目标钉
   13.4，与 Runner 的 `MACOSX_DEPLOYMENT_TARGET` 对齐）。macOS 版只出 Apple Silicon
   （arm64），不再支持 Intel Mac，x86_64 切片与 `x64-osx-fushi` triplet 已删除。
   install name `@rpath/libfushi_torrent_ffi.dylib`。CMakeLists 的 Apple 分支只导出
   `_ht_*`（`-exported_symbol`）并 `-dead_strip`，静态进来的 libtorrent/boost/openssl
   符号不外露。产物 `prebuilt/macos/libfushi_torrent_ffi.dylib`，脚本自检 `otool -L`
   里只许出现 `/usr/lib`、`/System` 系统库。
2. **随包**：Runner 构建阶段「Bundle native libraries」
   （`fushi/macos/bundle_native_libs.sh`）copy-if-present 进 `Contents/Frameworks`，
   缺架构直接报错；`EmbeddedTorrentEngine` 在 macOS 先按 `<exe>/../Frameworks/<名>`
   绝对路径加载（dyld 对 dlopen 叶名不保证走可执行文件的 rpath），裸名兜底。发布包由
   Developer ID 签名循环随其它 Mach-O 一起签。
3. **CI**：`build-multiplatform.yml` macos job（PR）与 `release-desktop.yml` macos job
   （develop push / 发布）跑同一脚本，持久库同名
   （`.github/actions/native-store-names/names.sh` 的 `torrent`），出包后核对 Frameworks
   里确有此库、架构与 app 本体一致（arm64）、无非系统依赖、C ABI 符号齐全；PR 门再拿包里那份跑
   `packages/fushi_torrent` 的真 FFI 测试。冷编约几十分钟，命中持久库后跳过。

## 尚未做（多平台 + 真机）
- http(s) .torrent URL 下载（内置引擎侧 magnet-only；Nyaa 链路产 magnet）。
- 反吸血的真实吸血 peer 触发（PCB 进度作弊需伪造进度的 peer；本地 rig 的
  做种者诚实，自动化只验 ip_filter 执行力 + peer_info 导出 + sweep 不误封，
  真封禁触发留真机）。
