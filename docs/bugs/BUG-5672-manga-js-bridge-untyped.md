## BUG-5672 · manga-js-bridge-untyped
- **报告**：2026-12-01（架构审计 2026-11-28 manga-ocr「manga-js-bridge-untyped」，arch/manga-io 遗留）
- **真实性**：✅ 成立：漫画阅读器与页面 DOM 之间是无类型桥——`fushi/lib/src/media/manga/manga_overlay_html.dart`（4014 行 Dart 字符串）里定义 23 个 `window.__manga* =` 钩子，`manga_bubble_focus_js.dart` / `manga_bubble_zoom_js.dart` 另有一批；宿主 `fushi/lib/src/media/manga/reader/manga_fushi_page.dart` 有 32 处拼 JSON 的 `evaluateJavascript`（例 `_replaceSpreadOcr`），JS → Dart 回调各自 `jsonDecode` 再手取字段。两端契约（钩子名、参数形状、回调 payload）没有单一定义，每次修桥都要配一条源码守卫或 node 脚本测试。
- **[ ] ① 未修复** — 根本方案（审计修正版）：页面脚本搬成资源文件（`fushi/assets/manga_reader/*.js`，同 `assets/lnreader`），Dart 端一份 sealed `MangaDocCommand` / `MangaDocEvent`（toJson / fromJson，带协议版本），JS 只暴露 `window.__manga.dispatch(cmd)` 与一条 `onMangaEvent` 回调；模板里插的运行时值（主题、l10n、设置）改成初始化命令下发，避免首帧闪；32 处拼串调用与各回调的手工 `jsonDecode` 全删，命令名由 Dart 生成的 JS 常量表保证两端一致。现有 node 测试与源码守卫先迁到 dispatch 协议再删旧钩子，不先删后补。规模 L，且宿主改动集中在 `manga_fushi_page.dart`（漫画页 State 拆分同一文件），本轮未做。
- **[ ] ② 未加自动化测试** — 做时补：命令 / 事件 sealed 类型的 round-trip 单测；「Dart 端没有 `evaluateJavascript` 拼 `window.__manga` 字符串」的源码守卫；node 跑真实资源脚本验证每个 Command 变体都有 dispatch 分支。
- **备注**：与漫画页 State 拆分（第 4 批）同文件，建议一起排期。
