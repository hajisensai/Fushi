## BUG-5988 · dist 批次的 flutter test 进程中途崩溃，没有 done 事件，整批记红
- **报告**：2026-12-08（agent 实测：#5028 在同一 head `fa69ee5524` 上连跑两次 local gate，两次都只因一批崩溃而判红，崩的地方不同）
  - 第 4 次：local 第 1 批（40 个 suite）80 秒后 `flutter test` 以 255 退出，0 个测试，stderr 为空，jsonl 只有 loading 事件。同样 40 个 suite 单独重跑：退出 0，761 个通过，5 个跳过。
  - 第 5 次：self-mac 第 7 批（53 个 suite）跑完 655 个测试后，3 个 suite 在 loading 时报 `Bad state: Cannot close sink while adding stream.`，栈顶是 `package:flutter_tools/src/test/flutter_platform.dart 773:43 FlutterPlatform._startTest`，随后没有 done 事件。dist_test 把这批里 11 个红 suite 拿到 local 重跑，全部 `only red on self-mac`。
- **真实性**：⚠️ 待定根因。从现象看是 flutter_tools 自身的问题（一个 race，或本机负载高时子进程起不来），不是被测代码的问题。目前定性为伪红，但两次连续出现，已经实际挡住合并。
- **[ ] ① 未修复** — 要查的方向：一是 `FlutterPlatform._startTest` 在测试进程起不来时会关一个还在 addStream 的 sink，这个 race 有没有上游 issue 和补丁（可以纳入 patched SDK）；二是本机 255 那次没有任何输出，要在 worker 侧留住 flutter_tools 的 crash log（`flutter_*.log`）。
- **[ ] ② 未加自动化测试** — 先找到能稳定复现的条件。
- **备注**：BUG-5987 是同一次 gate 里另一个挡路的问题。
