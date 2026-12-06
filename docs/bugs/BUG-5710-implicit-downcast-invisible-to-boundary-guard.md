## BUG-5710 · 收窄边界守卫看不见没写 as 的隐式下转型（需 strict-casts）
- **报告**：2026-12-01（架构重构 prefs-core 跟进 PR #4738，BUG-5657 拆出的遗留项）
- **真实性**：✅ 真问题（守卫的覆盖缺口）。`fushi_boundary_failures_are_exceptions`
  （`packages/fushi_lints/lib/src/rules/boundary_failures_are_exceptions.dart`）认的隐式 `Error` 来源是
  `dynamic` / `Object` 上的 `as` 与 `dynamic` 上的 `!`（`packages/fushi_lints/lib/src/rules/not_loaded_throws.dart`
  `_ResolvedSites.visitAsExpression` / `visitPostfixExpression`）。没写 `as` 的隐式下转型
  （`final String s = json['k'];`，`dynamic` 赋给具体类型）在已解析 AST 里没有对应节点，形状不符时同样以
  `TypeError` 穿过 `on Exception` 边界，规则看不见。
- **[ ] ① 未修复** — 根本解：挂了插件的全部包（app 与 `ScratchRootReach.packages`）的 `analysis_options.yaml`
  打开 `analyzer: language: strict-casts: true`，让每处隐式下转型都必须写成显式 `as`（或改走类型化解析层）；
  写成 `as` 之后上面的规则就能看见并计入账本。会动到全部挂了插件的包的大量 `dynamic` 赋值，要单独一批做。
- **[ ] ② 未加自动化测试** — 打开后由分析器本身报错兜底；门（`packages/fushi_lints/tool/gate.dart`）加一条
  「挂载点的 analysis_options 必须开 strict-casts」检查，防止被关掉。
- **备注**：BUG-5657 的守卫与账本已在 PR #4738 落地，本条只补「隐式下转型」这一种来源。
