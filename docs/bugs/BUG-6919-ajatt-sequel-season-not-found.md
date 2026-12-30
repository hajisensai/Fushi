## BUG-6919 · ajatt-sequel-season-not-found
- **报告**：2026-12-30（录 3.5.0 宣传片时发现：在线搜第三季第 50 集，来源里明明有，页面显示「没有找到字幕」）
- **真实性**：✅ 真 bug。根因 `fushi/lib/src/media/video/subtitle/ajatt_subtitle_provider.dart` 的 `rankAjattEntries`：检索词「薬屋のひとりごと」与第一季同名，就只留同名的一档，续作（「… 第3期」）在核对 AniList id 之前已被丢掉；`_confirmByAnilistId` 再按 id 把第一季排除，结果 0 条。凡是续作与第一季共用主标题的番都会这样。
- **[x] ① 已修复** — 有 AniList id 时先核对同名的，没有要找的那部就接着核对互相包含的（只认 id 确认的）；没有 id 时规则不变。
- **[x] ② 已加自动化测试** — `fushi/test/media/video/ajatt_subtitle_provider_test.dart`「检索词只与第一季同名、要的是第三季」。
- **备注**：
