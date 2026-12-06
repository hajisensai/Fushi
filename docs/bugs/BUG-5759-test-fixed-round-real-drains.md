## BUG-5759 · test/ 下约 100 处按固定轮数排空真实异步再断言（无条件封顶的 drain）
- **报告**：2026-12-02（来源：#4777 复审 nit 收口时的同类盘点，分支 fix/devreds-nits-reader-media）
- **真实性**：✅ 测试侧伪红源（不是产品缺陷）。形如
  `for (int i = 0; i < 5; i++) { await tester.runAsync(() => Future<void>.delayed(10ms)); await tester.pump(); }`
  之后直接 `expect(...)`：没有条件，等多少轮是猜的，机器满载时真实异步还没走完就断言。
  2026-12-02 盘点 `fushi/test/` 下约 101 个文件有这一写法（`grep -A2 -E "for \(int \w+ = 0; \w+ < [0-9]+; \w+\+\+\) \{"` 后接 `runAsync` / `Future.delayed`）；
  另有 `fushi/test/srs/srs_test_support.dart:43` `srsSettle` 的 `maxRounds` 到点静默返回（不报哪个条件没满足）。
  与本分支已收口的「`i < N && !cond` 预算轮询」是同一根因的另一形态：那一类已全部改成
  `untilListenable` / `pumpRealUntil` / `untilReal` 并由 `fushi/test/build/real_async_wait_ratchet_guard_test.dart`
  按 AST 禁止新增；这一类没有条件可等，要逐个找出断言真正依赖的状态再改，不能机械替换。
- **[ ] ① 未修复** — 方案：逐个文件找出 drain 之后断言依赖的状态，改成
  `pumpRealUntil(tester, () => <状态>, what: ...)`（或被测对象有信号时 `untilListenable`）；`srsSettle`
  到 `maxRounds` 改为 `fail` 并报出未静默的原因。全部改完后把 `real_async_wait_ratchet_guard_test.dart`
  的判据扩到「循环条件只有轮数上限、循环体 await 真实异步」。
- **[ ] ② 未加自动化测试** — 计划：上面的守卫扩展即是 ②。
- **备注**：不改产品代码；不涉及持久化 / wire。
