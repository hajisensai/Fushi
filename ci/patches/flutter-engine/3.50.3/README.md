# Flutter 3.50.3 Windows 引擎补丁：合成器内 HDR 输出、无障碍树加固

让 HDR 视频画在 Flutter **自己的**交换链里（R16G16B16A16_FLOAT + scRGB），
不再需要把 libmpv 的 gpu-next 画进主窗后面的独立宿主窗（该宿主窗已于 2026-10-18 删除）。只改 Windows 嵌入层
（`flutter_windows.dll`），Dart 侧与其它平台不受影响。

## 基线

| 仓库 | 提交 |
|---|---|
| flutter/flutter（tag 3.50.3） | `493b58a7f990b9f69491a0116208c713946ece77` |
| 引擎版本（`bin/internal/engine.version`） | `95122026668d749d712dbdb069255e7385e5029f` |
| ANGLE（`engine/src/flutter/third_party/angle`，DEPS 拉取） | `a8d74ca3e5e9e4ffa241330ceedcbe302443e472` |

升级 Flutter 时全部补丁都要重新对齐基线（3.44.0 → 3.47.6、3.47.6 → 3.50.0、3.50.0 → 3.50.3 的移植记录见文末）；`fushi/tool/flutter_sdk_store.dart` 会拒绝把引擎版本不符的产物装进 SDK 条目。

## 补丁（按顺序 `git apply`）

渲染后端：Fushi 五端全线 Impeller、不保留 Skia 回退（所有者 2026-10-24 拍板，
`docs/specs/2026-10-23-music-module-design.md` D13）。runner（`fushi/windows/runner/main.cpp`）显式
`set_impeller_switch(Enabled)`；HDR 输出在 Impeller 下由第 3 份补丁接上。

### `engine-hdr-output.patch`（flutter 仓库根目录 `git apply`）

- 新导出 `FlutterDesktopViewSetHdrOutput(view, enabled, sdr_white_nits)`：按 view 开关。
- `egl::Manager`：可选的 RGBA16F 配置（`EGL_EXT_pixel_format_float`）+ 不绑配置的
  上下文（`EGL_KHR_no_config_context`），同一上下文能挂 8-bit 与半浮点 surface；
  HDR 窗口 surface 带 `EGL_GL_COLORSPACE = EGL_GL_COLORSPACE_SCRGB_LINEAR_EXT`。
  任一扩展缺失 → HDR 不可用，原版路径不受影响。
- 合成器：HDR 开启时 backing store 是 RGBA16F，存「扩展范围 sRGB」（1.0 = 界面白，
  视频高光 >1、广色域为负分量）；Present 用一个 shader pass 解码成 scRGB
  （去预乘 → 保号 sRGB EOTF → × SDR 白/80 → 预乘）写进交换链。该 pass 保存并恢复
  它碰过的全部 GL 状态（与 Skia 共用上下文，泄漏 `GL_ARRAY_BUFFER` 会让 Skia
  下一帧把 VBO 偏移当指针读，ANGLE 内访问违例）。
- 外部纹理：`kFlutterDesktopPixelFormatRGBA16F`（=3）的 GPU surface 描述符按半浮点
  导入，Skia 侧按 `kRGBA_F16` 采样，不钳位。
- 渲染目标缓存按尺寸命中，补了「格式代」计数：开关 HDR 时作废旧 backing store。
- 诊断：`FUSHI_HDR_PROBE=1` 时在切到 RGBA16F 后第 120 帧回读 backing store 三个点；
  状态切换以 `FML_LOG(IMPORTANT)` 记一行（只在变化时）。
- 这份补丁本身只接了 Skia 路径（Impeller 下 `SetHdrOutput` 返回 false）；Impeller 由
  `engine-impeller-hdr.patch` 接上。

### `engine-underlay-composition.patch`（flutter 仓库根目录，叠在上一份之上）

`FlutterDesktopViewSetUnderlayComposition`：按 view 改用 DirectComposition 顶层 visual 呈现
（8-bit，开着时 HDR 暂停），让网页视频的窗口化 WebView2 子窗透过 Flutter 透明像素显示。
与渲染后端无关（只换窗口 surface）。

### `engine-impeller-hdr.patch`（flutter 仓库根目录，叠在前两份之上）

把合成器内 HDR 接到 Impeller（GLES / ANGLE）路径上，行为与 Skia 路径一致：

- 合成器：Impeller 的三条 backing store 分支都能分配 RGBA16F（隐式 MSAA = 半浮点纹理 +
  `EXT_multisampled_render_to_texture`；只有离屏 MSAA 时半浮点改走单采样纹理，因为 Present
  的 scRGB pass 要把 backing store 当纹理采样）；`SetHdrOutput` 不再因 Impeller 拒绝。
- embedder：`GL_RGBA16F` 的 backing store 包成 `kR16G16B16A16Float` 渲染目标；RGBA16F 外部
  纹理（HDR 视频）按 `kR16G16B16A16Float` 包装，不再被「只支持 GL_RGBA8」拒掉。
- Impeller 离屏格式：Impeller GLES 的离屏层（saveLayer、背景滤镜触发的整帧 readback、模糊等
  滤镜子 pass）一律按上下文默认的 8-bit 分配——不改的话画面里一出现 `BackdropFilter`，整帧
  就被钳回 ≤1.0（实测：backing store 中线三点全部 1.000）。`RenderTargetAllocator` 加了「默认
  颜色格式覆盖」，`Canvas` 在根目标是 RGBA16F 的帧里把它设成 RGBA16F、帧尾还原；渲染目标缓存
  命中时额外比对颜色格式。Impeller GLES 的着色器程序按 shader 缓存、与目标格式无关，半浮点
  变体不触发重新编译。
- 诊断：`FUSHI_HDR_PROBE=repeat` 每 30 帧回读一次（8-bit 帧也读，便于两种渲染器对照），
  `FUSHI_HDR_PROBE_LOG=<文件>` 同时追加到文件（`flutter test -d windows` 不收引擎日志）。
  取证脚本：`fushi/integration_test/video_compositor_hdr_probe_itest.dart`。

### `engine-d3d-keyed-mutex.patch`（flutter 仓库根目录，叠在前三份之上；BUG-3888）

外部视频纹理改成 keyed mutex 同步。原版 `ExternalTextureD3d` 对 share handle 只做一次
`eglCreatePbufferFromClientBuffer` + `eglBindTexImage`，之后一直直接采样那块跨设备共享纹理；
legacy `D3D11_RESOURCE_MISC_SHARED` 资源只靠 OS 隐式串行化，生产端（media_kit 的设备）随时可能
覆写正在被采样的纹理，ANGLE 自己也从不 `AcquireSync`。补丁：

- `ExternalTextureD3d`：share handle 先在 ANGLE 设备上 `OpenSharedResource` 看 `MiscFlags`。带
  `D3D11_RESOURCE_MISC_SHARED_KEYEDMUTEX` 时**不绑共享纹理**，另建一块引擎自有的同尺寸同格式纹理，
  GL 只绑它（`EGL_D3D_TEXTURE_ANGLE`）。每次 resolve（即生产端每 mark 一帧）在 raster 线程上
  `AcquireSync(0, 0)` → `CopyResource(引擎副本, 共享纹理)` → 立刻 `ReleaseSync(0)`；取不到（生产端正在写，
  `WAIT_TIMEOUT`）就沿用上一份副本，生产端放锁后再 mark 会重新 resolve。锁从不跨 ANGLE 的 draw 持有
  （ANGLE 注释：keyed mutex 释放会把资源从管线上解绑，打乱它的状态缓存），raster 线程从不等锁。
  不带 keyed mutex 的纹理走原版路径不变。
- `egl::Manager`：构造时让 ANGLE 的 D3D11 设备 `ID3D10Multithread::SetMultithreadProtected(TRUE)`（3.50.3 起上游自己的 `EnableMultithreadProtection` 就做这件事，补丁只在它成功后记 `multithread_protected_`）——
  上面的 D3D11 调用发生在 ANGLE 的共享上下文锁之外，而 IO 线程的 resource context 可能同时在 ANGLE
  里用同一个 immediate context；必须在任何别的线程用设备之前打开（中途切换会和在途调用竞争）。
  设备没被保护时，带 keyed mutex 的纹理不显示（报错日志），绝不无锁采样。
- 新导出 `FlutterDesktopGpuSurfaceSupportsKeyedMutex()`：插件用 `GetProcAddress` 查到它才给纹理加 keyed
  mutex；原版引擎没有这个导出，插件留在 legacy 共享纹理，「补丁引擎与原版引擎都能跑同一份 app」不变。
- 代价：每个新视频帧在 Flutter 设备上多一次整帧 GPU 拷贝。

### `engine-a11y-tree-hardening.patch`（flutter 仓库根目录，与前四份互不重叠，按序叠在其后；BUG-4380）

Windows 无障碍树加固（Windows 嵌入层与 `shell/platform/common` 的无障碍桥，Dart 侧不变）。原版
`AccessibilityBridge::CommitUpdates` 把框架的增量语义更新原样交给 `ui::AXTree::Unserialize`；
AXTree 拒收时**已经改完一部分树**，bridge 只打日志就 return，节点委托映射与树从此脱节，外部 UIA
客户端（输入法、划词、讲述人）一查询就在 `flutter_windows.dll` 里解引用空委托 / 已释放节点，或在
下一次重挂时 `CreateRemoveReparentedNodesUpdate` 的 `child_ids.erase(end())` 越界写坏堆（BUG-2337 /
BUG-2345 / BUG-3796 / BUG-4073 / BUG-4333 都是这一个失步模型）。补丁：

- bridge 保留框架下发过的每个节点的最新数据（`semantics_nodes_`，flags 按值存，不再指向已释放的
  embedder 缓冲区）和自定义动作（`custom_actions_`）。每次提交先合并 pending，再从根推出目标树
  （`PlanTree`：子节点必须有数据、每个节点只挂一个父节点且本帧重发的父节点优先、先父后子），与当前
  AXTree 比对生成两步更新（`ApplyTreePlan`）。框架违约的帧（列出没下发的子节点、孤儿节点、换父节点
  不重发、同一子节点两个父节点）不再交给 AXTree 拒收；缺的部分在数据到达后自动挂上。保留数据的上限是
  框架 id 空间（id 在 2^16-1 回绕）。
- AXTree 仍拒收时整树重建（`RebuildTree`）：先清事件、销毁全部委托（平台节点 `Destroy`，客户端拿到
  「元素不可用」），再用同一 tree id 新建 AXTree 从目标树重建；重建也失败就留空树。树与委托映射
  始终一致，绝不半应用。
- `OnNodeReparented` 重建委托（AXTree 在同一份更新里销毁并重建同 id 节点时只发这个回调）；
  删掉 release 下无效的 `assert` 与 `CreateRemoveReparentedNodesUpdate`。
- 委托：`ChildAtIndex` 越界返回 `nullptr`，`HitTestSync` 跳过拿不到委托的子节点。
- 引擎单测加在 `accessibility_bridge_unittests.cc`（未纳入本仓 CI，编引擎时跑
  `ninja -C out\host_debug flutter/shell/platform/common:common_cpp_unittests` 一类目标）。

上游没有对应修复（截至 2026-11-10，`main` 上 `accessibility_bridge.cc` 仍是拒收即 return）。
**删除条件**：上游 bridge 改成拒收后能自愈、且不再依赖 release 下无效的 `assert` 时删掉，或回移上游实现。

### `engine-program-binary-cache.patch`（flutter 仓库根目录，叠在前五份之上）

着色器程序磁盘缓存。冷启动时 `FlutterWindowsEngine::Run → … → PlatformView::NotifyCreated` 在主线程上
干等 raster 线程建 `impeller::ContentContext`，后者逐条 `PipelineLibraryGLES::CreatePipeline →
glLinkProgram`，ANGLE 在后台线程 `ProgramD3D::GetPixelExecutableTask → d3dcompiler_47` 把每条管线编成
DXBC——每次启动全量重编，Release 实测主线程阻塞约 1 秒（580→1587 ms）。ANGLE 自带的程序缓存只在内存里，
应用不给 `EGL_ANDROID_blob_cache` 回调就不落盘。补丁：

- `egl::ProgramBinaryCache`（新文件 `egl/program_binary_cache.{h,cc}` + 单测）：blob cache 的磁盘后端。
  一键一文件（`<目录>\<命名空间>\<SHA-1 十六进制>.bin`），文件头带 magic / 格式号 / 键长 / 值长 /
  FNV-1a 校验和、正文带完整键；读出时逐项核对，短文件、校验不符、键不符一律当未命中并入队删除。
  `Get` 同步读（它替代的就是同线程上的一次编译），ANGLE 先问大小再要字节，第一次读出的值暂存一次，
  不读两遍。`Put` 只把值拷进队列；后台线程（`THREAD_MODE_BACKGROUND_BEGIN`，CPU 与 I/O 都降优先级）
  负责写（临时文件 + `MoveFileExW` 原子替换，不 `FlushFileBuffers`——断电撕裂的文件过不了校验和）、
  命中后刷新 mtime、删坏文件、总量封顶（32 MB，按 mtime 淘汰最久未用；单条 >4 MB 不存；排队未写
  >16 MB 丢弃）。建不出目录、`ERROR_DISK_FULL` / `ERROR_ACCESS_DENIED` 等就整场停写，只退回照常编译。
- 命名空间（子目录名）= FNV-1a(格式号 + `GetFlutterEngineVersion()` + 本 `flutter_windows.dll` 文件的
  大小与修改时间)：换引擎版本、换补丁、重编 DLL 都换新目录，旧目录在后台删掉（只删 16 位小写十六进制
  名的目录，不碰别的东西）。
- `egl::Manager`：`eglInitialize` 之后、建上下文之前，若 runner 配了目录且 display 声明
  `EGL_ANDROID_blob_cache`，调 `eglSetBlobCacheFuncsANDROID`。display 被所有 manager 共用、最后一个才
  `eglTerminate`（ANGLE terminate 时清掉回调），所以装没装按 display 生命周期记。
- 新导出 `FlutterDesktopSetProgramBinaryCacheDirectory(const wchar_t*)`：进程级，必须在建第一个引擎
  之前调。runner 用 `GetProcAddress` 解析，原版引擎没有它就照常每次编译。

缓存 key 与失效（ANGLE `84027ac` 源码，行号按该版本；3.50.0 的 `a8d74ca` 上复核过：`ComputeHash` 仍含
`GetANGLESHVersion()` 与 `GL_RENDERER` 字符串，`Display` terminate 仍清掉 blob cache 回调）：

- key 是 `MemoryProgramCache::ComputeHash`（`src/libANGLE/MemoryProgramCache.cpp:69-113`）：各 shader 的
  `writeShaderKey`（源码 + 编译选项）、`ANGLE_PROGRAM_VERSION`、`GetANGLESHVersion()`、上下文 ES 版本、
  **`GL_RENDERER` 字符串**、attrib / uniform / 输出位置绑定、TF varyings。D3D11 下 `GL_RENDERER` =
  `ANGLE (<厂商>, <适配器描述> (<DeviceId>) Direct3D11 vs_5_0 ps_5_0, D3D11-<驱动版本>)`
  （`src/libANGLE/Context.cpp:3490-3520`、`renderer/d3d/d3d11/Renderer11.cpp:2340-2356`、`:4533-4540`，
  非 WebGL 上下文带完整驱动版本），所以**换显卡、换驱动都换 key**。
- 载入时再查一遍：`Program::deserialize`（`src/libANGLE/Program.cpp:2260-2300`）核对程序版本、
  64 位、SH 版本、renderer 字符串、ES 版本；`ProgramExecutableD3D::load`
  （`renderer/d3d/ProgramExecutableD3D.cpp:491-520`）核对 `DeviceIdentifier`（VendorId / DeviceId /
  SubSysId / Revision / FeatureLevel，`Renderer11.cpp:2358-2370`）与编译优化级别。任一不符 →
  `CacheGetResult::Rejected` → 重新从源码链接（`Program.cpp:996-1001`），并经 `Put` 覆盖旧文件。
- 值是 gzip（`angletypes.cpp:1063-1125` 的 `CompressBlob` / `DecompressBlob`），解压失败同样当未命中
  （`MemoryProgramCache.cpp:137-143`）。
- ANGLE 自己的 key **不**覆盖：ANGLE 翻译器 / D3D 后端改了 HLSL 生成但没动 `ANGLE_PROGRAM_VERSION`
  （那个哈希只跟序列化相关文件走）。这一块由上面的命名空间兜住：换任何一份 DLL 都换目录。
- 命中路径对 Impeller 成立：`PipelineLibraryGLES` 的 `LinkProgram`（`impeller/renderer/backend/gles/
  pipeline_library_gles.cc:77-175`）是普通的 `glCompileShader` ×2 + `glBindAttribLocation` +
  `glLinkProgram`，不设 `GL_PROGRAM_BINARY_RETRIEVABLE_HINT`、不是 separable，正好走
  `Program::link` 里的缓存查找（`Program.cpp:961-1001`）与 `cacheProgramBinaryIfNotAlready`
  （`:2380-2410`）。ANGLE 调回调时持着自己的 blob cache 锁（`BlobCache.cpp:55-72`、`:85-126`）。
- 只缓存链好的程序，不改任何着色器、管线状态或渲染目标格式：渲染结果与不缓存完全一样；HDR
  （`engine-impeller-hdr.patch`）的半浮点目标不进 key、也不触发重新编译（见上文该节）。

目录由 runner 决定（`fushi/windows/runner/main.cpp` `ResolveProgramBinaryCacheDirectory`）：
`FUSHI_TEST_ROOT` → `<测试根>\cache\shader-programs`；否则 exe 旁可写 → `<exe>.ShaderCache`；
否则 `%LOCALAPPDATA%\Fushi\ShaderCache\<exe 路径哈希>`。永远不在生产数据根 `%APPDATA%\Fushi\Fushi` 下。
诊断：`FUSHI_PROGRAM_CACHE_LOG=<文件>` 时后台线程每次排空队列追加一行命中 / 未命中 / 坏文件 / 写入 /
丢弃 / 淘汰计数。引擎单测 `egl/program_binary_cache_unittests.cc`（目标
`flutter/shell/platform/windows:flutter_windows_unittests`，未纳入本仓 CI）。

实测（2026-11-12，本机 Release、离屏 `FUSHI_TEST_HIDDEN`、隔离测试根，同一 exe + app.so 只换
`flutter_windows.dll`，进程创建 → Dart `main()`，6 轮）：原版 1458–1501 ms（中位 1464）；补丁首次
（删缓存）1478–1577 ms（中位 1488，75 条程序全部 miss → 后台写入 75 条，共 460 KB）；补丁第二次起
526–550 ms（中位 534，75/75 命中、0 写入）。

**删除条件**：上游 Windows 嵌入层自己接上 `EGL_ANDROID_blob_cache`（或 Impeller GLES 自带程序二进制
缓存）时删掉。

### `engine-resize-before-first-frame.patch`（flutter 仓库根目录，叠在前六份之上）

首帧前改窗口尺寸不再阻塞平台线程。原版 `FlutterWindowsView::OnWindowSizeChanged`
（`shell/platform/windows/flutter_windows_view.cc:209` 起）在 surface 有效且尺寸会变时置
`kResizeStarted`、发 metrics，然后 `PollOnce` 循环等 raster 线程把状态推到 `kDone`，最多等
`kWindowResizeTimeout{100}`（`:30`）。`kDone` 只由 `OnFramePresented`（`:748`）在
`OnFrameGenerated` / `OnEmptyFrameGenerated` 按目标尺寸重建 surface（`kFrameGenerated`）之后置上。
框架还没出过帧时（Fushi 冷启动 `binding.deferFirstFrame()` 压着首帧，`main.dart` 还在
`DesktopWindowPlacement.applyInitialPlacement()` 里），没有任何帧会来，平台线程每次都干等满
100 ms：`window_manager` 的 `setBounds` 是同步 `SetWindowPos`（WM_SIZE 在调用内送达 → 这一等就压在
`await setBounds` 上）；`maximize` 是 `PostMessage(WM_SYSCOMMAND, SC_MAXIMIZE)`，`await` 本身不等，
但它的 WM_SIZE 稍后在平台线程上再等一次 100 ms，期间平台消息全部停摆。

补丁：`FlutterWindowsView` 加 `has_presented_frame_`（`resize_mutex_` 保护），`OnFramePresented`
一进锁就置真。`OnWindowSizeChanged` 在同一把锁里置 `kResizeStarted` + 目标尺寸时顺带读它；从未呈现过
帧就发完 metrics 直接返回 `false`（返回值无人消费，`flutter_window.cc` `OnResize` 忽略它），不进
等待循环。resize 保持挂起，与原版「超时之后」完全同一条路径：之后第一帧若是目标尺寸，raster 线程在
`OnFrameGenerated` 里先 `ResizeRenderSurface` 再呈现；别的尺寸的帧被拒（`:187`），不会画在旧尺寸
surface 上。呈现过任意一帧之后行为与原版逐字相同。

引擎单测（`flutter_windows_view_unittests.cc`）：新增 `WindowResizeBeforeFirstFrameDoesNotBlock`
（两次首帧前改尺寸各 <50 ms 返回、旧尺寸帧被拒、首帧按新尺寸重建 surface 并完成 resize）与
`WindowResizeAfterFirstFrameStillBlocks`（呈现过一帧后照旧等满 100 ms）；原有
`WindowResizeTests` / `TestEmptyFrameResizes` / `WindowResizeRace` 测的是同步路径，开头补一次
`OnFramePresented()` 让它们仍走同步。

**删除条件**：上游让首帧前的 resize 不再同步等待（或整个 resize 同步改成不阻塞平台线程）时删掉。

### `engine-texture-frame-raster-thread.patch`（flutter 仓库根目录，叠在前七份之上；BUG-5200）

外部纹理的新帧不再经平台线程 / Dart UI 线程。原版
`FlutterWindowsTextureRegistrar::MarkTextureFrameAvailable`
（`shell/platform/windows/flutter_windows_texture_registrar.cc:103`）把每次 mark
`RunNowOrPostTask` 到平台线程，`Shell::OnPlatformViewMarkTextureFrameAvailable`
（`shell/common/shell.cc:1318`）在那里把 `MarkNewFrameAvailable` 排给 raster、再
`ScheduleFrame` 让 Animator 等 vsync 出一帧。Windows 上平台线程与 Dart UI 线程默认合并，
所以主线程只要忙过一个视频帧间隔（24 fps 是 41.7 ms），media_kit 就已把下一帧画进**同一块**
共享纹理，这一帧永远不上屏（应用内反馈 q5f7uiRd__：平移镜头「一卡一卡」，同片源 PotPlayer 不卡）。

补丁：embedder 加 `FlutterEngineMarkExternalTextureFrameAvailableOnRasterThread`（proc table
末尾追加），`EmbedderEngine::MarkTextureFrameAvailableOnRasterThread` 在生产方线程上把纹理 id
压进待标记集合；集合上已有排队的重画就合并，否则向 raster runner post 一个任务：同一把锁里
swap 出集合并清 `scheduled`（之后到的 mark 能排下一次重画，不会被漏掉），逐个
`MarkNewFrameAvailable`，再按 `Animator::DrawLastLayerTrees` 的方式补齐帧时记录器（vsync 区间按
主显示器刷新率）调 `Rasterizer::DrawLastLayerTrees`。Windows 注册器的 mark 改调这个入口。
Windows 上 DWM 合成、交换间隔 0（`NeedsVsync()` 为假），raster 线程直接呈现不需要等 vsync；
resize 期间尺寸不符的帧仍被 `OnFrameGenerated` 拒掉，与原版同一条门。

引擎单测（`flutter_windows_texture_registrar_unittests.cc`）：`RegisterUnregisterTexture` 改为
mock 新入口、旧入口被调就失败；新增 `MarkFrameAvailableFromProducerThreadSkipsPlatformThread`
（在独立线程上 mark，断言新入口在该线程上同步被调、不需要平台线程）。

实测（Windows 离屏 runner、1080p 24 fps、Dart 主线程每 150 ms 忙等 60 ms，原生出帧计数，
`fushi/integration_test/video_present_main_thread_busy_itest.dart`）：原版引擎 10 s 出 240 帧、
上屏 202、丢 38；补丁引擎 240 / 240、丢 0，出帧到取走的平均延迟 9.8 ms → 0.1 ms。
守卫 `fushi/test/build/texture_frame_raster_thread_engine_guard_test.dart`。

**删除条件**：上游让外部纹理 mark 不经平台线程直接在 raster 线程重画（或 Windows 默认不再合并
平台 / UI 线程且 mark 不再经 Animator）时删掉。

### `engine-gpu-texture-from-image.patch`（flutter 仓库根目录，与前八份互不重叠，叠在其后）

修上游 3.50.0 Flutter GPU `Texture.fromImage` 的进程级内存泄漏（2026-11-23 整机卡死事故：开全屏歌词动画
「镜台」后 Fushi 私有提交每秒涨约 180 MB，吃满系统提交上限，DWM 与多个服务崩溃）。

根因链（3.47 没有这段，3.50 引入）：

1. `lib/gpu/texture.cc` 的 `GetTextureFromImage` 为了调 `DlImageImpeller::GetImpellerTexture(ContentContext&)`，
   每次都在 **UI 线程**上现造一个 `impeller::AiksContext`。
2. `ContentContext` 构造函数（`impeller/entity/contents/content_context.cc` 约 600 行）给 1×1 空纹理提交一个
   blit 命令缓冲。
3. GLES 的 `CommandBufferGLES::OnSubmitCommands`（`command_buffer_gles.cc:82`）先
   `GpuSubmissionTracker::RecordSubmission()`；UI 线程不能 react，完成回调只能 `ReactorGLES::AddOperation`
   进 `ops_[UI 线程 id]`，而这个队列只有同一线程 react 时才会被 flush，于是这次提交**永远不完成**。
4. `GpuSubmissionTracker::CompletedThrough()` 返回 `pending_.front() - 1`，从此卡死在这个 id 之前。
5. 之后**真渲染器每一帧**的 `HostBuffer::Reset`（`impeller/core/host_buffer.cc:241-280`）都判定下一格 arena
   「GPU 还没用完」，把整格挪进 `retired_buffers_`、再新分配一块 1 MB 的 host-visible 缓冲；`retired_buffers_`
   靠 `CompletedThrough` 回收，永远不回收。泄漏与 Flutter GPU 是否还在用无关，主页空推帧也照漏。

补丁：`DlImageImpeller` 加 `GetResolvedTexture()`（默认 nullptr；`DlImageImpellerTexture` 返回自有纹理，
两个 deferred 实现返回 wrapper 已有的纹理），`GetTextureFromImage` 改调它，不再构造 `AiksContext`。三个
`GetImpellerTexture` 实现本来就不用 renderer 参数，行为不变；skwasm 的实现不受影响（走默认 nullptr，与它
不支持 Flutter GPU 一致）。

实测（Windows 离屏 runner，`fushi/integration_test/flutter_gpu_from_image_leak_itest.dart`，每段 300 帧量
`PrivateUsage`）：原版引擎 `toImageSync` / 异步 `toImage` 各 ±10 MB；第一次 `Texture.fromImage` 之后每 300 帧
+910 MB，且在主页空推帧上持续。同一份 exe 只换 `flutter_windows.dll` 的对照（`flutter drive --use-application-binary`）：原版 `fromImage` 段 +909.7 MB、之后空闲 +906.5 MB；补丁版 +34.9 MB、之后空闲 −6.9 MB，其余段均在 ±15 MB。守卫
`fushi/test/build/gpu_texture_from_image_engine_guard_test.dart`。

**删除条件**：上游 `GetTextureFromImage` 不再在 UI 线程构造 `ContentContext`（或 GLES 提交在不可 react 的线程上
也能完成）时删掉。

### `angle-scrgb-swapchain.patch`（ANGLE 仓库根目录 `git apply`）

ANGLE 的 D3D11 后端原本**从不设置交换链色彩空间**，也不声明
`EGL_EXT_gl_colorspace_scrgb_linear`。没有色彩空间标记的 FP16 交换链被 DWM 当
sRGB 合成，>1.0 全被钳掉（实测：backing store 里 2.57，桌面上 1.000）。补丁：

- Win32 构建声明 `EGL_EXT_gl_colorspace_scrgb_linear`；
- 窗口 surface 请求 scRGB-linear 时，FP16 交换链建在 **DirectComposition visual** 上（DWM 只在 flip
  模型上认色彩空间，composition 交换链就是 flip 模型），`CheckColorSpaceSupport` 确认可呈现后
  `SetColorSpace1(G10_P709)`；任何一步不行就让 surface 创建失败（引擎随之回退 8-bit），不做静默降级。
  该 visual 按不透明合成：它下面是窗口上一个 surface 的最后一帧。
- **不在 HWND 上建 flip 交换链**（BUG-7090）。同一个 HWND 由 flip 交换链呈现过之后，再建 blt 交换链、
  `Present` 都返回 `S_OK`，但 DWM 不再显示它：关 HDR 后窗口停在最后一帧 HDR 画面，改窗口尺寸也救不回来，
  日志没有任何报错。8-bit surface 也不能反过来改成 flip：HWND 上的 flip 交换链忽略 alpha，Mica 会丢。

## 构建与产物

一条脚本（Windows，VS 2022 C++ 工作负载 + ATL、任一 Windows 10/11 SDK、Python 3、
`<工作目录>\depot_tools`）：

```powershell
tool/flutter_engine/build_patched_engine.ps1 -Root D:\fe350 -PatchVersion hdr-output-2   # 自动取 fushi/.fvmrc 的 Flutter 版本
# 只重编 / 只打包：-Steps build,stage,pack -Modes release
# 本机 VS 缺 ATL 时：-AtlDir '<另一套 VS>\VC\Tools\MSVC\<ver>\atlmfc'
# 机器忙时限并发：-Jobs 8（每个 clang-cl 最多吃约 1 GB）
# SDK 没装「Debugging Tools for Windows」（gn 报 dbghelp.dll not found）：-WindowsSdkDir <镜像目录>，
#   目录里用 junction 指回真 SDK 的各子目录，再放一份 Debuggers\x64\dbghelp.dll（只被拷进 out 目录，不进产物）
```

步骤：sync（clone `.fvmrc` 版本 + `gclient sync`；已有源码树就 fetch 新 tag 切过去再增量 sync）→ patch（八份引擎补丁 + ANGLE 一份，干净树上按序打）→
build（`gn --runtime-mode <mode>` + `ninja flutter_windows`，与官方产物同配置）→
stage（按 `windows-x64{,-profile,-release}` 布局 + `engine-overlay.json`）→
pack（连同 pdb 打 zip——`flutter build windows` 要求缓存里有 `flutter_windows.dll.pdb`，
缺了 assemble 直接失败；打印 `artifacts.json` 片段：填上发布地址后放进本目录）。

安装：不再往任何 SDK 里覆盖。`fushi/tool/flutter_sdk_store.dart`（`bash ci/apply-patches.sh` / heavy.dart 调）在 Windows 上
建 SDK 条目时按本目录 `artifacts.json` 下载、校验 SHA-256、解压到 store 的 `engines/<sha>`（全机一次），再装进该条目自己的
`bin/cache/artifacts/engine/windows-x64*`；`artifacts.json` 是条目键的一部分，换引擎就是新条目，安装版 SDK 与其它条目保持原版引擎。
本机试一份刚编的 stage 目录：`FUSHI_FLUTTER_ENGINE_ARTIFACT_DIR=<stage 目录>` 再 `bash ci/apply-patches.sh`（按 stage 内容另成一个条目）。
`artifacts.json` 不存在时条目用原版引擎（app 运行期只能 SDR 输出）。

## 当前产物

3.50.3 当前的补丁引擎是 `hdr-output-2`（2027-01-02 本机编，**全部九份**引擎补丁 + ANGLE 补丁，三种模式 + 匹配的 pdb，
`flutter-engine-windows-3.50.3-hdr-output-2.zip`，SHA-256
`2c828dc992c8a09b9d76bdde01d14a79df2120ce2f0e02cbac6174846d7be09b`）。与 `hdr-output-1` 只差 ANGLE 补丁：
HDR surface 改走 DirectComposition（BUG-7090）。已发 release
`flutter-engine-3.50.3-hdr-output-2`（prerelease、非 Latest；tag 不以数字 / `v`+数字开头），
`artifacts.json` 的 `engineVersion` / `url` / `sha256` 均指向它，Windows 上的 SDK 条目（本机与 CI）自动装它。

改补丁后重编要换一个新的 `patchVersion` 发新 release，再改本目录的 `artifacts.json`；在那之前出的包
仍是旧引擎。旧 release 留着给旧提交复现用（3.50.3：`flutter-engine-3.50.3-hdr-output-1` 的 HDR 走 HWND flip 交换链，有 BUG-7090；3.50.0：`flutter-engine-3.50.0-hdr-output-3` 是全部九份，`flutter-engine-3.50.0-hdr-output-2` 是前八份、不含 BUG-5338 的第九份，`-1` 是前七份、不含
BUG-5200 的第八份；3.47.6 时代：`flutter-engine-3.47.6-hdr-output-5` 是全部八份，`-4` 是前七份，
`-3` 是前四份补丁，`-2` 是前三份、无 keyed mutex，`-1` 只有 Skia 路径的 HDR、不含 underlay；3.44.0 时代的是
`flutter-engine-3.44.0-hdr-output-2`）。

注意：在**已经打过补丁**的源码树上重跑 `patch` 步骤会失败——`Invoke-Patch` 用「能否反向应用」判断
已打过，但前几份补丁的改动被后几份覆盖后不能单独反向应用。增量重编时只打新补丁
（`git -C <Root>\flutter apply <新补丁>`），再跑 `-Steps build,stage,pack`。

## 3.44.0 → 3.47.6 移植记录

- ANGLE 版本没变（`84027ac`），`angle-scrgb-swapchain.patch` 原样沿用。
- `compositor_opengl.cc`：上游把 backing store 分配拆成 Impeller 的三条 MSAA 分支 + Skia
  分支，8-bit 纹理改用 `format_.sized_format`。半浮点分配挪进 Skia 分支，8-bit 沿用上游；
  `half_float` 的判定前移并直接并入 `half_float_renderable_`。
- `flutter_windows_view.h`：上游已自带 `<atomic>`，补丁不再加。
- embedder：上游把 `EmbedderExternalView::Render` 的渲染目标处理挪进
  `embedder_external_view_embedder.cc`，新增的缓存查找点用单参 `RenderTargetDescriptor`
  （取当前格式代），格式代失效语义不变。
- **Windows 默认渲染器变成 Impeller**（3.44 要显式 `--enable-impeller=true` 才开）：当时补丁只有
  Skia 路径，runner 曾显式钉 Skia；2026-10-24 起 `engine-impeller-hdr.patch` 把 HDR 接到
  Impeller，runner 改钉 Impeller（见上文「补丁」）。

## 3.47.6 → 3.50.0 移植记录

做法：两版各取补丁涉及的文件，在 3.50.0 上按序重放七份引擎补丁，逐份解冲突；没有哪份补丁的功能被上游原生
实现，八份补丁都保留、无删减（上游相关改动都是相邻代码，不覆盖补丁行为）。

- **上游开始翻转默认帧缓冲（flutter/flutter#193133）**：Impeller 下 `egl::Manager` 不再请求
  `EGL_EXPERIMENTAL_PRESENT_PATH_FAST_ANGLE`，改用 `EGL_SURFACE_ORIENTATION_INVERT_Y_ANGLE` 建窗口 surface，
  并对引擎传 `--impeller-top-left-default-framebuffer-origin`，backing store 改按自上而下存放。这个开关是
  **整个引擎一次性**的，所以补丁里的 HDR（scRGB 半浮点）与 underlay（DirectComposition）窗口 surface 也必须
  带同样的朝向属性，否则这两种 surface 是左下原点、内容却是自上而下，画面上下颠倒。`CreateWindowSurfaceWithConfig`
  改成一份属性表：先放尺寸与朝向，再按需追加 scRGB 色彩空间或 `EGL_DIRECT_COMPOSITION_ANGLE`。
  - HDR Present 的 scRGB shader pass 仍是 1:1 映射（backing store 与窗口 surface 朝向一致，与 blit 同理），不用改。
  - ANGLE 侧（`SwapChain11` 的 `NeedsOffscreenTexture`）：INVERT_Y 与 present path fast 一样直接画进交换链
    back buffer、不走离屏纹理，`angle-scrgb-swapchain.patch` 的 flip 模型交换链与 DComp 交换链创建路径不受影响；
    `validationEGL` 允许朝向属性与 `EGL_GL_COLORSPACE` / `EGL_DIRECT_COMPOSITION_ANGLE` 并用。
  - Skia 路径不翻转（上游只对 Impeller 开），行为与 3.47.6 相同。
- **上游先建 OpenGL ES 3 上下文（#191516）**：`InitializeContexts` 合并成「每种上下文配置都先试 ES 3 再退 ES 2」，
  HDR 的 no-config 上下文建不出来时仍整体退回绑定配置的上下文（HDR 报不可用）。ES 3 上下文下
  `half_float_sized_format_` 为真，半浮点 backing store 走 `GL_RGBA16F`；ES 2 的 `GL_HALF_FLOAT_OES` 分支保留给回退。
- **GLES2 下 backing store 用 unsized 格式（#192917）**：8-bit 分支改用上游新增的 `format_.internal_format`；
  半浮点分支不变（本来就按 ES 版本区分）。上游 `Initialize()` 新声明了 `description`，补丁里的同名局部变量删掉、复用之。
- `egl::Manager`：上游新增整词匹配的 `HasExtension`，HDR 配置探测与 `EGL_ANDROID_blob_cache` 探测都改用它
  （原来是子串 `find`），`<string>` 换成 `<string_view>`。
- 新增上游单测（#194114 的 `egl/manager_unittests.cc`、`compositor_opengl_angle_unittests.cc`）与补丁的
  `egl/program_binary_cache_unittests.cc` 并列进 `flutter_windows_unittests`。
- `FlutterWindowsEngine::CreateView` 多了 `allow_implicit_view` 参数：`engine-resize-before-first-frame` 新增的
  两个单测按上游其它测试补 `/*allow_implicit_view=*/true`。
- `impeller/renderer/render_target.h`：上游给 `RenderTargetAllocator` 加了 `Clear()`，与补丁的默认颜色格式覆盖并存。
- `#190256`（无隐式 MSAA 时离屏 MSAA）3.47.6 已含，补丁的三分支分配沿用。
- ANGLE `84027ac` → `a8d74ca`：上游把 `NativeWindow11Win32` 改成 `angle::ComPtr`（`createSwapChain` 出参变成
  `ComPtr<IDXGISwapChain>*`），`createScrgbSwapChain` 随之改写；上游删掉了 `supportsDXGI1_2`（默认 DXGI 1.2），
  Win32 构建无条件声明 `EGL_EXT_gl_colorspace_scrgb_linear`——缺 DXGI 1.4 / 色彩空间不可呈现时照旧让
  surface 创建失败，不静默降级。上游 D3D11 后端仍不声明 scRGB 扩展，补丁仍需要。

## 3.50.0 → 3.50.3 移植记录（2026-12-16，BUG-5625）

升级起因是 Linux：3.50.0 的 Wayland 子表面渲染器拿锁交换会死锁（flutter/flutter#196945，经 #197353 进 3.50.2 / 3.50.3），
与 Windows 补丁无关。3.50.0 → 3.50.3 上游 35 个提交里，与补丁涉及文件重叠的只有 `shell/platform/windows/egl/manager.{cc,h}`
（#196618 的修复：`EnableMultithreadProtection`）。ANGLE 版本没变（DEPS 未改 ANGLE），`angle-scrgb-swapchain.patch` 原样沿用。

- **`engine-d3d-keyed-mutex.patch` 重新生成**：上游在 `Manager` 构造末尾新增 `EnableMultithreadProtection()`，对 ANGLE 设备的
  immediate context `SetMultithreadProtected(TRUE)`（原因：EGL 调用改成只拿每显示器锁，raster 线程 present 与 IO 线程纹理
  上传会并发进 D3D11 immediate context）。这与补丁原来在构造函数里自己做的事是同一件，补丁去掉自己的 `<d3d10.h>` 与
  `InitializeDevice` + `SetMultithreadProtected` 那段，改为在上游函数成功打开保护之后记 `multithread_protected_ = true`；
  `protected_device()` 的语义（只在保护已开时交出设备）不变。差别只在 QI 的对象：上游从 immediate context 取
  `ID3D10Multithread`（微软文档的做法），补丁原来从设备取，两者指向同一把运行时锁。
- 其余八份引擎补丁对 3.50.3 源按序 `git apply` 零冲突（只有行号偏移），原样沿用；`engine-program-binary-cache` 原先打不上
  只是因为它叠在 keyed mutex 之后，重新生成 keyed mutex 后照常可打。

## 运行时契约

- runner 用 `GetProcAddress` 解析 `FlutterDesktopViewSetHdrOutput`：原版引擎没有这个
  导出 → 报告不支持，app 留在 SDR 纹理路径。补丁引擎与原版引擎都能跑同一份 app。
- media_kit 只在引擎报告支持之后才交出 format=3 的纹理描述符。
