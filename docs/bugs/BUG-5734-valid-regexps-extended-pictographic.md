## BUG-5734 · fushi_server dictionary_host.dart 的 \p{Extended_Pictographic} 被 valid_regexps 误报
- **报告**：2026-12-01（第 3 批 P0 #4752 定向 `flutter analyze --fatal-infos ../packages/fushi_server/lib` 时发现，与本 PR 改动无关）
- **真实性**：✅ 工具误报导致的分析红。`packages/fushi_server/lib/src/dictionary_host.dart:114` 的 `RegExp(r'\p{Extended_Pictographic}', unicode: true)` 在 Dart VM 上能编译且能匹配 emoji（本机 `dart run` 实测 `hasMatch('😀') == true`），但 Flutter 3.50.0 自带 analyzer 的 `valid_regexps` 规则报「Invalid regular expression syntax」（info 级）。带 `--fatal-infos` 分析 fushi_server 时因此必红。
- **[ ] ① 未修复** — 待定：确认 CI 的 analyze 是否同样报出；是则在该行写明理由的 `// ignore: valid_regexps`，或改用 analyzer 认得的等价写法（例如显式码点区间），并核对与 app 侧同款正则（如有）一致。
- **[ ] ② 未加自动化测试** — 修复时补一条 dictionary_host 去 emoji 行为的单测，防止改写成等价区间时漏码点。
- **备注**：命令与输出见 #4752 正文「验证」。
