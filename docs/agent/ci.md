# CI：缓存、分层快门、检查纪律、路径门

> [CLAUDE.md](../../CLAUDE.md) 的子文档，从 [build.md](build.md) 拆出。改 `.github/` 下任何东西前读。发布链路见 [release.md](release.md)。

## CI 缓存配额（TODO-2721）

GitHub Actions 给每个仓库的缓存配额是**硬上限 10 GB**，超了就按 LRU 静默驱逐。
驱逐不是洁癖问题：桌面发布 run `30729229450` 变红的最后一环就是 vcpkg 缓存被驱逐
后冷编 + 拉外部镜像失败。2026-08-02 实测 `gh api
repos/hajisensai/Fushi/actions/cache/usage` = **10.65 GB / 14 条**，长期在驱逐。

三条铁律（守卫 `fushi/test/build/workflow_cache_quota_guard_test.dart`）：

1. **pub cache 只准存一份，由 `subosito/flutter-action@v2` 存。**
   它的 `cache: true` 不只缓存 Flutter SDK，还会额外挂一个
   `Cache pub dependencies` 步骤把 `~/.pub-cache`（Windows 是
   `%LOCALAPPDATA%\Pub\Cache`）存成
   `flutter-pub-<os>-<channel>-<ver>-<arch>-<pubspec.lock hash>`。
   workflow 里再挂 `actions/cache` 存同一个目录只是换个 key 名存第二遍：实测
   `flutter-pub-linux-…-3fa29c49` = 149,357,387 B 与
   `Linux-pubcache-3fa29c49` = 149,365,205 B，同一批字节，三平台白占 447 MB，
   每个作业还要多解压一次（6~32 s）。**不要再加 `Cache pub packages` 步骤。**
   代价说清楚：flutter-action 那条 pub 缓存**没有 `restore-keys`**（实测其
   `actions/cache@v5` 输入里只有 `key`），所以 `pubspec.lock` 一变就是全冷，
   `flutter pub get` 要重下约 150 MB；旧的 `<OS>-pubcache-` 前缀能给个部分命中。
   这是有意取舍：换来的是 447 MB 永久配额 + 每作业少一次解压，而 lockfile 变更
   本来就不频繁，且那时重新解析依赖并不亏。
2. **Gradle 缓存三处必须逐字相同，且缓存步骤排在改 `*.gradle` 的 sed 前面。**
   `hashFiles()` 算的是**当时磁盘上**的内容。`main.yml` / `release.yml` 原先在缓存
   步骤之前就 `sed -i` 删掉了 `build.gradle` / `settings.gradle` 里的 aliyun 镜像行，
   而 `build-multiplatform.yml` 的同名 sed 在缓存步骤之后 —— 于是同一份内容被存成
   两条 key：`Linux-gradle-6facc6ed…`(2,901,298,096 B) 与
   `Linux-gradle-5709404c…`(2,901,388,049 B)，差 89,953 B，白占 2.7 GB。
3. **Gradle 只缓存下载物，不缓存派生产物。**
   `~/.gradle/caches` 全量含 `<ver>/transforms`（解包 AAR / jetify / desugar 输出），
   本机实测 5,073.7 MB，是 `modules-2`(1,937.2 MB) 的 2.6 倍，而它能从 modules-2
   重算。只列 `~/.gradle/caches/modules-2` + `~/.gradle/caches/journal-1` +
   `~/.gradle/wrapper/dists`。key 前缀带 `-v2-` 是为了让 `restore-keys` 够不到旧的
   胖缓存（否则每次先白拉 2.7 GB）。

另外：GitHub 缓存**按 ref 分桶**，`refs/pull/<N>/merge` 与 `refs/heads/develop` 上
同 key 是两条独立记录。正常 PR run 会命中 base 分支的缓存不新存，但仓库一旦超配额、
develop 那条被驱逐，下一个 PR run 就 miss 并在自己的 PR 桶里存一份 —— 越紧越复制，
是正反馈。`.github/workflows/cache-cleanup.yml` 在 PR 关闭时立刻删掉该 PR 桶
（GitHub 自己要等 7 天无访问才回收），并把当前用量写进 step summary。

**2026-12-22 又瘦了一轮**（当时 10.4 GB / 28 条，常驻超额；fsrs 门的五格一夜之间全被挤掉，下一轮全部冷编）：

- **macOS 不缓存 Flutter SDK**（`setup-fushi-flutter`）：一条 2,022 MB。实测安装步骤命中 38～101 s（中位约 67 s），
  现下 90～119 s，没命中还要再花 28～62 s 回存。Linux 那条（1.6 GB）几十个 job 共用、命中约 25 s，留着；Windows 本来就不缓存。
- **develop 会存的，PR 一律只读**：`native-fsrs-gate` 的 rust-cache 带 `save-if`。
  新加缓存先看有没有 develop 生产方，有就照这样写。
- **每个只读缓存都要有 develop 上的写入者**（BUG-6904）：PR 只读得到自己的桶和 develop 的桶，写入者若只在
  pull_request 上跑，别的 PR 永远 miss，而步骤照样是绿的。守卫 `fushi/test/build/workflow_cache_develop_writer_guard_test.dart`
  把每个 `actions/cache/restore` 与带 `save-if` 的 rust-cache 展开成「平台 + path + key」，要求某个 develop push / schedule 会跑的
  workflow 写同一条；写入者不能只在被仓库变量关掉的 job 里（调试版暂停时的 `release.yml` build），存量两条列在守卫里只减不增。小件的写入者放 `actions-cache-warm.yml`：每次 develop push 加每小时一次，命中只是一次还原，被驱逐了就补回。
  PR 的 R8 校验要的 Android arm64 原生库也由它写（2027-01-02：调试版暂停后没人写，6 次抽样每次都从头编 9～15 分钟）；键认 NDK 与钉死的 Rust，不认镜像版本号。
- **RWKV 权重**（约 13 MB）一律先 `uses: ./.github/actions/rwkv-weights-cache` 再跑 `fetch_model.sh`：key 是 `fetch_model.sh` 的内容哈希，只有
  `actions-cache-warm.yml` 传 `seed: 'true'` 写缓存，其余只读。权重没有再分发许可，只能放 Actions 缓存，不许进 artifact / release / 仓库
  （`native/fushi_rwkv/UPSTREAM.md`「小模型权重的许可」）。
- 上限可以在仓库 Settings › Actions 里调大，超出 10 GB 的部分按占用计费，由所有者决定。先瘦身再调。
- 这个 10 GB 只管 GitHub。本机与 dist 节点的缓存不受它限制，留得更多：`tool/native_libs.ps1` 每个产物 16 棵源码树、
  测试 kernel seed 12 份、`heavy.dart` 绿结果 30 天；dist 节点空闲磁盘 ≥100 GB 时每个 checkout 留 8 / 12 / 6 份，
  不足时退回 3 / 6 / 3（`worker_cache.sh`）。

查用量与逐条明细：

```bash
gh api repos/hajisensai/Fushi/actions/cache/usage
gh api "repos/hajisensai/Fushi/actions/caches?per_page=100"   --jq '.actions_caches[] | "\(.size_in_bytes) \(.ref) \(.key)"' | sort -rn
```

删存量缓存前先确认没有 in-flight 的 run 在用它（`gh run list --status in_progress`）。

**Windows 原生产物不再走 actions/cache，走持久库**（`.github/actions/native-artifact-store`）。
2026-09-29 实测整个缓存约 1 小时换一轮（10.8 GB / 21 条，最老条目 68 分钟前创建；
一条 15:27 存下的 vcpkg 二进制缓存 15:52 就已被驱逐），于是 libtorrent（冷编 20~27 min）
在 37 次桌面发布里 miss 22 次、18 次 PR 门里 miss 15 次，galgame helper / Mihon runtime
大多也在 miss。现在 libtorrent / fushi_p2p DLL、galgame helper dist、Mihon runtime、
fushi-anki-sync 五样按「输入哈希 + runner 镜像 + 工具链钉版」命名，存成 workflow
artifact（不占缓存配额，develop/main 保留 30 天、PR 7 天），下次按名字取；只认本仓
develop/main 与手动发版（`ship-` 标签，提交须在 develop 里）产出的件（PR run 另外认同一 PR head 自己产出的件），并先核 SHA256SUMS。
取不到就照旧从源码编，所以它不会重演 TODO-416「跨 workflow artifact 过期即静默缺件」。
vcpkg 的两条 actions/cache 只在 libtorrent 持久库 miss 时才挂。
`release.yml` 的 Android `build` job 同样把 libtorrent `.so`（arm64-v8a）与 fushi_p2p
`.so`（arm64-v8a / armeabi-v7a / x86_64）存进这个库（名字另含实际 NDK 版本、镜像内 vcpkg
修订、Rust / cargo-ndk 钉版与 ABI 列表）：命中时跳过 vcpkg 缓存、Rust 工具链、rust-cache、
cargo-ndk 与两次交叉编（2026-09-30 实测合计约 13 min），恢复件与现编件过同一组产物校验
（`verify_torrent_abi.sh` + AArch64 + 16KB 对齐；`verify_abi.sh` 逐 ABI）。

同一个持久库也覆盖 macOS / iOS / Linux：fushi_p2p（macOS arm64 dylib、iOS device
staticlib、Linux .so）、fushi-anki-sync（macOS arm64 release / 各平台 PR 用的 debug）、
Linux 静态 torrent bridge。规则：

- **名字只有一种算法**：`.github/actions/native-store-names/names.sh`（已提交树的
  `git ls-tree` blob 哈希 + ImageOS/ImageVersion + fushi_p2p Rust 钉版 + job 的 CC/CXX）。
  所有生产方与消费方都 `uses: ./.github/actions/native-store-names`，不许在 workflow 里内联
  拼名字；fushi_p2p 的 Rust 工具链也从它的 `p2p_rust` 输出读。本地干跑：
  `bash .github/actions/native-store-names/names.sh linux`。构建开始读新目录时把它加进
  names.sh 的路径表。
- **每份 PR 门读的件在 develop 上都有生产方**：与发布同名的件（Windows 五样、macOS p2p、
  iOS p2p）由 `release-desktop.yml` 在 develop push 上存（要编桌面的提交才有）；PR 专用变体（三平台 anki-sync
  debug、Linux p2p / 静态 torrent bridge）由 `native-cache-warm.yml` 在 develop push（改到
  输入时，按平台只起需要的 runner）与每日 schedule（补 runner 镜像换代）上 restore → 未命中才
  编 → 跑与 PR 门同一套校验 → 存。build-multiplatform 在 develop 上只有夜间派发的整轮（见下节），
  不能指望它；没有这条的话每条新 PR 首跑都冷编。Linux 的三份件（p2p / 静态 torrent bridge /
  anki-sync debug）的消费方是 `linux-server` job（无头服务端 bundle），不是 Linux app。
- 命中时只跳工具链与编译，ABI 符号表 / FFI 真调用测试 / version 冒烟 / 签名核对照跑在还原出来的
  件上；save 只排在这些校验之后。
- 守卫 `fushi/test/build/native_store_names_single_source_guard_test.dart` 钉死以上几条（含
  「PR 门 restore 的每个件都有同 runner、同 CC/CXX 的 develop 生产方」）。

## 第三方 action 钉 SHA（2026-11-21，拍板 ci-pin-actions）

- `.github/` 下所有外部 `uses:` 一律写成 `owner/repo@<40 位 commit SHA> # <版本>`（`gh api repos/<owner>/<repo>/commits/<tag> --jq .sha` 取 SHA，注释写该提交对应的完整版本 tag）；tag / 分支可被上游强推改写，只有 SHA 不可变。本仓组合 action（`./.github/actions/*`）与 `docker://` 不在此列。守卫 `fushi/test/build/workflow_action_sha_pin_guard_test.dart`。
- 升级交给 `.github/dependabot.yml`（github-actions，覆盖 workflows 与组合 action，每周一合成一个 PR 提到 `develop`），SHA 与版本注释一起改。`dtolnay/rust-toolchain` 钉 master 的 SHA（注释 `# master`，工具链版本由 `toolchain:` 输入决定）并在 Dependabot 里 ignore，需要时手动换 master 最新 SHA。

## PR 主门分层：快门每推必跑，全量按需 / 合并后跑（2026-11-18）

**起因（实测）**：近 3 天 `main.yml`（Build Android APK）占全仓 runner 分钟的 59%，把并发槽顶满——Linux job 排队 p75 29 分钟、p90 56 分钟；一次 PR 运行真正干活约 50 分钟，墙钟中位数 102 分钟、p90 199 分钟，被后一次 push 取消而白烧 2394 分钟。近 7 天各会话为等 CI 纯空等约 27 小时（平均每次 67 分钟）。而 PR 上这份全量，`develop` 每次 push 的 `release.yml` 本来就再跑一遍。

**叠层 PR**（BUG-6000）：按仓库规则，整串完成后只把最上层 PR 的目标分支改回 `develop`。即使头提交没变，`main.yml` 也会在改目标分支时检查整串差异。仍指向上一层分支的 PR 不触发主门。普通 PR 开启、重开、推送照旧。只改标题或正文时，工作流跳过各任务，保留已有检查。

2026-12-15 调整了 PR 的执行顺序。静态分析和 Android 验证在 plan 后直接开始，主机测试库只在应用相关时编译，包测试独立并行。缓存命中时 plan 自己就把库备好、不再另排一个 `host-test-libs` job；2027-01-02 起 fork 的 PR 也这样（此前跳过，那一跳排队中位 34 分钟、最长 57 分钟，真正只跑 1 分钟），Linux 的缓存键改认编译器与 glibc 的版本，不认镜像版本号（镜像滚动更新那几天两个版本混着发，查的和存的会对不上）。快门按 pub 依赖图选中改动包及其直接、间接依赖方，再补跑其他包里读取跨包源码、目录或夹具的测试。共享测试辅助文件命中时跑该包全部测试，依赖图不完整时跑全部包。单改 native/*/tests/ 下的 .cpp 或 .rs 测试源码不再触发应用全量和 R8，原生工作流仍按原路径运行。Windows 金图默认不在进 develop 的 PR 上跑，由合并后的 push 全量比（见下「过期 run」一节的分档）。

- Linux 快门保留同一份选测清单，大批次像全量分片一样共享编译、单并发，小批次保留普通模式，最多 400 个文件一批。Windows 仍按命令行长度切批。R8 按事件里的 base 和 PR head 做三点差异，避免排队期间合成合并提交带入别的改动。
- 测试库只在 develop push 验证通过后保存到 Actions 缓存，按完整的登记表源码、编译配方、工具链和 runner 镜像精确匹配。PR 只恢复。未命中、缺文件或镜像信息不全时从源码编译。命中仍检查 ABI 和测试特性，不给发布包使用。

**现在的形态**（`main.yml` 的 `plan` job 决定，判据写在它的注释里）：

| 层 | 跑什么 | 什么时候 |
|---|---|---|
| 快门 | `build`：analyze + JS 测试（`packages/` 有改动时加包测试）；`affected-tests`：目录枚举守卫整批 + 点名改动文件的守卫（整条路径，或目录常量拼文件名）+ 直接 import 改动库的测试 + 改动的测试文件 | 进 `develop` 的 PR，每次 push |
| 全量 | `unit-tests` 16 片 + 独立包测试 + 按路径运行 R8 / JVM 校验 | 带 `full-ci` 标签；进 `main` 的 PR；手动 dispatch；改动清单取不到。改了原生 / 插件集合 / pubspec / `fushi/tool/` / workflow 自身的 PR 2026-12-31 起**不再**自动跑：它跑快门 + 全部包测试 + R8，日志标出「Beyond the fast gate」（本机门对这类 PR 和 fork PR 照旧跑全量） |
| 合并后 | `release.yml` 的 9 片单测 + analyze + 3 片包测试 | `develop` / `main` 每次 push（PR 上已在同一内容跑绿的部分除外） |

- **合并后不重跑 PR 已跑绿的内容（2026-12-22）**：`release.yml` 的 `suite-timings-pick` 跑 `tool/ci_reuse_pr_results.py`。
  合并提交的 tree 与 PR 头完全相同、PR 头不落后于 develop、且托管 `main.yml` 在那个头上真的跑绿了，就跳过对应部分：
  PR 跑过全量的跳过全部单测分片与包测试（`full`），静态检查跑绿的跳过 `checks` 里的 analyze / fushi_lints / 独立包 analyze（`analysis`）。
  近 45 次合并里约 25 次 tree 相同；全跳过时一次省约 3.5 小时 runner。任何一条查不到（API 出错、内容不同、快门 PR）都照跑。
  同一提交的另一轮 `release.yml` 跑绿的部分也认，手动发的测试版 / 正式版同样适用（2027-01-02；9 片单测必须出自同一轮，合起来才算）。
- **手动发版的快停**（2027-01-02）：`release.yml` 的 `tests` 只在手动发测试版 / 正式版时 `fail-fast`，红了再由 `stop-release` 撤掉其余构建；push 照旧跑完所有的片（[release.md](release.md#发包门)）。
- **要在某条分支上跑全量**：`gh workflow run main.yml --ref <分支>`（结果挂在同一个 head commit 上，PR 页看得到）；或先给 PR 打 `full-ci` 标签再 push（标签在 push 时读，打完标签不会自动重跑）。
- **快门不是完备的**：只经传递依赖受影响的测试它选不到。回放最近 80 个已合并 PR，按传递 import 闭包选会选中 1400～3000 个测试文件（import 图里有大环），等于全量，所以不做。这类回归在合并后的 `develop` 上由 `release.yml` 暴露，红了按根因修——这正是「批量合并不逐条等 PR CI，合完看 `develop` 尖端」那条规则本来的做法。
- 选测与本地预检 `fushi/tool/pre_push_check.dart` 是同一份实现：从选测里删一条规则，等于从 PR 门里删。CI 上放开了 hub 上限（本地默认跳过「被 40 个以上测试 import 的库」）。
- 回放最近 80 个已合并 PR：72 个会触发主门，其中 50 个走快门、22 个走全量（2026-12-31 前的口径，那 22 个现在也走快门）。
- 守卫：`fushi/test/build/pr_tiered_gate_guard_test.dart`（两层互斥、判不出来一律全量、全量 pattern 加 `apk_only` 盖住 R8 门、合并后的全量兜底还在）。
- **2026-12-22 收窄全量触发面**：近 32 小时 9 片单测占全仓 runner 分钟的 29%，45 次 PR 运行有 33 次判全量，其中 7 次只因为 `ci/ios_sdk.py`、`tool/feedback_link.mjs`、Kotlin 源码、耗时表这类进不了 `flutter_tester` 的文件。现在 Android 源码（`apk_only`）只拆出 Android job；根 `tool/`、`ci/` 的设备脚本、`fushi/tool/dist_test/`、`suite_timings.json`、原生目录的 `.md` 走快门。
  - **前提**：这些文件只会被应用测试当文本读，而选测能选中每一个点名它们的测试。`fushi/test/build/fast_gate_selection_premise_guard_test.dart` 对仓库里每个不判全量的文件核对这一点，漏一个就红；要再把别的路径移出全量，先让它绿。选测规则在 `fushi/tool/test_flow/app_test_selector.dart`：只写目录常量、文件名另外拼的守卫（`'$_dir/$name.java'`）按文件名命中，重名文件再要求引用了它的上级目录。
  - **仍有的缺口**：脚本 A 调用脚本 B、测试只点名 A 时，改 B 选不到这个测试（根 `tool/` 的改动由 `ci-config-gate.yml` 整批跑到，但它不是必过检查，只显示红、不拦合并；其余等合并后）。
  - 包测试会读 `fushi/android/`、`tool/`、`ci/`，这些路径改动时跑全部包测试；这条 `all_packages` 判据由本机门从同一行读取，托管判全量时本机门也跑全部包。
- **同日 `native-fsrs-gate.yml`**：编译只占 2～4 分钟，慢的是跑测试。CI 上 `tool/rust_test.sh` 用满核（原来 4 核只开 3 个进程）；linux-x86_64 只跑 `id_audit` 构建（独立 job），默认构建由另外三格覆盖；Windows 的临时目录换到工作盘；Android 只编 armeabi-v7a / x86_64，arm64 由 `main.yml`（合并后 `release.yml`）编，三处都监听 `.cargo/config.toml`。
- **iOS 发布只编一次**（2027-01-02）：编一份不签名的归档，先打侧载包，再签名导出 TestFlight 包。反过来拿签名归档改侧载包不行：签名会按描述文件删 entitlement、缺描述文件时拿掉小组件扩展，侧载用户会少功能（[release.md](release.md#ios-包体积与崩溃符号2026-11-15)）。
- **加分片（2026-12-30）**：瓶颈是测试步骤本身（全量 9 片时每片 20～27 分钟，准备约 2.5 分钟）。单测 9 → 16 片，快门 `affected-tests` 4 → 6 片；包测试按文件数把最大、第二大的包各放一台，其余一台（2027-01-01 起 `release.yml` 也这样分）。
- **一片编一次、几个进程一起跑（2027-01-01）**：见下一节。
- **全量单测与本机门分摊（2026-12-09）**：全量的第 i 片是一个工作单元，做完记成 PR 头提交上的 commit status `unit-tests/<i>-of-<n>`=success（描述带整个分区的 digest，换表 / 片数 / 测试树不混算）。`plan` 只读选一次耗时表（优先沿用最早的 `unit-tests/table`），各片按同一快照分区。第 0 片通过后若仍无记录才写入，和本机门并发时只共享同一 digest 的结果；分片开跑前查自己的单元，已绿（本机门跑过）就跳过准备与测试，自己跑绿了写 success。全量时 `unit-tests` 检出 PR 头提交（不是合并引用：status 挂在头提交上，本机门测的也是它），fork PR 照旧。全量时 `ci-required` 内的 `units-green` 步骤（无检出，只读状态，分片总数来自矩阵）按 status 核「每个单元对同一 digest 都是 success」，它红 `gate-status` 就不写 `gate`。两边都只写 success，红了归跑的一方。实现与纯函数：`fushi/tool/test_flow/unit_status.dart`、`fushi/tool/unit_status_ci.dart`；本机门一侧见 [rules-detail.md](rules-detail.md#合并走集成-pr)。
- **Claude 云端机器**：配好后默认替 GitHub 跑排着队的单测分片，由主人的电脑核对事件日志后写单元状态，托管分片随之跳过；手动跑全量只报告（[cloud-units.md](cloud-units.md)）。

### 一片编一次、几个进程一起跑（2027-01-01）

`--experimental-faster-testing` 把一批 suite 编成一个 dill，放进同一个 `flutter_tester`；里面所有 engine 共用一条 UI 线程，
所以一批只用得上 4 核里的 1 核多，起子进程、等网络的 suite 更只有两成。12-30 试过同时跑两批 `flutter test`，内存到 20～25 GB
撤掉了：每个 `flutter test` 编完都不关编译器，3～4 GB 一直占着，而且每批各编一次（4 批约 4 分钟）。

现在一片只有一个 `flutter test`：整片编一次（约 75 秒，峰值 4.4 GB），编译器退出，再同时起 4 个 `flutter_tester`，一个跑完就领
下一批。补丁是 `ci/patches/flutter-sdk` 的 0007，包装器参数 `--testers=4`，拆输出在 `fushi/tool/test_flow/test_groups.dart`。

- **实测**（4 核 16 GB 的云端机器，9 片里的第 3 片，7914 条用例，表上 22.8 分钟）：连编译 8.9 分钟，编完后 7.3 分钟，整机最高用到 11 GB。
- **每批最多 75 个文件是为了内存**：进程从约 1.1 GB 起，跑一个文件涨一点。每批 150 个时同一片最高用到 14.6 GB，只剩 1.5 GB，还慢 50 秒。
  调大前先量内存。
- **隔离没变**：每批仍是自己的进程，原生崩溃只丢一批，没跑完的批没有结论，按红算。
- **一批不许拖住整片**：预测时间超过「每个进程该跑的一半」的批再切开。以前起子进程的 suite 全在一批，最长的一批 9.9 分钟。
- **起浏览器的 suite 单独成批，一批占 2 个名额，最先跑**（`test_file_shards.dart` `SuiteLoad`）：4 核上逐批量过，一个测试进程平均
  用 1.0～1.3 核；68 个浏览器 suite 连浏览器平均 0.6 核，但有一成时间到 1.3 核，最长的几个全程如此。旁边再有 3 个测试进程就要 5 核，
  有 2 个正好 4 核。哪些算浏览器 suite 由源码判（`dist_plan.dart` `distSuiteLoad`，和派机器同一套能力判据），漏标的由
  `shard_browser_suites_guard_test.dart` 顺着驱动脚本和辅助库的 import 查出来。
- **浏览器驱动只有一个时限**（`tool/reader_pitch_headless/cdp_client.mjs`）：整个跑手进程的，由起它的测试给，默认 75 秒，到点说出在等
  哪条命令再退出。原来每条命令另有 30 秒，可一条 `Runtime.evaluate` 就是页面里那整段计算，机器一忙就被当成挂死（run 53103587807）。
  浏览器退出、连接断开、页面崩溃都立刻报错，不等时限。
- **片数仍是 9**：按当天的表，9 片最慢的一片 7.5 分钟，16 片也要 7.1 分钟，因为最长的一个 suite（`sched_session_queue_test.dart`）就是
  7.1 分钟，再加片没有用。仓库在个人账号下，同时能用的托管机有限（免费档 20 台），发包时还有各平台的包要编。
- **一个测试文件不超过 90 秒**（2027-01-02）：片再多，最慢的一片也不会比最长的那个文件短。先找它反复做了什么、改成只做一次，还超的
  再按主题分份（约定在 `fushi/tool/test_flow/suite_parts.dart`）：用例留在原文件的一个函数里，用一个枚举参数说跑哪一份，
  原文件的 `main` 是第一份，其余每份一个几行的 `<原名>_<份>_test.dart`，import 原文件、换一个枚举值。这样账本和注释里按文件名的引用
  大多不用动；`@TestOn`、`@Tags`、`kSchedCloudUnfit` 要每份都写。守卫 `suite_parts_guard_test.dart` 查每个枚举值都有文件跑、
  没有两份跑同一批、机器要求没漏写，也查入库耗时表里超过 90 秒又不止一条用例的文件；develop 每次全量更新耗时表时，新超的会在
  `suite-timings` 作业里打成 `::warning`。只有一条用例的文件拆不开，只能改它做的事。
- 在本机量之前先把主机测试库备齐：缺 `fushi_compute` 时有两条用例会一直等到 10 分钟超时，看上去像并行卡死。
- 事件日志按批整段写，所以 `flutter_test.jsonl` 里看不出先后交错；每个 suite 的耗时仍是它自己的。正在跑的批边跑边写
  `flutter_test.group-<n>.jsonl`，跑完并入；作业撞上时限时这几份还在，跟着 `unit-test-events-*` 一起上传。

**耗时表取最近 3 次绿的中位数**（`fushi/tool/test_flow/suite_timings.dart`）：原来一次测量直接盖掉旧值。有个 suite 挂死到超时，
表上成了 41 分钟，于是下一轮它独占一片、1 分钟跑完，另外 8 片各多背 3.5 分钟。现在有失败用例的、进程崩了没跑完的都不计入，单次偏慢也
不会改变分片。从没绿过的 suite 先记红的那次，第一次绿就替换；旧表里的值说不清绿红，同样处理（表里 `green` 一节只有绿的）。

**2027-01-01 的时间账**（改前是 run 53083306016，改后是按上面实测推算的，托管机 4 个进程同时跑满时可能更慢，等真实 run 核对）：

| 部分 | 改前 | 改后 |
|---|---|---|
| 单测最慢一片 | 39.6 分钟 | 约 12 分钟（准备 2.5 + 编译 1.5 + 测试 7.5） |
| 包测试 | 全绿时约 36 分钟（一台顺序跑） | 三台，最慢的约 16 分钟（`fushi_engine` 本身 12.5） |
| `checks` | 10.5 分钟 | 不变 |

`fushi_engine` 现在是最长的一台，4 核已经跑满，要再快只能把它按文件拆到两台。

调度器那几份随机模拟（`sched_urgent_*`）和连真 git 的测试没有改短：前者是实打实的计算、热点分散，后者等的是真进程，现在都和别的批
同时跑，不再各占一整段时间。

## 过期 run：谁撤、什么时候撤、怎么不饿死（2026-12-31）

**规则**：合并 PR 不等 CI，只有发包看 CI（`release-gate`）；所以 PR 上只留很快给出结论的检查，排队积压由我们自己管，不当成 GitHub 的事。

**起因（实测）**：约 290 个 run 在排队、只有几个在跑，领到机器要 40 分钟以上。其中约 96 个属于已合入的 PR，约 121 个是 develop 上已被取代的 push run（History guard / Feedback fix link / 两个清理 workflow 各约 28 个）。清理靠另一个 workflow 去做，它自己也在同一条队里等，永远轮不到。

**撤销发生在 GitHub 建 run 的那一刻，不占机器**：

- **PR 合入 / 关闭**：每条 PR workflow 都监听 `closed`。这个事件建的 run 进同一个并发组，把排队的、在跑的都取消；它自己全部 job 的条件都是假，直接以 skipped 结束。fork PR 一样有效（不需要写权限）。
  - 并发组**必须用 PR 编号**：`${{ github.event.pull_request.number || github.ref }}`。合入后的 `closed` 事件里 `github.ref` 是目标分支（develop），只写 `github.ref` 就撤不到自己的，还会撞进 develop 的组。
  - 撤不到的（忽略普通 cancel 的 `always()` job、有冲突时关掉的 PR 不发事件、fork PR 未合并关闭与缓存）由 `supersede-develop-releases.yml` 的第二步兜底：在 `develop` push、fork PR 关闭后 `cache-cleanup` 结束触发的 `workflow_run`（同仓跳过）以及每 30 分钟 `schedule` 上按现状扫没人要的 run 与缓存（绝不检出 fork 代码，也不用 `pull_request_target`）。同仓 PR 没合就关的仍由 `cache-cleanup.yml` 清。
- **develop 连续合入**：每条 push workflow 按分支成组、`cancel-in-progress: false`。排队的永远只有最新那次，中间的被取代。
- **逐次比较范围的检查也能归并**：`history-guard.yml`（密钥、正则账本）与 `feedback-link.yml` 原来比 `before..after`，丢一个 run 就漏一段，所以一直不敢归并。现在起点取「上一次跑完（成功或失败）的 run 的头提交」（`tool/push_range_base.py`），被取代的 push 都算进下一次的范围；取消 / 超时的不算跑完。查不到历史就让这一步失败，不猜。

**不饿死**：

- 普通 push workflow：占着组的那次不会被新 push 打断，必定跑到底；它结束时等着的就是当时最新的提交。任一提交最多等「正在跑的剩余时间 + 自己一轮」就有一个不旧于它的结果，与合入频率无关。
- **桌面发布轮跟着 `release.yml`**（2027-01-01）：push 建的那条 `release-desktop.yml` run 第一次全部跳过，这个提交过了发包门，`release.yml` 的 `mark-publishable` 才把它重跑起来编。桌面自己排队，不占 `release.yml` 的组，见 [release.md](release.md#发版速度与-main-同步)。
- 发布（`release.yml`；桌面那轮不撤）另有一条「很年轻的旧 run 让位给新提交」（开跑不足 8 分钟，`tool/cancel_superseded_runs.sh`）。只有这一条时，合入间隔一直短于 8 分钟就会一直取消下去。所以加了上限：距上一次真正跑完的 push run 超过 30 分钟就不再取消任何一条，之后占着组的那条跑到底。两次跑完之间最多是「30 分钟 + 一整轮（含它自己等机器）」。
- 发包门没变：只认 `release-gate`=success，被取代的提交没有这个状态，也就不发包。

**PR 上谁默认跑**（守卫 `workflow_queue_policy_guard_test.dart` 里的表，新增 PR workflow 不登记就红）：

| 档 | workflow | 说明 |
|---|---|---|
| 每条 PR | `main.yml`、`history-guard.yml`（历史 / 密钥 / dart 与 rust 格式合成一个 job）、`pr-merge-gate.yml`（名单内作者跳过，不占机器） | 只许 Linux 机器 |
| 改到自己的输入才跑 | `ci-config-gate` / `server-gate` / `server-docker` / `leaderboard-worker` / `rwkv-train` / `native-*-gate` | 不许写 `fushi/**`、`**.dart` 这种几乎每条 PR 都命中的路径 |
| `full-ci` 标签或进 `main` | `build-multiplatform`、`golden-tests`，以及 `main.yml` 的 16 片全量 | 合并后分别由 `release-desktop.yml`（只编 `release.yml` 轮到的提交，加夜间整轮）、自己的 develop push、`release.yml` 覆盖 |
| 关闭时 | `cache-cleanup` | 只管没合入就关掉的同仓 PR |

标签在推送时读，打完要再推一次或手动 dispatch。

**主人的电脑也看着这条队**：托管的清理 job 自己要排队，积压时轮不到。所以开发机每 10 分钟的巡检（`ci_red_watch.mjs --sweep`）用主人的登录跑 `node tool/ci_queue.mjs sweep`，与上面兜底的那一步是同一份判据：

- 撤：PR 已关的（含 fork 与已删 fork）；PR 推了新提交、且看得见新提交那条 run 的；`develop` 上非发版 workflow 被新提交取代的旧运行（尚无在跑的 run 时留最早和最新的、撤中间；已有在跑的 run 时撤排在后面的旧 `pending`、比最新在跑更旧的等待 run 与重叠的旧在跑 run）。发版 workflow（`release*.yml`）、最新提交、`main`、手动触发的、有人点了重跑的（`run_attempt` 大于 1）不碰（手动发版缺机器时另由 `staleReleases` 让路）。普通 cancel 停不下的，下一次强制。
- 看：还要的 run 等机器超过 40 分钟，登记成反馈「[调度体检] GitHub Actions 排队积压」，最久的一条降到 20 分钟以内自动结案。等自己并发组里前一条的（`pending`）不算。
- 现看：`node tool/ci_queue.mjs sweep --dry-run`。云端会话只能干跑，没有撤 run 的权限。电脑关着时只剩并发组和托管的兜底。

**改不了的**：GitHub 托管机的总并发由账号套餐定，也没有 run 之间的优先级；让发包和 develop 全量先拿到机器，只能靠少排别的。

## 哪些 job 由自己的机器代跑（2026-12-31）

每个 job 的归属写在一张表里：`fushi/tool/test_flow/ci_job_placement.dart`。新加的 job 没登记、拿着凭据却登记成自己跑、机器对不上，`ci_job_placement_guard_test.dart` 就红。

| 归属 | 哪些 | 为什么 |
|---|---|---|
| 自己的 Linux（云机、节点） | 单测分片、快门、包测试、analyze、守卫、`native-*-gate` 的 Linux / Android 检查、服务端检查、Linux 与 Android 的「能编过」 | 不用凭据，结果只看代码 |
| 主人的 Windows / Mac | 金图、RWKV 训练、MSVC 与缩略图测试、三平台的「能编过」、arm64 字幕对拍 | 同上，但要那个系统 |
| 只能托管 | 签名与安装包、发布 / 部署 / 推 develop、写反馈服务与 R2 | 密钥只在仓库的 secrets 里 |
| 只能托管 | 定本次跑什么、汇总、撤 run、写 Actions 缓存、核对谁能合并 | 说的就是这次 run 或 PR 本身，几秒的事 |
| 只能托管 | 服务端 Docker 镜像 | 要 Docker 守护进程 |

**协议**（与已有的单测分片相同，见 `unit_status.dart`）：自己的机器在同一个提交上跑绿，由主人电脑上受信的调度器核对原始日志后写一条 commit status；托管的那个 job 查到它就不再跑。只写 success，从不写红：红了、日志不全、主人电脑关着，托管那份照跑，检查不会少。

**边界**：

- 写代跑状态和 `release-gate`、撤 run、签名、发布的凭据，云端会话和跑任务的云机都拿不到。云机只交日志，由主人电脑核对（`cloud_credit.dart`）。
- fork 与名单外作者的代码不上主人的机器；不给仓库注册 self-hosted runner。
- PR 检查采信代跑状态时不认 `github-actions[bot]` 写的（PR 里的 workflow 能用它写状态）。发包流程一律不采信，只认托管 run 自己的结果，见下面二期。

**分期**（表里每行写着自己在哪一期）：

1. PR 的全量单测分片：已有。2026-12-31 起 PR 默认不跑全量，所以它现在只对带 `full-ci` 的 PR 起作用。
2. develop 全量（`release.yml` 的 `tests`）：现在最占机器的一项，也是发包门在等的。调度器盯 develop 最新提交，优先于 PR 的活；先跑绿的分片在 `suite-timings-pick` 定矩阵时就去掉，一台托管机都不占；定完矩阵才跑绿的不算，托管照跑。只追最新提交，换了提交不打断手上那轮（同「不饿死」）。
   信任根见下面「发包全量的签名分片」。两侧都已接好，公钥 2027-01-01 起在 `tool/release_shard_key.pub`，已启用。
3. PR 上的其余 Linux 检查，按 job 逐个接，不碰发包门。共用的东西只在被测提交的 workflow 里写一次，托管的 job 与主人电脑都读那一处。
   - 已接 `affected-tests`（6 片）、`package-tests`（3 组）、`browser-extension`（一份），三个 job 用同一份实现：主人这边 `fushi/tool/test_flow/shared_jobs.dart`（登记、摘要、哪些值得领）加 `local_gate.dart --assist-hosted` 里的一个领取循环，托管那边 `tool/ci_shard_reuse.py`。再接一个 job 只加登记和「怎么跑这一份」，不另抄协议。
   - 分成几份、按什么选测试写在 `main.yml` 顶上的 `env`。主人电脑领还在等机器的份，核对日志后写 `<job>/<i>-of-<n>`，描述里带摘要。托管那边查两次：`plan` 定矩阵时去掉已绿的份；等到机器后先查一次，绿了就此结束。`browser-extension` 不等 `plan`，只有后一次。
   - 摘要管的是「提交之外还有什么决定结果」：前两个是改动清单、分法与选测参数；`browser-extension` 检出的是合并结果而不是 PR 头，所以取它检出的每个文件及内容（稀疏检出清单也从 `main.yml` 读），base 上动过其中任何一个就对不上。
   - 包测试的分组与选包只有「Run package tests」那一步会算：主人电脑原样跑那段脚本，设了 `PACKAGE_LIST` 时它只列不测。
   - 照旧在 GitHub 跑：摘要对不上、查不到、脚本报错、旧提交、fork、PR 全量、状态是 GitHub Actions 自己写的；要跑 GPU 测试的 PR，`affected-tests` 整批留在托管。
   - 其余 Linux 检查还没接。
4. 主人的 Windows / Mac：同一套，条件是机器空闲。

### 发包全量的签名分片

发包门认的是「全量跑绿」。能写 commit status 的不止主人电脑，GitHub 又只记账号、不记机器，所以状态本身不算数，只当信封：里面的 Ed25519 签名验得过才算（拍板 `infra-release-assist-trust` = b）。

- **谁签**：只有主人电脑上的调度器，而且要亲自核对过原始日志：退出码 0、实际执行数、跑的就是这个提交的快照、这一片的每个 suite 都绿。红的、不确定的不签也不写。
- **什么时候领**：主人电脑上的调度器没有 PR 的份可跑、又有空位时，看 develop 最新一次 push 的 `release.yml`；只有定矩阵的 `suite-timings-pick` 还没开始才领（`local_gate.dart --assist-release`，逻辑在 `fushi/tool/test_flow/release_assist.dart`）。它一开始，签了也没用，正在跑的就停下。develop 上没有公钥，或公钥不是本机那把，连问都不问。
  - 所以平时省不到时间：push 之后约 16 秒 `suite-timings-pick` 就开始了，主人电脑来不及领，更来不及跑完一片。只有 GitHub 排队很久时
    才用得上。要它真的省时间，得让每一片开跑前各查一次自己的签名（像 PR 全量的 `unit_status_ci.dart`），这是另一项改动。
- **在哪跑**：只用主人自己的 Linux 机器，和主人写明了算数的云机（见下）。云机因此不算数时，调度器日志和 `dart tool/heavy.dart --status` 里会写一行 `cloud results are not signed for releases` 和原因，点名缺哪一项。一台能用的都没有时，不问 GitHub，也不建工作区。每个测试文件按 GitHub 的样子在 Linux 上跑一遍（`dist_test.dart --as-hosted`），跳过的测试也必须是 GitHub 自己跳过的；别人的机器、Windows 和 Mac 跑绿的不算，红过一次再绿的也不算。
- **云机要主人写明才算**：能写信箱的人就能伪造云机传回的日志，所以默认一台都不算。在 `cloud.local.json`、`codex.local.json` 里各写各的 `"boxIsMachinesOnly": true`，意思是主人担保：**能写这个 `box` 仓库的，只有这些云机和本机的调度器；没有任何写代码的云端会话能访问它**，包括自己把 `FUSHI_CLOUD_BOX` 设成它的会话。要信箱单独用一个私有仓库，除云机的定时任务外，不给别的云环境授权。做不到就别写；合用信箱的看下一条。
  - 没写、写 `false`、配置读不出来，都不算；写了但 `box` 与 `sessionBox` 是同一个信箱，也不算。没填 `sessionBox` 不代表没有会话用它。
  - 写了还要实测：信箱里有带会话位置名（`d<日期>x<8 位>`）的分支就不算，列不出分支也不算。领每一片之前查一次，跑完签名之前再查一次；签名前查出来的，云机跑的那片作废，主人自己的 Linux 机器跑的不受影响。
  - 实测只是兜底：会话分支 7 天后会被清理，会话也可能不留位置名就写别的分支，查不出来不等于没人写过。真正的依据是主人那句担保和仓库的访问权限。
- **合用信箱的云机要算，另写 `"signWithSessions": true`**（2027-01-01 主人拍板）：意思是「会话能写这个信箱、代码也跑在这批机器上，我仍认它们的日志」。写了就不看 `boxIsMachinesOnly`、`sessionBox` 和会话分支；两份配置各写各的，不写等于 `false`。代价是某个会话伪造日志或在机器上留下东西时，没过测试的提交也可能被签名。主人接受它，是因为会话本来就能不等 CI 合进 `develop`。日志核对一项不减。
- **签什么**：格式版本、仓库、提交 40 位 SHA、第几片 / 共几片、整套分片清单的 sha256、耗时表文件的 sha256。字节序列只在 `tool/release_shard_sign.mjs` 的 `messageOf` 定义一次，签与验共用，测试里有固定向量。改格式就换 `VERSION`。
- **怎么验**：`release.yml` 的 `suite-timings-pick` 定矩阵时，从 develop 检出验签代码和公钥（不读被测提交里的），自己重算清单与耗时表。develop 的分法和被测提交自己的分法必须一致，否则剩下的片可能漏掉测试。验过的片不进矩阵，其余片改用签名里那张耗时表。
- **照旧在 GitHub 跑**：没有公钥、读不到状态、缺字段、验不过、提交 / 片号 / 清单 / 耗时表对不上、表过期、哪一步超时。这些都不报错。包测试与 `checks` 从不去掉。
- `release-gate` 仍只由 `release.yml` 写；安装包签名和发布的密钥仍只在 GitHub；fork 与名单外作者的代码不上主人的机器。

**启用**（主人自己做；在会话、CI、云机里跑会被拒绝）：在主人电脑上另开一个终端，进主 checkout 根目录，跑 `node tool/release_shard_sign.mjs keygen`。它只打印一行 `ed25519 …`，那是公钥；私钥留在 `%LOCALAPPDATA%\fushi\release-shard-key.pem`（Linux / Mac 是 `~/.config/fushi/`），只有当前用户可读。把那一行存成 `tool/release_shard_key.pub`，单独开 PR 合进 develop 就启用了。

**换钥匙**（换电脑、怀疑泄露）：

1. 怀疑泄露时先停用：开 PR 删掉 `tool/release_shard_key.pub`，合入后全部回到 GitHub 跑。
2. 主人电脑上跑 `node tool/release_shard_sign.mjs keygen --replace`（换电脑就在新电脑上跑 `keygen`）。
3. 把新的一行公钥写进 `tool/release_shard_key.pub`，合进 develop。旧钥匙签过的立即都不算。

忘了公钥是哪一行：`node tool/release_shard_sign.mjs public`。

## 一个检查红了不吞别的检查，红了绝不发布（2026-12-02）

步骤不写状态函数是隐式 `success()`：前面任何一步红就跳过。PR #4776 的 `ci-config-gate.yml` guards job 里主机库构建先红，后面的 workflow 守卫被整步跳过，没登记进 pre-push 账本的新步骤带着红 CI 合进了 develop。规则对**全部 workflow 的全部 job 与 `.github/actions/*` 的 composite action** 一视同仁，发布流水线不豁免。**默认拒绝**：按名字 / 命令认「是不是检查」的表认不全（shellcheck、actionlint、新脚本），所以它不决定一步受不受管，只决定该怎么表态：

- **每步显式表态**：第一步之后的每一步，`if` 的顶层 `&&` 合取项里恰好一个状态函数。检查写 `${{ !cancelled() && steps.<它真正要的步骤>.outcome == 'success' && <选择条件> }}`；副作用 / 没有检查依赖它的准备步骤写 `${{ success() && <选择条件> }}`。状态函数放进 `||`、`!( )` 或写两个都红（`success() || always()` 就是 `always()`）。
- **被检查点名的步骤不挂 success()**：检查直接或间接点名的准备 / 构建步骤，只要前面还有它没声明依赖的检查，就不许挂 `success()`（显式也不行），改成 `!cancelled() && …` 并点名它真要的步骤（缓存命中时跳过的构建写成 `(steps.x_build.outcome == 'success' || steps.x_store.outputs.hit == 'true')`）。唯一的结构化放行：声明为 `publish` / `deploy` 的步骤（部署后冒烟要部署，部署要前面全部）。
- **副作用由步骤自己声明**：步骤自己的 `env:` 写 `FUSHI_CI_EFFECT: publish | deploy | sign | store | cache | notify | report | read | none`（job / workflow 级 env 不许写）。必须声明的：job 的 token 有写权限（没写 `permissions:` = 仓库默认 write）或持有能写的凭据的非检查步骤；composite action 的非检查步骤（它以调用方的权限运行）；用写类 action（`upload-artifact` / `cache/save` / `action-gh-release` / `deploy-pages` …）的步骤；调用了里面有副作用的 composite 的步骤（不能声明 `none`）；`always()` / `!cancelled()` 的非检查步骤。
  - **能写的凭据不许声明 `none`**：写类 secret（只读名单 `kCiReadOnlySecrets` 之外：打进包的 API key 与签名材料才算只读；`toJSON(secrets)`、`secrets[...]` 整包 / 动态下标也算），以及 job token 可写时的 job token。job token 不只看显式引用（`github.token` / `secrets.GITHUB_TOKEN`）：没写 `persist-credentials: false` 的 checkout 之后，每个 run 步骤、本仓 composite 调用、以及会执行调用方脚本的 action（名单上标 `runsCallerScript`，如 `android-emulator-runner`）都拿着它（token 留在 `.git/config`）；某一步把凭据（直接引用，或持有凭据的 env 变量）写进 `$GITHUB_ENV` / `$GITHUB_OUTPUT` / `git config` / `git remote add|set-url`，其后每一步都算持有它；调用不在免 token 名单 `kCiTokenFreeActions`（守卫里有快照，含 `runsCallerScript` 标记，加一个或改标记要过审查）里的非本仓 action 也算拿着它（`actions/github-script`、`action-gh-release`、`deploy-pages` 的 token 输入默认就是它）。持有它的非检查步骤按它能做的归类；只是「配没配这个 secret」的判断只拿布尔值（`HAS_X: ${{ secrets.X != '' }}`，不算持有）。所以 token 能写的 job 里 checkout 一律 `persist-credentials: false`，要推送的那一步自己拿 `GH_TOKEN: ${{ github.token }}` 拼 `https://x-access-token:…@github.com/<repo>.git` 推。
  - **最小权限**（规则 10）：token 能写的 job 至少有一个拿着 token 的 `publish` / `deploy` / `store` / `notify` / `report` 步骤，否则 `permissions:` 降到 `contents: read`（用 native-artifact-store 的再加 `actions: read`）。没写 `permissions:` 按仓库默认 write 算。
  - 分类：`publish` / `deploy` 对外发布 / 部署；`sign` 公证 / 签名（后面的检查点名它验证）；`store` 交给别的 job / 后续 run 消费的 artifact、入库、取消 / 清理这类写操作；`cache` 只给按输入寻址的缓存入库（`native-artifact-store mode: save` / `actions/cache/save`）；`notify` 对外通知；`report` 只在 `failure()` / 无条件跑、没有检查点名的报告（Debug pulse）；`read` 用写凭据只读（生成 SVG、读 R2 账本、算发布计划），必须真持有凭据。
  - `publish` / `deploy` / `sign` / `store` / `notify` 的 `if` 顶层必须有 `success()`（或只在 `failure()` 跑的回滚）。跑检查命令（`kCiCheckCommand`）的步骤不许声明 `none` 以外的副作用：检查和发布拆成两步。
  - **缓存入库不挂整 job 的 `success()`**：按输入寻址的缓存跟发布产物分开，紧挨着它存的东西放，`if` 写 `${{ !cancelled() && steps.<产出步骤>.outcome == 'success' && steps.<直接点名该产出的检查>.outcome == 'success' && <命中 / 受信 ref 条件> }}`；本 job 别处红了照样入库，下次复用。只要直接点名产出的检查排在它前面，不要求全部检查。产出步骤要看得出写了 `with.path`（path 读它的 outputs，或它的脚本 / 输入写出这个路径）；经构建脚本间接写出的，在入库步骤 env 里写 `FUSHI_CI_CACHE_PRODUCER: <id>`。交给发布 job 下载的 artifact 仍是 `store` + `success()`。
  - **失败也留一份**：发布 job 下载的 artifact（桌面四平台安装包、Android APK / release channel）只在全绿时上传；另有 `if: failure()`、声明 `none`、名字带 `failed-` 前缀与 `run_attempt` 的诊断上传，名字不匹配任何发布 job 的下载。
- **composite 里的 `success()` 只看 composite 自己的前序步骤**（actions/runner `SuccessFunction`：composite main 步骤读 `action_status`），挡不住调用方 job 里更早的红检查。所以 composite 不自己入库：`fetch-vendored-binaries` 只还原 / 取件（输出 `store-hit` / `store-name` / `store-path`），持久保存是调用方紧跟取件的一步 `native-artifact-store mode: save` + `FUSHI_CI_EFFECT: cache`，`if` 点名取件步骤。
- **`continue-on-error` 除字面量 `false` 外都算可能为真**（`${{ true }}`、表达式都算）。有副作用的 job 里检查不许 `continue-on-error`（除非本 job 每个副作用都点名它）；只报告、不挡路的步骤声明 `FUSHI_CI_ROLE: diagnostic` 并 `continue-on-error: true`，不算检查（Windows / Android Dart 符号核对）。**job 级 `continue-on-error`**：失败的 job 在下游看来 `needs.<job>.result == 'success'`（actions/runner#1161，维护者确认；runner 只解析该字段，结论由服务端套用），所以被发布 / 部署 job（传递）依赖的检查 job 不许写它。
- **声明棘轮**：`diagnostic` / `report` / `sign` / `read` 这几类「放行」声明在守卫里有快照（`kDeclaredRoleSnapshot`），新增一条要改快照、过审查。
- **检查不排在同 job 的副作用之后**：入库 / 上传 / 发布挪到本 job 全部检查之后；点名 `publish` / `deploy` / `sign` 步骤的事后验证（部署后冒烟、公证后 Gatekeeper 核对）除外。
- **job 级 `needs` 门控**：有副作用、job 级 `always()` / `!cancelled()` 的 job，每个 `needs` 都要在 `if` 里有一个顶层 `&&` 合取项，它的**每个** `||` 分支都含 `needs.<job>.result == 'success'`、旁边的项是上游 job 自身 `if` 某个顶层合取项取反的 `== 'skipped'`（证明是有意跳过，不是红了：手动 `skip_tests` 对 tests 的 `!(dispatch && skip_tests)`；调试版暂停时 publish-settings-catalog 对 build 的 `!!(<暂停表达式>)`），或点名上游上传步骤结果的 job output（`needs.<job>.outputs.<o> == '…'`，该 output 读 `steps.<上传>.outcome` 且上传是 `success()` 的 `store`）——上游 failure 时该合取项必为假。`needs.<job>.result !=` 一律禁止（`!= 'cancelled'` 在 failure 时为真）。按 artifact 门控的 job（`publish-settings-catalog`）显式点名上游上传步骤：`tests` job 输出 `settings_catalog`（上传成功才是 `uploaded`），发布 job `needs: [build, tests]` 并要求它等于 `uploaded`；桌面 `publish` 按平台分四次下载，每次下载各自 `needs.<平台>.result == 'success'`。
- **发布 / 部署 job 的结构规则**：有 `publish` / `deploy` 步骤的 job，要么（传递）needs 本 workflow 全部跑检查的 job，要么只消费 artifact（不 checkout、至少一次下载、下载到的都是 `success()` 后上传的 `store`）；两者都不是就红。现状：TestFlight 上传与 release-server 发布是只消费 artifact，其余全部 needs 全部检查 job。
- job 的最终红绿不变（任一步红 job 仍红）。`if` 里读的 `steps.<id>` 必须是本 job 前面真有的步骤。`!cancelled()` / `always()` / `success()` / `steps.<id>.outcome == 'success'` 只管 job 内先后，不算「选择条件」：pre-push 本机门与按 `if` 断言的守卫读 `CiStep.selection`，不逐字比 `if` 字面量。

判定器与规则 `fushi/tool/test_flow/ci_step_independence.dart`（`dart tool/test_flow/ci_step_independence.dart` 秒级列违规），守卫 `fushi/test/tools/ci_independent_checks_guard_test.dart`（含对真 workflow 的变异 M1–M11 与 N1–N18：不写 `if` 的未知检查、换名换脚本的发布、`||` 里的状态函数、composite 里藏副作用、发布 job 的 `continue-on-error` 检查、被点名的 `success()`、上传排到检查前、`needs.<job>.result !=` 与恒真分支、发布 job 删掉检查依赖、持凭据步骤声明 `none`、job 级 `continue-on-error`、检查命令声明副作用、缓存入库挂回 `success()`、下载去掉平台门控、checkout 留 token、凭据写进 `$GITHUB_ENV` 传给后面步骤、执行脚本的 action 拿 checkout 留下的 token、`!a || b` 冒充上游 `(a || b)` 的取反）。

## 平台构建入口与复用边界

修改构建步骤时，按平台去 `.github/workflows/_build-*.yml`。每个文件只有 `workflow_call` 和一个构建 job，同仓相对路径调用，PR 和发布均取当前提交。各入口负责触发、路径门、并发、权限和发布审批。

| 复用文件 | 验证入口（`mode = pr`） | 发布入口（`mode = release`） |
|---|---|---|
| `_build-android.yml` | `main.yml` 的 build，传 plan 决定的 packages 开关，保留 host-test-libs 依赖 | `release.yml` 的 build，回传 channel、publish_managed_release、publish_manifest |
| `_build-windows.yml`、`_build-macos.yml`、`_build-ios.yml` | `build-multiplatform.yml` 的同名平台 job，沿用 changes 路由，手动和夜间也走验证模式 | `release-desktop.yml` 的同名平台 job，ios 回传 testflight |
| `_build-linux.yml` | 无。linux-server 是独立服务端冒烟任务 | `release-desktop.yml` 的 linux 仍等待 flatpak-baseapp |

- mode 区分验证和出包。推送的 debug 通道也走 release 模式。通道、build_only 和 testflight_only 继续从入口事件读取，签名与产物上传按同一份策略决定。不要添加能绕开入口审批或关闭必需签名检查的独立开关。
- 验证入口只给读取权限，不传仓库密钥。Android PR 的 R8 构建用临时 keystore 加空密钥桩，验证 APK 不分发。**CI 覆盖面的变化（2026-12-12 复用构建起）**：此前同仓 PR 有正式签名时走签名版 R8 验证、并把真实密钥烘进包；现在 PR 上的 R8 / release 验证构建一律不用正式签名、不注入真实密钥，**签名与密钥注入只在 `mode = release`（`release.yml` / `release-desktop.yml` 出包）时验证**，签名 / 密钥注入相关的回归在合并后的 `develop` push 上才暴露。换来的是 PR 上不再暴露任何仓库 secret。正式出包只从各平台的调用点逐个传入所需密钥，不用 `secrets: inherit`。Android 模拟器综合自动化仍由 `build-multiplatform.yml` 单独手动触发。
- 每个平台构建自行完整检出，发布序列统一经 `tool/release_sequence.sh` 计算。四个桌面及 Apple 平台和 publish 共用 `.github/actions/resolve-desktop-channel`。发布资产、清单和 TestFlight 上传仍在原入口的受控 job 中。
- Windows、macOS 由 `setup-fushi-native` 按 `list --host-build` 备齐应用需要的库，Windows 按同一清单检查安装目录。Android 的 `android-native-libs` 在发布时构建三 ABI，在 PR 上只编 arm64，校验每个 .so 的 ELF 架构和导出符号。APK 逐个检查有 Flutter 引擎的 ABI，覆盖登记表中 Android 的全部 `required: always` 库，包括 CMake 构建的 `fushi_aacs`。
- Windows / macOS 的随包 Rust 库由 `setup-fushi-native` 一次构建，rust-cache 合成一个条目 `app-<平台>-<工具链>`（此前每个 crate 一个 `fushi-<crate>-<平台>`）。合入后每个平台第一次构建是冷启动（命中不了旧的逐 crate 条目，编一遍全部库），之后按新 key 复用；旧条目不再被读，按 GitHub 缓存的 7 天未访问规则自然淘汰。换 `rust-toolchain.toml` 的版本同样会冷启动一次。
- 这两条路径都用 `build-env --release`，随包库不带测试特性。恢复的 P2P 产物仍需通过检查。Windows 的每项 FFI 测试只在对应库就绪后运行，单个库失败时其余库仍继续构建，整个 job 保持失败。Android 出包开启 Cargo 缓存，PR 验证默认关闭。
- Windows / macOS 的 libtorrent、Mihon 和仅 Windows 使用的 galgame helper 由 `.github/actions/build-*` 还原、构建和核验。缓存只在工作流里保存，条件直接点名产出与验证步骤。新加输入别漏改入口 paths、changes 或 `main.yml` 的 `FUSHI_PATH_FILTER` 和快门判据。
- 本机先跑 actionlint、`tool/check_release_policy.ps1` 和 `fushi/tool/test_flow/ci_step_independence.dart`。真实签名、发布审批及分发结果以对应的受信 GitHub Actions 运行记录为准。

## PR 平台 job 的路径门（2026-09-30）

2026-12-31 起进 develop 的 PR 默认整条不跑，打了 `full-ci` 标签（或进 main）才走下面的路径门。

`build-multiplatform.yml` 在 `pull_request` 上先跑一个几秒的 `changes` job：拿 PR merge commit
与它的第一个父提交做 `git diff --name-only --no-renames`，按六组正则（`app_common` / `smoke` /
`windows_only` / `macos_only` / `ios_only` / `server_only`，定义与注释都在该 job 里）决定
`windows` / `macos` / `ios` / `linux-server` 开不开。依据是 upstream 09-20..09-30 的 232 条 PR：
只改 Dart / 文档的 153 条吃掉了平台 job 约 62% 的分钟数、零真拦截；仅有的 3 次真拦截（改
`fushi/windows/runner` 的 MSVC / LNK 错误、新增 `native/fushi_p2p` 那条 PR 的 macOS + iOS 链接错误）
全在改原生 / 平台代码的 PR 上。按 09-20 以来 241 条已合并 PR 回放这套路由：Windows 43 次、
macOS 32 次、iOS 25 次、linux-server 95 次（此前每个 job 都是 237 次）。

- **push（main）与手动 `workflow_dispatch` 行为不变**：整轮全开。Android appSmoke 仍只在人手动
  dispatch 时跑。
- **兜底**：① 编译 / 链接——`release-desktop.yml` 在 `release.yml` 轮到的每个 develop 提交上做（只改测试的除外，排队时只留最新的） Windows / macOS / iOS
  的 release 构建，被路径门跳过的「只改 Dart 的 PR」合进 develop 后照样被编一遍；② appSmoke、
  debug 配置构建与 FFI 真调用测试只在 build-multiplatform 里——它的 `schedule` 每晚（UTC 18:41）
  在默认分支 develop 上整轮跑一次（Android appSmoke 除外，仍只在手动 dispatch 时跑）。2026-11-25
  默认分支改成 develop 之前，定时任务只能跑在落后的 main 上，靠一个 `nightly-develop` 派发器
  转发到 develop，现已删除。
- 改某个平台 job 让它多读一个目录 / 脚本时，同步把它加进对应正则。守卫
  `fushi/test/build/multiplatform_pr_gating_guard_test.dart` 对账「job 正文里调用到的
  `native/` `packages/` `tool/` `tools/` `ci/` `third_party/` `.github/` 路径都被该 job 的路由覆盖」，
  并按样例路径回放路由；它也钉死 Linux app 构建不回来、服务端随包冒烟留在 `linux-server`。
- `fushi/pubspec.yaml` 故意不在路由里：原生插件的增删一定改 `pubspec.lock`；09-20 以来单改它的
  5 条 PR 全是 `+build`、资产目录与纯 Dart 依赖。
- fushidicts 的 gcc-14 ctest 原挂在 Linux app job 上，已搬到 `native-fushidicts-gate.yml` 的
  `ctest-gcc`（与 `ctest-msvc` 并列），只在 `native/fushidicts/**` 或它读的
  `fushi/assets/transforms/**` 变化时跑。
