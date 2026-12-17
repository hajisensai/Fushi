## BUG-6111 · 圆角菜单首末行悬停高亮溢出轮廓
- **报告**：2026-12-12（拍板台 3oMJSJNnRr，Windows 牌组右键）
- **真实性**：✅ 真 bug。fushi/lib/src/utils/components/glass/fushi_glass_overlays.dart:1894、2846 将默认 Clip.none 传给带圆角的菜单 Material。InkWell 墨迹画在该层，子滚动视口不能裁它，首末行高亮越过圆角。
- **[x] ① 已修复** — 菜单 Material 必须依实际轮廓裁切悬停、聚焦和水波，保留显式指定的其他裁切级别。
- **[x] ② 已加自动化测试** — fushi/test/widgets/glass/fushi_context_menu_anchor_test.dart 在四种缩放组合验证实际承载墨迹的菜单层带形状且启用裁切。
- **备注**：待 Windows 真实指针复测。
