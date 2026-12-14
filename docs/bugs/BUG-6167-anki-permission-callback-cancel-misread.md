## BUG-6167 · 权限回调被取消（空数组）时误判为永久拒绝
- **报告**：2026-12-15（外部 PR #5240（Dorothy-ARM，kuma3 Anki / 并行版 AnkiDroid 兼容）带出，接手分支 dec/takeover-pr5240 核实）
- **真实性**：✅ 真 bug（根因 `fushi/android/app/src/main/java/app/fushi/reader/AnkiChannelHandler.java:45`（develop）请求码是 0、`:712` 只看 `grantResults[0]`：系统中断请求时回调的空数组被当成拒绝，rationale 又是 false，于是报「永久拒绝」；也不核对回调里的权限名是不是本次请求的那个）
- **[x] ① 已修复** — 专用非零请求码；先判空 / 长度不一致（= 取消 → denied）；按 `permissions[]` 找本次锁定的权限名；拒绝时按同一权限名的 rationale 分普通 / 永久拒绝；发起前核验权限定义与 provider 归属、本包声明，缺一回 unavailable。沿用原 PR 4650cbb4d4，提交 fdf1891735b 收成单一路径
- **[x] ② 已加自动化测试** — `fushi/test/android/anki_kuma3_handler_contract_test.dart` 场景 `permission-callback-cancellation-identity-and-preflight`；`packages/fushi_anki/test/ankidroid_permission_flow_test.dart`
- **备注**：「普通拒绝也引导去系统设置」的 UI 改动不随本条带入（拍板台待定），仍按 BUG-2098 原设计只在永久拒绝时给「去设置」。
