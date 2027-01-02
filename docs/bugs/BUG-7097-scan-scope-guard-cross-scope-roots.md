## BUG-7097 · 扫描范围守卫跨作用域串根、漏认经实例绕回的递归与模式变量遮蔽
- **报告**：2027-01-02（外部 PR #6390 及其审查）
- **真实性**：✅ 真 bug。根因 `fushi/test/helpers/scan_scope_scan.dart`：旧判据按名字在整个 import 闭包里平铺匹配，同名局部函数 / 库私有名互相串根（PR #6390 改成按库与词法作用域解析）。改完后还剩两处：`_reaches` 遇到类型定不下来的接收者直接断环，手写递归被标成只列一层，要求的声明范围变窄；`_resolveLocalDecl` / `_Writes` 不认模式声明与解构赋值，`final (root, x) = f()` 之后的 `root` 落到同名顶层常量，报出错误的根。
- **[x] ① 已修复** — 实例调用按动态分派取全部可能目标（类型未知取所有同名实例方法，类型已知取该类型、子类覆写与适用的 extension），类型参数与 typedef 按未知处理；模式变量参与词法解析并记追不到，解构赋值与 `for (x in xs)` 记为算不出的写。
- **[x] ② 自动化测试** — `fushi/test/tools/scan_scope_declaration_guard_test.dart`：「经实例接收者绕回来的遍历按递归算」「模式声明的同名局部变量遮蔽外层声明」两组。
- **备注**：整份守卫在合入 PR #6390 后原有 11 条红，逐条核过：5 个账本条目现在追得到临时目录，删掉；`tool/bug.dart` 6 → 11 处（测试经 `bugRepoRoot` 设进去的 fixture 仓库根现在看得见，真追不到）；`storage_usage_main_isolate_io_test` 的转发包装登记 1 处；`manga_ocr_engine_probe_system_ocr_test` 拿 `'.'` 当卷目录，改成假路径；`sched_source.dart` 的出处随调用点先后变，改成优先取真写出根的文件；`suite_inputs.dart` 的 `_normalRoot` 空串分支直接还回入参（行为不变，合入 PR #6390 之前就红）。`patched_pub.dart` `gcStore` 的真仓用例改为按源码内容定位行，不再写死行号区间。
