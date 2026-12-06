## BUG-5835 · 正则账本证据核验只核一条来源，能被同行拼接 / 同名调用绕过
- **报告**：2026-12-04（用户：#4830 第 13 次复审，集成方登记；用户要求停止该 PR 的复审循环后合入）
- **真实性**：✅ 真缺口（只在判据被故意写错时可利用，不影响现有账本数字）。`fushi/tool/test_flow/regex_ledger_monotonic.dart` 的 `verifyProof` → `followChain` → `_literalIn` 只要求终点区域子树里出现非 Dart 字面量，不要求值的**全部**来源都是它：`File('lib/main.dart').readAsStringSync() + ' notes.yml'`、三元两路、先赋后重赋、`split('.yml')` 都能放行；`_callArguments` 只比方法名，`Other().scan('a.yml')` 可冒充顶层 `scan` 的调用点，且只看判据报的那一个调用点。复审变异：审查 worktree 本地提交 db0956a340（`test/zz_chain/zz_chain_test.dart`），`regex_ledger_monotonic.dart ba6e0ed0d1` exit 0 两处放行。
- **根本方案**：放行改由脚本自己做保守、完整的来源枚举（判据链只当提示）：终点只认字面量或 `File(<字面量>)`+读取的固定形状；变量枚举初值与作用域内全部 `=` 赋值，形参枚举全部按词法作用域 / 接收者解析到该声明的调用点，函数 / getter 枚举全部 return，三元 / `??` / 集合每个分支各算来源，`+` / 插值每个操作数都要非 Dart，再加工调用（`split` 等）不放行；任一处追不进去即不放行。`noGroup` 同口径。上述五种写法各写一条必红单测。
- **[ ] ① 未修复** —
- **[ ] ② 未加自动化测试** —
- **备注**：#4830 已在 ba6e0ed0d1 合入（链核验挡住了跨函数 / 跨文件指无关字面量的伪造）。
