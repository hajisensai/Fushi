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
  - `tool/setup_worktree.ps1` 不再设 skip-worktree：只把主 checkout（只认那里未被跟踪的文件）或备份里的真值拷进本 worktree 的**被忽略**路径，目标是跟踪文件（迁移前的旧分支）就拒绝。见到旧方案留下的 skip-worktree 密钥标记时，先把与 HEAD 不同的内容备份到 `<git 公共目录>/fushi-baked-secrets/`，再清标记、还原入库版本（否则拉到「该文件已不入库」的提交时 git 报 local changes would be overwritten）；`-AllWorktrees` 一次处理全部 worktree（含主 checkout 与 `.claude/worktrees/` 下的），迁移后在主 checkout 再跑一次就从备份放回。已在临时仓里按「主 checkout + 两个旧 worktree + 一个新 worktree」实测通过。
  - 日志上传功能按用户拍板整个删除（端点 + token、`log_uploader.dart`、按钮、CI 注入、测试、`services/log-backend/` 接收端源码、Android 网络安全配置里该域名的条目），日志页改为「附带日志提交反馈」走应用内反馈。
- **[x] ② 已加自动化测试** — 规则只有一份 `tool/git_hooks/secret_guard.py`（入口 `secret_guard.sh`；Dart 词法：`'''`、raw、相邻字符串、`///` 与嵌套块注释，报文件里的真实行号）：① 不许跟踪 `*_secret.dart`；② 模板在 fushi/lib 下且被检查对象（index 或提交，不看工作树）自己的 `.gitignore` 有忽略规则；③ 模板里没有非空字符串、注释里没有字母数字混合的长 token；④ 任何改动的 Dart 文件不得给模板声明的常量赋非空值（防改名绕过）；⑤ 任何文件不得含 GOCSPX- secret。模式：`staged`（pre-commit / pre-merge-commit 钩子）、`tree`、`range BASE HEAD`（逐个提交对第一父提交查，提交过又删掉的值也红）、`ci BASE`（tree + range；`history-guard.yml` 的 `no-tracked-secrets` job 以 PR base.sha / push before 为 BASE、`fetch-depth: 0`，pre-push 门以 merge base 为 BASE）。`fushi/test/build/baked_secret_files_untracked_guard_test.dart` 在临时仓里真跑脚本与 `install.sh` 装的钩子，每条规则与每种模式各有「该红」用例和对应的「该绿」用例，并验证带真值的普通提交与自动合并被 git 拒绝。
  - 该测试第一版因写文件的工具把源码里的 `\n` 转义展开成了真换行，字符串字面量断行、整个文件解析失败、执行 0 条（审查发现）；改用不经 shell 转义的方式写入，并对本批全部改动文件跑 `dart format --output=none` / Python `ast.parse` / `bash -n` / YAML 解析逐一确认可解析。
- **备注**：
  - 不改写历史：两个泄露值已公开。Google Desktop OAuth client secret 已由用户轮换；日志上传 token 随功能删除作废（接收端由用户下线）。
  - 同类盘点：`docs/reviews/2026-05-29-deep-quality-audit.md` 里一条更早的 Google client secret（与现值不同）已脱敏；`google_lens_ocr_service.dart` 的 `AIza…` 是 Chromium 公开的 Lens key，不是本项目密钥，不在守卫范围。
