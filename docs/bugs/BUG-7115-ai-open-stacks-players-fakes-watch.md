## BUG-7115 · AI / CLI 打开视频核对字幕，整套没看过的原盘进了「继续观看」，看到第 1 集的番跳到最后一集
- **报告**：2027-01-02（用户：「观看记录变成原盘了，我根本没看那个番；还有一个原盘的番只看了第一集，给我丢最后一集了」，Windows，3.5.0-beta.42083）
- **真实性**：✅ 真 bug。用户库里 32 个原盘条目的 `played_at` 全是同一毫秒（2027-01-02 08:28:07.008）；学习诊断日志里 01:43～03:13 有脚本经 `fushi_cli library open` 逐集打开、暂停、跳到某句核对字幕、再跳回。三处缺陷叠加：
  - `fushi/lib/src/ops/ctl_library_routes.dart` `_openVideo` 直接 `navigator.push`，没像手机遥控点播、外部链接那样先 `ExternalMediaNavigation.closeActive()`：三十多个播放页叠在一起都活着。书 / 漫画的打开同样漏了。
  - `packages/fushi_engine/lib/media/video/progress/video_progress_store.dart` `_writePlayback` 不看播放头动没动：退出 app 时每个停着的页各 flush 一次，全部盖成「刚刚看过」。时刻打平后合集续播锚点落到最后一集。
  - 程序打开的播放页与用户点开的没有区别，开一下就写断点 / 最近播放 / 观看时长。只修前两处，核对过的集仍会顶掉用户真正在看的那集。
- **[x] ① 已修复** — `library open` 先收掉正开着的媒体页，并与其他外部入口排同一个队；播放头没动过的 flush 不改断点戳与播放时刻；新增 `VideoUnattendedOpenGate`，程序打开的页连续播满 1 分钟才算观看（跳转不累计），换集时状态随页带走。
- **[x] ② 已加自动化测试** — `fushi/test/ops/ctl_library_open_video_test.dart`（连开三集只剩一页且标成程序打开）、`fushi/test/media/video/video_unattended_open_gate_test.dart`、`packages/fushi_engine/test/media/video/progress/video_progress_store_test.dart`「播放头没动过的 flush」。
- **备注**：不回改已经写错的记录。程序打开后用户接着看，头 1 分钟内退出不留断点。没有在装好的 app 里复测整条路径。
