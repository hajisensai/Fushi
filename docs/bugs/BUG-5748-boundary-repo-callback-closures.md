## BUG-5748 · 边界规则不派生交给本仓库函数、在调用处同步执行的闭包
- **报告**：2026-12-02（架构重构 prefs-core 跟进 PR #4738 第三次复审：「闭包体不算」对同步回调不成立）
- **真实性**：✅ 真问题（守卫覆盖面缺口）。`fushi_boundary_failures_are_exceptions` 与它复用的
  `packages/fushi_lints/lib/src/rules/not_loaded_throws.dart` 派生，原先整体不进闭包体
  （`_ResolvedSites.visitFunctionExpression` / `_ParsedSites.visitFunctionExpression` 为空），理由是「闭包不在调用处
  执行」。这对同步回调不成立：`(j['items'] as List).map((e) => Foo.fromJson(e as Map<String, dynamic>)).toList()`
  这种最常见的解码写法里，强转在边界的 `try` 里同步失败、以 `TypeError` 穿过 `on Exception`。
  本 PR 已把**交给 SDK 同步回调成员**（`dart:core` / `dart:collection` 的 `map` / `where` / `forEach` / `fold` /
  `sort` / `List.generate` / `Map.update` 等，`syncCallbackMembers`）的闭包与 tear-off 并入调用点所在的体。
  剩下的一半：交给**本仓库**函数、由被调方在体内同步调用的闭包（如 `_withLock(() => …)`、`guard(() => …)`）
  仍不派生——要按被调方体内是否同步调用该形参（不在嵌套闭包里、不是 async 体里 await 之后）派生，跨库时要在解析树
  世界里按形参认调用；`parseUntrusted` / `parseRemoteJson` 的解码回调按声明库 + 名字豁免（与 `isRuntimeError`
  的白名单一样按类型认）。
- **[ ] ① 未修复** — 方案：`_Language` 增加「被调方 [callee] 在体内同步调用第 i 个形参」的派生（同世界查已解析体，
  别的库查解析树，结果按会话缓存）；`_enterInlineClosure` 的判据由「SDK 同步回调成员」扩成「SDK 同步回调成员，
  或同步调用该形参的本仓库可执行体（`parseUntrusted` 除外）」。
- **[ ] ② 未加自动化测试** — 在 `packages/fushi_lints/test/boundary_failures_are_exceptions_test.dart` 补
  「本仓库同步高阶函数的闭包里的强转被报、`parseUntrusted` 回调与异步回调不报」。
- **备注**：BUG-5657 的隐式来源一半在这条修完之前不算完整覆盖；见 BUG-5657「管不到的」。
