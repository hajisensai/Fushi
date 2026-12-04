## BUG-5856 · dist-worker-prepare-python-missing
- **报告**：2026-12-05（develop 收尾合并任务：dist_test / heavy analyze 外包时每批都看到）
- **真实性**：✅ 真问题（环境 + 脚本前置条件）。`fushi/tool/dist_test/worker_prepare.sh:168-172`「vendored binaries」阶段先试 `python3`、不可用就直接调 `python`；wight-win（`ssh-shim`，Git Bash）上两者都没有，报 `worker_prepare.sh: line 172: python: command not found`，prepare 以 127 失败，该节点整批单元改派别处（`prepare on wight-win#1 failed (exit 1)`）。结果是 wight-win 实际上一直不分担 test / analyze，本机与其他节点内存吃紧（同日多次 `no result (memory …)`、本机 analyze 子进程崩溃）。
  - 脚本侧同类缺口：Windows 上标准的 Python 入口是 `py` 启动器，脚本不认；缺 Python 时也不在 prepare 前置检查里给出可读的「这台 worker 缺 Python」，而是到第三个阶段才 127。
- **[ ] ① 未修复** — 根本解：worker 前置条件（Python、perl 等）收成一处探测（同 `stepProcessesUnavailable` 的做法），Windows 认 `py -3`；缺了在接入 / 体检时就把该节点标为不可用并说明原因，而不是每批 prepare 失败再改派。wight-win 本机补装 Python 需要机主操作。
- **[ ] ② 未加自动化测试** — 计划：`dist_test` 的 worker 体检用例覆盖「缺 Python → 节点不可用、原因可读」。
- **备注**：ssh-shim 拒绝任意命令（`error: rejected request`），无法从这边直接确认 wight-win 装了什么。
