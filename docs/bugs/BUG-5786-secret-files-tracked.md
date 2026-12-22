## BUG-5786 · 烘进包的密钥真值经 skip-worktree 被提交进 develop
- **报告**：2026-12-02（集成审查发现 develop 上被跟踪的密钥文件含真实值）
- **真实性**：✅ 真 bug。两个文件在 develop 上是真实值：
  - `fushi/lib/src/utils/misc/log_upload_secret.dart`：合并提交 28ddd5347e（Merge PR #4668，2026-12-01）的两个父提交与合并基都是空值桩（blob `fbd42ac91b`），合并结果却是真实值（`d1a1e812f7`）。
  - `fushi/lib/src/sync/google_oauth_secret.dart`：合并提交 5fd180a60b（2026-10-05）的两个父提交都是占位（`d8f116eea8`），合并结果是真实值（`ca0eb7167a`）；文件头还写着「GITIGNORED — 不入库」，实际一直被跟踪。
- **根因**：密钥方案本身——「入库占位 + 本机 `git update-index --skip-worktree` 藏真值」（`tool/setup_worktree.ps1` 旧版「搬运本地真值密钥 + 续 skip-worktree」一节）。skip-worktree 只是**本 worktree index 里的一个标志**，任何并发的 index 写入都能把它冲掉；冲掉之后真值就是普通的本地修改，`git add -u` / `git commit -a` 照提。28ddd5347e 的现场（集成代理的 transcript 与 `integration/arch-merge-15` reflog）：
  1. 14:04:42 UTC 提交 #4676 的合并（此时 worktree 里还没有真值）；
  2. 14:04:54 在**后台**跑 `tool/setup_worktree.ps1`（它先 `update-index --skip-worktree` 再拷入真值，且不检查 update-index 的退出码就打印「OK」）；
  3. 14:04:57（3 秒后）前台 `git merge --no-ff origin/arch/server-admin-routes`，与 setup 并发写 index——标志丢了，真值文件留在工作区；
  4. 解完冲突后 14:08:05 `git add -u && git commit` 把真值作为「本地修改」带进了合并提交。
  单独用 `git add -A` / `git add .` / `commit -a` / `merge --abort` / `reset --hard` / `checkout --theirs` 在临时仓里都**不会**清掉该标志（已逐一实测）；`git read-tree HEAD` 与并发 index 写入会。即：只要真值放在被跟踪的路径上，就总有某条 index 操作能把它带进提交。
- **[x] ① 已修复** — 分支 `fix/secret-files-untracked`：
  - 真值文件一律是 fushi/lib 下被 `.gitignore`（`/fushi/lib/**/*_secret.dart`）忽略、从不入库的 `*_secret.dart`；入库的只有同目录 `*_secret.example.dart`（全空值）。`google_oauth_secret.dart` / `dandanplay_secret.dart` / `acoustid_secret.dart` 移出索引；TMDB 拆成入库规则 `tmdb_default_key.dart` + 不入库 `tmdb_secret.dart`；OpenSubtitles key 从引擎（`packages/fushi_engine`，入库占位）搬到 app 的 `opensubtitles_secret.dart`，`main()` 里 `installBakedOpenSubtitlesKey()` 交给引擎（引擎不再持有任何烘进包的密钥）。
  - 缺文件时 `fushi/tool/gen_i18n.dart` 经 `fushi/tool/baked_secrets.dart` 从模板生成（bootstrap / heavy.dart / git 钩子 / CI gen-i18n / dist worker 都跑它），fresh clone 照常可编译。
  - `tool/setup_worktree.ps1` 不再设 skip-worktree：只把主 checkout（只认那里未被跟踪的文件）或备份里的真值拷进本 worktree 的**被忽略**路径，目标是跟踪文件（迁移前的旧分支）就拒绝。见到旧方案留下的 skip-worktree 密钥标记时按「备份 → 标记还在时把工作区写回入库内容并核对 → 最后清标记」的顺序处理，任何一步失败都不会留下「无标记 + 真值」。备份在 `<git 公共目录>/fushi-baked-secrets/`：每个 worktree 各存一份（`by-worktree/<路径>/`，互不覆盖），放回用的那份主 checkout 优先、其它 worktree 只在缺失时补，值不同只提示不覆盖。`-AllWorktrees` 一次处理全部 worktree（主 checkout 先处理），迁移后在主 checkout 再跑一次即从备份放回。临时仓实测：主 checkout 新值 + 旧 worktree 旧值时放回的是新值、旧值单独留存；index.lock 被占时标记保留、文件已是入库内容。
  - 日志上传功能按用户拍板整个删除（端点 + token、`log_uploader.dart`、按钮、CI 注入、测试、`services/log-backend/` 接收端源码、Android 网络安全配置里该域名的条目），日志页改为「附带日志提交反馈」走应用内反馈。
- **[x] ② 已加自动化测试** — 规则只有一份 `tool/git_hooks/secret_guard.py`（入口 `secret_guard.sh`；Dart 词法：`'''`、raw、相邻字符串、`///` 与嵌套块注释，报真实行号）：① 不许跟踪 `*_secret.dart`；② 模板在 fushi/lib 下且被检查对象（index 或提交，不看工作树）自己的 `.gitignore` 有忽略规则；③ 模板里没有非空字符串、注释里没有字母数字混合或 32 位以上十六进制的长 token；④ 任何 Dart 文件不得给模板声明的常量赋非空值（防改名绕过）；⑤ 任何文件不得含 GOCSPX- secret；⑥ 本机：任何文件不得含本 checkout 未跟踪 `*_secret.dart` 里 8 字符以上的值（yaml、map 字面量、`defaultValue:`、新常量名都拦，报错不打印值）。每个提交只按它**引入**的内容判：父提交已有的同一条发现不重报；合并提交只看与每个父都不同的文件（`git diff-tree -c`），所以「Merge develop into 分支」不误报，28ddd5347e 这种冲突解决写进真值的照样红。只读改动文件的 blob（一个 `git cat-file --batch` 进程，部分克隆先一次性补取缺的 blob），不扫整树：develop 上 326 个提交约 5 秒。模式：`staged`（pre-commit / pre-merge-commit 钩子，只对 HEAD 比：合并进来的一侧也算新内容）、`tree`、`range BASE HEAD`、`ci BASE`（tree + range；BASE 为空或全零只查树，其它解析不出的 BASE——如 force push 后的 before——判红；`history-guard.yml` 以 PR base.sha / push before 为 BASE、`fetch-depth: 0` + `blob:none`，pre-push 门以 merge base 为 BASE）。git 读不出 blob 一律报错，不当空串。`fushi/test/build/baked_secret_files_untracked_guard_test.dart` 在临时仓（含 blob:none 部分克隆）里真跑脚本与钩子，每条规则与每种模式都有「该红 / 该绿」用例。
  - 该测试第一版因写文件的工具把源码里的 `\n` 转义展开成了真换行，字符串字面量断行、整个文件解析失败、执行 0 条（审查发现）；改用不经 shell 转义的方式写入，并对本批全部改动文件跑 `dart format --output=none` / Python `ast.parse` / `bash -n` / YAML 解析逐一确认可解析。
  - 取路径的 git 调用只经 `git_paths()`，它强制 `-z`、按 NUL 切分；`git()` 遇到取路径的子命令直接报错，测试也断言源码里没有别的入口。曾经 tree 模式的 git grep 预过滤没带 -z：core.quotePath 会把中文 / 引号 / 控制字符路径加引号转义，与真实路径对不上，这些文件被当成「没命中」跳过（失效放行，自动安全审查发现）。现在预过滤只用来加速：grep 出错，或结果与 index 路径对不上时，退回逐个读内容。用例覆盖中文、空格 + 双引号、制表符文件名（经 `--cacheinfo` 直接写 index，Windows 上也能测）。
  - 守卫边界（收不进的）：CI 里没有真值，⑥ 只在本机生效；CI 能认的只有已知格式（GOCSPX-）与模板常量名，换个常量名在 CI 里写一个未知格式的值拦不住（本机 pre-commit 的 ⑥ 能拦）。不足 8 字符的值不比对。二进制文件不查。
- **备注**：
  - 不改写历史：两个泄露值已公开。Google Desktop OAuth client secret 已由用户轮换；日志上传 token 随功能删除作废（接收端由用户下线）。
  - 同类盘点：`docs/archive/reviews/2026-05-29-deep-quality-audit.md` 里一条更早的 Google client secret（与现值不同）已脱敏；`google_lens_ocr_service.dart` 的 `AIza…` 是 Chromium 公开的 Lens key，不是本项目密钥，不在守卫范围。
