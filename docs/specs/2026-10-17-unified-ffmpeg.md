# 统一 FFmpeg：播放器与制卡共用一份（2026-10-17）

## 结论

全平台只有**一份 FFmpeg 配方**：同一个版本、同一套补丁、同一份能力下限。每个平台上，播放器（libmpv）和制卡 / 导出 / ASR / 转码（ffmpeg 命令）**链接同一份 FFmpeg 产物**。能播的就能制卡，两边不会再因为 FFmpeg 版本或组件不同而能力漂移。

- 真相源：`tool/ffmpeg-unified/`
  - `recipe.env`：FFmpeg `n9.0.1`（commit `bf1b838f`，arthenica/FFmpeg 的同名 tag 指向同一个 commit）+ FFmpegKitNext `v9.0.0`
  - `patches/ffmpeg/`：所有平台都打的 FFmpeg 补丁（`prepare_ffmpeg_src.sh` 用 `git am` 逐个**提交**，FFmpegKitNext 构建前会 `git checkout` 部分目录，未提交的改动会被静默还原）
  - `patches/ffmpeg-kit-next/`：FFmpegKitNext 补丁
  - `capabilities.json`：制卡 / 导出 / ASR / 转码要求每个平台都具备的组件（下限；构建本身是完整组件集，不用 `--disable-everything`）
  - `verify_ffmpeg_capabilities.py`（桌面：直接运行产物检查）、`mobile/verify_mobile_outputs.py`（移动端：读二进制字节）
- 许可：GPLv3（`--enable-gpl` + x264），与 Fushi 本身一致。

## 为什么要统一

统一前有四份 FFmpeg：Windows 播放器用 MSYS2 的 9.0.1（全量），桌面制卡用 ffmpeg-min 7.1.5（白名单精简），Android / Apple 播放器用 6.1.6（无编码器、无 GPL），移动端制卡用 ffmpeg-kit 6.0。由此出现的问题：

- 能播不能制卡、制卡能力各平台不一致：桌面缺 `crop` 滤镜、缺 `matroska` / `s16le` / `wav` 封装器、缺一批文本字幕解码器；移动端缺 png 编码器、缺 AV1 编码器。
- 证书钉扎补丁（BUG-891）只打在移动端 ffmpeg-kit 上，桌面 ffmpeg-min 不认 `-tls_pin_sha256`。
- iOS 进程里同时加载 `Avcodec.framework`（6.1.6）和 `libavcodec.framework`（6.0）两份 libavcodec。
- 体积：Windows 多带约 52 MB ffmpeg-min，Android 的 libmpv.so 里静态塞了一份 FFmpeg。

## 补丁

| 补丁 | 作用 | 生效平台 |
|---|---|---|
| 0001 `avformat/tls` | `-tls_pin_sha256` 证书指纹钉扎，覆盖 openssl / gnutls / schannel / securetransport / mbedtls 五个后端。FFmpeg 8 起 `tls_verify` 默认为 1，所以设置了 pin 时由共享的 `ff_tls_open_underlying` 关掉 CA / 主机名校验，交给握手后的指纹比对；Android 的 OpenSSL 没有可用的 CA 包，并且系统证书目录用旧式（MD5）哈希命名，按目录查找认不出，所以逐个读入系统证书 | 全部 |
| 0002 `avutil/log` | 主 / 副日志回调：FFmpegKit 锁定主回调之后，libmpv 再调 `av_log_set_callback` 只会设到副回调；主回调把不属于任何会话的消息（会话 0）转交给副回调。否则二者谁后设就会抢走对方的日志（FFmpegKit 会话靠日志拿 ffmpeg 输出） | 全部（只有 Android / iOS 同一进程里两边并存） |
| 0003 `avcodec/videotoolbox` | iOS 上 10-bit 片源硬解改输出 BGRA（GLES 没有 10-bit 纹理）。来自 media-kit 的 libmpv-darwin-build | iOS |
| 0004 `avformat/tls_openssl` | Apple 上 OpenSSL 后端的证书校验改走系统信任库：对端证书链交给 Security.framework（`SecTrustCreateWithCertificates` + 绑定主机名的 `SecPolicyCreateSSL`，`SecTrustEvaluateWithError`），不再读 OpenSSL 编进去的默认 CA 目录（那是 CI 构建机的前缀 `/Users/runner/...`，用户设备上不存在；FFmpeg 8+ 又默认 `tls_verify=1`，不改就是 iOS / macOS 公网 HTTPS 全挂）。configure 给 darwin 上的 openssl 追加 `-framework CoreFoundation -framework Security`，podspec 声明 Security。调用方给了 `ca_file` 时仍走 OpenSSL；`tls_pin_sha256` 时 verify 已被共享路径关掉，不经过它 | iOS / macOS（代码在 `#ifdef __APPLE__`，其余平台不变） |
| 0005 `avformat/dashdec` | 删掉每次解析完 MPD 都调的 `xmlCleanupParser()`（进程级清理，会销毁 libxml2 的全局锁；两路 DASH 同时打开时另一路锁到已销毁的锁，Android 直接 abort，BUG-6483）。上游 master 至 2026-12-25 未修。`prepare_ffmpeg_src.sh` 打完补丁后按 `libav*` / `libsw*` 整棵树查 `xmlCleanup*`，升级 FFmpeg 时冒出新的调用会当场失败 | 全部（Linux 用系统 FFmpeg，不在内） |
| kit 0001 `ffmpegkit` | FFmpegKit 改用 0002 的主回调接口；会话 0 的消息转给 libmpv | Android / iOS |

为什么 Apple 不改用 SecureTransport：FFmpeg 9.0.1 仍支持 `--enable-securetransport`，它天然走系统信任，但 SecureTransport 自 iOS 13 / macOS 10.15 起已弃用且最高只到 TLS 1.2，换过去会让只开 TLS 1.3 的源连不上；OpenSSL + 系统信任链校验保留 TLS 1.3，信任判断与 URLSession 一致。

日志分流（0002 + kit 0001）为什么可以按线程会话号判：FFmpegKitNext 在 fftools 调度器起每个工作线程（解复用 / 解码 / 滤镜图 / 编码 / 封装，`ffmpeg_sched.c` `task_start()` → `saveFFmpegContext()` / `loadFFmpegContext()`）时把线程本地的 `globalSessionId` 复制过去，所以会话自己的滤镜输出（astats、loudnorm、ametadata 等，都在滤镜图线程或会话主线程打日志）带着会话号，不会被转给 libmpv；`prepare_kit.sh` 在上游丢掉这条传递时让构建失败。会话号为 0 的只剩编解码器 / 外部库自建的线程池（帧线程、x264 / dav1d / SVT-AV1 内部线程）——这些行在上游 FFmpegKit 里同样归不到任何会话（会话 0），现在转给 libmpv，不比上游少。真机上「边播放边制卡」的日志分流仍未实测。

GPL 对应源码声明：`tool/ffmpeg-unified/source_notice.py` 生成，写明 FFmpeg / FFmpegKitNext 的 tag 与提交、以及本仓配方与全部补丁所在的提交与路径；替换 FFmpegKitNext 的 `tools/source/SOURCE`（进 AAR `res/raw/source.txt`、`ffmpegkit.framework/SOURCE`），macOS 布局里每个 libav framework 的 `Resources/SOURCE`，Windows 归档的 `licenses/ffmpeg-unified/SOURCE.txt`。

已作废的旧补丁：`dash_base_url_escape`（9.0.1 上游已修复）、`vp9_videotoolbox` 解码器（mpv 的 VideoToolbox 硬解用的是标准 vp9 解码器的 `hw_configs`，不需要这个独立解码器）。

## 各平台形态

| 平台 | FFmpeg 产物 | 播放器 | 制卡 / 导出 |
|---|---|---|---|
| Windows x64 | `tool/ffmpeg-unified/windows/build_ffmpeg_msys2.sh`：configure 与 MSYS2 `mingw-w64-ffmpeg 9.0.1-3` 一致（去掉 whisper / librsvg / frei0r / libcaca / openal），shared，装到私有前缀 | `tool/bluray/build_libmpv.ps1` 链接该前缀；`package_libmpv.py` 把依赖闭包统一改名为 `fbd*.dll` | 同一个打包目录里的 `ffmpeg.exe` / `ffprobe.exe`，依赖同一套 `fbd*.dll`；随 `runtime-files.cmake` 自动装到 `fushi.exe` 旁边 |
| Android（arm64-v8a / armeabi-v7a / x86_64） | `.github/workflows/ffmpeg-unified-mobile.yml` → FFmpegKitNext `android.sh`（GPL、x264 / libvpx / opus / dav1d / SVT-AV1 / libwebp / openssl / libxml2 / MediaCodec / zlib） | `hajisensai/libmpv-android-video-build` 的 `fushi/unified-ffmpeg` 分支：`libmpv.so` 动态链接 AAR 里的 `libav*.so` | `third_party/ffmpeg_kit_next_flutter`（AAR 里同一批 `.so`） |
| iOS | 同一个 workflow → `ios.sh --xcframework`（VideoToolbox / AudioToolbox / zlib / bzip2） | libmpv-darwin-build 链接 `libav*.xcframework`（`@rpath`） | `ffmpeg_kit_next_flutter` 的 pod 自带这批 xcframework |
| macOS arm64 | 与 iOS 同源的 FFmpeg framework | `Mpv.framework` 链接它 | `ffmpeg` / `ffprobe` 程序链接同一套 framework |
| Linux / 无头服务端 | 系统 FFmpeg（播放器与 CLI 本来就共用） | 系统 libmpv | 系统或配置指定的 `ffmpeg` |

## 编码与解码策略

- 编码一律用软件编码器（x264 / libvpx-vp9 / SVT-AV1 / libwebp / libopus / aac）：同体积画质更好、支持按 CRF 控制质量、跨设备输出一致；规格（profile / level）写得规范，AnkiDroid / AnkiMobile / QQ 都能打开。
- 解码优先用硬件（Android MediaCodec、Apple VideoToolbox、Windows d3d11va / nvdec 等），dav1d 等软件解码器兜底。

## 落地实测（2026-10-17）

| 平台 | 产物来源 | 体积变化 | 实测 |
|---|---|---|---|
| Windows | 本机 MSYS2：`build_ffmpeg_msys2.sh` → `build_libmpv.ps1`（与以往 libmpv 一样是本地构建） | 运行时 123 → 103 个文件、174 → 160 MB；另删 ffmpeg-min 两个 exe（约 48 MB） | 打包后在只有系统目录的 PATH 下：能力下限、`smoke-test.sh` 全部制卡 / 导出 / 转码形态、`probe_libmpv`（TrueHD / Lua）、mkv dump-cache、`-tls_pin_sha256` 端到端（pin 正确能开、错误 / 不带被拒）、公网 HTTPS（FFmpeg 8+ 默认校验证书） |
| Android | `ffmpeg-unified-mobile.yml` run 39034160156；libmpv：`libmpv-android-build-fushi` run 39037350491（分支 `fushi/unified-ffmpeg` 452510d） | libmpv jar 约 9 → 3 MB / ABI；AAR 30 → 44 MB（多了 x86_64、SVT-AV1、WebP、libxml2、zlib、MediaCodec） | 产物字节守卫：configure、编解码器自证串、补丁标记、Android CA、16 KB 对齐；libmpv `DT_NEEDED libavcodec.so`、不含自带 FFmpeg 符号 |
| iOS | run 39032008713；libmpv：`libmpv-darwin-build` run 39034287620（`fushi/unified-ffmpeg` 0f29c43） | libmpv 包 28 → 9.4 MB；进程内只剩一份 libavcodec | 产物字节守卫；`verify_darwin_archive.py` 拒绝打包 FFmpeg、要求链接 `@rpath/libavcodec.framework` |
| macOS | run 39032008713；libmpv 同上 | libmpv 包 21.9 → 4.6 MB（只出 arm64）；FFmpeg 布局包 15.5 MB（替代 ffmpeg-min 的 28 MB） | CI Mac 上按 `fushi.app/Contents` 布局跑能力下限 + `smoke-test.sh`；libmpv 宿主探测：TrueHD、蓝光协议、碟片菜单、渲染 API |

2026-10-19 补丁 0004 之后全部重编：Android / iOS / macOS 来自 `ffmpeg-unified-mobile.yml` run 39225163967（`ci/ffmpeg-unified-mobile` 80acd319；三平台 `verify_mobile_outputs.py` / macOS `https_trust_smoke.sh` 通过，版本串 Android `n9.0.1-4-g79a6f40`、iOS `n9.0.1-4-g5907999`、macOS `n9.0.1-4-g326b7fb`）；Windows 本机重编为 `-dovi1-ffu2`（`n9.0.1-4-gc0efa48`）。libmpv（Android jar、Darwin tar）不需要重编：它们按名字动态链接 libav*，库的 ABI / 导出符号没变，只有 Apple 的 libavformat 多了 Security.framework 依赖。

2026-10-24 DVD（`tool/dvd`、kit 补丁 0003）之后再全部重编：`ffmpeg-unified-mobile.yml` run 40064825841，发布为 `unified-ffmpeg-9.0.1-r2`（三平台多了共享的 `libdvd{css,read,nav}`，libavformat 带 `dvdvideo`；版本串 Android `n9.0.1-4-ge8feddf`、iOS `n9.0.1-4-g3dcaa13`、macOS `n9.0.1-4-ga0085b8`）。这次 libmpv 要重编（`-Dgpl=true -Ddvdnav=enabled`）：Android 在私有镜像 `hajisensai/libmpv-android-build-fushi` run 40068054506（`fushi/dvd` 96ac8a5）；Darwin 也改走私有镜像 `hajisensai/libmpv-darwin-build-fushi` run 40067864441（`fushi/dvd` 95d986e，与 Android 同一做法：fork 仓保留源码与 Release，CI 在镜像仓手动 dispatch）。fork 补丁与顺序见 `tool/dvd/forks/README.md`。

2026-12-06 LAME（拍板 KVaud-OVEf：制卡句子音频可选 MP3，AnkiWeb 不播 AAC / M4A）之后再全部重编：kit 选项加 `--enable-lib-lame`（lame 3.100，静态链入 libavcodec），`ffmpeg-unified-mobile.yml` run 47649066183（`feat/sentence-audio-mp3` 1bf1e226，三平台 `verify_mobile_outputs.py --require-staged` / macOS `verify_ffmpeg_capabilities.py --require-staged` 通过），记为 `unified-ffmpeg-9.0.1-r3`；版本串 Android `n9.0.1-4-geb0cda6`、iOS `n9.0.1-4-ge1215a2`、macOS `n9.0.1-4-gb58874c`。Windows 的 libmpv 包本来就带 libmp3lame，于是 `libmp3lame` 从 `capabilities.json` 的 staged 挪进下限，LAME 自身串 `MAX_HEADER_BUF too small` 成为 `verify_mobile_outputs.py` 的常驻证据。libmpv（Android jar、Darwin tar）不需要重编：七个 libav* / libsw* 的导出符号与 r2 逐个相同（Android arm64 `.dynsym` 实测），LAME 是静态链入，没有新的动态依赖。

2026-12-25 补丁 0005 与 libbluray 补丁（BUG-6483）：**配方已改，产物还没重编**，欠账逐平台记在 `tool/ffmpeg-unified/vendored_patch_lag.json`，守卫 `vendored_patch_lag_guard_test.dart` 要求它与产物实际带的补丁严格一致。libbluray 的 `meta_parse()` 有同样的调用，而 Windows 上它与 libavformat 共用同一个 libxml2 DLL，所以 Windows 不再用 MSYS2 现成的 libbluray，改由 `tool/bluray/libbluray/build_libbluray_msys2.sh` 编进统一前缀；Android 的 libbluray 静态链在 libmpv.so 里，补丁随 `tool/bluray/forks/apply.sh android` 带进 fork；Apple 的 libbluray 编译时关了 libxml2，不涉及。出产物的步骤：

1. Android / iOS / macOS 的 FFmpeg：`gh workflow run ffmpeg-unified-mobile.yml --ref <含补丁的分支>`（Android job 先跑 `dash_concurrent_open_smoke.sh`，不过就不往下编）。下载三个 artifact：`ffmpeg-kit-next.aar` → `third_party/ffmpeg_kit_next_flutter/android/libs/`；`ffmpeg-kit-next-ios-xcframeworks.zip` 解到 `third_party/ffmpeg_kit_next_flutter/ios/ffmpeg_kit_next_flutter/Frameworks/`（连同入 git 的头文件与 `ffmpegkit.framework/SOURCE`）；`ffmpeg-unified-macos.tar.gz` → `third_party/media_kit_libs_macos_video/native/`。FFmpeg 的 ABI 与导出符号没变，Darwin 的 libmpv 不用重编。
2. Windows（只能本机 MSYS2）：`build_ffmpeg_msys2.sh <新目录>` → `tool/bluray/build_libmpv.ps1 -FfmpegWorkDirectory <同一目录>`（`package_libmpv.py` 按导入表拒绝任何调用 `xmlCleanup*` 的 DLL）→ 按 `third_party/media_kit_libs_windows_video/NATIVE_BUILD.md` 打归档，更新 `CMakeLists.txt` 的归档名与 MD5、三份 `native-*.json`，以及 `native/third_party_licenses/manifest.json` 里 Windows libbluray 的来源（不再是 MSYS2 包）。
3. Android 的 libmpv：fork 上从 `fushi/rdisc` 开分支，`bash tool/bluray/forks/apply.sh android <检出>`，镜像仓 dispatch；三个 jar 与 `provenance.json` / `sha256.json` 一起换，`provenance.json` 的 `patches` 加 `libbluray-patches/<补丁名>`。
4. 每换一份：`python3 tool/vendored_binaries.py register --group <组> <路径>...` → `publish`（更新 `tool/vendored_binaries.json` 的 size / sha256 / url），并从 `vendored_patch_lag.json` 删掉该平台的条目。全部清空后才把 BUG-6483 标为已修复。

HTTPS 信任冒烟：`tool/ffmpeg-unified/https_trust_smoke.sh`。负向用例全部本地封闭：脚本现生成证书、用 `openssl s_server` 监听 127.0.0.1 随机端口——A 自签证书走系统信任，必须被拒且错误输出匹配预期校验器（macOS：`System trust rejected the certificate`，即补丁 0004）；B 本地 CA 签发但 SAN 不符、C 本地 CA 签发但已过期（都带 `-ca_file`）必须被拒；D 对照组（本地 CA、合法、名字对）必须能打开，否则 B / C 的失败不说明问题。正向用例 E 需要真实公网 CA 链：固定提交上的固定文件（raw.githubusercontent.com）必须在 `tls_verify=1` 下打开；先用 `tls_verify=0` 判可达，不可达以退出码 3 报 NETWORK UNREACHABLE（失败，不会被当成通过或校验失败）。macOS CI 构建（`build_macos.sh`）里跑；Windows 产物在本机 Git bash 下跑过；iOS 不能在 CI 上跑程序，由字节守卫钉住补丁标记与 Security.framework 链接。

移动端能力下限：`mobile/verify_mobile_outputs.py`（CI）与 `fushi/test/tools/ffmpeg_unified_mobile_guard_test.dart` 都按 `capabilities.json` 逐项找组件短名（前后都是 NUL 的 C 字符串；`--enable-small` 只剥长名，没编进去的组件不会留下它）。

尚未做的真机验证：Android / iOS / macOS 真机上的播放与制卡（本机只有 Windows），尤其是 Android 15+ 16 KB 页设备、iOS 10-bit HDR 硬解（补丁 0003）、移动端「边播放边制卡」时的日志分流（补丁 0002）。

## 版本升级流程

1. 改 `recipe.env`（FFmpeg tag + commit；FFmpegKitNext tag + commit）。
2. 在新版本上重新应用 `patches/ffmpeg/*.patch`，有冲突就手工移植，`git format-patch` 重新导出。
3. 重编全部平台的产物（Windows 本机、移动端 CI、Darwin CI、Android libmpv CI），全部重新 vendor。
4. 跑 `fushi/test/tools/ffmpeg_unified_*` 守卫。
