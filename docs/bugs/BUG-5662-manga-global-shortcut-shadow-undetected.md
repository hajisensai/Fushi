## BUG-5662 · 漫画页解析 global 层快捷键，冲突检测却看不见：改键与全局命令撞键时设置页不报冲突
- **报告**：2026-12-01（架构审计 O4 `shortcut-dispatch-plan-scattered` 沿代码路径发现）
- **真实性**：✅ 真 bug。漫画页的键盘 / 鼠标解析阶梯是 manga → universal → **global**
  （`fushi/lib/src/media/manga/reader/manga_fushi_page.dart:428` 的 `_kMangaMouseLadder`、
  `:5067` 键盘 `??` 链里的 `scope: ShortcutScope.global`，均为修之前的行号），
  但设置页冲突检测读的是另一张手写表 `ShortcutScope.coactiveScopes`
  （`fushi/lib/src/shortcuts/shortcut_action.dart:107`，修之前），其中 manga 只和自己同组。
  于是把某个漫画动作改绑成 F11（`globalToggleFullscreen` 的默认键）或任一全局命令的键，
  设置页不报冲突，进漫画页后两者有一个永远触发不到。根因是「解析顺序」与「冲突检测」
  是两份各自手写的真相，没有任何东西让它们一致。
- **[x] ① 已修复** — 新建单一分派计划表 `fushi/lib/src/shortcuts/shortcut_surface.dart`
  （`ShortcutSurface` + 有序 `ScopeLayer`），注册表的 `resolve(surface, input)` 与
  `findConflict` / `shortcutBindingsConflict` 都从同一张表派生；删掉 `coactiveScopes`、
  抢占清单与各页面的 `??` 链 / 阶梯常量。分支 `arch/shortcut-dispatch`。
- **[x] ② 已加自动化测试** — `fushi/test/shortcuts/shortcut_surface_plan_test.dart`
  （漫画动作绑 F11 必须报与 `globalToggleFullscreen` 冲突，且漫画界面按计划解析；
  另钉五个平台的出厂默认表在每个界面零冲突）。
- **备注**：纯数据 / 解析层修复，未做真机复测。
