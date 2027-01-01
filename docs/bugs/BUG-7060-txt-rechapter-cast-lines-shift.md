## BUG-7060 · TXT 书换分章写法后，朗读选角里逐句指定的角色对到别的句子
- **报告**：2027-01-01（开发者复核登记，反馈 _vkBq6s-Jy）
- **真实性**：✅ 真 bug（根因 `packages/fushi_engine/lib/epub/epub_importer.dart` 换分章的事务只迁数据库里的锚；选角表是文件，行键是「章号:章内位置」，叙述视角 / 句首补字 / 已标注章 / 头像出处也按旧章存着，没人迁）
- **[x] ① 已修复** — 新增 `packages/fushi_engine/lib/tts/cast/text_split_cast_remap.dart`，和数据库锚用同一份对照一起迁；写失败时数据库、书目录、选角表一并退回
- **[x] ② 已加自动化测试** — `fushi/test/media/audiobook/text_split_anchor_remap_test.dart`（含选角写失败整体回滚）
- **备注**：反馈正文是空的，位置按标题与代码定位
