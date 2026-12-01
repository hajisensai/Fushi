## BUG-5745 · wight-win 准备 pub get 报不受信任的装入点（errno 448），节点被反复派活
- **报告**：2026-12-02（dist 日志：wight-win 140 个批次 139 个 infra，准备阶段 `pub get` 报 `Exists failed, path = '...\.dart_tool\fushi_patched\fushi-subtitles\packages\asr_subtitles' (OS Error: 无法遍历该路径，因为它包含不受信任的装入点。, errno = 448)`）
- **真实性**：✅ 真问题，分两层。
  - **机器 / 会话层（推测，未能在 wight-win 上验证：它是 shim 节点，只接受固定动词）**：448 是 `ERROR_UNTRUSTED_MOUNT_POINT`，Windows RedirectionGuard 对「由更低信任上下文创建的 junction」拒绝遍历。`fushi/tool/patched_pub.dart` `ensureLink` 在 `.dart_tool/fushi_patched/` 下为每个打补丁的包建 junction（Windows 上的目录链接）；本机（非 ssh 会话）与 self-mac / self-linux 都正常，只有经 OpenSSH 进入的 wight-win 失败。公开报告（NousResearch/hermes-agent#61557）记录了同一错误只在 OpenSSH 会话出现、在该会话里重建 junction 后恢复。若是机主机器策略（RedirectionGuard 系统策略 / ssh 登录拿到受限令牌），仓库里修不了，需机主处理：用 ssh 账户本身重建 worker 目录，或调整该机的 RedirectionGuard / `LocalAccountTokenFilterPolicy` 设置（需管理员，本仓不做）。
  - **调度层（已验证，仓库内修）**：`fushi/tool/sched/sched_remote_ssh.dart` `_prepareStep` 把它当成「这个快照的依赖准备失败」（`SchedRemoteFailureKind.prepare`），只让同一 prepare key 30 分钟内不去这台；每个新依赖集合、每 30 分钟都会再派一次，换来的总是同一个失败。
- **[x] ① 已修复（仓库内能修的部分）**：
  - `patched_pub.dart` `ensureLink`：在 Windows 上建 / 复用 junction 后确认本进程能遍历；遇到 448 就在本会话里重建（junction 是别的会话建的情况可恢复），重建后仍 448 就抛出写明原因的错误，不再让 pub 报一句「Failed to update packages」。
  - `sched_worker_config.dart` `distMachineFailureLine` 识别「机器本身拒绝」的准备输出（untrusted mount point / errno 448），`_prepareStep` 报 `SchedRemoteFailureKind.machine`；`sched_daemon.dart` 把该节点标为不健康 6 小时（`kSchedMachineFailureFor`），期间探测通了也不恢复，`--status` 写明原因。
- **[x] ② 已加自动化测试**：`sched_worker_config_test.dart`（用 wight-win 的原始输出判定为机器失败，普通依赖失败不算）、`sched_daemon_test.dart`（machine 失败后节点不健康、探测不解除、到期后恢复）。
- **备注**：wight-win 若在本修复后仍报 448，说明是机器策略，需要机主处理，调度器会把它挂起 6 小时一轮而不是反复派活。
