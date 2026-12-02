# 分级快车道：加功能 / 修 bug / 合并的提速流程

目标：单功能或单 bug 从 ~30 分钟压到 **~10–15 分钟**。手段只有三个——**消灭空等、按难度分工、验证按爆炸半径分级**。本文件是 [CLAUDE.md](../../CLAUDE.md) 「多使用子代理」和「验证」条目的展开，不改变真机验收、发布通道、提交纪律等硬规则。

## 现状 30 分钟花在哪（耗时解剖）

| 阶段 | 现状耗时 | 浪费点 |
|---|---|---|
| worktree + full bootstrap | 3–5 min 串行阻塞 | 根因分析根本不需要 `.dart_tool`，却在干等 pub get |
| 定位 / 根因分析 | 5–10 min 串行 | 多个独立疑点逐个查 |
| 实现 | 5–10 min | 机械面（样板/测试/多文件同构改动）没拆出去 |
| 验证 | 8–15 min | 小改动也跑全量 `flutter test`，而 CI 本来就会兜底 |
| 收尾（bug 文档/commit/PR） | 2–3 min | 等测试跑完才开始写 |

## 三条军规

1. **永不空等**：>30 秒的命令（bootstrap / test / gradle / build）在**有别的步骤可推进时**后台跑；主会话里预计 <2 分钟又无事可做的直接前台跑；子代理的等待切成不超过 4 分钟一片。原因是每次被唤醒都要重读整段上下文，见[等待与缓存](#等待与缓存)。
2. **按难度分工**：琐碎活主代理直接干（派发开销 > 收益）；机械面拆给子代理并行；根因、数据结构、整合这些错了会返工的难点主代理亲自把关。绝不让两个代理重复做同一件事。
3. **验证按爆炸半径分级**：分支上定向验证 + PR CI 兜底全量；本地**不跑**全量测试门（用户 2026-09-06 拍板，见 CLAUDE.md「验证」）。

## 难度分级 × 分工

| 级别 | 判据 | 谁干 | 分支上的验证 |
|---|---|---|---|
| **S 琐碎** | 文档、注释、单行改动、纯重命名 | 主代理直接干，**不派子代理**（派发开销 > 收益） | `git diff --cached --check`；涉及 Dart 再加定向 analyze |
| **A 小修** | 单文件或单模块，根因明确 | 主代理修核心；测试可拆一个子代理并行写 | 定向 `flutter test <目标...> --no-pub`（一次调用）；全量 analyze 交合并任务 |
| **B 功能 / 复杂 bug** | 跨模块、多文件、时序/状态/平台边界问题 | 主代理定根因和数据结构；机械面（样板、i18n、多文件同构、测试）拆子代理并行 | 定向 + 相邻功能测试；全量交 PR CI |
| **C 大型 / 长周期** | 多阶段、需分批审查 | 按 claim 拆多 agent；integration owner 统一收口 | 定向 + 目录枚举型守卫整批；全量交 PR CI |

**子代理纪律**（既有规则，重申）：后台派发，主代理不空等回传；每个子代理给明确文件清单，避免撞同一脏文件；强顺序依赖的步骤别硬拆；子代理回传必须核关键证据（`git diff --stat` / `test -f` / grep），不可全信叙述。审查 / 根因类子任务**不用 `fork`**（fork 继承整段对话连同已有倾向与猜测，失去独立性），用新开的子代理；派工 prompt **只给事实**（现象、复现步骤、文件路径、要回答的问题），不写「我怀疑是 X」「应该只要改 Y」，确有线索时标成「待证伪的线索」。

**子代理的额度账**（2026-10-29 额度审计）：每个新开子代理首轮就要装载规则文件与工具定义，固定开销约 8 万 token（主会话约 10 万），所以：
- 几次工具调用能做完的查找 / 读取主代理自己做；只有需要横扫多个文件、而主代理只要结论时才派只读定位子代理。
- **跑测试按模型分工**：定向测试的执行与报告（按退出码 + 实际执行数判绿 / 红，原样贴失败摘要）是机械活，交低成本模型子代理；**只有红了**才交强模型子代理按「并发伪红判别」分型、定根因。绿的结果不必再经强模型复核。
- 派工 prompt 给精确路径与行号范围，让子代理按需读片段，不整份读大文件；需要通读的大文件交给只读子代理读，主代理只收结论。

**开销的大头是「轮次 × 上下文」，不是首轮**（2026-11-10 审计：10-29 以来一台开发机上 121 个子代理的会话记录，共读入约 25 亿 token）：
- 99% 花在 Opus 类型（`general-purpose` / `general` / `reviewer`）上：每个平均 110～130 轮，上下文峰值中位 25～27 万，每一轮都把整段重读一遍。`scout` + `worker` 合计 14 个、占 0.7%，`worker` 只被派过 1 次。
- 这些 Opus 子代理 93.5% 的轮次只发一个工具调用；每个平均自己跑 8.5 次测试 / 构建，「起跑 / 等待 / 看日志」三类轮次合计占输入的 21%。
- 对策按预期收益排（①② 是从上面的数字推出来的做法，还没有前后对照数据）：① 一个子代理一个交付物，不让它拖着调查期的上下文一路跑到开 PR——调查 → 实现 → 验证跨阶段的大活，阶段之间用回报交接、换新子代理（经验判据：预计超过约 150 轮，或调查与实现各自成块）；② 主代理手头还有别的事时，测试 / analyze 派 `worker` 后台跑，不让 Opus 子代理在 25 万上下文里等；③ 并行读取、重活一条命令跑完这类逐轮纪律写在 `.claude/agents/*.md` 里，只有子代理加载，派工 prompt 不用再写。

**测试重复与排队**（2026-11-22 审计：本机租约历史 11-15～11-21 共 3730 条 + 同期 2121 个代理的会话记录）：
- 本机 test 排队 86 h、运行 45 h，排队是运行的两倍；单日（11-16）排队 143 h。排队 p90 约 8 分钟，301 次超过 10 分钟，最长近 2 小时。来源是 workflow 一次扇出几十个 Opus 代理、各自跑测试，挤 3 个槽位。
- 带显式文件的测试命令 30% 是同一代理原样重跑；1200+ 条重跑同一会话树里别的代理已跑过的文件（`wf:reviewer` 536 条、`wf:general` 664 条，前台等待约 40 h）。analyze 7 天 934 次，单个会话树最多 477 次。
- 对策：① `heavy.dart` 绿结果缓存（[heavy-lease.md](heavy-lease.md#绿结果缓存)），同内容同命令不再排队；② 审查代理不重跑已贴出绿结果的测试；③ 实现代理一个交付物只在写完后跑一次定向测试；④ workflow 里各代理只做定向测试，全量 / 成片目录由收尾的一步统一用 `dist_test` 跑一次；⑤ 子代理累计等 15 分钟（原 30 分钟）就交回委托方——25 万上下文的代理每 4 分钟一片按缓存价重读，等 15 分钟已接近新开一个代理的首轮开销（约 8 万）。
- 前提是 PR CI 可信：develop 全量红时 PR 快门也跟着红，各会话只能本机自证，又把队列堵死。develop 红按「合并后必跑」当天修。

**派工清单**（主代理一侧；仓库规则、共用 worktree 约定、回报格式都在代理定义里，prompt 不复述）：
1. **先进 worktree 再派。** 进之前派出去的子代理会被会话级隔离拦到连 `pwd` 都跑不了（2026-09-18 两个审查子代理因此空转 20 多分钟）；反过来，已有子代理在跑时主会话再 `EnterWorktree`，它们对各自工作区的 shell / 写文件也全部被拒（2026-10-19）。协调型会话要动代码就再派一个子代理，或等全部收工。
2. **prompt 写五样**：① 工作目录与分支；② 所有权——「共用」或「这个 worktree / 分支归你」，不写即共用（共用时子代理不切分支、不另开 worktree、不 commit / push，由主代理统一提交；2026-10-19 十五个修复代理挤在同一个 worktree，有代理 `checkout -b` 差点卷走别人的改动）；③ 文件清单与禁碰文件；④ 要回答的问题或完成判据；⑤ 多个子代理会碰同一批共享文件（i18n json、`app_model.dart`、偏好键、快捷键表）时给一个锁目录的绝对路径（`.worktrees/coordination/locks/<锁名>`，子代理 `mkdir` 拿锁、改完 `rmdir`）。
3. **回报第一行是状态**（`完成` / `部分完成` / `受阻` / `需改派`），先看它再决定读不读全文；`完成` 也照上面的纪律核关键证据。
4. **追问找原子代理**（`SendMessage`，它带着上下文），不为同一件事新开一个。

## 标准时间线（B 级功能，目标 ~12 min）

```
t=0   EnterWorktree → setup_worktree -SkipBootstrap（秒级，只搬密钥）
t=0   ↳ 后台: powershell -File tool/bootstrap.ps1
t=0   ↳ 并行: 主代理读代码定根因；≥2 个独立疑点 → 子代理并行定位
t=3   根因确定 → 主代理写核心修改；同时子代理并行写测试/机械面
t=8   bootstrap 已就绪 → dart format 改动文件 + 定向 test --no-pub（几个文件一次调用）；全量 analyze 不跑（合并时跑一次）
t=8   ↳ 测试跑的同时: 子代理建 bug 文档 (dart run tool/bug.dart new)，
      主代理写 commit message / PR 描述
t=12  测试绿 → commit → push → draft PR（CI 跑全量兜底）
```

S/A 级同理裁剪：S 级连 worktree bootstrap 都可 `-SkipBootstrap` 到底（纯文档不需要 pub get）；A 级只是没有并行实现面。

## 验证分级细则

- **定向测试** = 改动直接覆盖的 test 文件 + 相邻功能的 test 文件，`flutter test test/<路径> --no-pub`。
  - 🔴 **别靠脑子想「相邻功能」是哪些，机器能算**：改了 `fushi/lib/**` 时用
    `dart run tool/tests_for_changes.dart --include-dart --explain <改的文件…>` 反查
    「谁在源码里读这个文件」。**`--include-dart` 不加就恒为空**——工具默认把 Dart 树的
    改动整条过滤掉（`isDefaultBatchCoveredChange`，理由是「整批 51 条 + 定向测试兜底」），
    而**点名单个生产文件的守卫既不在那 51 条里、也不按功能域取名**，正好落在两道门的缝里。
    实测漏网：PR#764 收口弹窗复制入口，`test/dictionary/popup_touch_copy_actionmode_guard_test.dart`
    只被 `test/lookup` 的定向测试擦肩而过，红直接进了 develop（TODO-2745）。
- **`flutter analyze` 全量只在合并时跑一次**（含 test 目录；2026-11-24 用户拍板：开 PR 前不跑，PR 上由 CI 快门跑，合并任务在合并结果上跑一次）——它每次要 2–3 分钟（实测 125–171 s，不含排队）、一个 3.4–4 GB 的 analysis server，开发中改一处就全量跑一遍、批量合并时逐分支各跑一遍都是白烧（2026-10-25 用户拍板：开发中用 `dart tool/heavy.dart -- dart analyze <改动文件>`，全量留到合并 / 集成结果上一次）。租约上 analyze 是轻量任务：不占测试槽位、不排队，只记 4.5 GB 内存预算（[heavy-lease.md](heavy-lease.md)）。
- **分支 draft PR**：`dart format` + 定向测试做完即可 push（2026-11-24 起开 PR 前不跑全量 analyze；定向测试在开发中按需跑）；守卫与受影响的测试由 PR CI 的快门跑（`Build Android APK` 的 `build` + `affected-tests`，2026-11-18 起 PR 上默认不跑全量；全量在合并后的 `develop` 上由 **Build Release APK 的 Run unit tests** 跑，按需在分支上跑见 [build.md](build.md#pr-主门分层快门每推必跑全量按需--合并后跑2026-11-18)）。**推完就结束会话，不等 PR CI**；快门结论由合并任务在合并前读一次（[等待与缓存](#等待与缓存)）。声明「修好了」的真机复测门槛**不变**（[integration-testing.md](integration-testing.md)）。
- **合入 `develop`**：integration owner 本地全量 analyze + 定向 test + 「目录枚举型守卫」整批；**不再本地跑全量 test**（用户 2026-09-06 拍板：`dart run tool/flutter_test_failures.dart` 全量 / 裸 `flutter test` 全量一律不跑，全量只由 PR CI 兜底）。真要跑全量 / 成片目录时走跨机分流 `dart tool/dist_test.dart`（节点取 `FUSHI_DIST_CONFIG`，主力机设为 `D:/fushi-dist/workers.local.json`；`--config=` 已删；2026-10-27 用户拍板，见根 `CLAUDE.md`「验证」），不单机裸跑。别 `| tail` 吞退出码；重叠跑会互抢 `sqlite3.dll`，见下节。

## 并发伪红判别

本机常态是 5~10 个 agent 同时跑测试，**测试红有相当比例不是被测代码坏了**。下面三类都是实测形态，各有独立的定性办法。

**遇红先分型，再动手**——断言失败 / suite 装载失败 / 零输出，三者的处置完全不同，串了型就是白追一轮。

| 形态 | 症状 | 定性办法 | 处置 |
|---|---|---|---|
| ① 互抢 `sqlite3.dll` | 多个 `flutter_tester` 争用同一份 native 库；无关文件莫名失败，或进程不报错只静停 | 数一下本机在跑的并发测试进程（`dart` / `flutter_tester`） | 别重叠跑；错开或串行化后单独重跑该目标确认 |
| ② 宿主 IPC 崩溃 | VERDICT `FAILED - ...(N 个 error event(s), M 个 tests completed)`，但**零断言失败**；日志里 `Bad state: Cannot close sink while adding stream.` @ `flutter_tools/flutter_platform.dart:766` → `Connection closed before test suite loaded` | 本质是 suite **装载**失败，不是断言失败。**分片重跑并对账**：各分片完成数之和 ≈ 原批完成数 + 没装载上的数量 | 账对得上 → 伪红，按分片结果判绿，并在回报里写清对账数字 |
| ③ 结果文件被抢 | 跑很久**零输出、像卡死**；既没断言失败也没装载失败 | 看有没有并发进程在写同一份 `.codex-test/flutter-test/flutter_test.jsonl`（`flutter_test_failures.dart` 的默认输出目录就是 `../.codex-test/flutter-test`，所有 agent 共用） | **规避优先于诊断**：每次跑都显式给独立输出，`--output-dir=../.codex-test/flutter-test-<任务名>` |

出处：② PR#716 实测（7 路并发 / 27 个 dart+flutter_tester 进程；分片对账 325 + 2602 = 2927 ≈ 2923 完成 + 4 个没装载上）；③ PR#728 实测。

**2026-10-01 起这三类与下面的僵尸变体都有结构性规避**——前提是运行经过本机调度器（`dart tool/heavy.dart -- <命令>`；`pre_push_check` / `flutter_test_failures` 本身就是调度器客户端，见根 `CLAUDE.md`「本机重活一律经 heavy.dart」与 [heavy-lease.md](heavy-lease.md)）：本机上写 `build/` 的运行在同一 worktree 里互斥（heavy 直跑的 test / build、作业放到本机的批次、`pre_push_check` / `flutter_test_failures` 都算；①③不再在同一 checkout 里重叠）、全机并发由槽位与 5/8 内存预算封顶（②的 7 路并发不会再出现）、Job Object 关闭时连带杀掉残留 `flutter_tester`（僵尸变体）。**所以裸跑撞上这些形态，第一反应是改成经 heavy.dart 重跑，而不是去分型**；经过调度器仍红，才按下表分型。`dart tool/heavy.dart --status` 能直接看到本机此刻在跑什么、谁在排队。

**形态 ① 有一个很具体、且不需要别人并发就能自己撞上的变体：僵尸 `flutter_tester` 锁住自己 worktree 的 `sqlite3.dll`。** 症状是

```text
PathAccessException: Deletion failed, path = '…\fushi\build\native_assets\windows\sqlite3.dll' (OS Error: 拒绝访问。, errno = 5)
…
FLUTTER TEST VERDICT: FAILED - … Tests completed: 0
```

来源是**上一轮被超时/被 kill 的测试留下的 `flutter_tester` 子进程没跟着死**——父进程标记 killed 不等于它真死。它一直握着 `build/native_assets/windows/sqlite3.dll`，于是**下一轮在同一个 worktree 里必然零测试执行**，看起来像编译失败。TODO-2755 自校验期间实测撞了两次，两次都是自己上一条命令的残留。

定性和处置（🔴 **按 worktree 名过滤，别盲杀所有 `dart` / `flutter_tester`——本机有别的 agent 在跑**）：

```powershell
Get-CimInstance Win32_Process |
  Where-Object { $_.CommandLine -like '*<你的worktree目录名>*' -and $_.Name -like 'flutter_tester*' } |
  Select-Object ProcessId, CreationDate
# 确认是自己的残留（CreationDate 早于本轮）再杀：
# Stop-Process -Id <pid> -Force
```

### 判别纪律（三条，不可打折）

1. **先分型再动手**：先看是断言失败、suite 装载失败还是零输出。只有断言失败才是「被测代码可能坏了」，另两类先按并发伪红查。
2. 🔴 **不许拿「可能是并发伪红」当借口跳过真红**。伪红是要**证明**出来的（进程数、分片对账、并发结果文件），不是默认假设。判不明就如实写一句「这条红我没判明，交给 CI」并继续推进——**不要反复重跑碰运气，也不要默认它是假的**。
3. 🔴 **零测试执行的红也不算红**。变异测试里删掉整行造成编译失败、`0 tests ran` 的，那不是行为红，是**无效变异**，必须把变异改成能编译的形态再跑。这与「零测试执行的绿是假绿」（BUG-1157）是同一枚硬币的两面：**`N tests ran` 的 N 本身就是判据的一部分**，N=0 时 PASSED 和 FAILED 都不成立。

## 合并后必跑：目录枚举型守卫清单

### 由来（真事，不是预防性条款）

2026-08-02 一天内**连续四次**「刚合的 PR 把一条红带进 `develop`」，每次都靠下一条线程偶然发现；其中一条**在 `develop` 上躺了整整一天、跨了 5 条 PR** 没人察觉。同类修复在 git log 里是一串：`724b7d3f7`（PR#679 新守卫手写 maskComments → develop 单测门红 BUG-1358）、`3d5ffb77f`（合集三处裸 Material chrome → develop 守卫红 BUG-1392）、`9fd30d281`（制卡上下文守卫锚点失效 → develop 红）、`e4ca65212`（MD3 守卫红修复）。

根因**不是谁不小心**，是结构性的：

> **定向测试按功能域挑，而目录枚举型守卫的触发面与功能域正交。**

一条改视频合集 UI 的 PR，定向测试会挑 `test/media/collections/*`、`test/pages/video_*`——没有人会想到去跑 `test/settings/m3e_design_system_static_test.dart`。可那条守卫扫的是 `lib/src` **全树**，合集 PR 新写的裸 `Card(` 正落在它的扫描面里。**按名字挑测试，就永远挑不到它**；漏掉不是概率问题，是必然。

补上「每条 PR 合入后固定加跑这批」之后，累计 **30 条合并零红**。

### 判据：目录枚举型 vs 点名清单型

区分只有一条，**不看名字、不看所在目录、不看叫不叫 guard**——看**被检对象是怎么来的**：

| 类型 | 被检对象来源 | 新 PR 的新文件 | 进清单？ |
|---|---|---|---|
| **目录枚举型** | `Directory(...).listSync(recursive: true)` 现场枚举 | **自动纳入扫描面** | ✅ 进 |
| **点名清单型** | 源码里硬编码的文件路径常量表 | **天然在扫描集外** | ❌ 不进 |

点名清单型是本仓「静态守卫」的大多数（例如 `m3e_design_system_static_test.dart` 63 个 test 里有 62 个是点名的）。它们对新 PR 的新文件**零覆盖**——加进清单不会多抓到任何东西，只会让清单变长。它们由定向测试覆盖，位置正确。

**只枚举某个子树**的同样不进（`lib/src/sync` 的空 catch / PIN / TLS 三条、`lib/src/settings` 的旧 pref key、5 个媒体页根的焦点所有权……）：改动落在那个子树时，定向测试本来就会挑到它。

### 清单（51 条，2026-08-02 反向枚举全量得出；TODO-2707 补入三份新语料守卫；BUG-1498 补入出站装配守卫；BUG-2064 补入分享入口守卫；2026-09-03 反向枚举复核补入 14 条）

| 测试 | 扫描根 | 守什么 |
|---|---|---|
| `test/tools/source_guard_adoption_test.dart` | `test/` 全树 | 禁手写注释剥离，一律走 `helpers/source_guard.dart` |
| `test/settings/m3e_design_system_static_test.dart` | `lib/src` 全树（仅其中 1 个 test） | 页面 chrome 不得重开本地 M3E 决策（裸 `Card(`/`ListTile(`/`fontSize:`/数字字面量 `BorderRadius.circular(`/不处理 Apple 分支就直读 `surfaceContainer*`…；形状走 `FushiM3eShape` 等 token、面色走 `FushiDesignTokens.surfaces`） |
| `test/tools/dart_source_no_raw_nul_guard_test.dart` | `fushi/{lib,test}` + `packages/<非 vendored>/{lib,test}`（**磁盘枚举**，BUG-2378） | `.dart` 不得含裸 NUL（git 判 binary 会静默丢改动） |
| `test/tools/duplicate_policy_naming_guard_test.dart` | `lib` + `test` 全树 | 7 个淘汰命名不得复活 |
| `test/tools/media_kind_persistence_guard_test.dart` | 6 个生产 `lib` 根 | MediaKind 持久化只经 `dbValue`/`compositeKey` |
| `test/tools/book_format_discipline_guard_test.dart` | `lib`+`test`+`fushi_core/lib` | `BookFormat` 只经枚举落库/比较 |
| `test/tools/file_picker_discipline_guard_test.dart` | `lib` 全树 | 选择器走统一入口，裸调须登记 |
| `test/tools/image_picker_usage_guard_test.dart` | `lib` 全树 | 桌面可达代码不得直接用 `image_picker` |
| `test/tools/safe_file_name_guard_test.dart` | `lib` 全树 | Windows 非法文件名字符集单一真相源 |
| `test/tools/integration_test_no_tester_tap_guard_test.dart` | `integration_test/` 全树 | 集成测试禁坐标点击 |
| `test/tools/itest_focus_navigation_prerequisite_guard_test.dart` | `integration_test/` 全树 | 起真 app 的 itest 必须先开焦点导航 |
| `test/database/package_schema_version_literal_guard_test.dart` | `packages/*/test` 全树 | package 测试禁 `schemaVersion` 等值断言 |
| `test/sync/no_hardcoded_google_secret_test.dart` | `lib` 全树 | 源码不得出现 OAuth secret 明文 |
| `test/sync/mime_types_test.dart` | 6 个 `lib` 根 | 禁新增「扩展名 → image MIME」switch 副本 |
| `test/sync/desktop_lookup_foreground_guard_static_test.dart` | `lib/src` 全树 | 抢前台/任务栏闪烁只能走单一封装 |
| `test/storage/path_rebase_coverage_guard_test.dart` | `lib` 全树（pref 扫描） | 新增路径形 pref / DB 列必须双向登记 |
| `test/storage/storage_area_derivation_guard_test.dart` | `lib` + `fushi_engine/lib` + `fushi_audio/lib` | 受管目录只从存储区域登记表派生：「根 + 路径段」（字面量 / 平台分隔符 / 命名常量，持久根与缓存根都算）的手拼派生点零容忍，判据与 `fushi_server` 的同名守卫共用一条（`test/helpers/storage_derivation_scan.dart`）；已登记区域名不在登记表外手写；平台 support 目录只经 `AppPaths.platformSupportRootDirectory` 取 |
| `test/storage/storage_owner_model_guard_test.dart` | `lib` + `fushi_engine/lib` + `fushi_server/lib` | 存储条目的知识只在所有者里：扫描器够不着所有者布局，扫描器 / 页面 / 控制通道不写可删性、不裸删、不按种类分流 |
| `test/storage/scratch_root_guard_test.dart` | `lib` + `packages/*/lib` | 临时文件只落专属临时根：产品代码零 `Directory.systemTemp`（唯一入口 fushi_core `scratch_root.dart`，写代码时由 analyzer 规则 `fushi_platform_dirs_via_app_paths` 报），操作系统临时目录本身（`systemTempRootDirectory`）与专属临时根的跨进程共享层（`scratchRootDirectory`）的调用点逐个登记——在途文件一律进本进程的会话目录；依赖闭包有 fushi_core 的包恰好等于 `fushi_lints` `scratch_root_reach.dart` 的名单（两条规则 `fushi_process_entry_claims_scratch_session`——每个入口必经会话认领、入口按解析出的 pragma 常量认——与 `fushi_tree_bytes_via_storage_walk` 的作用域从它派生），名单里的包都挂了 fushi_lints |
| `test/storage/storage_usage_snapshot_guard_test.dart` | `lib` + `packages/*/lib` | 存储占用只有一份遍历、一份快照：「列目录 + 累加列出来的文件的大小」的第二份实现（不论 `recursive:`、手写递归、`+=` / `fold` / `map`、读大小放在 helper 里）在 app 与碰得到专属临时根的包里由 analyzer 规则 `fushi_tree_bytes_via_storage_walk` 按数据流报（存量豁免在它的账本里），规则作用域外的包由守卫按源码兜底（零容忍）；缓存容量整理要逐个文件的大小与时刻用 `measureTreeFiles` / `treeFilesSync`，扫描 / 快照 / 服务只在装配处构造，出口一律经 `StorageUsageService.shared` |
| `test/focus/focus_architecture_static_test.dart` | `lib/src` 全树 | 焦点滚动必须走 `FushiFocusScroll` |
| `test/lookup/auto_read_surface_coverage_guard_test.dart` | `lib` 全树 | 每个 `searchDictionary(` 调用点须声明接不接自动朗读 |
| `test/pages/lookup_overlay_dialog_gate_guard_test.dart` | `lib` 全树 | 查词浮层每个子项都能走到对话框隐藏计数 |
| `test/shortcuts/shortcut_channel_wiring_guard_test.dart` | `lib` 全树 | 开放的输入通道必须真有解析入口 |
| `test/webview/webview_render_process_gone_guard_test.dart` | `lib` 全树 | 每处 WebView 构造必须传 `onRenderProcessGone` |
| `test/widgets/horizontal_drag_scroll_guard_test.dart` | `lib` 全树 | 横向滚动区必须包 `HorizontalDragScrollable` |
| `test/widgets/reorderable_scale_safety_guard_test.dart` | `lib` 全树 | 禁用 SDK `ReorderableListView`/`GridView` |
| `test/media/collections/collection_asset_reclaim_test.dart` | `lib` 全树 | 禁裸调 DAO 删合集（须回收磁盘资产） |
| `test/media/drag_drop/drag_drop_platform_guard_test.dart` | `lib` 全树 | `desktop_drop` 只能被平台门控 wrapper 导入 |
| `test/media/media_cover_write_guard_test.dart` | `lib` 全树 | 封面写盘 → 驱逐缓存收口在 `MediaCoverService` |
| `test/media/sources/book_history_split_guard_test.dart` | `lib` 全树 | 书族源恒 `implementsHistory: false` |
| `test/media/video/real_path_directory_picker_test.dart` | `lib` 全树 | 生产代码不得用 iOS `FileType.audio` |
| `test/ios/info_plist_media_permission_guard_test.dart` | `lib` 全树（作谓词） | 用了相机/相册/音频就必须有 `Info.plist` 声明 |
| `test/i18n/i18n_completeness_test.dart` | `lib/i18n` 全部 17 份 | 17 语言 key 完整、无孤儿、插值一致 |
| `test/pages/reader_fushi_page_source_corpus_test.dart` | `reader_fushi/` part 目录枚举 | 合并语料覆盖每个 part（漏登记会让 90+ 条守卫真空通过） |
| `test/pages/reader_history_source_corpus_test.dart` | `reader_history/` part 目录枚举 | 同上，书架页语料 |
| `test/pages/video_fushi_page_source_corpus_test.dart` | `video_fushi/` part 目录枚举 | 同上，视频页语料 |
| `test/sync/sync_settings_schema_source_corpus_test.dart` | `sync_settings_schema/` part 目录枚举 | 同上，同步设置 schema 语料 |
| `test/tools/outbound_http_discipline_guard_test.dart` | `fushi/lib` + 6 个 `packages/*/lib` | 裸 `HttpClient(`/`http.Client(`/`IOClient(`/`Dio(` 必须经统一装配点，例外须登记（BUG-1498） |
| `test/utils/share_entry_point_guard_test.dart` | `lib` 全树 | 系统分享只能走 `FushiShare` 入口，裸 `Share.share`/`SharePlus*` 会丢 iOS popover 锚点（BUG-2064） |
| `test/dictionary/parked_realm_host_registration_guard_test.dart` | `lib` 全树 | 每个建 `DictionaryPopupController` 的宿主都要登记停驻 realm（自带 `hosts >= 7` 哨兵） |
| `test/lookup/popup_static_revision_dedup_guard_test.dart` | `lib` 全树 | 每个 `buildStackRenderScript` 调用方必须 commit 版本并接 `staticSettingsRequired` 回补 |
| `test/models/preference_keys_guard_test.dart` | `lib` + `../packages/*/lib` | `getPref*`/`setPref*` 的字面量键必须在 `kKnownPreferenceKeys` 里 |
| `test/pages/legacy_video_scrape_surface_guard_test.dart` | `lib` 全树 | legacy 在线刮削（TMDB 直连 / 候选链 / 弹窗）不得复活 |
| `test/pages/library_view_labels_unique_test.dart` | `lib` 全树 | 库页壳的视图标签全仓唯一（新壳自动入网） |
| `test/pages/open_in_anki_wiring_static_test.dart` | `lib` 全树 + `packages/fushi_anki/lib` | 「按词打开 Anki」只有登记的三条车道，禁第二处自制反查拼装（BUG-2051） |
| `test/shortcuts/video_pointer_channel_reachability_test.dart` | `lib` 全树 | 视频指针通道的每条腿都得有真宿主接住（两处 `expectScanScale`） |
| `test/stats/study_char_caliber_guard_test.dart` | `lib` + `../packages/*/lib` | 裸 `.runes/.characters.length` 计字口径必须登记 |
| `test/tools/epub_chapter_parse_entry_guard_test.dart` | `lib` + `../packages/*/lib` | EPUB 章节解析只有单一入口 |
| `test/tools/fushi_rename_guard_test.dart` | `lib` + 6 个 `packages/*/lib`（另加路径形态扫描根） | 旧代号 `Hibiki` 在代码位零残留 + 白名单无过期豁免 |
| `test/tools/outbound_user_agent_guard_test.dart` | `lib` 全树 | 对外 UA 不得再报旧名（本次补入 `expectScanScale`） |
| `test/tools/statistics_write_convergence_guard_test.dart` | `lib` 全树 | 统计写入口收敛，legacy 四表禁直写 |
| `test/tools/tests_for_changes_guard_test.dart` | `test/` 全树 + 全仓路径索引 | 「按触发条件加跑」的推导规则本身：索引规模 + 逐树下界 + 声明 glob 有效 |
| `test/torrent/download_http_client_proxy_test.dart` | `lib` + 4 个 `packages/*/lib` | 下载链路的 HttpClient 必须走统一代理装配 |
| `test/utils/net/network_image_proxy_guard_test.dart` | `lib` 全树 | 远端图片必须走 `AppHttpImage`/`AppCachedHttpImage`，裸 provider 会绕过全应用代理装配（自带 `expectScanScale` 哨兵） |
| `test/build/ui_idle_wait_guard_test.dart` | `lib` + `../packages/*/lib`（循环动画那条只扫 `lib`） | 禁调裸 `WidgetsFlutterBinding.ensureInitialized()`（所有入口用带 `FramePacedTaskScheduler` 的 binding，裸 binding 碰上常驻动画零延迟空转饿死 Windows 输入）；每个 `.repeat(` 循环动画必须表态：常驻装饰走 ambient ticker，其余写明跟着什么停（BUG-4387 / BUG-4725 / BUG-4893，两处 `expectScanScale`） |
| `test/build/helper_isolate_lifetime_guard_test.dart` | `lib` + `../packages/*/lib` | 辅助 isolate 默认用 `spawnOwnedIsolate` 起（随所有者退出），裸 `Isolate.spawn` 只留给登记过的按任务起、任务结束自己退出的文件：常驻池与归对象 close 的 isolate 在所有者先走时漏整个 isolate 组（2026-11-30，`dart test` 单进程下 fushi_engine 全包 12 GB 封顶崩溃） |
| `test/build/native_library_loader_guard_test.dart` | `lib` + `../packages/*/{lib,bin}`（按 AST 认 `DynamicLibrary.open/process`） | 第一方原生库只经唯一加载器 `NativeLibraryLoader` 开；字面量只许开操作系统库，算出来的路径 / `process()` 的文件登记且不写第一方产物名（2026-12-02 补入：改 `updaters/` 的 PR 选不中它，红进了 develop） |
| `test/ops/process_local_id_guard_test.dart` | `lib` + `../packages/*/lib` | 进程内发的对外 id 只经 `ProcessLocalTable` / `ProcessLocalId`，其余命中逐条登记来源（2026-12-02 补入：改引擎 EPUB 的 PR 选不中它，红进了 develop） |

一条命令跑完，**当前基线 362 tests**（2026-09-03 反向枚举复核后实测，51 条 ~62 秒；上一基线 256 / 37 条）——比争论「这条该不该跑」便宜得多，所以**不要挑，整批跑**：

**N 的演进链要留着，别只写当前值**——「N 应该是多少」本身就是判空转的信号，只写当前值就丢掉了「它为什么变」：

| N | 条数 | 变化来源 |
|---|---|---|
| 194 | 32 | 初版（34 秒） |
| 207 | 35 | PR#756 补入三条合并语料守卫 |
| 225 | 35 | PR#760 给禁止型判据补 18 条自校验 |
| 227 | 35 | 期间合入的 PR 又补了 2 条（这一格是**事后补记**：`develop` 上实测 227，没人在改动那刻更新这张表——N 的演进链只有当场记才准） |
| 239 | 35 | BUG-1489 给 `media_kind_persistence_guard` 补冻结迁移登记出口 + 10 条合成语料自校验 + 2 条登记自校验（3→15） |
| 250 | 36 | BUG-1498 新增 `outbound_http_discipline_guard`（11 例：登记制 + 规模哨兵 + 陈旧检测 + 总数常量 + 5 组合成语料自校验） |
| **252** | **36** | 又一次**事后补记**：2026-09-02 实测 252，守卫条数没变。多出的 2 例是 08-11 之后合入的 PR 往 `m3e_design_system_static_test` / `path_rebase_coverage_guard_test` 这类**点名清单型**用例里补的登记（`git log --since` 可查到一串）。**定性方法值得记住**：先按 suite 数一遍每条守卫的用例数——这批没有一条是「每个被扫文件生成一个 test」的，全是固定条数，所以**新增源码文件结构上改不了 N**；N 变了只可能是守卫文件自己被改过，`git log -- <那几个守卫>` 一查即知。（此后被 BUG-2064 与 09-03 的清单复核取代） |
| 256 | 37 | BUG-2064 新增 `share_entry_point_guard`（2 例：入口唯一性 + 锚点双路径）。**+6 里只有 +2 是本条**——同一棵树上先跑旧的 36 条实测 254，250→254 的 +4 来自这期间合入的其它改动。这一格就是「N 变了要能说出是哪一行变的」的样例：不实测旧清单就会把 +6 整个记到新守卫头上 |
| **360** | **51** | 2026-09-03 反向枚举复核（`develop@6441344d66`）：清单已过期，14 条符合判据的守卫从未被登记。**+104 的拆解**：先在同一棵树上跑旧的 37 条实测 **257**，256→257 的 **+1** 是期间漂移——PR#1152（`599bb36e86`）给 `test/pages/lookup_overlay_dialog_gate_guard_test.dart` 加了一条「恒不可见不动点真的解析出了停驻层」，4→5；剩下的 **+103** 全部来自新登记的 14 条，其中 **102 是它们本来就有的用例**、**1 是本次给 `legacy_video_scrape_surface_guard` 补的扫描规模哨兵**（`outbound_user_agent_guard` 的哨兵是并进既有用例的内联断言，不产生新用例） |
| **362** | **51** | BUG-2099 给 `file_picker_discipline_guard` 新增 2 条（`FileType.custom` 禁止型 + 该豁免清单不得虚挂）。**守卫条数没变，+2 全部来自本条**：同一棵树上跑完 51 条实测 362，与 360 的差恰好等于新增用例数，无期间漂移 |
| **368** | **51** | 2026-09-09（`develop@74ea365c63`，BUG-2378/2379 合入后实测）。**+6 全部是期间漂移，本次改动贡献 0**——这一格的价值在于**怎么证明的**：BUG-2378 只是把 `dart_source_no_raw_nul_guard` 的扫描根从写死清单改成磁盘枚举，并在**既有那一个 `test()` 内部**加了条包数哨兵，没有新增 `test()`。为了不靠「我觉得没加」下结论，把基底 `cdbca51416` 上的旧版守卫 `git show` 出来当临时探针跑了一遍：**旧 1 例、新 1 例**，差 0。所以 +6 只能来自 09-03 基线之后合入的其它 PR（未逐条归因）。**这个探针手法值得复用**：改了某条守卫又要解释 N 时，不必重建整棵旧树，把那一个文件的旧版本取出来单跑即可（**当前基线**） |

⚠️ **N 变了不一定是坏事，但必须能说出是哪一行变的**；反过来，**N 没变也不一定是漏跑**——见下面「判 N 之前先问：新增用例落在哪一批里」。


```bash
cd fushi && dart run tool/flutter_test_failures.dart --no-pub \
  --output-dir=../.codex-test/flutter-test-guards \
  test/tools/source_guard_adoption_test.dart test/settings/m3e_design_system_static_test.dart \
  test/tools/dart_source_no_raw_nul_guard_test.dart test/tools/duplicate_policy_naming_guard_test.dart \
  test/tools/media_kind_persistence_guard_test.dart test/tools/book_format_discipline_guard_test.dart \
  test/tools/file_picker_discipline_guard_test.dart test/tools/image_picker_usage_guard_test.dart \
  test/tools/safe_file_name_guard_test.dart test/tools/integration_test_no_tester_tap_guard_test.dart \
  test/tools/itest_focus_navigation_prerequisite_guard_test.dart \
  test/database/package_schema_version_literal_guard_test.dart \
  test/sync/no_hardcoded_google_secret_test.dart test/sync/mime_types_test.dart \
  test/sync/desktop_lookup_foreground_guard_static_test.dart \
  test/storage/path_rebase_coverage_guard_test.dart \
  test/storage/storage_area_derivation_guard_test.dart \
  test/storage/storage_owner_model_guard_test.dart \
  test/storage/scratch_root_guard_test.dart \
  test/storage/storage_usage_snapshot_guard_test.dart \
  test/focus/focus_architecture_static_test.dart test/lookup/auto_read_surface_coverage_guard_test.dart \
  test/pages/lookup_overlay_dialog_gate_guard_test.dart test/shortcuts/shortcut_channel_wiring_guard_test.dart \
  test/webview/webview_render_process_gone_guard_test.dart test/widgets/horizontal_drag_scroll_guard_test.dart \
  test/widgets/reorderable_scale_safety_guard_test.dart test/media/collections/collection_asset_reclaim_test.dart \
  test/media/drag_drop/drag_drop_platform_guard_test.dart test/media/media_cover_write_guard_test.dart \
  test/media/sources/book_history_split_guard_test.dart test/media/video/real_path_directory_picker_test.dart \
  test/ios/info_plist_media_permission_guard_test.dart test/i18n/i18n_completeness_test.dart \
  test/pages/reader_fushi_page_source_corpus_test.dart \
  test/pages/reader_history_source_corpus_test.dart \
  test/pages/video_fushi_page_source_corpus_test.dart \
  test/sync/sync_settings_schema_source_corpus_test.dart \
  test/tools/outbound_http_discipline_guard_test.dart \
  test/utils/share_entry_point_guard_test.dart \
  test/dictionary/parked_realm_host_registration_guard_test.dart \
  test/lookup/popup_static_revision_dedup_guard_test.dart \
  test/models/preference_keys_guard_test.dart \
  test/pages/legacy_video_scrape_surface_guard_test.dart \
  test/pages/library_view_labels_unique_test.dart \
  test/pages/open_in_anki_wiring_static_test.dart \
  test/shortcuts/video_pointer_channel_reachability_test.dart \
  test/stats/study_char_caliber_guard_test.dart \
  test/tools/epub_chapter_parse_entry_guard_test.dart \
  test/tools/fushi_rename_guard_test.dart \
  test/tools/outbound_user_agent_guard_test.dart \
  test/tools/statistics_write_convergence_guard_test.dart \
  test/tools/tests_for_changes_guard_test.dart \
  test/torrent/download_http_client_proxy_test.dart \
  test/utils/net/network_image_proxy_guard_test.dart \
  test/build/ui_idle_wait_guard_test.dart \
  test/build/helper_isolate_lifetime_guard_test.dart \
  test/build/native_library_loader_guard_test.dart \
  test/ops/process_local_id_guard_test.dart
```

### 清单会过期——怎么重新推导

**按行为反向枚举，不按名字猜**。名字里带 `guard` / `static` / `adoption` 的既不充分也不必要：`i18n_completeness_test.dart` 不带 guard 却必须进，`resume_prune_guard_test.dart` 带 guard 却是定点。

```bash
cd fushi
grep -rlE "listSync|\.list\(" test/ --include=*.dart | sort > /tmp/a
grep -rlE "['\"](\.\./)*(lib|test|assets|integration_test|packages|\.github|tools|docs|third_party)(/[^'\"]*)?['\"]" \
  test/ --include=*.dart | sort > /tmp/b
comm -12 /tmp/a /tmp/b   # 候选集，再逐个读代码定性
```

🔴 **两个已被实测踩到的坑**：

1. **`listSync(` 会被 `dart format` 折行**成 `listSync(\n  recursive: true,\n)`。单行正则 `listSync\(recursive: true\)` 漏掉 `source_guard_adoption_test.dart` 本身——本清单第一版就是这么漏的。要么用多行匹配，要么只 grep `listSync` 裸词再逐个看。（同一个坑也存在于被守的一侧：`test/storage/data_root_migrator_test.dart` 里 `contains('listSync(recursive: true')` 这条断言就抓不到折行写法——**PR#760 已改成折行容忍正则**；例子留在这里不是因为它还没修，而是因为「精确字面量断言被 `dart format` 折行打断」这个形态还会再出现。）
2. **grep 只能定位不能定性**。命中后必须**读代码**确认扫描根是仓库源码树而不是 `Directory.systemTemp` 临时目录——63 个候选里超过一半是「在临时目录造文件再遍历」的行为测试。
3. 🔴 **这条 grep 本身有一个已实测的漏网面：枚举被委托给了共享 helper 的守卫，`listSync` 不在自己文件里**。2026-09-03 复核时，清单里 4 条合并语料守卫（`reader_fushi_page` / `reader_history` / `video_fushi_page` / `sync_settings_schema`）**一条都没进候选集**——它们的目录枚举全在 `expectPartManifestMatchesDisk` 里。也就是说：**候选集是下界，不是全集**；已在清单里的条目**不许**因为「这次 grep 没命中」而被摘掉，摘之前必须去看它调的 helper。反向推导只用来**找漏登记的**，不用来**裁既有的**。

**2026-09-03 复核实测**（`develop@6441344d66`）：候选 97 个，其中 33 个已在清单里（另 4 条走 helper 未进候选）、64 个未登记。逐个读代码定性后 **14 条该进、50 条不该进**。50 条的排除理由分四类，比例大致是：**临时目录行为测试**（`Directory.systemTemp.createTemp*` 造文件再遍历）约 15 条；**native / 资产 / 配置树**（`.github/workflows`、`third_party/`、`native/`、`tools/browser-extension`、`android/app/src/main/res`）约 20 条——它们归下面「按触发条件加跑」那一半，不进本清单；**固定小目录**（`lib/i18n` 的 17 份、`assets/transforms`）约 8 条——新 PR 不会往里加文件，扫描面不生长；**子树枚举 / 点名清单**（`lib/src/sync`、`lib/src/settings`、`lib/src/media/video/discovery`、`_ScanRoot` 常量表）约 7 条，按上面「只枚举某个子树的不进」的既定判据排除。

### 扫描规模哨兵（TODO-2707 已补完）

TODO-2707（PR#756）已把这条补完：**35 条现在条条有扫描规模哨兵**——27 条走共享 `expectScanScale`（下界取实测值的约 80%，只在量级塌掉时才响，平时零维护）+ 4 条自带专用哨兵（`itest_focus_navigation_prerequisite` 的 `inScope >= 25`、`webview_render_process_gone` 的三重、`lookup_overlay_dialog_gate` 的多重、`book_history_split` 的集合非空）+ 4 条合并语料守卫走 `expectPartManifestMatchesDisk`。

`if (!dir.existsSync()) continue;` 这个早退写法在其中 6 条里仍然留着（`dart_source_no_raw_nul`、`duplicate_policy_naming`、`media_kind_persistence`、`book_format_discipline`、`package_schema_version_literal`、`mime_types`），但**它已经不再等于静默空转**：早退之后哨兵会因为 `scanned` 太小而红。留着早退、由哨兵兜底，比在每个扫描根上各写一遍 `fail` 更少重复。

🔴 **这件事真正的收获不是「修好了什么」，而是「以前无法证明什么」。**变异实测的做法是把 3 条守卫的扫描后缀改成永不匹配：**原判据在零文件扫描下全部保持绿色，只有哨兵响了**。也就是说此前那些「全绿」是真的绿，但**此前没有任何办法把它与「瞎着绿」区分开**。这也正是每次判绿都要自查 `N tests ran` 的 N 有没有偏小的理由——在哨兵补全之前，N 是唯一的空转信号。

**2026-09-03 新登记的 14 条体检结果**：12 条本来就有等价哨兵——4 条走 `expectScanScale`（`video_pointer_channel_reachability` ×2、`study_char_caliber`、`statistics_write_convergence`、`epub_chapter_parse_entry`）、3 条自带计数下界（`preference_keys` 的 `scanned > 100`、`download_http_client_proxy` 的 `scanned > 500`、`tests_for_changes_guard` 的 `index.length >= 1700` + 逐树下界）、5 条走**下游结果哨兵**（`parked_realm` 的 `hosts >= 7`、`popup_static_revision_dedup` 的 `callers` 非空、`library_view_labels_unique` 的 `labelsByFile >= 2`、`open_in_anki_wiring_static` 的「集合等于非空登记表」、`fushi_rename` 的「白名单条目必须仍有命中」——扫描面塌成 0 时它们全会红）。**剩下 2 条是纯禁止型、零哨兵，本次补上**：`legacy_video_scrape_surface`（新增一条独立哨兵用例，并把两个投影收敛到唯一枚举点 `productionDartFiles()`，否则哨兵与判据各扫各的就是假绿形态 ③）、`outbound_user_agent`（在既有用例里内联 `expectScanScale`，与判据共用同一次 `listSync`）。两条都做了变异实测：把唯一枚举点的 `.dart` 改成 `.dartXX`，**9 tests ran / 2 failed**，红的正是两条哨兵（不是零测试执行的假红）。

### 禁止型断言的盲区：全绿 ≠ 在工作

🔴 PR#760 挖出来的结构性问题，和上面的空转是同一族：

> **禁止型断言（「不得出现 X」）在健康仓库里本来就永远零命中。于是判据本身坏掉时，扫盘那条路根本检验不到它。**

「精确字面量被 `dart format` 折行打断」这类判据缺陷能坏很久没人发现，根子就在这儿：守卫每天都绿，而绿正是它坏掉时的预期表现。**扫描规模哨兵管的是「扫到东西了没」，管不到「判得准不准」。**

应对：给禁止型守卫补**判据自校验**——手写一小段必然违规的语料，喂给判据，要求它必须报出来。自校验语料必须与磁盘扫描**互不依赖、独立枚举**，否则同一个缺陷让两边一起失明。PR#760 做了新旧判据 A/B 实测：一条真假红（旧红新绿）、两条真假绿（旧绿新红）。

配套关系：**「合并后必跑清单」管的是「该跑的守卫有没有跑到」，判据自校验管的是「跑到的守卫判得准不准」**——两层都塌过，缺一层就是另一种形式的假绿。

**新写目录枚举型守卫时，扫描规模下界断言是必需项，不是加分项**；语料型守卫的「磁盘再枚举一遍」必须与生产侧用**不同**实现，否则枚举器自身的缺陷会让守卫与被守方在同一处同时失明。

### 变异实测的五种假绿

「新写守卫必须变异实测」这条规矩本身没人反对，翻车全发生在**「什么才算变异实测通过」**上。已经踩实的假绿有五种：前两种是变异本身做坏了，后三种是**变异做对了、仪器用错了**——后者更危险，因为它给出的是一个看着很正经的结论（「守卫有洞」），于是下一步会去修一个不存在的洞。

| # | 假绿形态 | 症状 | 为什么骗得过人 | 判据 |
|---|---|---|---|---|
| ① | **空操作变异** | 改了一处字面量，守卫仍绿 | 改的位置根本不在判据读取的窗口里——改到注释、改到同名的另一个符号、改到守卫扫描根之外 | 变异之后先确认判据**读得到**这处改动（把切出来的窗口打印一次），再看红不红 |
| ② | **编译失败变异** | `0 tests ran`，看起来「红了」 | 删掉整行造成语法错，测试根本没执行 | 🔴 **零测试执行不是行为红**（同「判别纪律 3」）。把变异改成能编译的形态重跑 |
| ③ | **守卫与自校验共用同一个枚举函数** | 变异后守卫和自校验一起绿 | 缺陷长在共用的枚举里，两边同时失明，还失明得非常一致 | 自校验必须**独立枚举**，与守卫侧零共享实现（`tool/bug.dart` 的 `buildRenumberPlan` / `findResidualRefs` 就是踩过这个坑的原型） |
| ④ | **注释把变异兜住** | 变异了实现，守卫仍绿 | 🔴 **本仓注释极其详尽**：被你删掉的那个字面量，在同一个文件的注释里往往还留着一份，判据不剥注释时照样命中 | 逐分支存活性**只能靠合成语料点名**——手写一小段必然违规的源码喂给判据，别指望在真实文件上做变异 |
| ⑤ | **仪器与变异层不匹配** | 变异了行为却跑源码守卫（或反过来），全绿 | 源码守卫读的是文本，行为变异不改文本；行为测试跑的是运行时，源码变异可能连编译产物都不影响 | 🔴 **行为变异必须配行为守卫，源码变异才配源码守卫。** 用错仪器拿到的绿会被读成「守卫有洞」 |

④ 和上一节是同一件事的一体两面：**禁止型断言在健康仓库里永远零命中**，所以「扫真实文件」这条路天生检验不到判据本身——判据坏没坏，只有合成语料能问出来。这也是为什么「守卫加了自校验」不是锦上添花，而是这类守卫**唯一**的存活性证据。

## 另一半：按触发条件加跑——**不点名，按树推导**

上面那 51 条扫的是 Dart 源码树。另一半守卫读的是 **native / 资产 / 配置树**：`fushi/windows`、`fushi/android`、`fushi/{ios,macos,linux}`、`packages/*/windows`、`native/`、`tools/browser-extension`、`.github/workflows`、`third_party/`。整批清单抓不到它们，因为它们只在碰对应资产时才可能红。

### 这里曾经挂着一份手写的 9 个测试名，它烂了——而且是必然烂的

结构性成因一句话：

> **清单的分类维度是「资产种类」（workflow / 扩展 / 二进制 / native），而真实触发面的维度是「哪棵源码树」。**

两者不对齐，于是五棵最大的 native 树里只有一棵被点了一个名：

| 树 | 引用它的守卫数（实测） | 旧手写清单覆盖 |
|---|---|---|
| `fushi/windows` | 75 | **只点了 `gal_ipc_contract_single_source` 1 个** |
| `fushi/android` | 38 | **0，无任何触发规则** |
| `tools/browser-extension` | 49 | 2 |
| `packages/flutter_inappwebview_windows` | 20 | **0** |
| `.github/workflows` | 20 | 3 |
| `native/fushidicts` / `native/galgame_hook` | 12 / 9 | 1（半覆盖） |
| `fushi/macos` / `fushi/ios` / `fushi/linux` | 9 / 7 / 2 | **0** |
| `packages/gamepads_windows` / `third_party/desktop_drop` | 4 / 3 | **0** |

改一行 `fushi/windows/runner/flutter_window.cpp` 会牵动 **72 条**守卫，旧清单一条都没提。这是「合入的 PR 把红带进 develop」已发生 3 次的共同根因之一（TODO-2720）。

### 现在：从仓库现状推导

```bash
cd fushi
dart run tool/tests_for_changes.dart --base=origin/develop            # 该加跑哪些
dart run tool/tests_for_changes.dart --base=origin/develop --explain  # 顺带说明被哪条路径命中
dart run tool/tests_for_changes.dart fushi/windows/runner/x.cpp      # 也可以直接给文件

# 直接串给测试入口：
dart run tool/flutter_test_failures.dart --no-pub \
  --output-dir=../.codex-test/flutter-test-trigger \
  $(dart run tool/tests_for_changes.dart --base=origin/develop)
```

> **推送前不需要跑这两条**：2026-11-24 起开 PR 前不跑全量，全量 `flutter analyze` 只在合并时跑一次（CLAUDE.md「验证」节），守卫与测试交给 PR CI。想在本地先筛一遍时，`dart run tool/pre_push_check.dart`（可选，不是门）已经把它们、本节的目录枚举守卫整批、直接 import 受影响的测试、全量 analyze 与改动包测试合成一条命令，改动为空时直接退出、不会退化成跑全量。2026-11-29 起它还按各 workflow 自己的路径过滤跑 CI 每推必跑的其余门（Rust / Dart format、history / 浅 fetch 守卫、Claude hook 与 `tool/` 的 Python 测试、release policy、fushi_lints 门、leaderboard worker 测试、goldens、被改动的原生库的 quick 测试），跑的就是 workflow 步骤自己的命令行，在步骤自己的目录与环境下跑（步骤带 `if:`、CI 现算的 env 或管道时拒绝硬跑，报「这一步要写专门的门」）；判据不在工具里另抄一份——no-old-history 的规则只在 `tool/history_guard.sh`，workflow 步骤与本机跑的是同一条 `bash tool/history_guard.sh`。哪个 CI 步骤对本机哪一步、哪些只留在 CI 及原因，登记在 `fushi/tool/test_flow/pre_push_ci_gates.dart`：每库一份的 `native-*-gate.yml` 不逐库手列，按 job 形状归类（用 `tool/rust_test.sh <库>` 的步骤 = 本机门，下一个库的 PR 门改成 quick profile 时本机自动接上；库清单只在 `native/crates.json`）。哪些门会跑、按什么顺序跑只在 `fushi/tool/test_flow/pre_push_gate_plan.dart` 一处定（`scheduledGates` / `runGates`，每个门的道、跑法、调度规则都是穷尽 switch，新增一个门不补齐就编不过），`pre_push_check.dart` 没有第二条起步骤的路。workflow 新增 job / 步骤而没登记、命令门的步骤变得本机重现不了、或被调度的门与实际执行的门不相等时，`pre_push_ci_gate_parity_guard_test.dart` 红。这里的手工串法留给只想看某棵树触发面的场合。

⚠️ 最后那条里 `$( )` **展开为空时不是空跑**：`flutter_test_failures.dart` 不带目标就跑全量。`--base` 选错（比如指到自己这条分支的 tip、diff 为空）会白等十几分钟，而输出看起来完全正常。跑之前先单独执行一遍上面第一条，确认它真的吐出了路径。

判据一句话：

> **改动文件 F 触发测试 T ⟺ T 的源码里引用了某个仓库路径 P，且 F 落在 P 底下。**

**为什么这条不会像名字表那样烂**：被提取的字符串和被守卫断言存在的路径，是同一个文件里的**同一个字面量**。树改名时守卫必须改那个字面量（不然它自己就红），索引自动跟着走。名字表没有这种耦合，只能靠人记得去改——这次就是没人记得。

规则本身由 `test/tools/tests_for_changes_guard_test.dart` 守着，三层判据：① 被替掉的那 9 条手写规则必须仍能被推导出来（**超集，不是近似**）；② 原先零覆盖的树现在每棵都推得出测试；③ 逐树规模下界，且下界由一份**与提取器毫无共享代码**的朴素 `contains` 扫描独立算出（共用同一个枚举函数会让守卫与被守方在同一处同时失明，`tool/bug.dart` 的 `buildRenumberPlan` / `findResidualRefs` 踩过）。

**有意的偏置：过度触发，不漏触发。** 漏一条 ⇒ 红带进 develop；多跑一条 ⇒ 多几秒。所以不剥注释（注释里点名一棵树本身就是证据）、路径解析退到最近存在的祖先（构建产物 / `.../` 省略写法 / 被删的叶子都还算数）。

**不需要分层**。实测 `fushi/windows/runner/flutter_window.cpp` 推出的 **72 条**跑完 **53 秒 / 594 tests**（`origin/develop@f0a00f410`）——比争论「该不该跑」便宜得多，整批跑。

**唯一的例外：扫描面运行时才算得出来的守卫。** 典型是 `powershell_51_compat_guard_test.dart`——它从 `.github/workflows/*.yml` 里解析 `powershell -File <脚本>`，被守的 `.ps1` 清单是 yml 内容决定的，源码里没有那些路径的字面量。这类守卫在**自己文件里**写一行声明：

```dart
// tests-for-changes: **/*.ps1
```

规则住在拥有它的那个文件里，改守卫的人一眼看得见；守卫断言每条声明至少匹配到一个真实文件，所以声明烂掉是**响的**不是哑的。

**扫全仓的守卫声明 `**`，并且在 CI 上不靠路径过滤。** 目前只有 `shallow_fetch_guard_test.dart`（脚本不得把完整克隆截成浅克隆）：它扫 `git ls-files` 的全部被追踪文件，任何文件被改都可能让它红，所以声明的 glob 是 `**`（本地预检与 `main.yml` 快门每次都选中它），而 PR / 推送上由**不带路径过滤**的 `.github/workflows/history-guard.yml` 直接跑同一份实现 `dart fushi/test/tools/shallow_fetch_guard.dart`（纯 dart:io、十秒左右，不要 pub get）——`main.yml` 与 `ci-config-gate.yml` 的 `paths` 都盖不住 `tools/`、`services/` 这些树。那份测试自己钉住两点：声明的 glob 盖得住扫描面里的每一个文件；`history-guard.yml` 的触发没有 `paths` / `paths-ignore`。新写一条扫描面是「全仓」的守卫照这个形状做，不要给它配一份文件类型清单——上一版就是清单没跟上扫描面，无辜的 PR 过了 PR CI、合并后才把 develop 弄红。

**反方向的例外：只是 fixture 的字面量。** 典型是 `bug_tool_number_pool_test.dart` / `bug_tool_renumber_scope_test.dart`：它们在临时 git 仓库里写 `docs/BUGS.md` 当 fixture，字面量恰好与真仓库的索引同名，于是每个走 BUG 流程的 PR（reindex 必改 `docs/BUGS.md`）都会把这两套起 git 子进程、单跑近 5 分钟、负载一高就 30 秒超时的测试拉进推送前检查。它们真正守的是 `tool/bug.dart`（那条引用照旧触发）。这类测试在**自己文件里**声明：

```dart
// tests-for-changes-ignore: docs/BUGS.md docs/bugs
```

忽略只作用于触发、不改提取（上面的规模哨兵不受影响）；守卫断言每条忽略都对得上本文件真被提取到的引用，并钉住「改 `docs/BUGS.md` 仍触发 `bugs_per_file_guard_test`」。只给「守的明显是另一样东西、这个字面量只是临时目录里的 fixture」的测试用——拿不准就别加，偏置仍是过度触发。

## 共享测试原语：它坏起来是静默的，改它的门也不在上面两批里

守卫的判据窗口很少是「整个文件」，多半是「某个方法体 / 某个类体」。切窗口这件事全仓集中在 `fushi/test/helpers/source_guard.dart` 的三个原语上——`methodBody`、`balancedBlockFrom`、`topLevelFunctionBody`。它们是上百条守卫共用的地基，**而地基塌下去的方式是静默的**：守卫不报错，只是换了一段源码继续「工作」。

### 已经连续三次栽在同一族缺陷上：签名形态

| # | 原语 | 撞上的签名形态 | 后果 | 结局 |
|---|---|---|---|---|
| ① | `methodBody` | **箭头函数体** `Foo bar() => …;` | 找不到 `{`，配对扫描越界，读到**下一个声明**——守卫在一段完全无关的源码上做断言 | PR#768 已修（`291d42af0`），并加了 `FUSHI_METHOD_BODY_AUDIT=1` 反向枚举全仓有多少守卫锚在箭头体上 |
| ② | `balancedBlockFrom` | **具名参数签名** `void f({required A a}) {` | 从声明处找第一个 `{`，抓到的是**参数列表**的花括号，切出来的「方法体」其实是一串参数 | PR#771 绕开（`test/reader/reader_exit_bounded_probe_test.dart` 里留了注释说明为什么不能直接 `balancedBlockFrom(start)`） |
| ③ | `topLevelFunctionBody` | **`async` / `async*` / `sync*` 体** | 右括号后第一个非空白字符不是 `{` 而是 `a`，被判成调用点、解析成 `null` ⇒ **实现正确时守卫转红** | PR#772 已修（`73eabe331`） |

三次都是同一个根：**用「找第一个 `{`」这类朴素规则去猜签名在哪儿结束**。而 Dart 合法签名的形态至少有

> `{具名}` / `[可选位置]` / `=> 箭头体` / `async` `async*` `sync*` / 泛型约束 `<T extends X>` / 构造器初始化列表 `: a = b, super(...)`

**每一种都能让朴素做法抓错窗口，且症状多为「静默拿错一段源码」而不是报错**——③ 是三次里唯一会转红的，前两次都表现为守卫继续绿着、只是在错的文本上绿。

⇒ 建议**把签名解析一次性收敛成单一实现**（三个原语共用一份），而不是每个原语各修各的；并给上面每一种形态各写一条**合成语料**的判据自校验（`test/helpers/source_guard_lexer_test.dart` 已经是这个形状）。理由不是洁癖：三次翻车分别落在三个不同的原语上，说明缺陷跟着「谁来解析签名」走，不跟着「谁在用它」走——**修好一个不会连带修好另外两个，这已经被实证三次了**。

### 改共享原语时的门：不是 51 条，是按 import 反查爆炸半径

51 条清单守的是「目录枚举型守卫扫到新文件」，`tests_for_changes.dart` 守的是「改了哪棵树」。共享测试原语两边都漏：它既不是被扫描的生产文件，也不是被守卫用字面量点名的仓库路径——它是被 `import` 进来的。原语坏了，**所有**用它的守卫都可能静默拿错窗口，而它们散布在全仓各功能域，定向测试同样挑不到。

正确的门是按 import 反查，整批跑：

```bash
cd fushi
# ① 只收测试文件——裸 grep -rl 会混进 test/helpers 下没有 main() 的工具文件
grep -rl "helpers/source_guard.dart" test/ --include=*_test.dart | sort > /tmp/blast.txt
# ② 再逐个校验确实是可跑的 suite（*_test.dart 命名也有例外）
while read -r f; do grep -q "void main(" "$f" && echo "$f"; done < /tmp/blast.txt > /tmp/blast_ok.txt
wc -l < /tmp/blast_ok.txt
# ③ 分批跑：一次性把这个量级的路径塞进命令行会撞 Windows 参数长度上限
rm -f /tmp/blast_part_*
split -l 40 /tmp/blast_ok.txt /tmp/blast_part_
i=0
for part in /tmp/blast_part_*; do
  i=$((i + 1))
  dart run tool/flutter_test_failures.dart --no-pub \
    --output-dir="../.codex-test/flutter-test-blast-$i" $(cat "$part")
done 2>&1 | tee /tmp/blast_run.log
```

实测规模：改 `source_guard.dart` 的爆炸半径是 **154 个测试文件 / 1341 tests**（`origin/develop@b4ed5d8f7`，分 4 批 332 / 295 / 456 / 258）。这个数只会往上走——前一天的实测是 153 个文件 / 1333 tests，所以**别把它当常量，每次现算**。

🔴 **三个已实测踩到的坑，前两个长得像并发伪红但都不是**：

1. **`grep -rl` 会混进非测试 helper。** `test/helpers/` 下有一批被 import 的工具文件，它们没有 `main()`。把它们当测试路径传进去，症状是 `Missing definition of main` 造成的**装载失败、零断言失败**——和「并发伪红形态 ②（宿主 IPC 崩溃）」外观几乎一样，很容易被当成伪红放过去。**那是列表错，不是并发伪红**：分型时先读错误文本，`Missing definition of main` 只可能是自己传错了路径。所以上面 ①②两道筛子都要（`--include=*_test.dart` 会滤掉大部分，但 `*_test.dart` 命名也有例外）。
2. **路径一次性全塞进命令行会撞 Windows 参数长度上限。** 必须分批（上面的 `split -l 40`），且**每批的 `--output-dir` 要分开**，否则后一批覆盖前一批的结果文件——那会退化成并发伪红形态 ③。
3. 🔴 **分批之后，循环的退出码只是最后一批的。** 本节这段命令块自己就中过招：4 批里第 1、3 批因为并发抢 `sqlite3.dll` 而 `Tests completed: 0` 直接红了，循环整体仍然 `EXIT=0`。**分批跑之后判绿的唯一入口是把所有 VERDICT 行都数出来**，条数要等于批数：

```bash
grep -c "FLUTTER TEST VERDICT: PASSED" /tmp/blast_run.log   # 必须等于批数
grep    "FLUTTER TEST VERDICT" /tmp/blast_run.log           # 逐行看，别只看最后一行
```

## 输出可信 ≠ 结论可信

`git push` 打印 `* [new branch] HEAD -> refs/heads/xxx`，看起来成功，**push 本身也没撒谎**——它确实把那个 ref 推上去了。撒谎的是**我们对「那个 ref 是什么」的默认假设**：detached HEAD 下 `HEAD` 早已不是工作所在的位置，推上去的是个陈旧 commit。

这类错误**读输出永远发现不了**，因为输出对它自己描述的那件事完全准确。唯一的定性办法是**问远端要真实 SHA**，再与本地比对：

```bash
BR=develop                                    # 换成你要核的分支名
git ls-remote origin "refs/heads/$BR"
gh api "repos/hajisensai/Fushi/git/ref/heads/$BR" --jq .object.sha
git rev-parse HEAD                            # 再拿它和「你以为推上去的那个东西」比对
```

这与既有的「push `develop` 假失败只信 `gh api` sha」是**同一条纪律的两个方向**：

| 方向 | 表象 | 真相 | 定性 |
|---|---|---|---|
| 假失败 | push 报 non-FF 错误 | 并发竞态，commit 其实已经进去了 | `gh api` 查远端 sha |
| **假成功** | push 报 `[new branch]` / `Everything up-to-date` | 推的 ref 不是工作所在位置（detached HEAD / 推错分支） | `git ls-remote` 查远端 sha |
| **单端点滞后** | 刚 push 成功，`gh api` 却仍返回旧 sha | 两个端点同一时刻不同值——`gh api` 有传播延迟 | `git ls-remote origin refs/heads/<branch>` 当场就是新值；判 `develop` head 一律以它为准 |
| **聚合端点失真** | `gh api .../actions/cache/usage` 报 **13,477 MB / 15 条**，看着已经爆了 10 GB 配额 | 同一时刻**逐条列举求和只有 8,543 MB / 10 条**——聚合端点把已删/已过期的条目还算在里面 | 判配额一律**逐条列举再求和**（`gh api .../actions/caches --paginate`），不信聚合数字 |

**通则：凡「远端 / 外部系统的状态」，一律以向它查询到的状态为准，不以本地命令的输出叙述为准；而「向它查询」不等于「问某一个端点」——同一份远端状态在 `gh api` 和 `git ls-remote` 上可以同时是两个值。** 本地输出只能证明「这条命令做了它说的事」，证明不了「这件事就是我要的事」。同族实例还有：`flutter test | tail` 的退出码是 `tail` 的（恒 0）、构建失败时零测试执行会被伪装成通过（BUG-1157）。

### 判「这条 PR 落地了没」是内容问题，不是补丁问题

🔴 **`git cherry` / `git patch-id` 在本仓大面积假阴性，禁止用作判据。** 原因是结构性的，不是偶发：本仓的合并流水线是**逐个 rebase 叠加 + 人工解冲突**，rebase 改写一次补丁、解冲突再改一次，patch-id 当场就对不上。实测一轮 24 条清账里 **≥8 条被 `git cherry` 误报成「没落地」——其中就包括整合线自己刚刚亲手合进去的那几条**。一个连「刚合的」都判错的工具，判不了「三周前那条」。

能用的判据是**新增行覆盖率 + 逐条核未命中行**：把 PR 的新增行拿去 `origin/develop` 的当前文件里找，算命中比例，再把没命中的行**逐条看是什么**。三条已被实测钉死的细则：

1. **必须拆成代码行 / 注释行分别算。** #716 整体覆盖率 92%，看着像「有东西没进去」；拆开之后**代码行 99.3%**——那 8% 全是注释，落地后被后续 PR 重写了措辞。混着算，注释的噪声会把代码的信号整个淹掉。
2. 🔴 **覆盖率永远不能单独下判定。** #719 是 **93.0%**、#716 是 **92.0%**，**数字几乎相同，结论完全相反**：#716 是「代码全落地了，只差 reason 串里的一个 bug 号」；#719 是「常量落地了、单符号 grep 也命中，但**消费这个常量的行为层根本没进去**」。同一个百分比既可以是「已落地」也可以是「只落了个壳」——**决定结论的是未命中的那几行是什么，不是百分比是多少**。
3. **未命中行的常见无害真身**：落地后又被改进 / 纯重排版（`dart format` 折行）/ 被后续 PR 整段取代 / slang codegen 头。#731 新增 **5899 行只差 2 行、覆盖率 100%**，而同一条 `git cherry` 报的是 **0/6**。

**选 grep 判据要选源码里真实存在的字面量，不是运行时拼接出来的产物名。** 实例：核 #757 时 grep `Windows-vcpkg-libtorrent` 得 0 命中，差点判成没落地——那串是 GitHub Actions 运行时拼出来的 cache key，**源码里真实存在的字面量是 `${{ runner.os }}-vcpkg-…`**。这是既有的「grep 只能定位不能定性」在**判落地**场景下的形态。

### 判「workflow 改动生效了没」：看 run 用的是哪个 commit 自带的 workflow

`push` 事件触发的 run，用的是**那个 commit 自己带的** workflow 文件，不是 `develop` 当前的。队列一积压就会长出这种假证据：改动早就合进 `develop` 了，但队列里还压着改动之前的 commit，它们跑起来当然还是旧行为——**看上去像「改了没生效」，其实是「这条 run 本来就不该有新行为」**。

所以别去看 `develop` 上的 workflow 长什么样，去看**这条 run 是哪个 commit 触发的**、再看那个 commit 上的 workflow：

```bash
gh run list --branch develop --limit 20 \
  --json databaseId,headSha,workflowName,createdAt,status,conclusion
SHA=$(gh run list --branch develop --limit 1 --json headSha --jq '.[0].headSha')
gh api -H "Accept: application/vnd.github.raw" \
  "repos/hajisensai/Fushi/contents/.github/workflows/main.yml?ref=$SHA" | head -40
```

### 判「测试跑全了没」是结构问题，不是算术问题

🔴 **别去数 `test(`。** 实测：整合线想核 `test/sync` 的 `N=1937` 对不对，用 grep 数出 9 个 `test(`，算 `1933 + 9 = 1942 ≠ 1937`，差 5，于是怀疑漏跑。**这条路本身就是错的**——源码里的 `test(` 数**从来不等于**运行时用例数：`testWidgets`、参数化循环、`group` 内动态生成的用例，全都对不上。

决定性的是 **suite 层的结构对账**：`test/sync` 磁盘 **237 个 suite、装载 237、0 缺失、0 空 suite** ⇒ 运行是完整的，N 的差额来自用例本身而不是漏跑。

**`N tests ran` 的 N 仍是判据的一部分**（N=0 时 PASSED 和 FAILED 都不成立），但它是**次级信号**：N 能证伪「跑了」，证明不了「跑全了」。清单 / 推导规则要回答的问题是「**该跑的 suite 有没有都跑到**」，那是结构问题，不是算术问题。

这和既有的「grep 只能定位不能定性」是同一个坑的两个面：那条讲**查代码**，这条讲**判测试覆盖**。

**同一个坑的另一面：「加了用例，N 就该变大」也不成立。** 这条只在**新增用例结构上属于被统计的那一批**时才成立。实例：PR#768 给共享原语补了判据自校验用例，但那些用例落在 `test/helpers/source_guard_lexer_test.dart`——一个**非目录枚举型**的新文件，压根不在这份清单的扫描面里。⇒ 跑整批时 **N 持平才是正确结果**。

🔴 **判 N 之前必须先问一句：新增用例落在哪一批里？** 不问就会把正确结果当成失败，而这个方向的错误特别危险——它会**反过来逼施工方去改判据凑数字**，把一个本来正确的实现改坏。「N 变了要说得出是哪一行变的」和「N 没变要说得出为什么本来就不该变」，是同一条纪律的两半。

## 三条零散硬规矩（各自有实测出处）

**① 改共用文案之前，先枚举它的全部使用点。** i18n key 不属于「某个页面」，属于**所有 import 了那个 widget 的页面**。实例：`scrape_all_confirm` 在 `fushi/lib/src/media/metadata/scrape_batch.dart` 里只出现一次，但 `ScrapeBatchDialog` 被 `home_video_page.dart` / `reader_fushi_history_page.dart` / `games_library_page.dart` **三页共用**——只沿视频页那条路径验证「文案是否如实」，等于把同一句谎话原样搬到书架页和游戏库页。改之前先跑一遍：

```bash
cd fushi
grep -rn "scrape_all_confirm" lib --include=*.dart | grep -v strings.g.dart   # 谁在用这个 key
grep -rn "scrape_batch.dart" lib --include=*.dart                            # 谁 import 了承载它的 widget
```

**② 条目 / 文档里的 `file:line` 会因文件移动失效。** 派工之前先验证路径还在（`test -f`）。拿着一个不存在的路径去「定位根因」的子代理不会停下来报错，它会转而去猜——而猜出来的东西读起来和真的一模一样。

**③ 凡经 bash 传递的文本，一律用单引号 heredoc，写完回读校验。** 反引号、`${{ }}`、`$(...)`、`$VAR`、`!` 会被 bash 当命令替换 / 历史展开**静默吞成空**，而 CLI 仍然报「已写入」——错误发生在写入侧、成功信号出现在输出侧，是本节通则的又一个实例。看板条目、`gh pr create --body`、`git commit -m` 全在射程内：

```bash
BODY="$(cat <<'EOF'
守卫锚在 `methodBody(` 上；CI key 是 ${{ runner.os }}-vcpkg-…；命中数 $(wc -l) 行；注意 ! 不会被展开
EOF
)"
printf '%s\n' "$BODY"   # 先回显逐字确认，再喂给看板 / gh / git
```

回显里少了任何一个特殊字符，就说明用错了引号形态——**别信 CLI 的「已写入」，写完一律回读原条目逐字比对**。

## 合并流水线（integration owner）

落地范式：干净 worktree ff → merge → 解 i18n → analyze + 集成结果快门选测 → bump。提速点：

- **PR CI 的红在这里收**：开发会话推完即停、不盯 CI（[等待与缓存](#等待与缓存)），所以合并前对每条 PR 跑一次 `gh pr checks <N>` 读现成结论（不 `--watch`）。快门红了就在合并任务里按根因修再合；还在跑的不等，合完看 `develop` 尖端。一次会话处理一批 PR，比每个开发会话各自被 CI 事件唤醒便宜。

- **推 `develop` 前在集成结果上重跑一次快门选测**（2026-12-02）：`cd fushi && dart tool/pre_push_check.dart --base=origin/develop --skip-analyze --app-tests-only --hub-limit=1000000`，与全量 analyze 同一时机、各跑一次。PR 快门只证明那条 PR 合到它跑 CI 那一刻的 base 是绿的：并行 PR 一条加守卫 / 调低棘轮上限、另一条加违规 / 加增量，或两条各自往同一张登记表加同一条，两边各绿、合起来红；最后一次 CI 被取消或没起就合时连这个也没有。起因与实例见 [rules-detail.md](rules-detail.md#全量-analyze-只在合并时跑)。
- 全量 test 在后台跑的**同时**，预解下一个 PR 的冲突和 i18n（流水线化，不是并行 merge）。
- 多 PR 逐个 **rebase 叠加**，不做旧基底 merge——旧基底 merge 会静默删掉先落地 PR 的文件（并发合并竞态）。
- 合并后核对以独立 `git diff --stat` 为准，不信子代理叙述。
- **长期集成分支只在整批 PR 前合一次 `develop`**，与最后一批合流并成一步、只验证一次；中途不合、不量落后数、不在汇报里写落后数。两种例外与起因见 [rules-detail.md](rules-detail.md#集成分支不追-develop)。

## 等待与缓存

等待本身不花额度，花额度的是**等完之后那一轮要重读多少上下文**。2026-11-20 统计本机近 10 天 2435 份 fushi 会话记录（按 `message.id` 去重，成本按 input=1 / 缓存读 0.1 / 5 分钟写 1.25 / 1 小时写 2 / 输出 5 折算）：

| 现象 | 实测 | 对策 |
|---|---|---|
| **子代理缓存只保 5 分钟**（主会话 1 小时），前台一等超过 5 分钟，下一轮整段上下文重写 | 1752 次失效、重写 1.97 亿 token，98% 紧跟在一次前台阻塞的 Bash 之后，间隔中位数 10.1 分钟 = `timeout 600000` 的上限；其中 `until … sleep` 等待循环 989 次、`heavy flutter test` 315 次 | 子代理前台 `timeout` 给 270000，等待切成不超过 4 分钟一片（[.claude/agents](../../.claude/agents) 的「省轮次」）；`tool/claude_hooks/subagent_wait_slice.mjs` 把子代理里超过 270 秒的前台 `timeout` 压到 270 秒（到点命令转后台、不被杀）。它是用户级 hook，不在仓库的 `.claude/settings.json` 里：每台机器跑一次 `node tool/claude_hooks/subagent_wait_slice.mjs --install`（拷到 `~/.claude/hooks/` 并注册，可重复跑），装完新开的会话才生效。切片在累计等待约 30 分钟以内都比失效一次便宜，按实测口径省掉这项额外成本的 74–78% |
| 主会话被 PR 的 CI 事件唤醒 | 966 轮 / 1.35 亿，其中真改了代码的只有 17%；review 评论事件 564 轮里 465 轮只回一句话；另有后台 `wait-ci` 类等待 271 轮 / 0.57 亿 | **开发会话 push + 开 PR 后就结束**：不挂 `wait-ci` / `gh run watch` / `gh pr checks --watch`，不开 Auto-fix 与 PR 监视。PR CI 的结论由合并任务在合并前读一次（见「合并流水线」），红了在那里按根因修 |
| 主会话被后台任务逐个唤醒 | 4670 轮 / 10.3 亿，平均每轮 6 次调用，每次都重读主上下文；10 分钟内连着 ≥3 次的唤醒串占全部唤醒的一半 | 同一批要后台跑的命令合成一条命令、一个日志，只被唤醒一次；≥3 个 Opus 类子任务走一个 Workflow；不带着还在跑的后台任务结束子代理（710 条「子代理在等自己的后台任务」通知，641 条主会话只回了一句话） |
| 不到 2 分钟的命令也丢后台 | 351 个里 171 个发起后主会话什么都没做，只是把一条前台命令拆成了两轮 | 主会话里预计 <2 分钟、期间没有别的事可推进的命令**前台跑**（主会话缓存保 1 小时，前台等 10 分钟以内不会失效） |

不要做的「优化」：把子代理缓存改成 1 小时（`subagentPromptCacheTtl`）。1 小时写入单价是 5 分钟的 1.6 倍，子代理 3.76 亿 token 的写入全部涨价约 2.8 亿，多于它能省掉的 2.27 亿。

统计口径与脚本留在 PR 描述里；要复查就按上面的折算口径对 `~/.claude/projects/*fushi*/**/*.jsonl` 重算。

## 失败的工具调用

每次被拒或报错的调用也要把整段上下文重读一遍，还常常引出两三轮绕路。2026-11-21 复盘一个合并 / 修复会话（主会话加上 9 个 workflow 共 469 个代理，12,602 条 shell 命令，408 次失败调用，白读约 3900 万 token 缓存）：

| 现象 | 实测 | 对策 |
|---|---|---|
| 子代理改主 checkout 下 `.worktrees/rev-NNNN` 的文件被拒（「is in the base repo checkout」） | 98 次，失败后再改用 Python 脚本写文件 | worktree 会话另建的 worktree 放仓库目录外 `../fushi-wt/<名>`（[rules-detail.md](rules-detail.md#worktree-初始化)） |
| `isolation: 'worktree'` 的代理把 git 写进复合命令，被判「too complex」拒跑 | 122 次，连 `git diff --cached --check; echo check=$?` 都会被拒 | 含 `git` 的命令写成单条朴素命令，多步分几次调用（[.claude/agents](../../.claude/agents)） |
| 租约 hook 把引号里的 `flutter build` / `gradlew`（grep 模式、JSON 说明文字）当成裸跑重活 | 回放 12,602 条命令：旧版拦 13 条，其中 10 条误判 | `tool/claude_hooks/require_heavy_lease.mjs` 改为认引号、跳过 heredoc 正文切分，回放只剩 3 条真裸跑 |
| 输出太长被落盘后又被整份 Read 回来 | 26 次，86.6 万字符 | 落盘文件用 `grep -n` / `sed -n` 取需要的部分 |
| 每个子代理第一轮都把 CLAUDE.md 各写一遍缓存 | 467 个代理第一轮共写 911 万 token（每个约 1.95 万），共享的只有工具 + 系统提示词约 2 万：CLAUDE.md 排在各自的任务文字之前，缓存断点在任务文字之后 | 代理定义设 `omitClaudeMd: true`，由 `tool/claude_hooks/sync_agent_claude_md.mjs` 把根 CLAUDE.md 原文生成进定义正文（即系统提示词），同类型代理共享缓存；`subagent_config.test.mjs` 守同步，`ci-config-gate` 在改 CLAUDE.md 时触发 |
| 单个子代理连跑 1 小时以上，主会话的 1 小时缓存在等它时过期 | 主会话 2 次整段重写共 60.7 万 token（按 2 倍价），其中一次重写 32.7 万之后 1 分钟就压缩了上下文 | 一个子代理只做一件事，预计超过 45 分钟的拆成几段派 |

另外两点：桌面端 usage report 里的 `Session` 只算主会话自己的调用，这次只占总成本约 5%，算额度要把 `<会话>/subagents/**` 一起算；缓存命中本身健康，扣掉新内容后，本该命中却没命中的只有 251 万 token。

## 空等浪费禁止清单

- ❌ 前台跑 bootstrap / 全量 test / gradle 并盯着输出——一律后台，期间推进其它步骤。
- ❌ 子代理里 `timeout 600000` 的前台命令、不带 `timeout 240` 的 `until … sleep` 等待——超过 5 分钟就整段上下文重写。
- ❌ 开发会话推完 PR 后留下来等 CI、开 Auto-fix / PR 监视——交给合并任务。
- ❌ 主会话把不到 2 分钟的命令丢后台然后干等通知；几条后台命令各发各的、各唤醒一次。
- ❌ 集成分支每合完一批就顺手合一次 `develop` 再重跑全量；汇报里写「落后 develop N 个提交」——只在整批 PR 前合一次。
- ❌ 同一疑点串行试三轮 grep——派一个搜索子代理一次扫完拿结论。
- ❌ 测试跑完才开始写 bug 文档 / PR 描述。
- ❌ 只为读几个文件就新建 worktree + full bootstrap——**只读/分析不需要 worktree**，直接在原工作区读。
- ❌ 同一子任务派两个子代理各做一遍「互相印证」——要印证就派**不同角度**（如实现 vs 反驳审查），不是重复劳动。
