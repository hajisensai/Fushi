## BUG-5625 · Linux 版停在主页卡死（外部反馈，待补信息）
- **报告**：2026-11-29（外部用户，服务端 Docker 更新讨论里顺带提：「Fushi on Linux just freezes on the home screen」；之后补了一段 `PortalGlobalHotKeyBackend` 的 AccessDenied 日志，并认为是它导致的卡顿）
- **真实性**：❌ 未复现（待补信息）。
  - 反馈人怀疑的 AccessDenied 已单独立为 BUG-5624 并修复。它是真 bug（Flatpak 里应用外快捷键绑不上），但不会造成卡死：错误异步抛出，被 `PortalGlobalHotKeyBackend._serial` 的 `catchError` 接住并记日志，UI isolate 不受影响；`main.dart` 里调 `startDesktopLookupSurfaces` 的地方也是 `unawaited` + try/catch。
  - 复现尝试：VM103（Ubuntu 26.04，Xvfb，Mesa llvmpipe 上跑 Impeller OpenGLES），全新数据目录，冷启动 v3.4.2 发布包 `fushi-3.4.2-linux-x64.tar.gz`。
    1. 普通会话总线，X11：进到引导页，点击有响应。
    2. 会话总线换成 `xdg-dbus-proxy --filter --own=app.fushi.reader --talk=org.freedesktop.portal.*`（模拟 Flatpak），加 `XDG_SESSION_TYPE=wayland`（走 portal 分支），GTK 画在 X11 上（同 Flatpak 的 `GDK_BACKEND=x11`）。引导页点「跳过」后进到主页，正常渲染。20 / 40 / 70 秒各采一次线程：主线程停在 `poll_schedule_timeout`，30 秒内 CPU 约 3 秒，raster 线程在 futex 上等，没有死循环，也没有线程卡在内核里。
    - 没验到的环境：真 Flatpak 沙箱、真 Wayland 合成器（KDE / GNOME 的 XWayland）、真 GPU 驱动（NVIDIA 专有驱动 / Mesa 硬件驱动）、已有书库与词典的老数据目录。VM 只有软件渲染，没有 sudo，装不了 flatpak。
  - 相关未合 PR：#4677（BUG-5634，libflutter 导出半套 `_Unwind_*`，导致 C++ 异常直接 terminate）。它的表现是**进程退出**（abort，退出码 134），不是卡死，与这条不符。#4683（glog 同步写盘卡平台线程，Windows 实测）：Linux 上是否同理本轮没核实，拿到反馈人的线程栈（平台线程卡在 write / fsync）就能定。
  - **反馈人补充（2026-11-29 23:10）**：NixOS，Flatpak，Flatpak 提交 `ce37fe5`，合成器 Niri（Wayland；Flatpak 固定 `GDK_BACKEND=x11`，所以走 xwayland-satellite），GPU AMD Radeon RX 550。引导页（问是否学语言那页）能点；一进主页就卡，点击没反应。终端输出在 `startup timeline +1: first-frame-raster=70` 之后就没有新行了，`WebView engine pre-warm ended` 也没打印。
  - **用同一个 Flatpak 包复测**：v3.4.2 的 `.flatpak` 包解析出来的提交正是 `ce37fe57…`。在 VM103 的特权 docker 容器（ubuntu:26.04）里按用户安装，运行时 org.gnome.Platform//49 从 flathub 拉；环境是 Xvfb（X11）、Mesa llvmpipe、xdg-desktop-portal(-gtk)。冷启动后点「Skip for now → Skip」进主页，再点侧栏「Books」立刻跳到书架页。`WebView engine pre-warm ended: loaded`，WPE 预热正常完成。**未复现**。
  - 所以 app 的 Dart 启动链在 X11 + 软件渲染下没问题，卡死依赖反馈人环境里我们没有的三样之一：① Niri + xwayland-satellite（X11 窗口经 satellite 转给 Niri），② AMD 真 GPU 驱动（radeonsi）上的 Impeller OpenGLES 路径，③ NixOS 宿主的图形驱动注入（Flatpak 用自己的 Mesa 扩展，一般与宿主无关）。「新内容不再上屏、点击看着没反应」既可能是 raster 线程卡在 GPU 驱动里，也可能是输入或窗口在 xwayland-satellite 那层丢了。要区分只能看反馈人机器上的线程状态，以及下面的对照实验。
- **[ ] ① 未修复** — 根因不明，等补信息。
- **[ ] ② 未加自动化测试** —
- **备注**：第二轮要请反馈人做的（第 1、2 项已给）：
  - A. 卡住时各线程停在哪（不用 gdb）：`P=$(pgrep -f 'app/bin/fushi' | head -1); for t in /proc/$P/task/*; do echo "$(cat $t/comm) $(cut -d' ' -f3 $t/stat) $(cat $t/wchan)"; done`。重点看 `io.flutter.raster`（或 `*.raster`）与主线程：卡在 `amdgpu` / `drm` / `dma_fence` 一类的 wchan，就是 GPU 驱动那条路。
  - B. 对照实验，每次一条，看主页还卡不卡：
    - `flatpak run --env=LIBGL_ALWAYS_SOFTWARE=1 app.fushi.reader`：换软件渲染，仍是 Impeller，没有关 Impeller。不卡就是 AMD 驱动那条路。
    - `flatpak run --env=GDK_BACKEND=wayland app.fushi.reader`：不经 xwayland-satellite。不卡就是 satellite 那层。
  - C. 有 gdb 时：`sudo gdb -p $P -batch -ex 'thread apply all bt 30'`。
- **备注（初版）**：需要向反馈人要的信息：
  1. 发行版与版本；安装方式（Flatpak / tar.gz / AUR …）；Fushi 版本号（设置 › 关于）。
  2. 桌面环境，X11 还是 Wayland（`echo $XDG_SESSION_TYPE`）；GPU 型号与驱动（`glxinfo -B` 或 `vulkaninfo --summary`）。
  3. 从终端启动的完整输出（Flatpak：`flatpak run app.fushi.reader`），一直到卡住为止。
  4. 卡住时是整个窗口不重绘（拖动、缩放都没反应），还是只是点击没反应；能否用 Tab / 方向键移动焦点。
  5. 卡住时的线程栈：`gdb -p $(pidof fushi) -batch -ex 'thread apply all bt'`（Flatpak：`flatpak enter <实例> gdb …`，或 `flatpak run --devel --command=sh app.fushi.reader`）。
  6. 数据目录里的 `error_log.txt` 与当天的 glog 日志（tar.gz 版数据目录在 `~/.local/share/app.fushi.reader/`，Flatpak 版在 `~/.var/app/app.fushi.reader/` 下）。
