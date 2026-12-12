## BUG-6064 · 音乐库重扫误删读取失败目录的曲目
- **报告**：2026-12-12（反馈 ZJpY2Oq-ka，HBK-AUDIT-225）
- **真实性**：✅ 真 bug。原 native/fushi_music/src/scan.rs:214-239 在目录打不开时报错，目录迭代与条目类型查询错误却被忽略。原 fushi/lib/src/media/music/music_library_scanner.dart:489-545 只汇总错误，拿成功结果当完整清单，故未读子树的旧曲目被软删，来源成员也被标为缺失。
- **[x] ① 已修复** — 原生端报告失败的具体路径，迭代失败拿不到名字时报所在目录。扫描收尾用规范路径逐级查未读范围，曲库和来源成员统一保留未能核实的旧项，正常重解析与同名前缀的兄弟目录仍独立对账。保留旧解析结果时不推进来源解析修订号。
- **[x] ② 已加自动化测试** — native/fushi_music/src/scan.rs 的 unreadable_entry_reports_incomplete_directory 注入迭代失败。fushi/test/media/music/music_library_scanner_test.dart 的 BUG-6064 验证单文件、子树、同名前缀、CUE 多曲、来源成员、修订号及下次恢复扫描。
