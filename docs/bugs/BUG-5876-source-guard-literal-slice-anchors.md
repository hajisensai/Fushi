## BUG-5876 · 源码守卫按字面量 indexOf / 相邻成员切片钉旧文件位置，拆一次红一片
- **报告**：2026-12-06（架构重构第 6 批 guard-anchors 流；第二轮收口为这类红修了 11 个提交）
- **真实性**：✅ 真（测试结构缺陷，非用户可见错误）。test/ 下的源码守卫大量写成
  `src.substring(start, src.indexOf('\n  void next', start))`：左边界锚在被测成员签名上，右边界锚在「它后面紧挨着的成员 / 字面量」上，
  读的文件也写死成成员当时所在的那个文件（如 `lib/src/models/app_model.dart`）。成员一被拆进新的 host / controller、邻居一改名、
  中间插进新成员，守卫就切错或找不到——切短让要求型断言假红，切长让禁止型断言读到邻居而假红 / 被邻居喂绿。
  盘点（2026-12-06，`fushi/test/helpers/literal_slice_scan.dart` 判据）：1064 个文件 2127 处；其中读 `app_model.dart` 的 81 个文件 183 处。
  已有的「按结构取声明」工具 `fushi/test/helpers/dart_decl_ast.dart` 的 `DartSource` 只认单文件、只取函数体、找不到时不给新落点，
  `fushi/test/helpers/app_model_init_source.dart` 还在用签名文本锚（`methodBody(source, 'Future<void> initialise()')`），
  没有任何机制阻止新守卫继续写字面量切片。
- **[ ] ① 部分修复（PR 见 arch/b6-guard-anchors）** — 机制：`DartSource` 收成 Dart 源码守卫取声明的唯一入口
  （`DartSource.library` 跟 `part`；`declaration` / `declarationCode` / `typeCode` 按「类型 + 成员名」或顶层名取函数 / 方法 / getter /
  setter / 构造器 / 字段 / 顶层量；找不到时列出本源码与 `lib/` 下同名声明的落点）；`appModelInitSteps` 改走语法树；
  新增棘轮 `fushi/test/build/literal_slice_ratchet_guard_test.dart` + 基线 `literal_slice_baseline.tsv`（只减不增，少了也要下调）。
  读 `app_model.dart` 与本轮拆出的 host / controller 的守卫按棘轮逐个迁移，余量留在基线里，下一轮继续清。
- **[x] ② 已加自动化测试** — `fushi/test/build/literal_slice_ratchet_guard_test.dart`（判据自检 + 全 test/ 棘轮）、
  `fushi/test/helpers/dart_decl_ast_test.dart`（按类型 + 成员名定位、跨 part、缺 part 就红、找不到时报出 lib/ 新落点）。
- **备注**：非 Dart 语料（JS / Kotlin / Swift / C++）用 `source_guard.dart` 的 `methodBody`（花括号配对），不在 `DartSource` 范围。
