## BUG-6341 · 查词服务器全部断连且本机无结果时误报未找到词条
- **报告**：2026-12-22（反馈 l8XiNtgTQu，漫画查词浮层）
- **真实性**：✅ 代码路径确认。修前 `fushi/lib/src/models/dictionary_lookup_service.dart:759–761,836–855,1082–1085` 在首次全断连时捕获传输异常返回 null，已知离线时跳过查询，均与在线未命中走同一空结果。`dictionary_popup_layer.dart:2708`、`home_dictionary_page.dart:1729`、`popup_settings_injection.dart:1318` 无法区分。
- **[x] ① 已修复** — 查询时分别记录传输全失败和已知离线，空查结果携带仅本次显示的状态。查词浮层、首页与 WebView 复用互联不可达提示。保留本机命中，不向本机缓存、历史或线上载荷写入连接状态。
- **[x] ② 已加自动化测试** — `app_model_remote_reachability_test.dart` 回环服务器断连、冷却、本机查询、历史及重连，`base_source_page_nested_popup_flash_test.dart` 检查真实浮层空态，`dictionary_popup_entries_fetch_test.dart` 检查 WebView 按次更新。
- **备注**：截图中的词是否实际收录及该次查询与断连的时间对应关系尚未确认。此项只修误导性提示，不保证任意查询在恢复连接后都有结果。
