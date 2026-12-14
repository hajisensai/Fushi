## BUG-6149 · 统计事实读取 lint 把字幕锚点表枚举当成直接查询
- **报告**：2026-12-14。#5164 的 [build](https://github.com/hajisensai/Fushi/actions/runs/49000815830/job/150741021232) 在加载 lint 插件分析包时退出 2。已有的 fushi_stat_fact_reads_via_service 警告点名 packages/fushi_engine/lib/media/audiobook/subtitle_body_anchor_remap.dart:355:21、433:71、516:38。
- **真实性**：✅ 已核实。packages/fushi_lints/lib/src/rules/stat_fact_reads_via_service.dart:178–204、251–266、277–316 匹配表名并递归收集常量列表和对象字段，因而把 favorite_sentences 的枚举声明、values 和 switch 分支都当成查询。实际读取在 subtitle_body_anchor_remap.dart:521 走 getFavoriteSentenceRowsAnchoredInBook，已登记在 packages/fushi_lints/lib/src/ledger/stat_fact_reads_via_service.dart:144。合并基线 746b88c028、develop 3d3b7102c7 和 d3c4a8a2a2 的源文件都是 94143989f7。
- [ ] ① 区分枚举元数据与实际 SQL / 表读取表达式，保留经常量拼装查询的拦截。
- [ ] ② 补上表名枚举、values、switch 和实际拼装查询的正反例，复跑启用插件的包分析。
