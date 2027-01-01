## BUG-7035 · Windows 上 NVIDIA D3D11 驱动里访问冲突闪退
- **报告**：2026-12-30（应用内反馈 PqnPu7KzGm、wBtuRRboIy，同一地区同型号配置，Windows 26300，3.4.2-debug.40390；15:25、15:34、16:39 三次）
- **真实性**：✅ 真崩溃，三次签名完全一致：`0xc0000005` 写 `0x24`，`ntdll.dll+0x1a12d` ← `ntdll+0x1bd1f` ← `ntdll+0x1cf92` ← `nvwgf2umx.dll+0x4973d8` …。**触发者未定位。**
  - 栈全程在 NVIDIA 的 D3D11 用户态驱动里，摘要只有 10 帧，看不到是 Fushi 的哪个模块、哪条线程调进去的。
  - 写空指针 + `0x24` 与「进入一个已经销毁的临界区」相符（x64 上 `RTL_CRITICAL_SECTION_DEBUG.ContentionCount` 的偏移正是 `0x24`），即可能是 D3D 设备 / 上下文释放后还在用，或驱动自己的收尾竞态。只是推测。
  - 三次停在不同页面：PDF 阅读页开着查词弹窗、启动约 6 秒的漫画书架、漫画阅读页。不是内存耗尽：系统提交内存 12～25 GB / 32 GB。
  - 已核对：WebView 取帧用的 D3D11 设备全进程一个、不随弹窗销毁，并开了 `SetMultithreadProtected`（`packages/flutter_inappwebview_windows/windows/custom_platform_view/graphics_context.cc`）。
- **[ ] ① 未修复** — 缺完整调用栈。需要用户机器上的 `hibiki-5064-4036515.dmp`、`hibiki-29128-128421.dmp` 或 `hibiki-6088-140216093.dmp`（「诊断 → 崩溃转储」），以及显卡型号与驱动版本。
- **[ ] ② 未加自动化测试** — 同上。
- **备注**：拿到 dump 后用 `fushi/tool/windows_dump_symbolize.dart stack` 还原。
