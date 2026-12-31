# 集成测试与设备验证

> [CLAUDE.md](../../CLAUDE.md) 的子文档。执行前先读 CLAUDE.md 的「基本规则」「验证」。

集成测试只跑在**模拟器**上：`ci/integration-test.sh` 忽略物理真机，只用 `emulator-<port>` 序列号。无模拟器在线时会自动从 AVD 启一台。

## 测试三层架构（禁止手动 adb / 手动点击）

所有测试通过脚本完成，不允许手工执行 `adb` 命令或手动在模拟器上点击。

| 层级 | 工具 | 职责 | 适用场景 |
|------|------|------|----------|
| **编排（推荐）** | `ci/integration-test.sh` | 选/启模拟器 + 构建 + provision + 跑全部目标 + 汇总 | 一键全自动跑集成测试 |
| **文件操作** | `ci/emulator-test.sh` | 推送素材、授权限、触发 MediaScanner | 仅需准备素材时 |
| **状态验证** | `run-as app.fushi.reader sqlite3 files/fushi.db` | 直查 `fushi.db` | 导入结果、配置持久化、cue 数量、Profile |
| **UI 交互** | `flutter drive` 集成测试 | CJK 搜索、阅读器翻页、划词查词 | 单独跑某个目标 |

### 关键约束

- ADB 脚本（`ci/*.sh`）**不得**向 Flutter 文本框输入 CJK——`input text` 在 Android 上不支持 Unicode，`settext.jar` 找不到 Flutter 的 EditText。CJK 文字输入只能通过 `tester.enterText()` 在 Flutter 集成测试里完成。
- 导入验证优先用 DB 查询（`run-as app.fushi.reader sqlite3 files/fushi.db`），不依赖 UI dump 匹配文字。
- **UI 交互一律焦点驱动，禁止坐标点击。** Flutter 集成测试操作真 app **只发框架级合成按键**（`tester.sendKeyEvent`，经 `FocusDriver`），绝不用 `tester.tap` / 坐标点击，也不用 ADB 截图猜坐标 `input tap`——点击依赖精确屏幕位置，布局/滚动/缩放/平台一变就错位易错；焦点+键位置无关且三端一致。详见下方「焦点驱动操作」。
- adb 用 Android SDK 自带的 `platform-tools/adb`（`$ANDROID_HOME` 下；确保版本够新），不要依赖 PATH 里可能过时的 adb。
- 需要新增测试流程时，先判断属于哪一层，不要在错误的层做事。
- 不要在同一台模拟器上并发跑两个编排脚本——日志会互相污染。

## 焦点驱动操作（不用点击，三端一致）

焦点 + 合成按键**位置无关**，而且**不要求 OS 窗口真获得焦点**——所以同一份测试在模拟器、Windows 离屏 runner、Mac 离屏 runner 上机制完全一致（为何禁坐标点击见上「关键约束」）。

**原语**：`integration_test/helpers/focus_driver.dart` 的 `FocusDriver`（只发 `tester.sendKeyEvent`，绝不 `tester.tap`）：

| 方法 | 键 | 作用 |
|---|---|---|
| `reachAll()` | `Tab` | 遍历当前页可达焦点；**Tab 本身会把懒加载列表滚动 + 构建出屏外的行**（所以别用 `find.byType(X).first` 硬定位——页顶可能没有目标控件） |
| `focusWidget(finder)` | `Tab` | Tab 到焦点落进 finder 子树 |
| `activate()` | `Enter` | 激活开关 / 按钮（**确认不走空格**——App 已把裸空格中和为 `DoNothingIntent`，焦点确认统一 Enter / 手柄 A，见 `lib/src/shortcuts/global_navigation.dart`） |
| `adjust(steps:)` | `←/→` 方向键 | 加减（Slider/Stepper/Segmented 是 `_GamepadAdjustableValue` 单一焦点停靠点，不用 Space） |

**标准操作模式**（见 `integration_test/comprehensive_settings_test.dart` 与 widget 层 `test/settings/settings_schema_coverage_test.dart`）：
`Tab` 遍历 → 对落到的每个控件**检测类型**（向上遍历 widget 祖先找 `AdaptiveSettings{Switch,Slider,Stepper,Segmented}Row`）→ **按类型驱动**（Switch→`Enter`，可调→方向键）→ 断言**真写穿 DB / 真生效**（不只点几下）→ **还原** prefs（不动用户真实设置）。

**激活键的平台差异**：app 主激活是手柄 `gameButtonA`——模拟器（Android）能合成它；**桌面（Windows/Mac）合不出**（无物理键映射，`sendKeyEvent(gameButtonA)` 抛 "not found in windows physical key map"）→ 桌面用 `Enter`（不走 `Space`，见上表）。`Tab` 与方向键到处都行，优先用它们。

**为何能离屏后台跑**：合成按键走 Flutter 框架（不走 OS），与窗口是否在前台无关。桌面 runner 认环境变量 `FUSHI_TEST_HIDDEN` 把窗口停到屏外 + 不抢前台（`windows/runner/win32_window.cpp` / `macos/Runner/MainFlutterWindow.swift`），不挡你用电脑。

> 帧时 / 性能探针要在**固定像素数**下比各轮时（BUG-3888），Windows 另加 `FUSHI_TEST_ONSCREEN=1 FUSHI_TEST_WINDOW_RECT=x,y,w,h`（外框物理像素）：runner 把位置和尺寸整轮钉住、Dart 启动时的工作区居中 / 恢复几何让位，**不置顶、不借前台线程输入、仍 `WS_EX_NOACTIVATE`**，被你的窗口盖住也照跑。与 `FUSHI_TEST_TOPMOST` 同时给时后者优先（那个会置顶，用户在用电脑时别用）。每轮核对探针打印的实际 size，对不上的那轮作废。

> 要录屏上真像素又不占桌面：`-Visible` 再设 `FUSHI_TEST_CLOAKED=1`，窗口在屏内隐形、可按句柄用 WGC 采集（见 [release-video.md](release-video.md)）。

> 帧时探针的 build 段只有 profile（AOT）才可信：`run_windows_itest.ps1 -Mode profile <target>` 用同一套隔离（APPDATA / TEMP / WebView2 / `FUSHI_TEST_ROOT`）改跑 `flutter drive --profile`，离屏、不抢焦点；`HomePage.debugSelectTab` 在 profile 下是 null，开页改用 `launchFushiTestApp(seedPrefs: {ModuleId.startupPrefKey: ...})`。示例 `integration_test/music_scroll_perf_itest.dart`。

> 离屏抓**真实像素**（观察功能是否渲染出来）走 Dart 抓图，不是 OS PrintWindow（后者对
> Flutter/WebView 离屏全白）。见 [computer-use-testing.md](computer-use-testing.md) 的
> 「离屏观察」与 `integration_test/helpers/observe_capture.dart`。

**两端跑同一份焦点驱动测试**（可见应用巡检和截图取证流程见 [computer-use-testing.md](computer-use-testing.md)）：
```bash
# 模拟器（Android，gameButtonA 可合成）
flutter test integration_test/<t>_test.dart -d emulator-<port>     # 或 ci/integration-test.sh
# Windows 离屏后台（PowerShell，仓库根）
.\fushi\tool\run_windows_itest.ps1 integration_test/<t>_test.dart
# Windows + WebView2 里的 DRM 站点（Netflix / PlayReady）live 测试：必须 -Visible -KeepUserDirs——
# runner 默认重定向 LOCALAPPDATA / USERPROFILE / TEMP，任一被改都让 MF CDM 报 Netflix D7702/D7703
# （0x80070003，实测二分）；该开关保留三者真实、APPDATA 与 WebView2 profile 仍隔离
.\fushi\tool\run_windows_itest.ps1 -Visible -KeepUserDirs integration_test/web_video_netflix_live_itest.dart
# Mac 跨机 / iOS 模拟器（Windows 当总指挥，sync→Mac ff→跑）
#   入口脚本含内网地址与 SSH 主机，**不入库**；仓库内的等价入口是下文 `dart tool/dist_test.dart --itest`
#   （iOS 模拟器同一台 Mac，WebKit + 真安全区 34pt）。
#   隐藏窗口下 WKWebView 页面常报 document.hidden=true、requestAnimationFrame 不跑
#   （2026-09-12 探针多次 raf=0，非每次）。重锚落定已改经 _reanchorFrame（隐藏页走
#   setTimeout），位置 / 进度 / 账本在 Mac runner 上照常落地；若某测试仍卡 pending，
#   给它加 WebView 探针（见 audiobook_resume_align_itest）打 raf/hidden 再判。
# iOS 模拟器里「平台视图（WKWebView）能不能收到真实触摸」：
#   TEST=integration_test/ios_popup_real_touch_itest.dart \
#     bash integration_test/support/run_sim_touch_itest.sh <udid>     # Mac，fushi/ 下
#   XCUITest 投真实触摸；测试侧必须先 IosRealTouchSession.start(binding)——集成测试绑定的
#   TestPlatformDispatcher 吞掉 onHitTest，不装它 WKWebView 一次触摸都收不到（BUG-1692 iOS 节）。
```

**本机 Windows + 自己的 Mac 一起跑桌面集成测试**：在 `fushi/` 下 `dart tool/dist_test.dart --itest`（只跑 `tool/test_flow/dist_itests.json` 清单里的文件，每台机器每轮只编一次 app、每个文件一次 `flutter drive --use-application-binary` 启动——`flutter test -d` 每个文件都从临时入口整编一遍，单文件 45–130 s 全耗在编译上；每个文件在清单列出的每个平台各启动一次；Windows 走上面的 `run_windows_itest.ps1` 隔离，Mac 经 ssh 离屏 + `FUSHI_TEST_ROOT` 隔离数据根，Linux 同 Mac、另给每次启动一个 Xvfb 与会话 D-Bus；Linux 虚拟机休眠让位时那一平台 10 分钟后记为没跑，不影响另两台的结果）。worker 要在 `workers.local.json` 里声明 `itest` 能力才会接，朋友机器（`ssh-shim`）永远不接。云端会话没有这两台机器，用 `fushi-handoff itest <PR> <文件…>` 请主人的电脑跑（[cloud-units.md](cloud-units.md#真-app-测试-itest)）。哪一批放到哪台机器由本机常驻调度器决定（2026-11-30 起，[heavy-lease.md](heavy-lease.md)），节点配置取 `FUSHI_DIST_CONFIG`，否则 `fushi/tool/dist_test/workers.local.json`。设计与实测见 [docs/specs/2026-10-24-distributed-unit-tests.md](../specs/2026-10-24-distributed-unit-tests.md)「集成测试分流」。

`reader_computer_use_flow` 在 Windows runner 下还会把可见验收证据（function-matrix、flutter-ui-tree、截图）写进 `.codex-test/windows-itest/<run-id>/computer-use/...`——产物清单、判读规则、「截图缺失≠功能失败」见 [computer-use-testing.md](computer-use-testing.md)。

**会话机器上没有设备（云端会话）时，在 GitHub 上跑指定的集成测试**：交给共用调度器的作业只能落到云端 Linux 机器，`--itest` 派不到 Windows / Mac。两条路：

- PR 打了 `full-ci` 标签时按改动跑（进 `develop` 的 PR 默认只跑快门；标签在推送时读，先打标签再推，运行建出来后摘掉，免得以后每次推送都跑全量）：`build-multiplatform.yml` 的 `changes` job 里登记「哪些文件变了 → 跑哪几份」（现有一组：高级制卡关窗，`advanced_mining_itests`）。只登记真相关的产品文件与测试装置，别让无关 PR 多付一次 Windows 构建和一台模拟器。
- 手动触发（要有 Actions 写权限，云端会话的令牌没有）：

```bash
gh workflow run build-multiplatform.yml --repo hajisensai/fushi --ref <分支> -f platform=windows -f itests="advanced_mining_dismiss_reader_test.dart advanced_mining_dismiss_video_test.dart"
gh workflow run build-multiplatform.yml --repo hajisensai/fushi --ref <分支> -f platform=android -f itests="advanced_mining_dismiss_reader_test.dart"
```

`itests` 是空格分开的 `fushi/integration_test/` 下的文件名，由 `ci/run-named-itests.sh` 逐个校验后执行（PR 上点名的走同一个脚本），任一份红则 job 红；日志与截图在产物 `windows-named-itests` / `android-comprehensive-report`。Windows 是 GitHub 的 `windows-2022` 机器（真 app、真 WebView2，窗口在 runner 自己的桌面上），安卓是带 KVM 的 x86_64 **模拟器**：写证据时照实写，不写成真机。模拟器没有 x86_64 的 FFmpegKit，要现造视频的测试在那里跑不了。

## 一键运行（全自动，仅模拟器）

集成测试的唯一入口是 `ci/integration-test.sh`：自动选/启一台模拟器（物理真机会被忽略），构建一次 debug APK，自动 provision 所有前置（AnkiDroid 安装+建 collection+授权、字典 zip 推 `/sdcard`），再遍历全部 `integration_test/*_test.dart` 目标逐个 `flutter drive`，最后打印分类 PASS/SKIP/FAIL 汇总（任一失败退出非零）。

```bash
bash ci/integration-test.sh                      # 起/选模拟器，构建，provision，跑全部目标
bash ci/integration-test.sh --skip-build         # 复用已构建的 app-debug.apk
bash ci/integration-test.sh --only=app_smoke,reader_pagination
bash ci/integration-test.sh --avd=fushi_gpu_test
```

每个目标的日志落在 `.codex-test/itest-logs/<target>.log`。

当前 `ci/integration-test.sh` 的静态 `ALL_TARGETS` 共 **20** 个目标：`anki_integration`、`app_smoke`、`comprehensive_imports`、`comprehensive_reader_lookup`、`comprehensive_settings`、`feature_flows`、`gamepad_navigation`、`home_keyboard`、`image_pause_detection`、`navigation_stability`、`popup_dictionary`、`reader_caret`、`reader_computer_use_flow`、`reader_dictionary`、`reader_keyboard`、`reader_pagination`、`reader_popup_caret`、`regression`、`settings_validation`、`user_path`。runner 不自动 glob，新增目标必须同时加入该列表。

书库依赖类测试（`reader_dictionary` / `reader_keyboard` / `reader_computer_use_flow` / `regression`）由 `integration_test/helpers/library_fixture.dart` 在测试内自带 fixture，全新安装也无需手动导入（fixture 细节见下方「测试素材」）。

### 默认 AVD 与四个已固化陷阱（安卓）

- **默认 AVD 不再硬编不存在的名字**：`ci/integration-test.sh` 只在没有模拟器在线时才需要 AVD；此时若未传 `--avd=` / `AVD=`，脚本优先启 GPU 验证过的 `fushi_gpu_test`（android-34，能真渲染 Flutter 像素），否则退回 `emulator -list-avds` 的第一台；都没有则明确报错要求先建 AVD 或传 `--avd=<name>`。旧文档里的 `hoshi_test_api35` 从不存在，已废弃。
- **代理二相性（build 带代理 / drive 不带代理）**：构建 APK 阶段（`flutter build apk`，下载 libmpv android jar、sqlite3 dll 等原生依赖）以及 AnkiDroid APK 下载可能依赖 `HTTPS_PROXY` / `HTTP_PROXY`；但 `flutter drive` 连的是本机 Dart VM service（`127.0.0.1:<port>`），把这个 localhost 连接走 HTTP 代理会被中途关闭（`HttpException: Connection closed`），导致**每个目标都失败**。脚本已在所有下载完成后、进入 `flutter drive` 目标循环前自动 `unset HTTPS_PROXY HTTP_PROXY`，无需手动处理。若你手动分阶段跑：**build 阶段带代理，`--skip-build` 跑 drive 阶段一律不带代理**。
- **AnkiDroid provisioning（仅 `anki_integration` 目标需要）**：AnkiDroid 22.4.3 在 API 34 全新安装后停在 `IntroductionActivity`，必须点一次「Get started」才会创建 `collection.anki2`——`monkey` 启动只会重复弹出该页而不会推进。`ci/lib/provision-ankidroid.sh` 会先 `am start` 该页并尝试焦点遍历 + Enter 无坐标推进，再校验 collection 是否落盘；若仍缺失会**大声报错并给出唯一手动步骤**（在模拟器里手点一次「Get started」后重跑），不会静默假装 provision 成功。
- **Android 16（API ≥ 36）镜像：SurfaceFlinger 每几秒 abort 一次，表现为「模拟器一直加载 + 最后弹崩溃报告框」**。guest 侧 `mapper.ranchu.so` 在 `GoldfishMapper::readFromHost()` 里断言 `!rcEnc->featureInfo()->hasReadColorBufferDma` 失败 → SurfaceFlinger 的 `RegionSamplingThread` SIGABRT → Launcher 抛 `Couldn't removeRegionSamplingListener` → system_server 重启，界面永远回到加载态；最终宿主 emulator 也 `abort()` 弹出 crash 对话框。**这不是宿主 GPU/驱动问题**：`-gpu host` / `swiftshader_indirect` / `-no-window`、emulator 36.5.11 与 37.1.11、android-36 与 android-36.1 全部一致复现，android-34 从不触发；`hw.gpu.enabled`、`-feature -GLDMA`、磁盘空间、僵尸进程均已排除。唯一触发者是手势导航条注册的 RegionSamplingListener，**切 3 按钮导航即根除**（实测：手势 8~14 次 abort/90s、`surfaceflinger` ETIME 00:01；3 按钮 0 次/90s、ETIME 稳定增长）。`ci/integration-test.sh` 已在 boot 后按 `ro.build.version.sdk >= 36` 自动执行，**但 `-wipe-data` 会清掉该 overlay 设置**，手动起模拟器时需自己补：`adb shell cmd overlay enable com.android.internal.systemui.navbar.threebutton && adb shell cmd overlay disable com.android.internal.systemui.navbar.gestural`。断言存在于 `system.img` 内的 `mapper.ranchu.so`，我们无法修补，等 Google 修好镜像后可删掉这段。
- **同一 bug 的副作用：API ≥ 36 上 `adb shell screencap` 永久失效**（它自己也走 `readFromHost`，返回 72 字节的 `Assertion failed: ...` 文本而不是 PNG）。模拟器截图取证改用宿主侧 `adb emu screenrecord screenshot <目录>`（会在该目录写出 `Screenshot_<ts>.png`）。注意 `PrintWindow` 抓 emulator 窗口只得到空白，因为画面是 OpenGL 直接渲染的。

## AnkiDroid 集成测试

AnkiDroid API（`AddContentApi` ContentProvider）的真实链路验证必须走 `ci/anki-integration-test.sh`，不要手动拼 `flutter drive`：

```bash
bash ci/anki-integration-test.sh              # 完整：装 AnkiDroid -> 建 collection -> 建 APK -> 授权安装 -> 跑测试
bash ci/anki-integration-test.sh --skip-build # 复用已构建的 app-debug.apk
```

脚本覆盖（对应 `integration_test/anki_integration_test.dart`）：`fetchConfiguration()` 返回真实 decks/note types、`isDuplicate()`、`mineEntry()` add-or-duplicate。

**为什么需要独立脚本（关键约束）：** AnkiDroid API 受 *dangerous* 权限 `com.ichi2.anki.permission.READ_WRITE_DATABASE` 管控，Android 只在用户点了 AnkiDroid 运行时弹窗「Allow」后才授予。Fushi 在运行时正确发起请求（`AnkiChannelHandler.java` 的 `ankiDroid.requestPermission(...)`），但自动化 `flutter drive` 每次全新安装且无法点系统弹窗，于是 fresh-install 一律返回 `AnkiFetchError`。脚本用 `adb install -g`（授予全部运行时权限 = 等价用户点 Allow）预装 APK，`flutter drive` 的 `-r` 重装会**保留**该授权，从而确定性复现已授权状态。这是测试夹具步骤，**不是**产品代码里的绕过。

`adb install -g` 不可省略：`flutter drive` 收尾会卸载 app，下一次运行是全新安装、无授权——所以每轮都要先 `-g` 预装。脚本已做幂等处理。`ci/anki-integration-test.sh` 的 provision 逻辑被 `ci/integration-test.sh` 经 `ci/lib/provision-ankidroid.sh` 复用。

## ADB 降级安装（不卸载）

Android 14+ 的 `adb install -d` 在 user build 真机上会被拒绝（`INSTALL_FAILED_VERSION_DOWNGRADE`）。用 `cmd package install` 替代：

```bash
adb push app.apk /data/local/tmp/downgrade.apk
adb shell "cmd package install -d -r /data/local/tmp/downgrade.apk"
```

| 方法 | Android 15 模拟器 | Android 16 真机 (user build) |
|------|-------------------|------------------------------|
| `adb install -r -d` | 成功 | 失败 |
| `pm install -r -d` | 成功 | 失败 |
| `cmd package install -d -r` | 成功 | 成功 |

注意：`pm uninstall -k`（保留数据卸载）后再装低版本同样会被 Android 16 拒绝，必须用 `cmd package install -d` 或完全卸载。

## SRS 换代：真实旧版本二进制实测

G7 / G8 / G11 的合并条件（用已发布的旧发行包打开封存文件 / 同步换代后的位置 / 还原新备份，必须拒绝且一个字节不变）用
`tool/srs_old_binary/`：下载并校验旧版本 Windows 包、在隔离数据根里经桌面控制通道驱动、输出逐字节对比报告。
版本集、隔离方式、各动作的驱动与判据、调用示例与已知发现见 [srs-old-binary-harness.md](srs-old-binary-harness.md)。

## DB 状态验证查询

```sql
SELECT name FROM dictionary_metadata;   -- 字典是否导入
SELECT title, author FROM epub_books;   -- EPUB 是否导入
SELECT COUNT(*) FROM audio_cues;        -- 字幕 cue 数量
SELECT COUNT(*) FROM preferences;       -- 偏好设置条数
SELECT name FROM profiles;              -- Profile 列表
```

## 测试素材

自动化集成测试**不依赖任何外部素材**：库依赖类测试（`reader_dictionary` / `reader_keyboard` / `reader_computer_use_flow` / `regression`）由 `integration_test/helpers/library_fixture.dart` 自带 fixture —— `seedReaderBook` 用 `EpubGenerator`+`EpubImporter` 程序化导入合成 EPUB，`seedDictionary` 导入 runner 推送的字典或生成最小测试字典。全新安装也能跑，无需准备任何文件。

需要用真实素材做手动/额外测试时（各人路径不同，不写死）：

- 把自己的 EPUB / 音频 / 字幕 / 字典(`.zip`) 放进仓库外的 `.codex-test/fixtures/<任意名>/`（`.codex-test/` 整体 gitignored，不入库），在脚本或测试里引用该路径；或直接在 app 内手动导入。
- 临时截图、UI XML、logcat 片段也放 `.codex-test/` 下，并在最终回复里给出具体路径。
- 推送到模拟器时用 ASCII 文件名（避免 Windows/adb 对 CJK 文件名抽风）；大文件推送后用 `adb shell ls -lh` 确认大小，不要只信 `adb push` 的一行输出。

## 手工验证与证据留存

- 真机/导入必须通过 DocumentsUI 选择测试文件，或用等价的已授权 `content://` URI；不要用 `file:///sdcard/...` 或 shell 拼出的未授权 `content://...` 冒充真实导入。
- 默认保留模拟器 app 数据；除非目标要求首启/空库/重复导入/迁移/损坏恢复，或用户明确要求干净导入，否则不要 `pm clear`。确实清数据时必须在回复中说明。
- 安装包测试先确认设备 ABI 和 APK variant：`x86_64` 模拟器装 `app-x86_64-release.apk`，arm64 真机装 `app-arm64-v8a-release.apk`。不要用本地源码状态代替已安装 APK 的行为。
- 阅读器/导入/播放/布局问题必须用真实模拟器或用户指定设备复测，并留下证据路径。每次安装包或阅读器手工测试至少记录：
  - APK 路径、`versionName`、`versionCode`、安装设备序列号和 ABI。
  - 测试数据来源路径，以及推送到设备后的路径和大小。
  - 关键截图（`.codex-test/<case>.png`）、UI hierarchy（`.codex-test/<case>.xml`）、logcat 证据路径。
- 对遮挡/布局类问题，除截图外还要记录边界数据：WebView bounds、正文节点 bounds、遮挡控件 bounds。
- 对导入类问题，logcat 至少筛 `fushi-import`、`BookImportDialog`、`EpubImporter`、`ReaderFushi`、`Renderer process`、`AndroidRuntime`、`Exception`、`Error`。
- 真机锁屏、权限弹窗、DocumentsUI 不可达、文件未显示等都当作测试阻塞明确说出来；不要把未测到的路径说成通过。
- 不要把「导入成功」和「阅读器渲染正确」混为一个结论；导入、打开、播放、布局验证要分开说。
