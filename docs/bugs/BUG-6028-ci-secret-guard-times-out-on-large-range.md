## BUG-6028 · History guard 的 no-tracked-secrets 在大范围（集成分支）上撞 10 分钟上限
- **报告**：2026-12-10（集成 PR #5075 分型 CI 红时发现）
- **真实性**：✅ 必现于大提交范围。`History guard` workflow 的 `no-tracked-secrets` job（`timeout-minutes: 10`）跑 `bash tool/git_hooks/secret_guard.sh ci "$BASE_SHA"`，checkout 用 `fetch-depth: 0` + `filter: blob:none`；逐提交看 `BASE..HEAD` 时按需从远端补拉 blob（取消时留下的孤儿进程是 `git` / `git-remote-https` / `python3`），#5075（`origin/develop..HEAD` 239 个提交、783 个改动文件）每一轮都在约 9.5 分钟处被取消：
  - run 48414612420（`661d956dcc`，job 148699140381，22:19:22 开始扫、22:28:46 `The operation was canceled.`）；
  - 同分支此前 48399562155（`83b4bc347a`）、48389242395、48365727983、48365559594、48362629941、48357510401、48331660834 全部 cancelled；
  - 同一时段普通功能分支（几个提交）都绿。
- 不是泄密：本机提交钩子的 `secret guard (staged)` 每次提交都过；CI 侧是没扫完就到点。
- 不挡合并：develop 规则集必过检查只有 `gate`；`no-tracked-secrets` 不在 `ci-required` 的 needs 里。
- **[x] ① 已修复**（已核实合入 `develop @ d0668e7b`：`tool/git_hooks/secret_guard.py:140-228` 已改为单次 `git cat-file --batch` + `prefetch()` 单轮预取缺失 blob）— 方向：一次 `git cat-file --batch` / 一次 `git log -p` 批量取改动 blob（不要逐提交逐文件触发 lazy fetch），或对 `ci` 模式先预取 `BASE..HEAD` 涉及的 blob；必要时按范围大小放宽上限。
- **[x] ② 已加自动化测试**（已核实合入 `develop @ d0668e7b`：`fushi/test/build/baked_secret_files_untracked_guard_test.dart:700-728` 通过 `GIT_TRACE2_EVENT` 断言 `secret_guard.sh ci` 仅执行 `expect(fetches, 1)`）— 修好后加一个范围含数百提交的 fixture 测耗时上界（或至少断言 blob 只取一次）。
