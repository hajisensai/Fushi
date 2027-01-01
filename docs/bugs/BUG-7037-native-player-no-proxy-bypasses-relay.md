## BUG-7037 · 用户环境设了 NO_PROXY 时，播放器绕开应用内中继直连
- **报告**：2027-01-01（`app_native_proxy_mpv_test.dart` 在 wight-win 上红：mpv 报 `Server returned nothing`，原点收到 0 个请求）
- **真实性**：✅ 真 bug。`fushi/lib/src/media/video/video_player_controller.dart` 给进程内 libmpv 设 `http-proxy`（应用内中继），但 libmpv 的 libcurl / FFmpeg 还会按进程环境里的 `NO_PROXY` 再筛一遍主机，命中就绕开中继直连。互联主机的自签 https 地址已经降成明文 http 交给中继升回，直连等于对着 https 端口说明文，视频打不开；公网目标则绕过应用内的代理设置。用随包 libmpv 单独复现：`NO_PROXY` 为 `127.0.0.1` 或 `*` 时请求到原点、不到中继，清掉就到中继。wight-win 红是因为 worker 脚本把回环地址写进了 `NO_PROXY`（BUG-5809）。
- **[x] ① 已修复** — `fushi/lib/src/utils/net/inherited_proxy_bypass.dart`：把中继交给进程内 libmpv 之前，把继承来的 `NO_PROXY` 从进程环境移到应用自己的变量，代理裁决改读那一份，用户的绕过规则照旧由中继逐个目标执行。没在 libmpv 里打补丁：Linux 用发行版的 libmpv，补不到。
- **[x] ② 已加自动化测试** — `fushi/test/utils/net/native_player_no_proxy_test.dart`（真 libmpv，进程里挂着 `NO_PROXY`，只在 Windows 跑）、`inherited_proxy_bypass_test.dart`（移走与规则仍生效，各平台都跑）、`app_native_proxy_mpv_test.dart` 失败时带上中继与 mpv 的日志。
- **备注**：子进程不受影响：Dart 起子进程用自己的环境快照，变量还在。
