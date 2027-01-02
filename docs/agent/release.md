# 发布通道、版本号与默认分支

> [CLAUDE.md](../../CLAUDE.md) 的子文档，从 [build.md](build.md) 拆出。改发布 workflow、版本号、更新清单、签名或反馈回填时读。

## TODO-207 release channel invariants

客户端按 stable / beta / debug 三个通道过滤 GitHub Release。stable 只看正式 Latest；beta/debug 扫描最近 releases，但只接受 tag 形如 `v<version>-beta.<seq>` / `v<version>-debug.<seq>+<short-sha>` 且 `prerelease=true` 的 release。旧的 `debug-<sha>` tag 不可比较，客户端会忽略。

**数据库 schema 闸（2026-11-16）**：更新清单每个 asset 带 `dbSchemaVersion`（`tool/publish_update_manifest.sh` 从 `packages/fushi_core/lib/src/database/db_schema_version.dart` 的 `kFushiDbSchemaVersion` 抠出，`merge_update_manifest.py` 原样保留）。客户端选包时比本机 schema 低的 asset 一律跳过，不管发布序号 / 基版本怎么判——装上就是「库比程序新」、app 拒绝打开。所以调试版用户永远不会被推回 schema 更旧的正式版。schema 版本号只在那个常量里改；改写法要同步脚本里的 sed 正则（守卫 `fushi/test/utils/misc/update_checker_db_schema_guard_test.dart`）。

debug 通道发布的是 release-signed debug-channel APK：文件名保留 `-debug.apk` 供客户端过滤，APK 使用 release keystore、写入 `versionName=<version>-debug.<seq>` 和单调 `versionCode`（公式见下「版本号与 build number」），用于覆盖正式签名包并让同一平台后续 debug/beta/formal release 仍可比较。debug push 仍必须是 prerelease / non-Latest，绝不能创建或更新 formal / Latest。

**滚动 debug release（TODO-1049）**：debug 通道**不再**每次 push 新建一个 `v<version>-debug.<seq>+<short-sha>` GitHub Release——否则 debug 高频构建会在 Releases 列表无限堆积、淹没正式/beta 条目（用户明确诉求：调试版不该占 Release 位）。改为所有 debug 构建复用**同一个固定滚动 tag `debug-rolling`**（`steps.channel.outputs.publish_tag`），列表里 debug 永远只有 1 条。关键不变式：GitHub Release 的 git tag（`publish_tag=debug-rolling`）与「客户端版本比较用的版本化 tag」（`steps.channel.outputs.tag = v<version>-debug.<seq>+<short-sha>`）**解耦**——manifest `latest-debug.json` 的 `tag` 字段仍写版本化 tag（客户端据 `<seq>` 单调判断「有无更新」，逻辑零改动），而资产下载 URL 走 `releases/download/debug-rolling/<name>`（`publish_update_manifest.sh` 的 `DOWNLOAD_TAG`）。softprops 只 upsert 同名 asset、不删旧 commit 的 asset，故发布前有一步按当前 `versionName` token 清理滚动 release 上非本 seq 的陈旧资产（同 commit 的 Android+desktop 共享 seq、互不误删；新 commit 清旧 commit）。`release.yml` 里另有一步 GC 掉历史遗留的版本化 debug prerelease（tag 形如 `v...-debug.<seq>+`，不含滚动 tag），把列表收敛到单条。beta/formal 不受影响：其 release 就是版本化 tag 本身，`publish_tag == tag`。

**滚动 debug release 置顶（拍板台 RRYro9vSEU，2026-11-24）**：GitHub Releases 列表按 release 的 `created_at` 排，而它等于 **tag 所指提交的日期**（现算，不是建 release 的时间）。滚动 tag 原来一直指着 2026-08-10 的提交，调试版沉在第 40 条左右。两条发布 workflow 在 softprops 发布之后都跑 `tool/bump_rolling_release_tag.sh`：新造一个提交（tree 与父 = 默认分支尖端，日期为现在，提交信息带构建 sha），force 更新滚动 tag 指过去。只挪 tag、不删重建 release：release id、资产、`releases/download/<rolling tag>/<name>` 链接、更新清单全不动，没有窗口期，也不会删掉另一条 workflow 并行传的资产。不指向 develop 提交，是为了避开 GITHUB_TOKEN「目标提交相对默认分支改了 workflows」的限制。失败只 `::warning`（资产已发完），下一次发布自愈。守卫：`fushi/test/tools/bump_rolling_release_tag_script_test.dart`。

Android / Windows / macOS / iOS debug/beta workflow 必须使用跨 workflow 统一 release 序列（cross-workflow release sequence）：发布 workflow 都用完整历史 checkout 后的 `git rev-list --count HEAD` 生成 `<seq>`，不得用各自独立的 `github.run_number` / `GITHUB_RUN_NUMBER` 生成 tag、安装包版本或 Android `versionCode` 扩展位。Android `versionCode = versionCodeBase(1_000_000_000) + 100 × <seq> + abiOffset`（公式在 `fushi/android/app/build.gradle`，CI 只把 `<seq>` 当 `--build-number` 传入），不再用旧的 `PUBSPEC_BUILD × 1_000_000 + seq` build number——那个数会把 versionCode 顶到约 66 亿，溢出 int32 且超 Android 21 亿上限，beta/release 的 Android 包根本建不出来（TODO-414）。同一 commit / 同一语义版本的自动 debug 默认 tag 必须相同，合并到同一个 GitHub Release（single GitHub Release）。两条 workflow 的 concurrency 组**各自独立**（组名 = `fushi-release-<workflow 名>-<tag|sha>`；**push 事件按分支**：`fushi-release-<workflow 名>-<refs/heads/…>`，2026-09-30 起——同分支的 push 发布串行、正在跑的那轮跑完、排队中的旧 pending 被后来者顶掉，仍 `cancel-in-progress: false`，跳过的 commit 无害因为 debug 序号 = commit 数）：同一条 workflow 同 tag/sha 串行，两条 workflow 之间并行上传同一个 Release——GitHub 的 concurrency 组是仓库级的，2026-09-08 之前两条同名组，正式版 `release: published` 同时点燃两条时桌面/Apple 必须等 Android 整条跑完，且同组第二个 pending 会把第一个 pending 取消（2026-09-03 实测 cancelled + 0 job）。并行安全性依赖三处既有设计：rolling prune 只删本平台资产（TODO-1131）、softprops 建 release 撞车重取、`publish_update_manifest.sh` 的重取合并循环（TODO-781）；守卫 `fushi/test/build/release_workflow_concurrency_guard_test.dart`。客户端自装平台必须先按本平台 asset 过滤 release：Android 只接受匹配通道的 APK，Windows 只接受匹配通道的 `-windows-setup.exe`，macOS 只接受 `-macos-arm64.zip`（也认改名前的 `-macos.zip`）；如果远端只有错平台新版本，Android/Windows/macOS 返回无更新而不是打开 release 页。iOS 发布 no-codesign `.ipa` 只作为 GitHub 下载产物，不做应用内自动安装。Unsupported 平台仍可在没有本平台自装 asset 时打开 release 页。若手动 Android / desktop/Apple workflow 指定 `tag_name`，也应使用同一个 tag 合并到同一个 Release，由各平台客户端选择自己的 asset。

> Google Drive 同步的 OAuth 凭据已写死进源码默认值（`lib/src/sync/google_drive_auth.dart`），构建无需再传 `--dart-define`。如需换凭据，改该文件的 `defaultValue` 或自行加 `--dart-define` 覆盖。

## 默认分支（2026-11-25 起是 develop）

GitHub 默认分支是 `develop`（用户 2026-11-25 拍板：开发分支才是主分支，`main` 只当正式版快照，正式版发布后由 `release.yml` 自动从 develop 合进去，见下「快速发版」节的 main 同步）。在这之前默认分支是 `main`，它落后 develop 一个发布周期，于是 `schedule` / `workflow_run` / `pull_request_target`（只读默认分支上的 workflow 定义）都读到旧文件，留下过几处绕路，切换时一并收掉或改了注释：

- `build-multiplatform.yml` 的夜间整轮原本靠 `nightly-develop` 派发器转发到 develop，现在 `schedule` 直接在 develop 上整轮跑，派发器与 `nightly` 输入已删。
- 两条图表 workflow（`dev-activity.yml` / `star-history.yml`）的机器人提交改落 develop（`[skip ci]` + GITHUB_TOKEN，不触发任何构建），推送被拒时 rebase 重试；develop 历史里因此每天最多多两条 `chore(readme)` 提交。
- 滚动 debug release 的 `target_commitish` 与 `tool/bump_rolling_release_tag.sh` 挪 tag 用的「默认分支尖端」随之变成 develop 尖端，与构建产物同一条线。
- `native-cache-warm.yml` 的每日 schedule、其余只认默认分支定义的触发器自动改读 develop 上的定义。
- `cache-cleanup` / `supersede-develop-releases` / `feedback-link` / 设置目录发布当初为绕开默认分支而选的方案原样保留（各自注释已注明当初的理由已不成立，现方案仍可用）。

外部贡献者开 PR 默认指向 develop，不用再手动改 base。

## 发包门

用户 2026-12-30：合并不再强制 `gate`，「但是发包之前强制gate。也就是调试版测试版正式版的包推送之前」。

- **凭证**：提交上的 commit status `release-gate`=success。只有 `release.yml` 的 `mark-publishable` job 会写，且只在同一轮 Android 构建与 `tests`（analyze + 全量单测 + 各 package）都绿后写（单测分片可以由验过签名的自有机器结果代替，要主人提交公钥才启用，见 [ci.md](ci.md#发包全量的签名分片)）；红的、取消的、跳过的都不写，也没有手动开关。
- **谁要它**：Android（`publish-android` 直接要求 `tests` 成功）；桌面 / iOS / TestFlight（`release-desktop.yml` 的 `release-gate` job 跑 `tool/release_gate.py` 等同一提交的 `mark-publishable` 出结果，`testflight` 与 `publish` 都要它通过）；服务端（`tool/server_release_plan.py` 只挑带凭证、且到它为止最近一次 `server-gate.yml` 也绿的提交，缺记录不算绿，debug 取最新一个绿的、不往回退，显式指定通道而提交没过就拒绝）。
- **没过时**：push 的提交不编桌面包；手动触发的 beta / formal 直接红，并写明怎么补。修好 `develop`、新提交过门后自动恢复发包。
- **被顶掉的提交**：短时间内连续合并时，正在跑的那轮 `release.yml` 会跑完，还在排队的会被更新的 push 顶掉；被顶掉的提交没有凭证，也不编桌面包，由后面的提交发。
- **同一提交不重测**：已带凭证的提交再触发 `release.yml`（手动 formal / beta）时由 `tool/ci_reuse_pr_results.py` 直接复用，不再跑一遍全量，所以取消「跳测试」不会让发版变慢。没有凭证、但同一提交的另一轮 `release.yml` 测试已经跑绿的也直接认（2027-01-02）：调试版暂停时 push 那轮不编包，也就不写凭证，以前发测试版要把 9 片单测从头再跑一遍。
- **手动发的版红了马上停**（2027-01-02）：`tests (checks)`（静态检查）排第一个；红一片，其余的片立刻取消，`stop-release` job 在 run 页面写出哪条红，撤掉同一次发版的 `release-desktop.yml` 和本 run 还在编的安卓包（`tool/release_stop.py`）。这两个 run 记成「取消」，红的 job 仍是红的。push 的不停，要看全所有的红。凭证的规则没变。守卫：`release_gate_guard_test.dart`。
- 守卫：`fushi/test/build/release_gate_guard_test.dart`、`tool/release_gate_test.py`、`tool/server_release_plan_test.py`。

## 发包前的翻译

新文案除中文外先填英文，合并时不拦。发 beta / 正式版之前看一次还剩多少，剩得多就批量翻一轮：

1. 看条数：`release.yml` 的 `tests (checks)` 运行摘要里有每种语言的表；本地跑 `dart fushi/tool/i18n_untranslated.dart`。
2. 导出：`dart fushi/tool/i18n_untranslated.dart --export <目录>`，每种语言一份 `<语言>.json`（键 → 英文）。
3. 原地把值换成译文。占位符（`$name`、`${n}`）一个不能少；本来就该写成英文的（产品名、外来词）留着不动；这轮不翻的删掉那一行。
4. 导回：`--import <目录>`。留着英文的记进 `fushi/tool/i18n_same_as_english.json`，英文原文没变就不再算未翻译。
5. 浏览器扩展的弹窗文案从 app 译文派生，导回后同步：`node tools/browser-extension/scripts/sync-app-popup-strings.mjs`，再跑 `node tools/browser-extension/scripts/sync-mirrors.mjs`；漏了 CI 的 `browser-extension` 会红。

## 发布通道

默认 push 只发 debug 通道；beta/test 和 formal 都必须手动触发。任何 push 触发的 GitHub Release 都必须是 prerelease 且 `make_latest: false`，不得创建或更新 Latest/正式 release。

- debug（push 自动）：`develop` 与 `main` 的 push 走 `.github/workflows/release.yml` 发 Android debug GitHub prerelease，走 `.github/workflows/release-desktop.yml` 发 Windows debug installer、macOS app zip、iOS no-codesign IPA；后者由前者开跑时带起来（2027-01-01 起，见「发版速度与 main 同步」）。两个分支缺一不可：2026-09-03 摘掉过桌面的 `develop`，那批平台的调试包就停更了。Artifact 名称为 `fushi-debug-apk-${{ github.sha }}`，Actions artifact APK 文件名为 `fushi-<version>-<short-sha>-debug.apk`，保留 14 天；Android debug GitHub Release 使用 release-signed debug-channel APK，文件名为 `fushi-<version>-debug.<seq>-<short-sha>-debug.apk`；Windows debug GitHub Release 使用 Inno Setup installer，文件名为 `fushi-<version>-debug.<seq>-windows-setup.exe`；macOS 为 `fushi-<version>-debug.<seq>-macos-arm64.zip`（更新器只吃它），另出同名 `.dmg` 供手动下载安装（挂载后拖进 Applications；未签名的 ad-hoc 包在 dmg 里附 Gatekeeper 放行说明 `打开说明 How to open.txt`）；iOS 为 `fushi-<version>-debug.<seq>-ios.ipa`。Windows/macOS/iOS 都用同一个 `0.x.y-debug.<seq>` 作为 Flutter `--build-name`，保证安装后的 `PackageInfo.version` 能停止同一 debug release 的重复提示/自动安装。GitHub Release 的 git tag 固定为滚动的 `debug-rolling`（TODO-1049，见上「滚动 debug release」）；客户端版本比较用的版本化 tag 仍为 `v<version>-debug.<seq>+<short-sha>`（写进 manifest `tag` 字段）。同一 commit 的 Android/Windows/macOS/iOS 自动 debug 必须落到同一个 GitHub Release（即同一个 `debug-rolling` 滚动 release），且必须是 prerelease / non-Latest；各客户端必须按本平台资产后缀过滤，不能互相吃错平台资产，也不能等 beta/test 或 formal installer。
- beta/test（手动）：通过 `.github/workflows/release.yml` 或 `.github/workflows/release-desktop.yml` 的 `workflow_dispatch` 选择 `beta`，或手动发布一个勾选 prerelease 且非 Latest 的 GitHub Release。Android 默认 tag 为 `v<version>-beta.<seq>`，产物为三个 split ABI release APK `fushi-<version>-beta.<seq>-<abi>.apk`；Windows 产物为 `fushi-<version>-beta.<seq>-windows-setup.exe`；macOS 产物为 `fushi-<version>-beta.<seq>-macos-arm64.zip`；iOS 产物为 `fushi-<version>-beta.<seq>-ios.ipa`。**版本名对所有版本 tag 从 tag 派生**（BUG-1836）：beta 包此前用 pubspec 的裸 `<version>`，导致「运行中代码版本」这条更新落地判据在 beta 通道退化成常量。唯一例外是 iOS 的 `--build-name`——Apple 只接受至多三段非负整数的 `CFBundleShortVersionString`，故传剥掉预发布段的 `apple_build_version_name`；`--dart-define=FUSHI_BUILD_VERSION` 仍注入完整版本名。如需 Android、Windows、macOS、iOS 合并到同一 beta/test Release，两个手动 workflow 使用同一个 `tag_name`；未指定时，同一 commit 上两条 workflow 的默认 `<seq>` 相同，也会合并到同一 Release。
- formal（手动）：通过手动 GitHub Release 或 `workflow_dispatch` 选择 `formal`。默认 tag 为 `v<version>`；Android 产物为三个 split ABI release APK，Windows 产物为 installer，macOS 为 app zip，iOS 为 no-codesign IPA。formal 是唯一允许成为 Latest 的通道。**`workflow_dispatch` 的 formal / beta 构建完、过了发包门就直接发布**，不等人批准，见下「手动发版」。
- 禁止事项：不要把 push、debug tag、debug APK 或 beta/test workflow 接到 formal/Latest；不要让 push 上传正式 release APK 或发布 formal/Latest；不要把 beta/test 发布成 non-prerelease 或 Latest。

### 暂停调试版自动发布（2026-11-27）

用途：测试版放出去试用期间（例如「测试版测 1 天再发正式版」），让 debug 通道不再出包，免得 debug 通道的用户被新提交打断、runner 也让给 beta / formal。开关是**仓库变量** `FUSHI_PAUSE_DEBUG_RELEASE`，值为 `true`（GitHub 表达式比较不分大小写）时暂停，删掉或改成别的值即恢复，不用改代码、不用提交。

- **暂停**：`gh variable set FUSHI_PAUSE_DEBUG_RELEASE --body true --repo hajisensai/Fushi`
- **恢复**：`gh variable delete FUSHI_PAUSE_DEBUG_RELEASE --repo hajisensai/Fushi`（或 `--body false`）。恢复后不自动补发暂停期间的提交：下一次进 push 路径的提交照常出包（序号 = commit 数，跳号无害）；想立刻出一版就手动 dispatch `channel=debug`（变量删掉之后）。
- 只作用于 **debug 通道的两个入口**：push 事件（在两条 workflow 里只会解析成 debug）与 `workflow_dispatch channel=debug`（2026-11-28 补上：此前只挡 push，有人手动 dispatch debug 就把 debug.33039 推给了 debug 通道用户）。`workflow_dispatch` 的 beta / formal、`release: published` 事件一律不看这个变量，暂停期间照常发，包括它们的 TestFlight。暂停期间确实要出一版 debug，先删变量再 dispatch。
- `release.yml`：`build` 与 `publish-android` 两个 job 在 job 级 `if` 上跳过（Android 构建、debug pulse、滚动 debug 资产上传、更新清单全不跑，连 runner 都不占）。`host-test-libs` / `tests` 不受影响——它们是 develop 上唯一的 app 全量单测门；`publish-settings-catalog`（官网设置目录）跟着 `tests` 照跑，它不是调试版发布。
- `release-desktop.yml`：windows / macos / flatpak-baseapp / linux / ios / testflight / publish 每个 job 都在 job 级 `if` 上跳过（含 develop push 每次的 debug TestFlight 上传）；`publish` 带 `always()`，不会随 needs 跳过，所以它自己也判。
- 服务端 `hajisensai/fushi-server`：`release-server.yml` 的 plan step 把同名变量交给 `tool/server_release_plan.py`，暂停时 auto 不再挑「develop 新提交 → debug」，app 正式版 / beta 的服务端候选照常。注意可复用 workflow 的 `vars` 取的是**调用方**仓的变量，所以要连服务端 debug 一起停，得在 fushi-server 上另设同名变量（`--repo hajisensai/fushi-server`）；只在本仓设时服务端 debug 照发（它不进五端 app 的更新通道，不影响测试版试用）。
- 守卫：`fushi/test/build/release_debug_pause_guard_test.dart`（每处引用必须是 `!(vars.FUSHI_PAUSE_DEBUG_RELEASE == 'true' && (github.event_name == 'push' || github.event.inputs.channel == 'debug'))` 整体表达式、哪些 job 挡哪些不挡、服务端暂停判断排在 formal / beta 之后）、`tool/check_release_policy.ps1`（同一表达式与出现次数）、`tool/server_release_plan_test.py`。

### 更新清单的三个来源（BUG-6474）

客户端按这个顺序取 `latest-<channel>-fushi.json`：

1. GitHub 直连（`raw.githubusercontent.com`，`update-manifest` 分支）；
2. 官网 `https://fushi.moe/releases/v/update-manifest/<文件>?src=r2`；
3. 第三方 GitHub 镜像。

三路同时请求，前两路都失败才用第 3 路。前两路可信：可以自动安装，包哈希可当 Windows 提权凭据，包可以经镜像下载（按哈希校验）。第 3 路只提示有新版。官网那路不跟随跳转，转去别的主机就当没取到。GitHub 与官网前后脚都答时用 GitHub 的；只有官网答时可能比 GitHub 旧，效果只是晚一点看到新版，不会降级。「哪些来源可信」只写在 `update_checker_net.dart` 的 `UpdateOrigin`。

官网那份存在 R2 桶 `fushi-releases` 的 `releases/update-manifest/` 下，走官网 Worker 现成的版本化路由，不用改 Worker 就能取到。只有 `.github/workflows/publish-official-manifest.yml` 写它，规则在 `tool/publish_official_manifest.mjs`：

- **正式版**：`mirror-releases.yml` 把包镜像成功后，由它的最后一个 job 发。逐个确认清单里的包能从官网取到、大小一致，才换清单；超过 300 MB、本来就不镜像的包不等。镜像被跳过（如超出 8 GB 预算）时，官网继续给上一版清单。
- **beta / debug**：`publish_update_manifest.sh` 推完清单后 dispatch。这两个通道的包不在官网，客户端按 tag 形状知道，不会去官网下包，只从 GitHub 或镜像下。
- **不倒退**：每次都读分支最新提交，同一通道串行；官网现有的发布序号或签名时刻更新时不覆盖。读不到官网现状、签名对不上清单，都直接失败、留着旧清单。
- **撤回坏版本**：改完 `update-manifest` 分支后，再运行 `gh workflow run publish-official-manifest.yml -f channel=<stable|beta|debug> -f allow_rollback=true`。
- 用的是 `mirror-releases.yml` 已有的 `CLOUDFLARE_API_TOKEN` / `CLOUDFLARE_ACCOUNT_ID`，没有新 secret。

把测试版的包也镜像上去目前没做：一次 debug 发布六个包约 1.6 GB（2026-12-25 的清单），正式版留两版已占约 4 GB，免费额度 10 GB、预算线 8 GB。

### 更新清单签名（BUG-6456）

更新清单会经第三方 GitHub 镜像取回。配了签名私钥后，`tool/publish_update_manifest.sh` 在同一个提交里多写一份 `latest-<channel>-fushi.signed.json`（`tool/sign_update_manifest.py`，ECDSA P-256）：`payload` 是清单原始字节的 base64，`signedAt` 是签名时刻，`signature` 覆盖两者。未签名的 `latest-<channel>-fushi.json` 照常发，给没有内置公钥的旧客户端。

客户端公钥在 `packages/fushi_engine/lib/updates/update_manifest_signature.dart` 的 `kUpdateManifestPublicKeys`。2026-12-25 起内置主、备两把（列表为空 = 不验签，按上一节的来源定可信）。非空时三个来源一律要验签，GitHub 直连与官网也不例外：

- 只认签名清单，每个镜像候选各自验签；验签通过就是可信的，自动安装和经镜像下载包都恢复；各通道记住接受过的最新 `signedAt`（偏好 `update_manifest_signed_at`），更早的一律不收，镜像不能重放旧清单。新装的客户端没有记录，挡不住第一次就拿到旧清单，版本比较仍不会让它装回比自己旧的版本，但镜像能让它装上比自己新、却已被撤回或不是最新的版本。
- 官网同样只认 `.signed.json`，未签名的那份不看。
- 取不到签名清单时只回退**直连**的 GitHub API，不走镜像，也不走 302 跳转（拿不到哈希）。
- 没有公布 SHA-256 的包不提供安装。

启用步骤（顺序不能反，先有签名再有验签）：

```bash
# 1. 在自己的机器上（Git Bash / Linux / macOS）生成主用和备用两把私钥，离线备份，不要放进仓库
openssl ecparam -name prime256v1 -genkey -noout -out update-manifest.pem
openssl ecparam -name prime256v1 -genkey -noout -out update-manifest-spare.pem
# 2. 主用私钥存成仓库 secret
gh secret set UPDATE_MANIFEST_SIGNING_KEY < update-manifest.pem
# 3. 打印两把公钥，留到第 5 步
python3 tool/sign_update_manifest.py public-key update-manifest.pem
python3 tool/sign_update_manifest.py public-key update-manifest-spare.pem
```

4. 等 debug、beta、stable 各发过一次，确认 `update-manifest` 分支上三个 `latest-<channel>-fushi.signed.json` 都在。发正式版的那个提交必须已带签名脚本（`main` 要到正式版发布后才从 `develop` 同步），否则只更新未签名的那份。不想等正式版，就照下面「手工改清单」的命令给现有的 `latest-stable-fushi.json` 签一份提交上去，再运行 `gh workflow run publish-official-manifest.yml -f channel=stable` 放上官网。还没有签名清单的通道，新客户端只能靠直连 GitHub API 更新。
5. 把两把公钥加进 `kUpdateManifestPublicKeys`，随下一版发出。主用私钥丢了或泄露，把 secret 换成备用那把就行；两把都丢时，已装的客户端只能靠直连 GitHub API 更新。此后装了新版的客户端才受保护。

- **换钥匙**：先把新公钥加进列表（新旧并存）发一版，等用户升上来，再换 secret；等各通道的 `.signed.json` 都由新私钥签过，最后删旧公钥。secret 里的私钥不在这份列表里时，发布脚本直接报错。
- **启用后不能删 secret**：分支上已有 `.signed.json` 而私钥为空时发布会失败，否则验签的客户端会停在旧清单上而没人发现。
- **手工改清单（撤回坏版本）**：改完必须重签并一起提交，否则验签的客户端看不到；官网那份按上一节的命令另外更新：
  `UPDATE_MANIFEST_SIGNING_KEY="$(cat update-manifest.pem)" python3 tool/sign_update_manifest.py sign latest-stable-fushi.json`
  如果是用 `git revert` 把清单和 `.signed.json` 一起退回旧提交，先删掉 `.signed.json` 再签：内容相同的清单不会重签，而旧的签名时刻会被客户端当成重放拒收。

### 反馈修复的发布回填（2026-10-13）

应用内反馈的状态挂在**修复 commit** 上：`.github/workflows/feedback-link.yml` 只挂 push develop/main，由 `tool/feedback_link.mjs` 逐个 commit 解析 message，并用 `GITHUB_TOKEN` 查 `GET /repos/{repo}/commits/{sha}/pulls` 取关联 PR（只认已合并、base 是本分支的）解析其描述，把 `Feedback: <id>[, <id>…]` / `Feedback-NoApp: <id>…` 行（行首、不区分大小写）登记到反馈服务 `POST /v1/ci/feedback/fixed`（幂等：sha 与 scope 不变的重登记不重置发布记录）。commit message 里的 id 归该 commit，PR 描述里的 id 归该 PR 在这次 push 里最后一个 commit，同一 id 多次出现取 push 顺序最后的那个；main 上只处理 distinct 的 commit（正式版后 develop 同步进 main 不重登记）。不用 `pull_request_target`：它要在有 secret 的上下文里处理外部 PR，而合并本身就是 push。两条发布 workflow 在「Publish mirror update manifest」之后各有回填步骤（`release.yml` = android；`release-desktop.yml` 的 publish job 按本次真实存在的产物分别回填 windows / macos / ios），跑 `tool/feedback_mark_released.sh`：GET `pending?channel&platform` → 本地 `git cat-file -e` + `git merge-base --is-ancestor <fix> <github.sha>` → POST `released`，把「这个通道 / 平台的这个版本已包含修复」记下（`manifest_channel` 的 `formal` 映射成 `stable`）。发布回填仍是 `continue-on-error: true`，不影响发版。独立登记工作流遇到 GitHub 查询失败、提交列表不完整时在写入前失败；反馈服务请求失败、缺号或回包未逐项确认时标红并列出待核对的批次。排除故障并确认没有更新的修复覆盖同一反馈后，重跑原 push 的失败任务，同提交同范围的重试不会清空发布进度。若已有后续修复，只按实际合入证据单独补漏，不重放旧批次。需要仓库 **secret `FEEDBACK_CI_TOKEN`**（与反馈 Worker 的同名 secret 一致；未配置时两个脚本 `::notice` 后直接跳过）与可选的仓库 **variable `FEEDBACK_API_BASE`**（接口根，缺省 `https://rank.fushi.moe`）。守卫 `fushi/test/build/feedback_workflow_guard_test.dart`，脚本离线测试 `fushi/test/tools/feedback_{mark_released,link}_script_test.dart`。

合流时 GitHub 对提交可能只返回外层 PR。脚本另外从已关闭的 PR 核对同一合并提交、同一目标分支且头提交在本次推送里的已合并 PR，补读它们的描述（BUG-6366）。补查使用 GitHub API，不扫描反馈库。重跑旧版 workflow 仍使用旧脚本，历史合并需要按当时 PR 描述逐项核对。

### 仓库 BUG 同步进反馈（2026-11-27）

`docs/bugs/BUG-*.md` 里「① 未修复」的条目自动出现在应用内反馈（开发者处理台 `/dev` 与 App 开发者视图，列表项带 `repoBug`），不再靠 agent 手动 `fushi_cli feedback submit`。`.github/workflows/bug-feedback-sync.yml` 在 push develop（`docs/bugs/**` 变化）时跑 `tool/bug_feedback_sync.mjs`，做的是**对账**而不是追加，跑多少次结果都一样：

- 文件状态与 `tool/bug.dart statusIcons` 同一口径：有 ① 没勾 = open；勾了 `[x] ①` = fixed；没勾但「真实性」行有 ❌ = dropped；既无 ① 也无 ② = record。同号多个文件（develop 上还没 settle）的号整轮跳过。
- `GET /v1/ci/feedback/bugs` 拿服务端已同步的 `{bug, id, hash, status}`，本地算差异后 `POST /v1/ci/feedback/bugs`（每批 ≤ 25）：open 且服务端没有 → 新建（category bug、无反馈人、`origin {"source":"repo_bug"}`，标题 `BUG-NNNN · 标题`，正文是 BUG 文件全文 + 仓库链接，截到 8000 字）；open 且 `SHA-256(标题\n正文)` 变了 → 改文字（服务端那条是「已解决」的 = 回归，拉回 open、清修复记录、时间线记一笔；开发者手动 wont_fix / duplicate / closed 的只改文字不动状态）；服务端 open / in_progress 而文件 fixed → 走与 `/v1/ci/feedback/fixed` 同一份 `MARK_FIXED_SQL`，修复 commit 记本次 push 的 `github.sha`（scope app，发布回填照常跟进）；文件 dropped / record / 已删除或改号 → `closed`。
- 服务端：`services/leaderboard/src/feedback_repo_bugs.js` + 迁移 `0028_feedback_repo_bug.sql`（`repo_bug` 部分唯一索引保证一个号只有一条，INSERT … ON CONFLICT 原子 upsert）。不扣用户提交的 `feedback` 日预算，只扣 `write_rows`。
- 凭据沿用 secret `FEEDBACK_CI_TOKEN` 与 variable `FEEDBACK_API_BASE`；没配 token、或 Worker 还没部署带迁移 0028 的版本（接口 404）→ `::notice` 跳过；其他接口错误让这条 workflow 变红（不重试，下一次 push 重新对账）。
- 回填范围：仓库 variable `BUG_FEEDBACK_MIN_NUMBER`，只为号 ≥ 它的 BUG **新建**反馈（不设 = 全部未修复的都建），已建的照常更新 / 结案。首次上线：先手动部署 Worker（`leaderboard-worker-deploy.yml`，会先跑迁移 0028），再 `gh workflow run bug-feedback-sync.yml -f dry_run=true` 看 `PLAN` 行，确认后 `-f dry_run=false` 跑一次正式对账（之后每次 develop push 自动跑）。
- 归属（所有者 2026-11-27 拍板挂上）：仓库 variable `BUG_FEEDBACK_AS` = 开发者账户 id 或昵称，服务端按 `scripts/feedback.mjs --as` 同一口径解析（只认 `role='dev'`，查不到 / 昵称重名整批 400 `bad_account`），新建 / 改写的行 `account_id` 挂到该账户，App「我的反馈」里也看得到、能追加说明 / 结案；不设 = 不挂账户、只在开发者视图出现。不带 `as` 的改写不清已有归属。
- `bug-number-settle.yml` 推回的改号 / 重建索引提交带 `[skip ci]`，不触发本 workflow，改号由下一次 develop push 一并对账。
- 测试：`services/leaderboard/test/feedback_repo_bugs.test.js`（真迁移 + 真 Worker 路由端到端跑脚本：两次同步只一条、勾 ① 结案、改回重开、删除结案、撞号跳过、回填下限、分批）；守卫 `fushi/test/build/feedback_workflow_guard_test.dart`。

### 设置项目录自动同步到官网（2026-11-16）

官网 `fushi.moe/settings.md`、`/settings.json` 是给 AI 读的全量设置项目录（键、中英标题、位置、类型、可选值、范围、默认值），**不手工维护**：

- 导出器 `fushi/test/settings/settings_catalog_export_test.dart` 遍历 `fushi_cli config ls` 用的同一份设置索引（`buildSettingsIndex`，整棵 schema + 逃生口页面）。平时是普通单测（守「能走完整棵 schema、机密项不出值」）；设了 `FUSHI_SETTINGS_CATALOG_DIR` 才把 `settings-catalog.{json,md}` 写进那个目录。内容必须确定（不带时间戳 / commit）。
- **按出包平台各算一遍**（拍板台 pr3506，2026-11-21）：CI 在 Linux 上跑，而 Linux 不出包，所以导出器用 `debugHostPlatformOverride`（`fushi/lib/src/platform/host_platform.dart`）+ `debugDefaultTargetPlatformOverride` 按 Android / iOS / Windows / macOS 各建一个全新安装的 app 走一遍索引（文案取 Android 的中英两遍）。四个平台默认值一致的给 `default`，不一致的改给 `defaultByPlatform`（如 iOS 的挖矿片段格式 `mp4H264`、下载后端 `qbittorrent`）；只在部分平台显示的行给 `platforms`；顶层 `platforms` 列出算过的平台。字段是加法，`kSettingsCatalogSchema` 不变。前提是设置层读平台只经 `hostPlatform`：`lib/src/settings/`、`settings_index.dart`、`ctl_settings_body_*.dart` 与它们依赖的 `store_compliance.dart` / `DesktopLookupService.isDesktop` / `isDesktopSystemBallPlatform` 禁止直读 `Platform.isXxx`（`fushi/test/settings/settings_host_platform_guard_test.dart` 守），`PlatformServices` 的平台字段默认值与 `platform_utils.dart` 的平台判据也读它。读 `Platform.isXxx` 的其余代码（运行期能力判断）不受覆盖影响，若某个设置的默认值经它们间接算出，会在四个平台上都显示 CI 宿主的值——改成读 `hostPlatform` 即可。
- `release.yml` 的 `tests (checks)` 在每次 push 上跑它并传 artifact `settings-catalog`；同一 workflow 的 `publish-settings-catalog` job（`needs: tests` + `always()`，单测分片红不挡它，只有 run 被取消才不跑；job 级 `contents: write`，tests 仍只读）取本 run 的 artifact，由 `tool/publish_settings_catalog.sh` 推到 `update-manifest` 分支：develop → `settings-catalog-debug.*`，main → `settings-catalog-stable.*`。设置没变就不产生提交；与 `publish-android` 并发推同一分支时，脚本被拒后重取远端 tip、只在最新提交上重放这两个文件。没有 artifact 记 notice 后正常结束。
- **不用 `workflow_run`**：放在 `release.yml` 里同 run 发布链路最短。（当初还因为它只认默认分支上的定义，而默认分支曾是落后一个发布周期的 main；2026-11-25 起默认分支是 develop，见下文「默认分支」。）
- 官网仓（`hajisensai/fushi.moe`）的边缘 Worker `edge/src/settings-catalog.ts` 同域代理这两个文件（不带参数给 stable，没有就退回 debug；`?channel=debug` 指定），llms.txt 的「App reference」指向它。
- 加减设置项不需要做任何事；改了目录 JSON 的字段含义才要把导出器的 `kSettingsCatalogSchema` 与 Worker 的 `CATALOG_SCHEMA` 一起加一。接线（环境变量名 / artifact 名 / 发布 job 的触发条件与权限）由 `fushi/test/tools/settings_catalog_publish_script_test.dart` 守。

### Windows 安装器：原地升级与「数据存储位置」页

（历史备注：2.0 改名那一轮，formal 通道曾有「先发 Android 迁移桥包 `bridge-<version>-<abi>.apk`
再发本体」的 CI 硬门，让已出货的 Hibiki v1.2.0 先命中桥包。该硬门与 `bridge/*` 分支已随
2.7.0 正式版（资产表只有 `fushi-*`）一起退役；只剩
`fushi/test/utils/misc/formal_asset_naming_legacy_contract_test.dart` 继续钉住本体资产名
「产品族前缀 + ABI 全名」的命名契约，别再按桥包顺序发版。）

- 改名前的 Windows 老用户按 `-windows-setup.exe` 后缀直接拿
  `fushi-<version>-windows-setup.exe`，Inno `AppId` 未变 → 原地升级，数据由
  `legacy_support_dir_migration.dart` 自动搬迁。
- Windows 安装器的「数据存储位置」页（`fushi/windows/installer/fushi.iss`）**只在全新
  安装出现**。`IsFreshInstall` 是**三个**条件的 and：无卸载键、`%APPDATA%\Fushi\Fushi`
  不存在、`%APPDATA%\Hibiki\Hibiki` 也不存在（第三条兜改名前的老用户「卸载留数据后
  重装」——首启 `migrateLegacySupportDir` 会把旧名搬成新名并认出旧库，那台机器不该被
  再问一次）。用户的选择写进 `{app}\data_root.bootstrap`，app 首启在 `AppPaths.resolve()`
  之前由 `lib/src/storage/installer_data_root_bootstrap.dart` 一次性消费**后删除**。
  「消费」不等于「采纳」：app 侧还会独立否决安装器的选择——已有 `data_root` 偏好、平台
  support 根下已有主库、路径不是绝对路径、与安装目录相同或互相包含、目标下已有非空
  `documents`/`support` 子树，任何一条命中都只删文件不写偏好；**选中默认位置**
  （`<Documents>\Fushi`）同样**不写** pref，按全新安装的固定落点走。升级 / 保留数据重装 /
  静默自更新都不弹这页、不写这个文件；安装器是一次性写者，数据根的唯一真相源仍是 app 的
  `data_root` 偏好（要搬走走设置里的迁移）。
  改 iss 后本机可用 `ISCC.exe /DAppVersion=0.0.0 /DSourceDir=<任意含一个文件的目录>
  /DOutputDir=<临时目录> fushi.iss` 验编译，但**别运行**产物——同 AppId 会覆盖本机真实
  安装的卸载键。**CI 不编译这个 iss**：`build-multiplatform.yml` 的 `windows` 检查根本
  不碰它，真正跑 ISCC 的 `release-desktop.yml` 没有 `pull_request` 触发。所以 Pascal 侧
  的唯一门是源码守卫 `test/build/windows_installer_data_root_page_guard_test.dart`——
  它钉的是**效果**（整式比对、每条校验后必须 `Result := False;`、`if ... then Exit;`
  成对、跨语句顺序），改动 iss 后新增断言必须做变异实测再提交。

### 发版速度与 main 同步

手动发版不能跳测试（2026-12-30 删掉了 `skip_tests`，见上「发包门」）。已经过门、各平台包也编好的 `develop` 提交发得最快：测试直接复用，包直接转正（见「编一次，转正」），只剩签名、公证、打包；测试版还要编安卓另外两种 ABI，正式版连这个也不用。

- **原生库逐个复用**（2027-01-01）：桌面三个平台的发布包用到的 Rust 库打成一份存进原生库存储，里面记着每个库自己的源码键（`tool/native_release_store.py`）。改一个 crate 只重编那一个，其余照用；以前整组源码算一个名字，改一行就整组重编 8～10 分钟。只收本仓库 `release-desktop.yml` 在 `develop` 的提交上产出的那份（push 的，或手动发版的：`develop` 或 `ship-` 标签，标签指的提交必须在 `develop` 里），每个库用之前照样核对导出表。手动发版也往里存（2027-01-02 起）：调试版暂停时没有 push 会编桌面，只认 push 的那份就一直是空的，每个测试版都把整组 Rust 库和 Linux 的 torrent 重编一遍（Linux 20～27 分钟，macOS、Windows 7～14 分钟）。同一轮里 iOS 红了也不影响 Windows 的库被后面用。
- **桌面跟着 `release.yml` 走，但自己排队**（2027-01-01）：两条 workflow 以前各听各的 push、各排各的队，会落在不同提交上：桌面编完一小时却拿不到发包门，过了门的提交又没有桌面包。现在：
  - push 建出来的那条 `release-desktop.yml` run，第一次（`github.run_attempt` 为 1）每个 job 都跳过，几秒结束，不占机器。
  - 这个提交过了发包门，`release.yml` 的 `mark-publishable` 紧接着把那条 run 重跑一次，这次才编（`tool/release_desktop_start.py`）。所以桌面只编发得出去的提交，红的不占机器；代价是调试版的桌面包晚一轮测试的时间。手动发版不走这里：缺包照旧和测试并行现编。
  - 桌面 run 有自己的并发组：正在编的编完，排队的只留最新一个。`release.yml` 的组不含桌面，测试和安卓一完就轮到下一个提交。
  - 重跑沿用那次 push 的 event、`github.sha`、`github.ref`，所以调试通道、TestFlight 自动传、转正的来源核对都不用改。不用 `workflow_dispatch`：它只收分支或标签，事件也不再是 push。不用 `workflow_run`：它的 `github.sha` 和 run 的 `head_sha` 都是默认分支顶端，转正就没法靠 GitHub 的记录核对产物属于哪个提交。
  - 只动了测试、调度工具的 push 不编桌面，清单也在那个脚本里（以前是路径过滤）。比的是上一个桌面包真发出去了的提交以来的全部改动；编过但没过门的、还在编的、失败的都不算数，否则「改产品代码红了、下一个只修测试」会没有包。问不清楚就编。
  - 开不起来时 `mark-publishable` 变红，和别的 CI 红一样会被自动转交；门在它之前已经写好，不受影响。补救：在 `release.yml` 那轮点「Re-run failed jobs」。
  - 调试版暂停时走不到这里：`build` 跳过，`mark-publishable` 也跟着跳过。正好卡在暂停前后的，那条 run 空跑几秒，不红。恢复后第一个提交和暂停前最后发出去的桌面包比，暂停期间的改动都算进去。
  - `supersede-develop-releases.yml` 只撤 `release.yml` 的年轻旧轮，不撤桌面的：桌面开始编时门已经过了。
- **手动发版不被旧构建挤住**（2027-01-01）：正式 / 测试版有 job 一分钟还领不到机器时，`tool/ci_queue.mjs` 撤掉三种 run：更旧提交的 `develop` push 轮；同通道更旧提交、发包门已经红了的手动轮；发包门已经红了的那个提交的手动桌面轮（编出来也发不了）。机器够就一条都不撤。正在发布或传 TestFlight 的、已经排队等着发的、更新提交的、`release` 事件的、问不清楚的都不撤。它在主人的电脑上跑（`fushi-handoff release` 触发一分半后一次，之后每 10 分钟一次），不用托管机器，排队时照样有效。两条 workflow 的 `run-name` 给手动发版的那轮起名 `Release beta` / `Release formal`，它靠这个认通道。

- **正式版发布后，发的那个提交自动合进 main**（2026-09-08 起；2027-01-01 起合的是被发的提交，不是 `develop` 顶端）：`release.yml` 的 `publish-android` job（2026-10-17 前在 build job 里）在正式通道（`workflow_dispatch channel=formal` 或手动发非 prerelease 的 GitHub Release）写完更新清单后，在临时克隆里 `git merge --no-ff -X theirs <被发的提交>` 进 main 再推（提交信息沿用人工时代的 `Merge develop into main for <tag>`）。main 上只有两种提交——从 develop 合来的合并提交，和 2026-11-25 之前两条图表 workflow 的机器人提交（当时默认分支是 main，scheduled 只在默认分支跑，SVG 落 main；之后改落 develop），所以 main 永远不是 develop 的祖先、纯快进不可行；`-X theirs` 让图表 SVG 冲突取 develop 的，其它冲突（modify/delete）直接红、绝不 force-push。只在 `release.yml` 做一次（桌面 workflow 不做，两条并行时不会推两条合并提交）；GITHUB_TOKEN 的 push 不级联触发 main 的 push 构建。守卫 `fushi/test/build/release_workflow_main_sync_guard_test.dart`。
- 平台并行：Android（`release.yml`）与桌面（`release-desktop.yml`）是两条独立 workflow，concurrency 组名含各自 workflow 名，同一 tag 同时 dispatch / 同一 `release: published` 事件点燃即真并行（2026-09-08 起；此前两条同名组会串行、后到的 pending 还会取消先到的 pending）。Windows、macOS、iOS 并行构建，Linux 等待 `flatpak-baseapp`。`publish` 汇总各平台成功的构建结果。

### 发版顺序

2027-01-01 用户定的固定流程，每个版本都照做：

1. **准备发版**：这一版要的需求做完、合进 `develop`，版本号和更新公告就位。
2. **出测试版，同时暂停调试版**：`fushi-handoff release beta` 两件一起做（手动触发测试版的，自己设[暂停开关](#暂停调试版自动发布2026-11-27)）。调试版通道按发布序号取最新的包、也收测试版，所以暂停后调试版用户全都用上这个测试版；不暂停的话，下一次合并就把他们带走了。
3. **试用一段时间**：要修的照常合进 `develop`，再发一个测试版；调试版一直停着。触发成功之后测试才红、没发出来的，暂停不会自动撤：修好再发一个测试版，或不发了就 `release resume-debug`。
4. **用户说没问题，才发正式版**：`fushi-handoff release formal`。不自己判断试用够了。发的就是试用过的那个测试版的提交，各平台的包[直接转正](#编一次转正2027-01-01)，不重新编译；试用期间又合的改动不在里面，要带上就先再发一个测试版。
5. **用户确认正式版没问题，才恢复调试版**：`fushi-handoff release resume-debug`。正式版刚发出时不自动恢复。

正式版和它转正的那个测试版是同一提交、同一发布序号，更新检查按序号比，所以已经装了那个测试版的人不会收到正式版的更新提示，版本名也停在测试版；两个包内容相同。要不要改，在拍板台 `formal-over-same-beta`。

更新公告跟着提交走：发测试版时 `docs/release-notes/<版本>.md` 就得在那个提交里，缺了拒绝。之后在 `develop` 上又改了公告，正式版也拒绝，不拿旧公告发：再发一个测试版，或点名 `develop` 最新的提交（发的就是没试用过的）。

### 编一次，转正（2027-01-01）

同一提交的测试版、正式版、调试包只差一个版本名。所以发版时构建 job 先去取同一提交已经编好的包，换上版本名，再从签名开始照常走；取不到就照旧现编，不用选。平时每次合入不为发版多编、多存任何东西。

取谁的包，按顺序：

1. **正式版先取同一提交已经发布成功的测试版**：用户试用过的就是它；而且试用期间调试版停着，push 不编包，也只有它。
2. 再取那个提交进 `develop` 时编的调试包。测试版只有这一种，所以暂停期间发的第二个测试版是现编的。

| 平台 | 取自 | 换什么 | 之后照常做 |
|---|---|---|---|
| Windows | `desktop-artifacts-windows` 的安装器，静默装进临时目录还原出打包前的整个目录 | 随包标签、`version.json`、`fushi.exe` 的版本资源 | 签名、Inno 安装器、负载核对、装一遍回验 |
| macOS | `desktop-artifacts-macos` 的 zip | 随包标签、主 app 与小组件的 `Info.plist` | 去掉旧公证票，整包重新签名、公证、dmg |
| iOS | `desktop-artifacts-ios` 的未签名 IPA | 随包标签（`Info.plist` 是纯数字版本，与通道无关） | 无；TestFlight 上已有这个构建才转正，见下 |
| Linux | `desktop-artifacts-linux` 的 tar.gz | 顶层目录名、随包标签、`version.json` | Flatpak、容器镜像 |
| Android arm64 | 测试版或调试版的 APK | 随包标签、manifest 的版本名与版本号 | zipalign、同一把密钥重签 v1 + v2 + v3、签名与原生库核对 |
| Android armeabi-v7a、x86_64 | 测试版的 APK；调试版没有，所以发测试版时现编 | 同上 | 同上；少一个就不发安卓 |

- **随包标签** `fushi/assets/release/label.json`：仓库里是 `{}`，转正时写 `{"built": 烘进代码的名字, "released": 发布名}`。app 启动时读它（`build_version.dart`），只有 `built` 等于代码里烘的那个名字才采用；转正过的包再转正（调试包 → 测试版 → 正式版）时 `built` 不变、只换 `released`，所以更新只换了一半文件时仍报代码自己的版本（BUG-1786 / BUG-1836 的判据不变）。发布名、资产名、tag、清单字段、安卓版本号与现编的完全一样，更新比较和升级路径不受影响。
- **可信来源**（`tool/release_promote.py`）：只收本仓库、指定 workflow 文件、正是这个提交的 run，该平台的 job 必须成功，产物没过期且字节与 GitHub 记下的 sha256 一致。PR、fork、别的手动 run 的产物不收。发包门在发布 job 里，两条路都过，没有少检查。
  - 调试包：`develop` 的 push。
  - 测试版：`workflow_dispatch`，run 名是 `Release beta`，整条 run 和发布 job 都成功，ref 是 `develop` 或这个提交的 `ship-` 标签（别的分支有自己的缓存，编译可能用到）。run 名由 GitHub 按那个提交自己的 workflow 文件和 dispatch 的输入算出来，事后改不了；能触发 `workflow_dispatch` 的只有对本仓库有写权限的人。
- **TestFlight 一个构建号只收一次**，号就是提交序号。同一提交的任何一轮（测试版或 push）传过，正式版就不再签、不再传，TestFlight 上那个就是它，现编时也一样；都没传过，就现编并上传。
- **什么时候会现编**：该提交的包还没编好或红了、产物过期（测试版留 30 天，调试包 14 天）、缺符号、TestFlight 还没有这个构建、没有 Windows 证书、给了自定 `tag_name`（版本数字不同）。日志里有一条 `Compiling` 注明原因。
- **符号**：Windows 与安卓的符号随包一起取来，由原来的上传步骤按正式 / 测试版的 90 天重新存。iOS 的本来就存 90 天。
- **已知差别**：转正的安卓包里 `BuildConfig.VERSION_NAME` 仍是当初编译时的名字，只有漫画扩展拼 User-Agent 时用到。
- 守卫：`fushi/test/build/release_promote_wiring_guard_test.dart`（脚本认的 job 名、产物名与 workflow 一致）。

### 发哪个提交

看这次要发的改动合到了哪，不是 `develop` 顶端，也不是随便最新一个能发的（2027-01-01 用户）：

```
fushi-handoff release beta 6216 a1b2c3d4     # 必须包含的 PR / 提交，可以多个
fushi-handoff release beta                   # 测试版不点名：develop 顶端
fushi-handoff release formal                 # 正式版不点名：最新那个测试版的提交
```

正式版不点名，发的是最新那个还没转正的测试版的提交（安卓和桌面两条都发布成功才算，只成一半就拒绝，补完或点名），结果里列出那之后 `develop` 又合了哪些（不在里面）；没有这样的测试版才是 `develop` 顶端。`develop` 的版本号已经换了、或那个测试版不在 `develop` 上时不猜，拒绝并要求点名。

点名时取 `develop` 上包含它们全部、发包门没红的最早一个提交：包都能转正就直接转正，缺就现编。不为了更快往后跳，那样会顺带没要求的改动；后面若有一个已经过门、包也编好的，只在结果里列出它和它会多带的合并，要发它就撤掉这一轮、点名那个提交再触发。最多往后看 20 个提交。结果里写明选了哪个提交、比要求的多带了哪些合并（从同通道上一个版本算起）。PR 没合并、提交不在 `develop` 上、已经随同通道的某个版本发过、看过的全红，都拒绝并说明。

dispatch 只收分支或标签，run 里每次检出也按那个名字取，所以它在选中的提交上打一个 `ship-<sha 前 12 位>` 标签再触发，不能触发完就删。`tool/ci_queue.mjs sweep` 收它：标签没有未完的 run 满半小时就删，成功、失败、撤掉都一样；之后要重跑，重新触发一次即可（同一提交还是同一个标签）。代码见 `fushi/tool/cloud_release.dart`。

### 手动发版

**触发就是发版**（2027-01-01 用户：「为什么总要我审批，直接弄不就行了」，取代 2026-10-17 的审批门）：正式版和测试版构建完、过了[发包门](#发包门)就直接发给用户，没有人工批准这一步，也没有反悔的机会。所以只在用户当轮明说发哪个通道时才触发。代价是不能再提前构建好等一句话秒发；想先拿包试，用 `build_only=true`。

**结构**：两条发布 workflow 都拆成「构建 job」与「发布 job」，所有对外动作只在发布 job 里：

| workflow | 构建 job（只构建 / 签名 / 上传 run artifact） | 发布 job（等齐构建与发包门） |
|---|---|---|
| `release.yml` | `build` | `publish-android`：GitHub Release 上传 / 创建、滚动 debug 清理、更新清单、反馈回填、正式版 main 同步。通道解析结果经 build 的 job outputs 传过来，APK 取自 run artifact `fushi-<channel>-apk-<sha>` |
| `release-desktop.yml` | `windows` / `macos` / `ios` | `publish`（三平台 Release 资产 + 清单 + 回填）、`testflight`（取 `ios` 签好的 `ios-testflight-signed-ipa` artifact 后 `altool` 上传；该 artifact 刻意不叫 `desktop-artifacts-*`，App Store 签名包绝不进 Release） |

- 发布 job 的 `environment` 都是 `release-auto`（id `24572756532`），没有保护规则，不等人；部署记录纯展示。
- **手动发的正式 / 测试版，桌面四个平台（Windows、macOS、iOS、Linux）缺一个就整个 `publish` 不发**；修好后在 run 页面重跑失败的 job。push 的 debug 和 `release` 事件仍是哪个平台绿了就发哪个。Android 与 TestFlight 各自过了发包门就发，不等桌面其余平台。
- `build_only=true`：两条 workflow 的发布 job 都整个跳过。
- 正式 / 测试版的 run artifact 留 30 天，盖住 GitHub 允许重跑失败 job 的窗口（push 的 14 天；签名 IPA 1 天）。
- 守卫：`fushi/test/build/release_publish_gate_guard_test.dart`。

**流程**：

1. 准备好 `docs/release-notes/<版本>.md` 与 `fushi/pubspec.yaml` 版本号（公告在构建时就读进 job outputs，构建后改公告要重新 dispatch）。
2. 触发，在主人的电脑上（同一提交上两条一起 dispatch；要指定发哪些改动见[上一节](#发哪个提交)；不给 `tag_name` 时两条按同一 commit 算出同一个 `v<version>` / `v<version>-beta.<seq>`，落到同一个 Release）：

   ```bash
   cd fushi
   dart tool/release_start.dart beta      # 或 formal；后面可跟必须包含的 PR / 提交
   ```

   云端会话没有 Actions 写权限，用 `fushi-handoff release beta`（或 `formal`），由主人的电脑代触发，走的是同一段代码，见 [cloud-units.md](cloud-units.md#发版-release)。不要直接敲 `gh workflow run` 发 beta / formal：那样不会先查下面这一步。

   **发版前先过静态检查**（2027-01-02）：触发之前先要到这个提交的静态检查（analyze、独立包 analyze）和目录枚举型守卫的结论，没过就什么都不触发、也不暂停调试版，直接说哪条红。起因是 2027-01-01 两轮测试版等了约半小时才报红，一轮漏登记、一轮静态检查没过。
   - 先问 GitHub（`tool/release_static.py`）：已有凭证 `release-gate` 或 `release-static`、或同一内容的全量已跑绿，直接过；`release.yml` 的某个测试 / 构建 job 在这个提交的 push 那轮红过而没有哪轮绿过，直接拒绝（是机器的问题就重跑那个 job）。手动发的那轮只看静态检查红没红：别的片可能是偶发红，而那轮重跑不了（另一半已撤、`ship-` 标签会删），只能再叫一次发版，所以照下一条把守卫查一遍就放行。
   - 都没有才在自己的机器上跑（`dart tool/local_gate.dart --release-static=<提交>`，经调度器），红的守卫再按 GitHub 的跑法复跑一次，只在自家机器上红的不拦。绿了写提交状态 `release-static`，下次不重跑；它只省这一步，不能代替 `release-gate`。
   - 没查出来（没机器、跑到一半断了）也不触发，说明写「NOT KNOWN」，再叫一次即可。
   - 检查期间 `develop` 又合了别的，发的仍是查过的那个提交（打 `ship-` 标签触发）。
   - 代码与测试：`fushi/tool/test_flow/release_static.dart`、`fushi/test/tools/release_static_test.dart`、`fushi/test/tools/cloud_release_test.dart`。

3. 看两条 run 都绿、同一个 Release 里各平台的包都在。

### Apple 签名与 TestFlight

`release-desktop.yml` 的 `ios` / `macos` job 在仓库 secrets 齐全时额外做 Apple 签名，
完整清单、首次配置、证书轮换与排障见 [apple-signing.md](apple-signing.md)。这里只记
影响发布判断的三条：

- **Apple 凭据全部可选**。缺任何一项，对应链路整段跳过，未签名 IPA / ad-hoc macOS zip
  照常发布 —— fork 和无开发者账号的状态下发布链路完全不受影响。
- **TestFlight 上传两条路**：手动 `workflow_dispatch` 的 beta / formal 放行（输入
  `upload_testflight`，默认开；签名 IPA 在 `ios` job 里构建好，上传在独立的 `testflight` job，
  先过发包门，见上「手动发版」），debug 只在 `testflight_only=true` 时放行；**push 的 debug 通道
  每次都传**（先过上面的「发包门」；2026-11-02 用户拍板「改成每次 ci 自动推 tf，不用每次看」，取代 09-16 的「发布
  序列 % 3 == 0 才传」与 10-14 的「大合并后核序列、不整除手动补发」）。构建号 = 共享发布序列
  （commit 计数），沿 develop 每次 push 单调递增。只认 develop：`main` 的 push 不传（main 的 commit 数远低于 develop，序列落在已传号段下面，快进到已传过的 sha 时必撞号，见下条）。代价：每条 push 多一趟约 15 分钟签名构建，TestFlight 列表
  debug 构建变多（每个挂 90 天）。缺任一 Apple 密钥 push 门直接关（fork 照常绿）。被后续 push
  顶掉的 pending run 不传，由更新的那轮传。09-14 ~ 09-16 的定时通道 `testflight-debug.yml`
  已撤（两条节律并存会重复上传），守卫钉着不得回潮。
- **`testflight_only` 手动补传**仍保留（`gh workflow run release-desktop.yml --repo
  hajisensai/fushi --ref develop -f channel=debug -f testflight_only=true`）：只签 iOS、不发
  Release、走独立 concurrency 组。日常不需要；同一 sha 上 push 已传过时它必撞号（见下条）。
- **同一个 commit 不能重复传 TestFlight**（2026-10-22 实测）：build number 由
  `tool/release_sequence.sh`（commit 数 + 地板）算出、经 `--build-number` 直接喂给 iOS 构建，
  `pubspec.yaml` 的 `+build` 与 `workflow_dispatch` 输入都改不了它。所以在同一个 sha 上重跑
  `testflight_only` 必然算出同一个号，ASC 直接 409 `ENTITY_ERROR.ATTRIBUTE.INVALID.DUPLICATE`
  （`The bundle version must be higher than the previously uploaded version: '<seq>'`）：`ios`
  job 全绿、只有 `testflight` job 红，容易误判成签名或凭据问题。要真正再出一份新包，唯一前提是
  让序列涨一格（develop 多一个 commit），触发方式本身解决不了。纯为出包抬序列时优先落 docs 类
  改动——`docs/**` 不在本 workflow 的 push `paths` 里，不会顺带触发一轮全量构建，随后单独 dispatch
  `testflight_only` 只跑一轮 iOS。

- **GitHub Release 里的 `fushi-<版本>-ios.ipa` 仍是未签名包**，从 `flutter build ipa --release
  --no-codesign` 的归档直接打。老用户自签侧载的就是它，不能换成 App Store 签名包。TestFlight 的包由同一份
  归档签名导出（手动 beta/formal，或每次 develop debug push），不进 Release 资产，也不再编第二遍
  （见「iOS 包体积与崩溃符号」）。
- macOS 走 **Developer ID + 公证**，不进 Mac App Store：`Release.entitlements` 已刻意
  去沙盒以支持应用内自动更新替换 `/Applications/fushi.app`，商店强制沙盒，两者不可兼得。

### Android 崩溃 / ANR 的 Dart 符号（2026-11-21，BUG-4955）

- Android 上 gen_snapshot 不 strip，`fushi/build/app/intermediates/flutter/release/<abi>/app.so` 是带
  `.symtab` + `.debug_info` + `.debug_line` 的完整 ELF，AGP 打包时才 strip 成 APK 里的 `lib/<abi>/libapp.so`（build-id 不变）。
  `release.yml` 每次 `flutter build apk --release` 之后用 `fushi/tool/android_dart_symbols.sh stash <target-platform>`
  收这份 ELF（一台只编一个 ABI，符号产物名在 arm64 以外带 ABI 后缀），出包后 `verify` 核对每个 release APK
  的 libapp.so build-id 与收到的一致，按发布序号上传 artifact `android-dart-symbols-<序号>`（正式 / 测试版 90 天、
  debug 通道 14 天，`continue-on-error`、不进 Release 资产）。守卫 `fushi/test/build/android_dart_symbols_guard_test.dart`。
- **不用 `--split-debug-info`**：它连带 `--dwarf-stack-traces`，会把 app 内的 Dart 栈改成 DWARF 形式，诊断日志的
  `ui_activity_probe` 调用点归因（`who=` / `fcb=`）与反馈里的符号化栈全部退化。这里运行时零改动。
- **还原**：ANR / tombstone 栈里 `base.apk (offset …) (???) (BuildId: <id>)` 的帧就是 libapp.so，`pc` 是相对 libapp.so
  装载基址的偏移（Dart ELF 的 vaddr 从 0 起）。按报告的版本 / 构建号下载 artifact
  （`gh run download <run-id> -n android-dart-symbols-<序号>`），先 `readelf -n <abi>/app.so` 核对 Build ID 与报告一致，再
  `llvm-symbolizer --obj=arm64-v8a/app.so 0x05cbbc30 0x0249c48c …`（NDK 的 `toolchains/llvm/prebuilt/*/bin/` 里有）
  得到 Dart 函数名与 `文件:行`。

### Windows 卡死 / 崩溃 dump 的符号（2026-11-27，BUG-5568）

- Windows 上 gen_snapshot 默认 `--strip`，包里 `data/app.so` 只剩节头；app.so 由 Dart 自己的 ELF loader
  装进私有内存（不是 LoadLibrary），dump 的模块表里没有它，cdb 里 Dart 帧全是 ``0x0000021e`f3f2966f`` 裸地址。
- **出包另存调试信息**：`_build-windows.yml` 的 `flutter build windows --release` 带
  `--extra-gen-snapshot-options=--save-debugging-info=…/fushi/build/windows-dart-symbols/app.windows-x64.symbols`，
  出包后 `dart tool/windows_dump_symbolize.dart verify <app.so> <symbols>` 核对 build-id，按发布序号上传 artifact
  `windows-dart-symbols-<序号>`（debug 通道 14 天、其余 90 天，`continue-on-error`、不进 Release 资产）。
  包里的 app.so 与 app 内 Dart 栈格式都不变；**不用 `--split-debug-info`**（理由同 Android）。守卫
  `fushi/test/build/windows_dart_symbols_guard_test.dart`。
- **dump 自带基址**：runner（`fushi/windows/runner/dart_aot_image.h`）找到装载中的 app.so，把
  `dart_aot base=0x… span=0x… build_id=…` 写进每份 minidump（user stream `0x46555348`），hang dump 时
  `hang_watchdog.log` 也记一行。BUG-5568 之前的 dump 没有这条，基址要从活进程扫（见 BUG 文件）。
- **引擎符号**：`flutter_windows.dll`（含 Dart VM 与 GC）的 pdb 在补丁引擎 zip 里——
  `ci/patches/flutter-engine/<Flutter 版本>/artifacts.json` 的 `url`，解压取 `windows-x64-release/`。
  装了补丁引擎的包签过名，md5 与 zip 里的 dll 不同，但 pdb GUID 一致，cdb 能直接匹配。
- **还原**：装的版本号 `3.4.0-debug.<序号>`（`fushi.exe` 文件版本）→ `gh run download <run-id> -n windows-dart-symbols-<序号>`，然后
  `dart tool/windows_dump_symbolize.dart stack --dump hang-….dmp --dart-symbols app.windows-x64.symbols --engine-symbols <引擎 pdb 目录>`
  （`--threads main` 只看主线程；旧 dump 加 `--base 0x…`）。输出是 cdb 的栈，Dart 帧后面接
  `[dart] 函数 (文件:行)`（经 `flutter symbolize`）。
- **看门狗自己没跑也会记**：看门狗线程两圈之间隔了 ≥2 s（不含系统睡眠）就往 `hang_watchdog.log` 写
  `watchdog thread did not run for … ms (wall clock … ms)`——整个进程没被调度时其它判据全都量不到。
- **dump 取自进程快照**（`PssCaptureSnapshot`），不对活进程写：在自己进程里对活进程调 `MiniDumpWriteDump`
  会先挂起其余线程，再去等其中某个线程握着的堆锁，整个进程冻死、dump 0 字节。快照拍不出来就记 `(write failed)`。
- **同一时刻只有一个线程写 dump**（`dump_lock.h`；dbghelp 不许并发进入）：崩溃 dump 优先，看门狗遇到有人在写或进程正在
  崩溃就放弃这一份，也记 `(write failed)`；崩溃线程最多等 10 秒，等不到时 `crash_summary.log` 照写、`dump=<not written>`。

### iOS 包体积与崩溃符号（2026-11-15）

- **slang 不生成 flat map**（`fushi/slang.yaml` 的 `flat_map: false`，BUG-4640）：17 个
  `_flatMapFunction` 在 iOS 快照里占 15 MB，还会让 Windows gen_snapshot 爆栈（BUG-1589）。
  文案只走生成的 getter，`t['key']` 编译不过；守卫 `test/build/slang_flat_map_disabled_guard_test.dart`。
- **整个 release 只编一次 iOS**（2027-01-02）：`flutter build ipa --release --no-codesign` 出一份归档
  （`build/ios/archive/Runner.xcarchive`，不需要证书），侧载用的未签名 IPA 直接从它打包，App Store IPA 由
  `tool/ios_sign_archive.py` 给同一份归档补上证书签名再 `xcodebuild -exportArchive`。此前为了让 Xcode 顺手签名，
  同样的入口、版本号、dart-define 又整编一遍，发版每次多花 14～22 分钟。
  - 先打侧载包、后签名：签名会改归档，缺小组件描述文件时还会拿掉扩展，侧载包不受影响。
  - `exportArchive` 重签时 entitlement 取自归档里已有的签名，没签过就导出会**悄悄**丢掉推送、App Group、内存额度。
    所以先逐个 bundle 签好，导出后 `check-ipa` 把包里的 entitlement、描述文件与版本号读回来核对，不一致就红。
- **出包命令带 `--split-debug-info`、不 `--obfuscate`**（BUG-4655）：Dart 符号拆到 `build/ios/dart-symbols`，按
  发布序号上传 artifact `ios-dart-symbols-<序号>`（与 `ios-dsyms-<序号>` 同为 90 天；侧载包与 TestFlight 包是同一个
  二进制，各一份就够。2027-01-02 以前的构建分 `-unsigned-` / `-testflight-` 两份）。
  不混淆是因为仓里有 `runtimeType.toString()` 判断，混淆只多省 0.7 MB。
  代价：release 包里的 Dart 栈是 DWARF 形式（`*** *** ***` 头 + `#00 abs 0x… virt 0x… _kDartIsolateSnapshotInstructions+0x…`），
  诊断日志 / 反馈里看不到文件名行号；`ui_activity_probe` 的调用点归因在 iOS release 包上会退化成原始帧。
  **还原**：按报告里的构建号下载对应 artifact（`gh run download <run-id> -n ios-dart-symbols-<序号>`），把栈原文存成文件后
  `flutter symbolize -i stack.txt -d app.ios-arm64.symbols`。原生帧（`Runner+偏移`）照旧用 `ios-dsyms-*` 的 dSYM。
- **iOS 包里每个 Mach-O 都 `strip -x`**（`tool/ios_strip_local_symbols.sh`，BUG-4656）：只去本地符号，
  逐个比对 strip 前后的导出集合与 Runner 的 FFI 前缀计数，变了就让出包失败，之后再跑一遍 7 个
  `verify_abi.sh`。崩溃符号化靠 dSYM，不受影响。在归档上做一次，打包与签名都在它之后：archive 动作下 Runner 已按
  `STRIP_STYLE=non-global` 处理（实测再 strip 是空操作），但 CocoaPods 嵌的预编译 framework 原样进包（Harfbuzz、
  PDFium 等，strip 能省 9.8 MB）。
- **已知未修：dev_dependencies 插件的 framework 仍进 Release IPA**（integration_test 82 KB、
  flutter_native_splash 72 KB）。根因在 Flutter 3.47.6：release 构建只把它们从
  `GeneratedPluginRegistrant` 里滤掉（`flutter_tools/lib/src/flutter_plugins.dart:1410` 的 `releaseMode`
  过滤），而 `bin/podhelper.rb` 的 `flutter_install_plugin_pods`（:292）不看
  `.flutter-plugins-dependencies` 的 `dev_dependency` 标记，照样 `pod` 进所有配置。在 Podfile 里把它们
  限到 Debug / Profile 试过（Mac 实测 Pods-Runner-frameworks.sh 的 Release 段确实不再嵌入），但注册表只在
  跑 pub 的 `flutter build` 里按 release 重生成（`runner/flutter_command.dart:1982` 的
  `regeneratePlatformSpecificToolingIfApplicable`，`--no-pub` 时跳过）：`--no-pub` 的 release 构建或
  pub get 后直接用 Xcode archive，注册表仍 `@import flutter_native_splash`，编译直接
  `Module 'flutter_native_splash' not found`。为 150 KB 引入这个坑不划算，等 Flutter 的 podhelper
  自己按 `dev_dependency` 过滤。

## 版本号与 build number

Flutter 版本号以 `fushi/pubspec.yaml` 的 `version: X.Y.Z+build` 为准。准备 push 前先判断本轮改动是否影响用户可安装/可分发产物：

- **`+build`（build number）= 发布序号**：每次出包 / 发布单调 +1，**与语义版本是否变无关**——同一个 `X.Y.Z` 可连续 `+150`、`+151`…（实践即如此：多数发布只 +build、不动 `X.Y.Z`）。它仅做日志 / 可读版本标识，不进 Android `versionCode`。
- **语义版本 `X.Y.Z` 按里程碑升，不是每次发布都升**：
  - 一批功能完成 / 大模块 / 用户可见大改：升 minor 并重置 patch（如 `0.9.29` -> `0.10.0`）。
  - 一批修复 / 小功能阶段性收口：升 patch（如 `0.10.0` -> `0.10.1`）。
  - 单个零散 commit 通常**只 +build**；攒到一批 / 里程碑再升 `X.Y.Z`（届时 `+build` 也照常 +1）。
- Android `versionCode` 的单调递增由 CI 的 `git rev-list --count HEAD`（每个 commit +1）**加一次性地板**经 `--build-number` 喂给 `build.gradle` 的 `versionCodeBase + 100 × <seq> + abiOffset` 保证；`build.gradle` 还带 2.1e9 上限断言，越界即 fail-fast（TODO-414）。**不依赖 pubspec `+build`**。
- 纯文档、PM 元数据、不影响分发行为的 CI 维护不强制 bump；发布、安装包或运行行为变化应 bump。
- **序号算式收在 `tool/release_sequence.sh` 一个文件里**，六处 workflow 一律 `RELEASE_SEQUENCE=$(bash tool/release_sequence.sh)`，不得在 workflow 里写裸 `git rev-list --count HEAD` 赋值（守卫会红）。算式 = 提交计数 + `RELEASE_SEQUENCE_FLOOR`。
- **为什么有地板**：提交计数只在「历史只增不减」时单调，**重写历史会让它倒退**。2026-08-12 develop 被强推成重写后的历史，计数从 10546 掉到 9466，而已发布并装到用户机器上的最大序号是 10405。序号倒退会同时锁死三处单调比较——Android `versionCode`（系统安装器拒装）、app 内更新器的 `releaseSequence` 全序比较（永远提示已是最新）、`tool/merge_update_manifest.py` 的「Never downgrades the advertised top-level release」（新包写不进清单）。这三处都没错，错的是序号倒退，所以修在源头加地板，而不是去放宽任何一处守卫。2026-11-01 第二次重写（filter-repo 剪掉 54 个空提交）计数 20671 → 20619，已发布最大 22671，地板抬到 2200（20619 + 2200 = 22819）。
- **什么时候要再抬地板**：只有再次重写历史、且新的 `计数 + FLOOR` 不再高于「已发布过的最大序号」时。抬之前先去 GitHub Release 资产名里查真实的 `-debug.<seq>` / `-beta.<seq>` 最大值，别凭感觉加。守卫：`fushi/test/build/release_sequence_floor_guard_test.dart`。
- 发布 workflow 修改后必须运行 `tool/check_release_policy.ps1`（Windows：`powershell -NoProfile -ExecutionPolicy Bypass -File tool/check_release_policy.ps1`；GitHub Actions 用 `pwsh`）。该守卫会拒绝重新引入 workflow-local run number、缺失完整历史 checkout、缺失同 tag/commit 发布并发锁，或文档缺少 cross-workflow release sequence / single GitHub Release 规则。
