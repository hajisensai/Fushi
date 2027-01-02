# 文档索引

| 目录 / 文件 | 放什么 | 有效性 |
|---|---|---|
| [../CLAUDE.md](../CLAUDE.md) | agent 每轮都要守的硬规则 | 现行，唯一真相源 |
| [agent/](agent/) | 按主题拆开的规则与现状，索引在 `CLAUDE.md` 末尾 | 现行，跟着代码改 |
| [BUGS.md](BUGS.md) / [bugs/](bugs/) | BUG 登记，一个 BUG 一个文件；`BUGS.md` 是自动生成的索引，不手改 | 现行 |
| [specs/](specs/README.md) | 带日期的设计与实现方案 | 写下时的决定，现状以代码为准 |
| [plans/](plans/) | 跨多步的实施计划与批次记录 | 同上 |
| [reviews/](reviews/) | 审查报告、实测与选型记录 | 只反映当天的代码 |
| [design/](design/) | 设计稿与视觉参考 | 参考 |
| [archive/](archive/README.md) | 已经过时、只留作考古的文档 | 不作依据 |
| [release-notes/](release-notes/) | 正式版更新说明 | 发布时定稿 |
| [anki-placeholders.md](anki-placeholders.md) | 卡片字段占位符里需要解释格式的几个（目前是 `{subtitle-timings}`） | 现行 |
| [user-guide.md](user-guide.md) 及各语言版、[readme/](readme/) | 给用户看的说明与各语言 README | 现行 |
| [ai/](ai/README.md) | 给 AI 照着执行的操作流程（字幕、有声书、漫画配音、下载、整理、制卡等）；官网 fushi.moe/ai 是同一份 | 现行，命令、结构和链接由测试检查 |
| [mcp-external-ai.md](mcp-external-ai.md)、[android-external-lookup.md](android-external-lookup.md)、[tts-custom-http.md](tts-custom-http.md)、[srs-donation-data-format.md](srs-donation-data-format.md) | 对外接口与数据格式 | 现行 |

## 新文档放哪

- 每轮都要守的规则写进 `CLAUDE.md`，一两句话；细节、实测数据和拍板原文写进 `agent/`。
- 设计写 `specs/YYYY-MM-DD-<主题>-design.md`，实施步骤写 `-plan.md`。审查报告写 `reviews/YYYY-MM-DD-*.md`。
- 做完后仍然成立的事实要搬进 `agent/` 对应的文件，别让人去旧方案里找现状。
