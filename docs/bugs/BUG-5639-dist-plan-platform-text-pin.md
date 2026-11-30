## BUG-5639 · dist 排布器按源码文本判平台：用例文件里出现一次 `Platform.isWindows` 就整个钉到 Windows，逐用例的 `testOn:` 不看
- **报告**：2026-11-30（agent 自查：arch/storage-usage-snapshot 返修时发现，wave1f 复审要求登记）
- **真实性**：✅ 真 bug（代码路径推导）。根因 `fushi/tool/test_flow/dist_plan.dart:53`：`_platformCheck` 对整个用例文件做文本匹配，`scanSuiteRequirement`（:66）见到任何一处 `Platform.isWindows` / `Platform.isMacOS` 就把整个文件只排到对应平台；平台声明只认文件级 `@TestOn`（:54），逐用例 / 逐组的 `testOn:` 命名参数完全不看。两种后果：
  - 只为取可执行文件名（`Platform.isWindows ? 'dart.exe' : 'dart'`）判了一次平台的文件，被钉在 Windows 上，里面 `testOn: '!windows'` 的 POSIX 用例在 dist 里永远没人跑（`fushi/test/sync/obfuscating_sync_backend_test.dart` 原来就是这样，槽位的 POSIX flock 路径本地 dist 从没跑过）；
  - 反过来，用 `testOn:` 把 Windows / POSIX 断言拆成两条用例、正文不判平台的文件算「任意 worker 跑一次」，落到哪台就只跑那一半。
  - 现状规模：`fushi/test` 下 256 个用例文件含 `Platform.isWindows|isMacOS`，4 个用逐用例 `testOn:`。
- **[ ] ① 未修复** — 方案：排布依据改成 package:test 自己的平台声明，与 runner 判断一致：解析文件级 `@TestOn` 与逐用例 / 逐组的 `testOn:` / `skip:` 平台条件（用同一个 `platformsAdmittedBy` 求值），要求的不再是「每个列出的平台都跑一次」，而是「每条声明都至少落在一台有 worker 的平台上」的覆盖集；正文里的 `Platform.isX` 不再钉平台，改由守卫要求「按平台不同的断言写成带 `testOn:` 的用例」，存量 256 个文件按守卫逐批迁。改动会换掉大量文件的排布机器、并给测试写法加一条新约束，要和 dist 的批量估算（`distChunkBudgetMs`）一起设计，不在 arch/storage-usage-snapshot 里做。本 PR 只把两处取 dart 可执行文件名的写法收进 `fushi/test/helpers/sdk_dart_executable.dart`（扩展名取自当前进程，不判平台），`obfuscating_sync_backend_test` 因此不再被钉住。
- **[ ] ② 未加自动化测试** — 修复时在 `fushi/test/tools/dist_plan_test.dart` 加：正文只有取文件名的平台判断不钉平台；`testOn: 'windows'` 与 `testOn: '!windows'` 两条用例的文件排到 Windows 与一台 POSIX worker 各一次；文件级 `@TestOn` 仍是硬约束。
- **备注**：`fushi/test/tools/heavy_lease_test.dart:1194` 与 `packages/` 下几个包的同名 helper 也在用例或 support 文件里判可执行文件名；包里的 support 文件不在用例文件里，不触发钉住。
