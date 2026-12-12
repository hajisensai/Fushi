## BUG-5625 · Linux 版停在主页卡死（外部反馈，等看门狗记录）
- **报告**：2026-11-29（外部用户，服务端 Docker 更新讨论里顺带提：「Fushi on Linux just freezes on the home screen」；之后补了一段 `PortalGlobalHotKeyBackend` 的 AccessDenied 日志，并认为是它导致的卡顿）
- **真实性**：❌ 未复现（等看门狗记录）。
  - 反馈人怀疑的 AccessDenied 已单独立为 BUG-5624 并修复。它是真 bug（Flatpak 里应用外快捷键绑不上），但不会造成卡死：错误异步抛出，被 `PortalGlobalHotKeyBackend._serial` 的 `catchError` 接住并记日志，UI isolate 不受影响；`main.dart` 里调 `startDesktopLookupSurfaces` 的地方也是 `unawaited` + try/catch。
  - 复现尝试：VM103（Ubuntu 26.04，Xvfb，Mesa llvmpipe 上跑 Impeller OpenGLES），全新数据目录，冷启动 v3.4.2 发布包 `fushi-3.4.2-linux-x64.tar.gz`。
    1. 普通会话总线，X11：进到引导页，点击有响应。
    2. 会话总线换成 `xdg-dbus-proxy --filter --own=app.fushi.reader --talk=org.freedesktop.portal.*`（模拟 Flatpak），加 `XDG_SESSION_TYPE=wayland`（走 portal 分支），GTK 画在 X11 上（同 Flatpak 的 `GDK_BACKEND=x11`）。引导页点「跳过」后进到主页，正常渲染。20 / 40 / 70 秒各采一次线程：主线程停在 `poll_schedule_timeout`，30 秒内 CPU 约 3 秒，raster 线程在 futex 上等，没有死循环，也没有线程卡在内核里。
    - 没验到的环境：真 Flatpak 沙箱、真 Wayland 合成器（KDE / GNOME 的 XWayland）、真 GPU 驱动（NVIDIA 专有驱动 / Mesa 硬件驱动）、已有书库与词典的老数据目录。VM 只有软件渲染，没有 sudo，装不了 flatpak。
  - 相关未合 PR：#4677（BUG-5634，libflutter 导出半套 `_Unwind_*`，导致 C++ 异常直接 terminate）。它的表现是**进程退出**（abort，退出码 134），不是卡死，与这条不符。#4683（glog 同步写盘卡平台线程，Windows 实测）：Linux 上是否同理本轮没核实，拿到反馈人的线程栈（平台线程卡在 write / fsync）就能定。
  - **反馈人补充（2026-11-29 23:10）**：NixOS，Flatpak，Flatpak 提交 `ce37fe5`，合成器 Niri（Wayland；Flatpak 固定 `GDK_BACKEND=x11`，所以走 xwayland-satellite），GPU AMD Radeon RX 550。引导页（问是否学语言那页）能点；一进主页就卡，点击没反应。终端输出在 `startup timeline +1: first-frame-raster=70` 之后就没有新行了，`WebView engine pre-warm ended` 也没打印。
  - **用同一个 Flatpak 包复测**：v3.4.2 的 `.flatpak` 包解析出来的提交正是 `ce37fe57…`。在 VM103 的特权 docker 容器（ubuntu:26.04）里按用户安装，运行时 org.gnome.Platform//49 从 flathub 拉；环境是 Xvfb（X11）、Mesa llvmpipe、xdg-desktop-portal(-gtk)。冷启动后点「Skip for now → Skip」进主页，再点侧栏「Books」立刻跳到书架页。`WebView engine pre-warm ended: loaded`，WPE 预热正常完成。**未复现**。
  - 所以 app 的 Dart 启动链在 X11 + 软件渲染下没问题，卡死依赖反馈人环境里我们没有的三样之一：① Niri + xwayland-satellite（X11 窗口经 satellite 转给 Niri），② AMD 真 GPU 驱动（radeonsi）上的 Impeller OpenGLES 路径，③ NixOS 宿主的图形驱动注入（Flatpak 用自己的 Mesa 扩展，一般与宿主无关）。「新内容不再上屏、点击看着没反应」既可能是 raster 线程卡在 GPU 驱动里，也可能是输入或窗口在 xwayland-satellite 那层丢了。要区分只能看反馈人机器上的线程状态，以及下面的对照实验。
  - **第二轮回复（2026-11-30 02:01）**：
    - 线程命令无效：`pgrep -f 'app/bin/fushi'` 匹配到的是外层 `bwrap`（输出只有 `bwrap S poll_schedule_timeout`）。Flatpak 里的 app 主进程是 `/app/fushi/fushi`，要用 `pgrep -x fushi`（容器里核对过）。
    - `LIBGL_ALWAYS_SOFTWARE=1`：起初能用（有点卡），**最后也卡死**，但卡住前主页多画出了不少：Continue、Today、Recently added 都加载出来了，只有 Review 还是骨架屏。→ 不是 AMD GPU 驱动独有的问题。
    - `GDK_BACKEND=wayland`：同样卡死。主页的 Continue、Today、Review 都停在骨架屏，和正常启动一样。→ 也不是 xwayland-satellite 独有的问题。
    - 推断（未证实）：Linux 嵌入层里 Dart UI isolate 跑在 GTK 主线程上（线程列表里没有单独的 ui 线程），主线程上一次长时间同步阻塞就会让画面和输入一起停。卡住的时间点跟渲染速度有关：软件渲染慢，卡之前多加载了一些数据。这和「UI 空闲后才触发」的任务对得上，首个嫌疑是 WebView 预热（`runWebViewPrewarmWhenIdle` → `HeadlessInAppWebView.run()`，WPE WebKit）：第一次的终端输出里没有 `WebView engine pre-warm ended`。容器里（Xvfb、llvmpipe）同一个提交的预热能正常 `loaded`。
    - 反馈人仍怀疑是 AccessDenied（BUG-5624）。那条路只在 `XDG_SESSION_TYPE=wayland` 时走，可以用下面的 D 直接排除或确认。
  - **第三轮复现（2026-11-30，不再找反馈人）**：同一 Flatpak 提交 `ce37fe5`，VM103 特权容器，都未复现：
    - 按反馈人的模块组合（只开 home / music / browse / srs，引导已完成）冷启动直接进主页，Xvfb + llvmpipe：主页正常、点击有响应。
    - sway headless（pixman）+ XWayland，Flatpak 原样启动：主页正常。
    - Niri（嵌套在 Xvfb 里，llvmpipe）+ 从源码编的 xwayland-satellite，Flatpak 原样启动，窗口最大化到 2560×1440：主页正常，主线程停在 `poll_schedule_timeout`。
    - 顺带发现：主页 / 引导页静止时持续出帧（llvmpipe 吃 7.5～8.4 核），与 BUG-5583 同一类（静止页面持续出帧），已在那条补证据；它让软件渲染很卡，但不会让主页冻住。
  - **决定（用户 2026-11-30）**：不再让反馈人跑命令（D～G 撤回）。给 Linux runner 补卡顿看门狗，让 app 自己取证：主循环 ≥3 秒不应答，或主循环在转但 Dart 心跳 ≥10 秒静默，就把全线程状态和原生栈写进 `~/.cache/fushi/crashdumps/hang_watchdog.log`（Flatpak：`~/.var/app/app.fushi.reader/cache/…`），下次启动折进错误日志（`MainThread.hangRecovered`），反馈人在 app 里「发送给开发者」就能带上。拿到记录再定根因。
  - **第二份反馈（2026-12-06，应用内反馈 `Nmf_RlO-pI`，Discord foob2483，2026-12-12 读）**：3.4.2+33142 stable，Flatpak（GNOME 49 runtime），NixOS（内核 6.18.64），Niri，窗口 1281×1064@1.00。描述：「启动就卡死；`LIBGL_ALWAYS_SOFTWARE=1` 不卡，但太慢，视频没法用」。与本条第二轮回复不同（那次软件渲染最后也卡死），这次软件渲染能一直用。
    - 附带的日志来自软件渲染那次能用的运行（用来提交反馈的那一次），**没有卡死现场**：错误只有 BUG-5624 的 `PortalGlobalHotKeyBackend` AccessDenied（已修，不会造成卡死）；`Startup.timeline` 正常走完（total=671ms，`first-frame-raster=150`）；还有 `UpdateChecker` 两个镜像连不上，属于噪声。
    - 看门狗（`bb2b45973ad`，11-30）**不在 v3.4.2 里**（`git merge-base --is-ancestor` 为否），stable 用户在下一个正式版发布前拿不到卡死记录。取证路径只剩两条：一是反馈人切到 Flatpak `debug` 分支（`flatpak_updater.dart` 认 `stable` / `beta` / `debug` 三个分支），用硬件渲染复现一次卡死，重启后发送错误日志；二是等下一个正式版。
    - 新增的信息：「硬件 GL 卡、llvmpipe 不卡」这次成立，嫌疑重新偏向 GPU 路径。Flatpak 钉的是 X11，GTK 经 xwayland-satellite 用 GLX 呈现，Flutter 在 X11 上每帧 `glReadPixels` + `gdk_cairo_draw_from_gl`（见 BUG-4533）。这条路上主线程阻塞在 GLX 呈现或 Present 等待里，比 WebView 预热更符合「只有硬件渲染卡」。仍是推断，等看门狗栈定。启动器（`tool/linux/flatpak/fushi_launcher.sh`）只在崩溃信号时回退 Wayland，卡死不会触发。
    - **反馈人回复（2026-12-12）**：`--env=GDK_BACKEND=wayland` 之前试过多次，同样卡死；会装调试版复现。→ X11 / xwayland-satellite / GLX 呈现不是必要条件（与第一位反馈人的 wayland 结论一致），上一条推断作废。两种窗口后端都卡、只有 llvmpipe 不卡，共同点是**硬件 EGL + Impeller OpenGLES**（Flatpak 自带 Mesa 的硬件驱动；第一位是 AMD RX 550 / radeonsi）。下一步仍是看调试版看门狗记录里 raster 线程与主线程各停在哪。
- **[ ] ① 未修复** — 根因不明，等看门狗记录（反馈人更新到带看门狗的版本、复现一次卡死、重启后发送错误日志）。
- **[x] ② 取证手段已加自动化测试**（不是根因回归测试，根因修复时另补）— `fushi/linux/runner/hang_watchdog.{h,cc}`（接线：`my_application.cc` 的 `app.fushi/window` `dartHeartbeat`、release / profile 启动、shutdown 停止）；Dart 侧 `dart_heartbeat.dart` / `window_caption_channel.dart` / `hang_watchdog_log.dart` 扩到 Linux。测试 `fushi/test/build/linux_hang_watchdog_guard_test.dart`（接线与日志路径两侧一致）与 `linux_hang_watchdog_harness_test.dart`（`@TestOn(linux)`）：在 Linux 上真编 `test/build/linux_hang_watchdog/harness.cc` 跑起来——GLib 主循环在 `FushiHarnessStuckInMainLoop` 里卡 1.5 秒，记录里要有主线程原生栈、该函数名、恢复行，以及 Dart 心跳静默记录和恢复行（VM103 实跑通过）。单测：`test/utils/dart_heartbeat_test.dart`、`test/utils/misc/hang_watchdog_log_test.dart`。
- **（已撤回）第三轮原打算请反馈人做的**：
  - D. `flatpak run --env=XDG_SESSION_TYPE=x11 app.fushi.reader`：快捷键改走 X11 keybinder，不碰 GlobalShortcuts portal。还卡就排除 BUG-5624。
  - E. 卡住时：`P=$(pgrep -x fushi | head -1); echo main: $(cat /proc/$P/task/$P/wchan); top -H -b -n 1 -p $P | head -25`。
  - F. gdb：`sudo gdb -p $P -batch -ex "set sysroot /proc/$P/root" -ex 'thread apply all bt 30'`。
  - G. 「设置 › 杂项」打开「低内存模式」（跳过 WebView 预热）再启动一次。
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
