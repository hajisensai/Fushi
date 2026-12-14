## BUG-6005 · 安卓平板漫画左右翻页：第一次点按翻页，之后点按只弹菜单
- **报告**：2026-12-03（反馈 gkG5IWnLHH，QQ 群转述：安卓平板设成左右翻页模式，第一次点按翻页正常，后续点按变成弹菜单，音量键翻页正常）
- **真实性**：⚠ 未能读码定位，需真机信息。点击翻页链路：`fushi/lib/src/media/manga/manga_overlay_html.dart` 的 `_onTap`（约 3350 行）——命中 OCR 字 → 查词；命中 `_tapZoneTurn` 热区 → `onMangaTurn`；命中不到热区（或「放大态」`_userZoomedIn()` 把 zone 置空，BUG-3634）→ 空白点语义 `_deferEmptyTap` → `onTapEmpty` 切悬浮栏。「后续点按只弹菜单」= 第二次起 zone 为 null，候选根因：(a) 翻页后 `ZOOM` 残留大于 `ZOOM_REST`（`_resetZoomForNewPage` / `_applyWidePolicy` 的静止倍率记账，约 1770-1850、2040-2070 行）使 `_userZoomedIn()` 为真；(b) 触点落在 `tapZoneLayout` 的中央非热区（`left_right` 布局中央是 `onTapEmpty`）而用户以为在热区内。读码两条都没有坐实。
- **[ ] ① 未修复** — 需要：App 版本、平板型号 / Android 版本、漫画「点击区域」布局设置、缩放相关设置（默认缩放、宽页自动放大 / 切半）、是否开了「显示点击区域」提示层、是否 e-ink 模式；最好附翻第二页时的 `onTapEmpty` 前后日志。
- **[ ] ② 未加自动化测试** — 定位后在 `manga_overlay_html` 的 JS 行为测试里补「翻页后再点热区仍翻页」。
- **备注**：已在反馈上向反馈人要复现信息。
