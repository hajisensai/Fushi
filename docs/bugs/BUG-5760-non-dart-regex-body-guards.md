## BUG-5760 · 非 Dart 语料（C++/TS/JS/Rust/Java/pbxproj/CSS）的源码守卫仍用正则从原文抓块体 / 常量初值
- **报告**：2026-12-02（来源：#4778 复审 nit「正则从原文取声明体会被前置注释诱饵骗过」的同类盘点；#4785 复审把判据扩到
  「`=` / `=>` 后的初值捕获」与「`\{([^}]*)` 非右括号字符类」后重新盘点，分支 fix/devreds-nits-reader-media）
- **真实性**：✅ 守卫可被注释诱饵 / 注释掉的要求行骗绿（测试侧缺陷）。Dart 语料的同类写法已在本分支全部改成
  `fushi/test/helpers/dart_decl_ast.dart`（按 AST 取声明 / 初值 / 箭头体 / 语句），并由
  `fushi/test/build/regex_declaration_body_guard_test.dart` 禁止新增。剩下扫**非 Dart** 语料的条目（第三轮复审时盘点为
  约 70 个文件、100 余条：绝大多数是弹窗 / 阅读器 CSS 规则体 `selector\s*\{([^}]*)\}` 与通用规则解析
  `([^{}]+)\{([^{}]*)\}`，其余是 C++ runner / hook 常量与槽表、JS 脚本常量、Rust / TS 插件 SDK、Java 悬浮球常量、
  Kotlin Mihon 常量、Swift 小组件版本、Ruby podspec、Podfile.lock、子模块清单、pbxproj 构建设置），AST helper 用不上。
  前置一段注释掉的同名块 / 常量（`// interface Plugin { ... }`、`/* html, body { ... } */`、`// const kX = 1;`）会先被
  `firstMatch` 命中。
- **跟踪方式（第四轮复审后）**：守卫的判据改成「认用途」——按数据流追被匹配文本的来源，追到 `.css` / `.cpp` / `.yml` …
  就判为非 Dart、**不计入任何账本**。原先逐条登记的 `_nonDart` 表随之删除，只留两条判据看不出来源的
  （`_notDartSource`：调用方在别的文件的 YAML 扫描、Dart 文件里拼进来的 JS 语料）。也就是说：这一类**不再由守卫计数，
  新增也不会红**，由本 BUG 单独跟踪。没有另立「只减不增」账本的原因：判据分辨不出一处非 Dart 正则是否已经先掩掉
  注释（`maskCssComments(css)` 之后再取块是正确写法），在共享 helper 落地前，账本只会把正确的新写法一起拦住、又给
  不出可用的替代。
- **[ ] ① 未修复** — 方案：给 C++ / JS / TS / Rust / Java / CSS 各配一份等长掩码（`source_mask.dart` 已有
  `maskComments` / `maskJsComments` / `maskCssComments`），守卫一律「先掩注释、再配对取块 / 取常量」，抽成一个共享
  helper（取块、取常量都在掩码后的文本上配对括号，不用 `[^}]*` 猜边界）；pbxproj 走它的结构化解析。helper 落地后
  再给「非 Dart 语料上未经掩码的取块正则」立守卫。
- **[ ] ② 未加自动化测试** — 计划：共享 helper 补「注释诱饵不被认」的自检用例。
- **备注**：不改产品代码。偏好键守卫的 Dart 全库扫描器见 BUG-5762（已改成 AST）。
