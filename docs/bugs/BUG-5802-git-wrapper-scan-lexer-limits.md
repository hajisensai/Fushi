## BUG-5802 · git 登记面守卫的包装扫描是语言无关的近似词法，几处边界会放过包装名的出现
- **报告**：2026-12-02（PR #4771 第五轮复审 nit：把「已知限制」只写在注释 / PR 正文里，没有登记）
- **真实性**：✅ 真限制（按代码确认；全仓当前 0 个实例）。`fushi/test/tools/git_entry_env_test.dart` 的扫描器不知道文件是什么语言，用一套语言无关的近似判「这里是代码还是字符串 / 注释」：
  - `_nonCodeMask`（`git_entry_env_test.dart:2314`）与 `_callArgs`（`:2063`）把 `//` 一律当行注释、把行首 / 空白后的 `#` 一律当行注释。Python 的整除 `a // b` 之后同一行的内容、Dart 里罕见的 `#symbol` 之后的内容都会被当成注释跳过，那里的包装名出现 / 实参不再判。
  - 单引号 / 双引号字符串必须在同一行闭合才算字符串（为了不把 Rust 生命周期 `'a` 当字符串开头）；Rust 一行里两个生命周期之间的代码会被当成字符串跳过。PowerShell here-string（`@' … '@`）不当字符串，里面的内容按代码扫（偏严，不会放过）。
  - shell / PowerShell 包装不按 import 跨文件追（`_fileKey`，`:1912`）：`. ./lib.ps1` / `source lib.sh` 引入的包装，调用点只靠命令词扫描（`_commandWordCall`，`:2439`，名字带 git 才按 git 扫）。
  - 包装经对象字段间接传（`self.runner = git` 之后 `self.runner(…)`）：赋值那一处按「当成值传走」判红，但同一对象上已有的别名字段不追。
- **[ ] ① 未修复** — 根本解是让扫描器按文件语言分词：`scanGitConfigRegistrations` 收文件路径，按扩展名选 Dart / Python / JS / Rust / shell / PowerShell 各自的注释与字符串规则（`//` 只在 C 系语言是注释、`#` 只在 Python / shell / PowerShell 是注释、Rust 的生命周期与字符字面量分开认），`_callArgs` 与 `_nonCodeMask` 共用同一个按语言的词法器；shell / PowerShell 的 `source` / 点源引入纳入 `_importKeys`。要动的是整套扫描器的入口签名与所有解析器自测（它们现在按「不知道语言」调），留待单独一轮做。
- **[ ] ② 未加自动化测试** — 按语言分词后，解析器自测补：Python `x = a // b; zz(…)` 同行的转发判红、Rust 两个生命周期之间的包装调用判红、PowerShell 点源引入的包装调用点按转发判。
- **备注**：这些边界都只会让包装名的个别出现「不判」，不会把已经认出的注册命令放行；BUG-5749 的钩子块自己清 git 变量（实跑 ④）兜住漏网的后果。
