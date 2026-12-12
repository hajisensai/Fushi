## BUG-5764 · 源码守卫在原文上 `indexOf` 截方法体再 `contains`，注释掉要求的那一行照样绿
- **报告**：2026-12-02（来源：#4785 第三轮复审 nit「`video_mobile_controls_margin_test` 的 `mobileThemeBody` 靠 indexOf 截取」，
  分支 fix/devreds-nits-reader-media）
- **真实性**：✅ 测试侧缺陷，与 BUG-5760 / BUG-5762（正则取块）同一类，只是不走正则、`regex_declaration_body_guard_test`
  管不到。典型写法：`final int start = src.indexOf('Foo _bar(');` → `src.indexOf('\n}', start)` 或大括号计数截出一段 →
  `expect(body, contains('x: y'))`。截出的体带着注释，把要求的那一行注释掉 `contains` 照样命中；签名前放一段注释掉的同名
  方法，`indexOf` 先命中诱饵。盘点：`fushi/test/` 下同时用 `.indexOf(` 与 `.substring(` 且读源码文件的约 1000 个文件
  （`grep -rlE "\.indexOf\(" test | xargs grep -lE "\.substring\(" | xargs grep -lE "readAsStringSync|readVideoFushiSource|readPartCorpus"`），
  其中相当一部分是这种截体守卫（例：`fushi/test/pages/video_double_tap_seek_guard_test.dart:44-79` 的
  `bodyFromBrace` / `methodBody` / `methodBodyByName`，`fushi/test/build/online_source_session_guard_test.dart` 的
  「窄类型上没有取目录的方法」`body(code, header)`）。
- **[ ] ① 未修复** — 方案：Dart 语料一律改走 `fushi/test/helpers/dart_decl_ast.dart`（`DartSource.body` /
  `arrowExpression` / `initializer` / `namedArgumentIn` / `hasStatement` / `countExpressions` 判语句，注释不是 AST 节点），
  删掉各文件自带的 `bodyFromBrace` 一类截体 helper；再加一条 AST 守卫：`test/` 下对读入的源码文本做
  `indexOf` → `substring` 截段后 `contains` 的写法判红（`regex_declaration_body_guard_test` 的同类），存量按文件逐条清零。
  已在本分支先改完 `fushi/test/pages/video_mobile_controls_margin_test.dart`（整文件改成按语法树判命名实参 / 初值 / 三元门控）。
  量大（约千个文件），按目录分批做。
- **[ ] ② 未加自动化测试** — 计划：上面那条新守卫带「注释诱饵 / 注释掉的要求行」自检用例。
- **备注**：不改产品代码。
