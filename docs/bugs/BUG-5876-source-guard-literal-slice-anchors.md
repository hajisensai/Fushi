## BUG-5876 · 源码守卫按字面量 indexOf / 相邻成员切片钉旧文件位置，拆一次红一片
- **报告**：2026-12-06（架构重构第 6 批 guard-anchors 流；第二轮收口为这类红修了 11 个提交）
- **真实性**：✅ 真（测试结构缺陷，非用户可见错误）。test/ 下的源码守卫大量写成
  `src.substring(start, src.indexOf('\n  void next', start))`：左边界锚在被测成员签名上，右边界锚在「它后面紧挨着的成员 / 字面量」上，
  读的文件也写死成成员当时所在的那个文件（如 `lib/src/models/app_model.dart`）。成员一被拆进新的 host / controller、邻居一改名、
  中间插进新成员，守卫就切错或找不到——切短让要求型断言假红，切长让禁止型断言读到邻居而假红 / 被邻居喂绿。
  盘点（2026-12-06，`fushi/test/helpers/literal_slice_scan.dart` 判据）：test/ 下 914 个文件 1730 处。
  已有的「按结构取声明」工具 `fushi/test/helpers/dart_decl_ast.dart` 的 `DartSource` 只认单文件、只取函数体、找不到时不给新落点，
  `fushi/test/helpers/app_model_init_source.dart` 还在用签名文本锚（`methodBody(source, 'Future<void> initialise()')`），
  没有任何机制阻止新守卫继续写字面量切片。
- **[ ] ① 部分修复（PR 见 arch/b6-guard-anchors）** — 机制：`DartSource` 收成 Dart 源码守卫取声明的唯一入口
  （`DartSource.library` 跟 `part`；`declaration` / `declarationCode` / `typeCode` 按「类型 + 成员名」或顶层名取函数 / 方法 / getter /
  setter / 构造器 / 字段 / 顶层量；找不到时列出本源码与 `lib/` 下同名声明的落点）；`appModelInitSteps` 改走语法树；
  新增棘轮 `fushi/test/build/literal_slice_ratchet_guard_test.dart` + 基线 `literal_slice_baseline.tsv`（只减不增，少了也要下调）。
  读 `app_model.dart` 与本轮拆出的 host / controller 的守卫按棘轮逐个迁移（PR #4934：29 个守卫文件 + appModelInitSteps 的 6 个调用方，基线 914 文件 1730 处 → 894 / 1694），
  其中顺手修掉一处已在 batch6 上红的守卫（`floating_lyric_global_lookup_guard_test` 的 app 级路由锚点随 F7 拆走）、删掉一处死代码
  （`describe_mine_outcome_test` 的剔除函数已随 `remote_mine_result.dart` 独立）。
  **余项**：读 `app_model.dart` / F7 host 的守卫还剩 39 个文件 94 处，加上漫画 `page/` 控制器、阅读器控制器共 65 个文件 145 处；
  多数是方法体**内**按语句次序切（`substring(open, retirement)`、`case` 分支、schema 条目按 `id:` 切）或切 JS / XML / plist，
  要逐条改成语法树的语句 / 分支 / 命名实参判据，下一轮按基线继续清。
- **[x] ② 已加自动化测试** — `fushi/test/build/literal_slice_ratchet_guard_test.dart`（判据自检 + 全 test/ 棘轮）、
  `fushi/test/helpers/dart_decl_ast_test.dart`（按类型 + 成员名定位、跨 part、缺 part 就红、找不到时报出 lib/ 新落点）。
- **备注**：非 Dart 语料（JS / Kotlin / Swift / C++）用 `source_guard.dart` 的 `methodBody`（花括号配对），不在 `DartSource` 范围。
