## BUG-6792 · dict-media-percent-encoded-path
- **报告**：2026-12-24（用户：「好像好多地方没数据渲染出来」，明鏡「活用表（口語）」只有标题、没有表格）
- **真实性**：✅ 真 bug。词典 HTML 的资源引用是 URL，非 ASCII 文件名写成百分号编码（`appendix/images/%E5%8F%A3%E8%AA%9E_1.png`），MDD 里的资源名是原名（`口語_1.png`）；`dict-media.js` 明写不解码，`native/fushidicts/fushidicts_src/query.cpp` `get_media_file` 也只按原样查，于是整张图取不到。实测明鏡抽样 178 处图片引用里 125 处、漢辞海 133 处里 4 处要解码才找得到。
- **[x] ① 已修复** — `get_media_file`（所有取图面的唯一入口：查词弹窗、翻阅、应用外查词窗、扩展、服务端）先按原名找，找不到再按解码后的名字找。
- **[x] ② 已加自动化测试** — `native/fushidicts/tests/media_import_query_test.cpp`
- **备注**：不用重新导入词典。
