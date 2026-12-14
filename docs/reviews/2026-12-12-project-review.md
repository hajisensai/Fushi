# Fushi 项目审查 · 2026-12-12

## Scope

审查基线为 [develop 的 784cfdee42](https://github.com/hajisensai/Fushi/tree/784cfdee422b14dc361c367f064f004f0a7f8a54)。按 24 个方向并行追踪用户入口、持久化边界、异常分支和现有测试，另做 3 组独立复核，检查恢复、界面时序与后端操作是否已有保护。范围限于下列路径。

48 条发现已写入开发者反馈并逐条核对。优先建议验证覆盖恢复中断（201）、词典替换失败（213）、删除共享字幕（217）和删除未接管的下载记录（221）。这些路径可能影响用户原有数据或正在进行的任务。

**证据边界**　所有条目均为静态审查发现。本文是 `784cfdee42` 时点的快照，各条的 open 是该时点的状态，不随修复更新；修复进度以反馈台与修复 PR（#5155）为准。未运行应用、设备测试或故障注入。下列验证步骤尚待执行。链接指向需要开发者权限的处理台。

## Findings

| 范围 | 审查编号 | P1 | P2 | P3 |
| --- | --- | ---: | ---: | ---: |
| 数据库与备份恢复 | 201–204 | 4 | 0 | 0 |
| 配置、同步与复习 | 205–212 | 6 | 2 | 0 |
| 词典、字幕与文件整理 | 213–218 | 4 | 2 | 0 |
| AI 撤销、下载与更新 | 219–224 | 4 | 2 | 0 |
| 音乐、有声书与小说 | 225–230 | 1 | 5 | 0 |
| 视频播放与漫画进度 | 231–234 | 1 | 3 | 0 |
| 浏览器与在线源 | 235–238 | 0 | 4 | 0 |
| 启动、排行榜与统计 | 239–244 | 2 | 4 | 0 |
| 视频清单与命令行 | 245–248 | 0 | 3 | 1 |
| **总计** | **48 条** | **22** | **25** | **1** |

P1 优先排查数据损失、状态错配和核心流程阻断。P2 涉及可感知的错误结果、进度与恢复。P3 为命令行展示缺失。分级依据潜在影响，发生频率未经测量。

### 数据库与备份恢复

#### HBK-AUDIT-201 · 覆盖恢复中断后，旧主库可能配上备份的复习库

P1 · open · [反馈 `XMmaF-YTpF`](https://rank.fushi.moe/dev/f/XMmaF-YTpF)

覆盖导入先写含复习库计划的恢复标记，再替换主库。若在两步间退出，启动恢复会清理暂存主库，却继续安装备份复习库。旧档案可能找不到原卡片，旧复习库仍有回退副本。

- **依据**　[`fushi/lib/src/sync/backup_service/restore.part.dart:1323-1362`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/backup_service/restore.part.dart#L1323-L1362)、[`fushi/lib/src/sync/backup_service/restore.part.dart:2788-2791`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/backup_service/restore.part.dart#L2788-L2791)、[`fushi/lib/src/sync/backup_service/restore.part.dart:2888`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/backup_service/restore.part.dart#L2888)、[`fushi/lib/src/sync/backup_service/srs_restore.part.dart:305-320`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/backup_service/srs_restore.part.dart#L305-L320)
- **建议**　给整组恢复分配事务 ID，只有活主库已提交同一 ID 才重放复习库计划，否则撤销暂存。
- **验证**　两套库写入不同档案与卡片，在主库改名前后分别中断，连续启动两次，检查两库始终成对。

#### HBK-AUDIT-202 · 还原点回滚在记录日志前改名，异常退出可使活库失联

P1 · open · [反馈 `o_1oEiIP7y`](https://rank.fushi.moe/dev/f/o_1oEiIP7y)

检查活库是否可移动时，先改成 .rollback-probe 再改回。中途退出或第二次改名失败，恢复日志还没写，重启按原名找不到数据库，可能打开新空库。原文件可能仍在探测路径。

- **依据**　[`packages/fushi_core/lib/src/database/restore_points.dart:1105-1137`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/restore_points.dart#L1105-L1137)、[`packages/fushi_core/lib/src/database/restore_points.dart:1505-1510`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/restore_points.dart#L1505-L1510)、[`packages/fushi_core/lib/src/database/restore_points.dart:667-671`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/restore_points.dart#L667-L671)
- **建议**　取消无日志的改名，所有移动纳入可恢复协议，并安全识别已有探测残留。
- **验证**　给主库和复习库写标记，在两次改名间模拟退出，重开后核对标记和路径。

#### HBK-AUDIT-203 · 恢复回滚前的还原点时可能漏掉 WAL 中已提交的记录

P1 · open · [反馈 `u5oIC-vIHv`](https://rank.fushi.moe/dev/f/u5oIC-vIHv)

回滚前保留主文件及 WAL。再次选择该还原点时，SQLite 校验可读取 WAL，实际安装只复制主文件。若存在未写回主文件的已提交记录，校验通过也可能少数据。例如 Android 关闭主库后终止仍持有数据库的弹窗进程，可能留下非空 WAL。

- **依据**　[`packages/fushi_core/lib/src/database/restore_points.dart:1219-1225`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/restore_points.dart#L1219-L1225)、[`packages/fushi_core/lib/src/database/restore_points.dart:1474-1495`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/restore_points.dart#L1474-L1495)、[`packages/fushi_core/lib/src/database/restore_points.dart:1198-1206`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/restore_points.dart#L1198-L1206)、[`fushi/lib/src/sync/auto_backup/restore_point_catalog.dart:82-89`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/auto_backup/restore_point_catalog.dart#L82-L89)、[`fushi/lib/src/models/app_model.dart:2440`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/models/app_model.dart#L2440)
- **建议**　用 SQLite 一致快照生成自包含临时库，校验并安装同一份产物。
- **验证**　先落盘表结构，禁自动检查点并提交仅在 WAL 的记录，保留非空 WAL 后回滚再恢复，核对记录。

#### HBK-AUDIT-204 · 覆盖备份取消导入字体或发音库，仍可能替换本机登记

P1 · open · [反馈 `gGptXB21KO`](https://rank.fushi.moe/dev/f/gGptXB21KO)

普通备份中含两类资源，目标机覆盖时取消勾选。文件复制尊重本次选择，数据库回灌依据却只看导出时的排除项。结果本机文件还在，登记指向备份中的资源。

- **依据**　[`fushi/lib/src/sync/sync_settings_schema/backup.part.dart:1304-1308`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/sync_settings_schema/backup.part.dart#L1304-L1308)、[`fushi/lib/src/sync/backup_service/restore.part.dart:1198-1208`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/backup_service/restore.part.dart#L1198-L1208)、[`fushi/lib/src/sync/backup_service/restore.part.dart:1362`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/backup_service/restore.part.dart#L1362)、[`fushi/lib/src/sync/backup_service/restore.part.dart:1559-1565`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/backup_service/restore.part.dart#L1559-L1565)
- **建议**　从导入选择和包内内容生成统一计划，同时控制文件、登记与中断恢复。
- **验证**　源和目标放不同字体及发音库，两种导入设置开关下分别取消单项，检查原文件和目录登记保持一致。

### 配置、同步与复习

#### HBK-AUDIT-205 · 配置切换失败或中断后，激活 ID 与实际设置可能分属两个配置

P1 · open · [反馈 `lOVzheF5Cn`](https://rank.fushi.moe/dev/f/lOVzheF5Cn)

从 A 切到 B，先写 B 的 ID，之后提交偏好和词典，最后另写 Anki。若最后一步失败，只恢复 A 的 ID，仍生效的 B 设置可能在下次切换时写回 A。第一步后强退也会留下不一致。

- **依据**　[`fushi/lib/src/profile/profile_view_model.dart:394-405`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/profile/profile_view_model.dart#L394-L405)、[`fushi/lib/src/profile/profile_repository.dart:351-441`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/profile/profile_repository.dart#L351-L441)、[`fushi/lib/src/anki/anki_settings_drift_store.dart:32-33`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/anki/anki_settings_drift_store.dart#L32-L33)
- **建议**　在同一数据库事务提交身份与全部设置，成功后才通知消费者。
- **验证**　让 Anki 存储抛错，另测写入身份后中断，重新开库断言身份、偏好、词典、牌组全部一致。

#### HBK-AUDIT-206 · Android 常驻查词弹窗刷新时可能把新配置写回旧配置

P1 · open · [反馈 `cmEkfSV7lM`](https://rank.fushi.moe/dev/f/cmEkfSV7lM)

开启制卡，在 A 打开常驻查词弹窗，主进程切到 B 后再次外部查词。跨进程刷新重建视图模型，旧实例销毁时仍按 A 的 ID 快照，读取的共享数据库却已是 B 的实时设置，可能覆盖 A。

- **依据**　[`fushi/lib/popup_main.dart:164`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/popup_main.dart#L164)、[`fushi/lib/src/lookup/popup_dictionary_entry.dart:79`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/lookup/popup_dictionary_entry.dart#L79)、[`fushi/lib/src/profile/profile_view_model.dart:803-806`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/profile/profile_view_model.dart#L803-L806)、[`fushi/lib/src/profile/profile_view_model.dart:218-225`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/profile/profile_view_model.dart#L218-L225)、[`fushi/lib/src/profile/profile_repository.dart:205-247`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/profile/profile_repository.dart#L205-L247)
- **建议**　取消视图销毁时的无条件快照，由配置持久层按身份和版本在切换事务中保存。
- **验证**　双连接分别模拟弹窗与主进程，给 A、B 不同词典及牌组，刷新弹窗后切回 A，断言原设置保留。

#### HBK-AUDIT-207 · 互联删除部分失败后，重试可能误删重新导入的同键资产

P1 · open · [反馈 `7kvpJLeLLw`](https://rank.fushi.moe/dev/f/7kvpJLeLLw)

同批删除 A 成功、B 失败，整批基线不推进。主机重新导入相同 UID 的 A 后，下轮又按键删除当前 A。主机已执行但响应丢失也会导致重放。书籍有同类路径。

- **依据**　[`fushi/lib/src/sync/sync_orchestrator/tombstones.part.dart:256-296`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/sync_orchestrator/tombstones.part.dart#L256-L296)、[`fushi/lib/src/sync/interconnect_sync_backend/videos.part.dart:162-170`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/interconnect_sync_backend/videos.part.dart#L162-L170)、[`packages/fushi_engine/lib/sync/fushi_sync_server/video.part.dart:891-902`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/sync/fushi_sync_server/video.part.dart#L891-L902)、[`packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart:1014-1023`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart#L1014-L1023)
- **建议**　按主机和每次删除操作保存回执，主机原子去重并核对资产导入代次。
- **验证**　模拟部分失败及成功后丢回包，主机重新导入同键内容，再同步两轮，验证新资产保留且 B 可完成。

#### HBK-AUDIT-208 · 离线设备晚发布的删除可能永久跳过复核

P2 · open · [反馈 `HGGnfbJlso`](https://rank.fushi.moe/dev/f/HGGnfbJlso)

C 原有 X、Y。A 离线先删 X，B 在线后删 Y，C 先复核 Y，随后 A 上线。全局基线已推进至 Y 的删除时间，首次看到的 X 因时间更早被过滤。读取完整也不能保证离线变更已经发布。

- **依据**　[`fushi/lib/src/sync/sync_orchestrator.dart:1658`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/sync_orchestrator.dart#L1658)、[`fushi/lib/src/sync/sync_orchestrator.dart:1752-1778`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/sync_orchestrator.dart#L1752-L1778)、[`fushi/lib/src/sync/deletion_prompt.dart:491-499`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/sync/deletion_prompt.dart#L491-L499)
- **建议**　按通道、类型、资产键和删除版本记录复核结果，或使用能覆盖晚到事件的发布序列。
- **验证**　模拟三端按上述顺序同步，第二轮应提示 X，确认后第三轮不再重复提示。

#### HBK-AUDIT-209 · 复习重置后撤销，可能误撤另一设备的评分

P1 · open · [反馈 `1swWcTsq09`](https://rank.fushi.moe/dev/f/1swWcTsq09)

A 重置后另读卡片的最后日志作为撤销凭据。若 B 在这两次请求间对同卡评分，A 取到 B 的日志，撤销检查会接受这条最新日志，真正的重置仍生效。

- **依据**　[`fushi/lib/src/pages/implementations/srs/srs_review_page.dart:1463-1467`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/srs/srs_review_page.dart#L1463-L1467)、[`fushi/lib/src/srs/srs_remote_store_client.dart:1081-1083`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/srs/srs_remote_store_client.dart#L1081-L1083)、[`packages/fushi_engine/lib/srs/srs_remote_store.dart:1749-1753`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/srs/srs_remote_store.dart#L1749-L1753)、[`native/fushi_fsrs/src/store/gen4/cmd/writes_intent.rs:1021-1026`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/native/fushi_fsrs/src/store/gen4/cmd/writes_intent.rs#L1021-L1026)
- **建议**　让重置命令在写入时直接返回本次日志 ID，贯通本机与远端调用。
- **验证**　延迟主机的重置回包，插入 B 的评分后放行，确认 A 撤销被拒，B 的评分保留。

#### HBK-AUDIT-210 · 远程复习撤销失败丢失栈顶，再试会撤掉更早的操作

P2 · open · [反馈 `mbOO1zXVEu`](https://rank.fushi.moe/dev/f/mbOO1zXVEu)

连续评 A、B 两张卡。页面先弹栈再请求撤销 B，断网使请求未送达时只提示失败。联网后再按撤销，栈顶已是 A，结果 B 保留、A 被撤销。

- **依据**　[`fushi/lib/src/pages/implementations/srs/srs_review_page.dart:1324-1348`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/srs/srs_review_page.dart#L1324-L1348)、[`fushi/lib/src/srs/srs_review_undo.dart:52-55`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/srs/srs_review_undo.dart#L52-L55)、[`fushi/lib/src/srs/srs_remote_store_client.dart:468-475`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/srs/srs_remote_store_client.dart#L468-L475)
- **建议**　保留在途凭据至写入结果明确，未送达可重试，回包不明时用请求 ID 核对结果。
- **验证**　分别模拟请求未到达、回包丢失及成功后重载失败，确保重试只撤销 B 一次。

#### HBK-AUDIT-211 · Anki 媒体未传完仍显示同步成功，退出可能丢掉待传附件

P1 · open · [反馈 `tQiKov58FE`](https://rank.fushi.moe/dev/f/tQiKov58FE)

带音频的新卡完成集合同步后媒体上传失败，媒体错误仅保留在空闲消息中，已确认卡的日志被清除。未同步卡为零时退出或切号不再要求放弃确认，清理本机集合可能删掉尚未上传的附件副本。

- **依据**　[`native/fushi_anki_sync/src/main.rs:264-282`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/native/fushi_anki_sync/src/main.rs#L264-L282)、[`packages/fushi_engine/lib/anki_sync/anki_sync_session.dart:451-473`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/anki_sync/anki_sync_session.dart#L451-L473)、[`packages/fushi_engine/lib/anki_sync/anki_sync_session.dart:676-683`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/anki_sync/anki_sync_session.dart#L676-L683)、[`packages/fushi_engine/lib/anki_sync/anki_sync_journal.dart:193-205`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/anki_sync/anki_sync_journal.dart#L193-L205)、[`fushi/lib/src/anki/sync_client/anki_sync_client_section.dart:402-410`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/anki/sync_client/anki_sync_client_section.dart#L402-L410)
- **建议**　单独持久化媒体待传状态，补传成功才清理。让状态栏和退出保护感知它，避免重放已确认的卡。
- **验证**　用临时音频模拟集合成功、媒体失败，再重启、尝试退出及重试，核对附件与卡片数量。

#### HBK-AUDIT-212 · Anki 整库下载后重放本机卡片，字段重排会导致内容错位

P1 · open · [反馈 `Ib-Ndxqx2w`](https://rank.fushi.moe/dev/f/Ib-Ndxqx2w)

离线制卡后，另一端交换同名笔记类型的读音与释义字段。整库下载后重放只保留值数组，按新定义下标写入，读音和释义互换，字段减少还会截断。

- **依据**　[`packages/fushi_engine/lib/anki_sync/anki_sync_miner.dart:116-132`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/anki_sync/anki_sync_miner.dart#L116-L132)、[`packages/fushi_engine/lib/anki_sync/anki_sync_journal.dart:35-58`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/anki_sync/anki_sync_journal.dart#L35-L58)、[`packages/fushi_engine/lib/anki_sync/anki_sync_session.dart:445-467`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/anki_sync/anki_sync_session.dart#L445-L467)、[`native/fushi_anki_sync/src/main.rs:157-165`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/native/fushi_anki_sync/src/main.rs#L157-L165)
- **建议**　日志保留字段身份，按当前定义重排，缺失或歧义时保留待处理项。
- **验证**　构造整库下载前后的重排、删字段两种定义，断言写入正确或明确阻止确认。

### 词典、字幕与文件整理

#### HBK-AUDIT-213 · 词典覆盖更新先删旧本，发布或入库失败后无法恢复

P1 · open · [反馈 `RbXrr1XFZ0`](https://rank.fushi.moe/dev/f/RbXrr1XFZ0)

更新时先删旧词典元数据与目录，才发布暂存目录和写新行。若改名失败、复制时磁盘满或数据库提交失败，旧本已不可用。异名替换与另一本撞名时两本都可能受影响。

- **依据**　[`fushi/lib/src/pages/implementations/dictionary_dialog_page.dart:4308-4310`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/dictionary_dialog_page.dart#L4308-L4310)、[`fushi/lib/src/models/dictionary_import_manager.dart:780-801`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/models/dictionary_import_manager.dart#L780-L801)、[`fushi/lib/src/models/dictionary_import_manager.dart:832`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/models/dictionary_import_manager.dart#L832)、[`fushi/lib/src/models/dictionary_import_manager.dart:1209-1231`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/models/dictionary_import_manager.dart#L1209-L1231)
- **建议**　校验暂存产物，释放映射并保留可恢复旧目录，使用切换日志与元数据事务保证失败能回滚。
- **验证**　在目录发布、复制及数据库提交处分别注入失败，重启核对原词条、顺序和配置。

#### HBK-AUDIT-214 · Yomitan 标题含前导空格时导入成功却无法查词

P2 · open · [反馈 `gUejMvK4R6`](https://rank.fushi.moe/dev/f/gUejMvK4R6)

原生建目录时保留标题前导空格，Dart 对标题两端去空白。查找子目录失败就发布整个父目录，索引多嵌套一层，元数据仍报成功，查词引擎从根层找不到索引。

- **依据**　[`native/fushidicts/fushidicts_src/importer.cpp:1947-1969`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/native/fushidicts/fushidicts_src/importer.cpp#L1947-L1969)、[`native/fushidicts/fushidicts_src/importer.cpp:2119-2139`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/native/fushidicts/fushidicts_src/importer.cpp#L2119-L2139)、[`fushi/lib/src/models/dictionary_import_manager.dart:788-801`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/models/dictionary_import_manager.dart#L788-L801)、[`fushi/lib/src/models/dictionary_import_manager.dart:915-916`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/models/dictionary_import_manager.dart#L915-L916)、[`native/fushidicts/fushidicts_src/query.cpp:435-446`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/native/fushidicts/fushidicts_src/query.cpp#L435-L446)
- **建议**　直接使用原生返回的实际目录身份，显示名独立，发布前校验根层结构。
- **验证**　导入标题以空格开头的词典包，验证根层索引、重启查词和再次导入。

#### HBK-AUDIT-215 · 不同视频导入同名外挂字幕时会覆盖已绑定的副本

P1 · open · [反馈 `K6vbbMhVyA`](https://rank.fushi.moe/dev/f/K6vbbMhVyA)

不同目录的 01.srt 先后附加到 A、B。受管目录只按文件名复制，两个视频指向同一路径，重开 A 可能读到 B 的字幕。复制发生在解析前，第二份损坏也能破坏第一份。

- **依据**　[`fushi/lib/src/media/video/video_subtitle_attach.dart:110-126`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/video/video_subtitle_attach.dart#L110-L126)、[`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:2594-2598`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart#L2594-L2598)、[`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:5160-5165`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart#L5160-L5165)、[`fushi/lib/src/pages/implementations/video_fushi_page.dart:6947-6957`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi_page.dart#L6947-L6957)
- **建议**　给各绑定分配独立副本，验证后原子发布。保留同一视频同轨道重新拉取的替换语义。
- **验证**　先后附加内容不同的同名字幕，再用损坏文件重试，重开 A 必须仍显示原文。

#### HBK-AUDIT-216 · 从合集删除当前字幕，重开仍可能显示已删台词

P2 · open · [反馈 `kIabHj8awK`](https://rank.fushi.moe/dev/f/kIabHj8awK)

合集批量指派持久化了字幕源和台词缓存。从合集进入播放页删除当前外挂时只清指针，重开无源时命中旧台词，可能跳过默认探测。

- **依据**　[`fushi/lib/src/pages/implementations/subtitle_collection_panel.dart:1435-1454`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/subtitle_collection_panel.dart#L1435-L1454)、[`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:751-811`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart#L751-L811)、[`fushi/lib/src/media/video/backend/video_subtitle_store.dart:120-127`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/video/backend/video_subtitle_store.dart#L120-L127)、[`packages/fushi_core/lib/src/database/database_video_domain.part.dart:3781-3786`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/database_video_domain.part.dart#L3781-L3786)、[`fushi/lib/src/pages/implementations/video_fushi_page.dart:7068-7071`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi_page.dart#L7068-L7071)、[`fushi/lib/src/pages/implementations/video_fushi_page.dart:6935-6937`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi_page.dart#L6935-L6937)
- **建议**　让源变更和对应台词失效共用事务，缓存绑定源身份。
- **验证**　真实库批量指派后在合集页删除当前外挂，重开检查旧句消失、默认轨可选。

#### HBK-AUDIT-217 · 删除一个视频版本时可能把另一版本共用的外挂字幕原件删掉

P1 · open · [反馈 `bvaxIFctV9`](https://rank.fushi.moe/dev/f/bvaxIFctV9)

同目录有 EP01.mkv、EP01.mp4、EP01.ja.srt 和 EP01.zh.ass。保留的 mp4 只选择日语，删除 mkv 并勾选本地文件。匹配规则只排除更长主干，保留集合只含显式引用，未选的共享中文字幕也进入删除名单。

- **依据**　[`packages/fushi_engine/lib/media/video/video_book_repository.dart:1215-1251`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/video_book_repository.dart#L1215-L1251)、[`packages/fushi_engine/lib/media/video/video_local_files.dart:284-295`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/video_local_files.dart#L284-L295)、[`packages/fushi_engine/lib/media/video/video_local_files.dart:325-337`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/video_local_files.dart#L325-L337)、[`packages/fushi_engine/lib/media/video/video_sidecar.dart:237-256`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/video_sidecar.dart#L237-L256)
- **建议**　按目录确定所有潜在使用者，只有全部使用者都删除才清理共享字幕，整理改名共用相同归属规则。
- **验证**　用临时目录分别删除单个、全部版本，检查单删保留共享字幕，全部删除才清理。

#### HBK-AUDIT-218 · 视频整理提交后清理旧目录失败，会把文件搬回去却留下新路径

P1 · open · [反馈 `3zMlMsuOSo`](https://rank.fushi.moe/dev/f/3zMlMsuOSo)

文件已搬迁且数据库事务提交后，仍在同一个异常处理块里枚举旧目录。若目录恰被删除或不可列举，异常会触发反向搬盘，数据库却已指向新位置。

- **依据**　[`packages/fushi_engine/lib/media/video/organize/video_filename_organize_service.dart:656-687`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/organize/video_filename_organize_service.dart#L656-L687)、[`packages/fushi_engine/lib/media/video/organize/video_filename_organize_service.dart:709-718`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/organize/video_filename_organize_service.dart#L709-L718)、[`packages/fushi_engine/lib/media/video/video_book_repository.dart:835-872`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/video_book_repository.dart#L835-L872)
- **建议**　明确数据库提交边界，提交后的目录清理单独记录失败，不能再进入搬迁回滚。
- **验证**　提交后注入目录枚举异常，核对磁盘位置、库路径和撤销计划一致。

### AI 撤销、下载与更新

#### HBK-AUDIT-219 · AI 撤销创建或复制配置会误删用户后续保存的改动

P1 · open · [反馈 `7PCtuFk3_D`](https://rank.fushi.moe/dev/f/7PCtuFk3_D)

AI 复制 A 得 B，用户随后改名并修改 B。撤销时只查 ID 是否还在就确认删除，未核对后续修改。创建路径还可能把后来手选的 C 切回 A。导入撤销也缺少操作后状态比对。

- **依据**　[`fushi/lib/src/ops/op_descriptions_settings_more.dart:317-365`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/ops/op_descriptions_settings_more.dart#L317-L365)、[`fushi/lib/src/ops/op_descriptions_settings_more.dart:398-445`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/ops/op_descriptions_settings_more.dart#L398-L445)、[`fushi/lib/src/ops/ctl_settings_routes.dart:784-808`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/ops/ctl_settings_routes.dart#L784-L808)、[`fushi/lib/src/profile/profile_view_model.dart:466-499`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/profile/profile_view_model.dart#L466-L499)
- **建议**　在配置变更锁内比对版本、内容与激活选择，遇到后续修改应保留现状并说明冲突。
- **验证**　覆盖改名、改设置、第三档激活、覆盖导入后再编辑，断言撤销不删改后续工作。

#### HBK-AUDIT-220 · AI 撤销删除书签时会把原有的同网址书签误认成已恢复

P2 · open · [反馈 `13Uk0_OC8A`](https://rank.fushi.moe/dev/f/13Uk0_OC8A)

两个目录各有同网址书签。AI 删除 A 后立即撤销，B 被当成新加回的书签，撤销被标为已处理，A 的标题与位置未恢复。另在先删子项再删目录的逆序撤销中，父目录重建换 ID，使子项找不到原父级。

- **依据**　[`fushi/lib/src/ops/op_descriptions_web.dart:298-347`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/ops/op_descriptions_web.dart#L298-L347)、[`fushi/lib/src/ai/agent/ai_agent_toolbox.dart:319-330`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/ai/agent/ai_agent_toolbox.dart#L319-L330)、[`packages/fushi_core/lib/src/database/database_web_browser.part.dart:275-307`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/database_web_browser.part.dart#L275-L307)
- **建议**　用稳定身份和删除前基线区分原有项与新增项，逆序恢复时维护父子 ID 映射。
- **验证**　测试跨目录同网址、先删子再删父后整场撤销，以及用户事后主动重加。

#### HBK-AUDIT-221 · 删除未接管的选择性下载记录，会移除 qB 原有任务

P1 · open · [反馈 `0_LUlP8ZL7`](https://rank.fushi.moe/dev/f/0_LUlP8ZL7)

qB 已有相同种子。Fushi 选择部分文件下载，检测到已有任务而拒绝接管，记录仍有种子哈希。删除失败记录时即使选择保留文件，也会用哈希移除原下载或做种任务。这里丢失的是任务。

- **依据**　[`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:1791-1793`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart#L1791-L1793)、[`packages/fushi_engine/lib/media/video/download/video_download_pipeline/stage_enqueue.part.dart:192-202`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/download/video_download_pipeline/stage_enqueue.part.dart#L192-L202)、[`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:2781-2802`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart#L2781-L2802)、[`packages/fushi_engine/lib/media/torrent/qbittorrent_client.dart:617-625`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/torrent/qbittorrent_client.dart#L617-L625)
- **建议**　把候选哈希与已取得管理权的任务句柄分开，未接管的记录只能清理本地状态。
- **验证**　假后端预置同哈希任务，选择子集后删失败记录，断言没有调用后端移除，原任务仍在。

#### HBK-AUDIT-222 · BT 投递在途时暂停，界面已停而后端可能继续下载

P1 · open · [反馈 `jjlW4qIJS8`](https://rank.fushi.moe/dev/f/jjlW4qIJS8)

后端收到整包任务但尚未返回时点击暂停。后端 ID 尚未落库，暂停跳过后端操作并撤销本地租约。投递返回后无法再提交状态，也没有补偿暂停。

- **依据**　[`fushi/lib/src/pages/implementations/video_download_jobs_panel.dart:81-83`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_download_jobs_panel.dart#L81-L83)、[`packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart:2181-2198`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/download/video_download_pipeline_service.dart#L2181-L2198)、[`packages/fushi_engine/lib/media/video/download/video_download_pipeline/stage_enqueue.part.dart:80-109`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/download/video_download_pipeline/stage_enqueue.part.dart#L80-L109)、[`packages/fushi_core/lib/src/database/database_video_domain.part.dart:2802-2824`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/database_video_domain.part.dart#L2802-L2824)
- **建议**　串行处理同一任务的投递与暂停，等在途投递结果明确后暂停已接收任务，再确认本地状态。
- **验证**　用现有 pauseAdd 门闩阻塞投递，发出暂停后放行，检查后端实际停止，恢复不重复加种。

#### HBK-AUDIT-223 · 取消更新时若正在校验完整包或清理缓存，仍可能启动安装

P1 · open · [反馈 `tSDWHOAi_2`](https://rank.fushi.moe/dev/f/tSDWHOAi_2)

已下载包命中时等待本地哈希，或新包完成后清理缓存时点击取消。此时没有可中断的 HTTP，返回成功路径缺少取消复核，仍可交给安装器。

- **依据**　[`fushi/lib/src/utils/misc/update_checker_headless.dart:86-89`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/utils/misc/update_checker_headless.dart#L86-L89)、[`fushi/lib/src/utils/misc/update_checker_download.dart:481-484`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/utils/misc/update_checker_download.dart#L481-L484)、[`fushi/lib/src/utils/misc/update_checker_release.dart:1089-1126`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/utils/misc/update_checker_release.dart#L1089-L1126)、[`fushi/lib/src/utils/misc/update_checker_release.dart:1277-1281`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/utils/misc/update_checker_release.dart#L1277-L1281)
- **建议**　统一管理从可取消下载到安装的状态转换，交接前检查令牌，交接后停止显示取消入口。
- **验证**　阻塞本地校验及清理分别取消，放行后断言返回取消且安装器调用为零。

#### HBK-AUDIT-224 · 更新包 404 后切到新版，回执和安装交接仍使用原版本号

P2 · open · [反馈 `-Ae1R_Ms7_`](https://rank.fushi.moe/dev/f/-Ae1R_Ms7_)

滚动更新中原资产失效，重选得到更新版本却只带回文件。下载的是新版，元数据、CLI 报告和交给安装器的版本仍来自旧目标。

- **依据**　[`fushi/lib/src/utils/misc/update_checker_release.dart:1313-1354`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/utils/misc/update_checker_release.dart#L1313-L1354)、[`fushi/lib/src/utils/misc/update_checker_release.dart:1114-1126`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/utils/misc/update_checker_release.dart#L1114-L1126)、[`fushi/lib/src/updates/app_update_cli.dart:234-243`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/updates/app_update_cli.dart#L234-L243)、[`fushi/lib/src/updates/app_update_cli.dart:309-312`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/updates/app_update_cli.dart#L309-L312)
- **建议**　让下载结果携带实际版本及资产，缓存标识、回执和安装共用该结果。
- **验证**　扩展 404 重选用例，目标从 debug.6421 换到 6425，断言文件、回执及安装参数全部为 6425。

### 音乐、有声书与小说

#### HBK-AUDIT-225 · 音乐库重扫遇到暂不可读的子目录，可能整批移除其中的曲目

P1 · open · [反馈 `ZJpY2Oq-ka`](https://rank.fushi.moe/dev/f/ZJpY2Oq-ka)

已入库的专辑目录暂时不可读。扫描继续但失败目录内的旧曲目未进入本轮已见集合，随后仍按全源对账，把对应记录标为删除。文件仍在，曲目从库内消失。

- **依据**　[`native/fushi_music/src/scan.rs:214-239`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/native/fushi_music/src/scan.rs#L214-L239)、[`fushi/lib/src/media/music/music_library_scanner.dart:489-501`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/music/music_library_scanner.dart#L489-L501)、[`fushi/lib/src/media/music/music_library_scanner.dart:535-545`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/music/music_library_scanner.dart#L535-L545)、[`packages/fushi_core/lib/src/database/database_music.part.dart:158-177`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/database_music.part.dart#L158-L177)
- **建议**　扫描器传回未完整枚举的范围，曲库和来源成员仅对确认缺失的路径执行删除。
- **验证**　两个专辑中一个返回目录错误，另一个实际删歌，重扫后只有真实缺失的一首应被移除。

#### HBK-AUDIT-226 · 桌面歌单导出再导入，会漏掉相对路径以 # 开头的曲目

P2 · open · [反馈 `Raxn6jpE3Y`](https://rank.fushi.moe/dev/f/Raxn6jpE3Y)

向同目录导出 M3U8，文件名为 #01.flac 或位于 #Album 目录时写出的相对路径首字符是 #，原生导入将整行当作注释跳过。

- **依据**　[`fushi/lib/src/pages/implementations/music/music_playlist_actions.dart:282-295`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/music/music_playlist_actions.dart#L282-L295)、[`fushi/lib/src/media/music/music_local_playlists.dart:438-463`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/music/music_local_playlists.dart#L438-L463)、[`native/fushi_music/src/playlist.rs:40-51`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/native/fushi_music/src/playlist.rs#L40-L51)
- **建议**　统一路径行编码，对以 # 开头的相对路径写入 ./ 前缀。
- **验证**　混合普通、特殊文件名及目录导出再解析，核对数量、顺序和实际文件。

#### HBK-AUDIT-227 · 有声书从短轨跳到长轨的句子，会被截到上一轨时长

P2 · open · [反馈 `UL0pwMcip_`](https://rank.fushi.moe/dev/f/UL0pwMcip_)

A 长 2 秒、B 长 120 秒，正在 A 时点 B 的第 45 秒句。换轨前用当前音轨时长限制目标轨内偏移，发到播放器的是 B 的第 2 秒。单句试听也走同一路径。

- **依据**　[`fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart:1914-1925`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/reader_fushi/lyrics.part.dart#L1914-L1925)、[`fushi/lib/src/media/audiobook/audiobook_controller.dart:1596-1615`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/audiobook/audiobook_controller.dart#L1596-L1615)、[`fushi/lib/src/media/audiobook/audiobook_controller.dart:1646-1652`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/audiobook/audiobook_controller.dart#L1646-L1652)、[`fushi/lib/src/media/audiobook/audiobook_controller.dart:2009-2012`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/audiobook/audiobook_controller.dart#L2009-L2012)
- **建议**　按目标索引取时长，未知时不采用旧轨上限，统一跳句和试听定位。
- **验证**　复用短轨加长轨假播放器，检查跳句和试听都传入 B 的 45 秒，另测目标时长未知。

#### HBK-AUDIT-228 · 有声书末句试听可能串播下一轨，整本结束也未回位

P2 · open · [反馈 `Mbw-TPJgFB`](https://rank.fushi.moe/dev/f/Mbw-TPJgFB)

10 秒音轨末句结束于 9.8 秒，延迟设为正 500 毫秒，停止点成为 10.3 秒。试听只比较文件内时间，跨轨后归零，可能再播下一轨约 10.3 秒，末轨结束也可能不归位。

- **依据**　[`fushi/lib/src/pages/implementations/reader_fushi_page.dart:5285-5297`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/reader_fushi_page.dart#L5285-L5297)、[`fushi/lib/src/media/audiobook/audiobook_controller.dart:1637-1645`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/audiobook/audiobook_controller.dart#L1637-L1645)、[`fushi/lib/src/media/audiobook/audiobook_controller.dart:1798-1830`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/audiobook/audiobook_controller.dart#L1798-L1830)、[`packages/fushi_audio/lib/src/audiobook/playback_coordinator.dart:1105-1119`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_audio/lib/src/audiobook/playback_coordinator.dart#L1105-L1119)
- **建议**　停止点绑定目标轨及偏移，跨轨和整本结束走同一收尾流程，保证只回位一次。
- **验证**　模拟 9900 毫秒跳到下一轨 0 及末轨 completed，两者均停止并回原点。

#### HBK-AUDIT-229 · EPUB 按字数跳转精度丢失，长章最后 1% 会直接跳到末页

P2 · open · [反馈 `0C6eEZUphy`](https://rank.fushi.moe/dev/f/0C6eEZUphy)

导航面板把精确偏移降为比例，同章和跨章都可能落在长段开头。三种模式把大于等于 0.99 当成后退到章末的信号，十万单位长章跳到 99000 会落末页。

- **依据**　[`fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart:1832-1852`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart#L1832-L1852)、[`fushi/assets/reader_engine/core.js:636-661`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/assets/reader_engine/core.js#L636-L661)、[`fushi/assets/reader_engine/mode_continuous.js:454`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/assets/reader_engine/mode_continuous.js#L454)、[`fushi/assets/reader_engine/mode_vn.js:3043`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/assets/reader_engine/mode_vn.js#L3043)
- **建议**　显式传递章内绝对偏移，把后退到末页的意图与普通位置分开。
- **验证**　三模式覆盖单长段中点、长章 99%、跨章跳转和后退到上一章末页。

#### HBK-AUDIT-230 · 歌词模式从书签或收藏回跳，可能播放前一句

P2 · open · [反馈 `gjc8lx5v3X`](https://rank.fushi.moe/dev/f/gjc8lx5v3X)

存书签时匹配文本的 UTF-16 偏移转换为学习单位，回跳却把学习单位直接与原匹配偏移比较。已有夹具 ABC 123𠮷猫だ 中，猫だ 的匹配起点 8 对应学习位置 3，反查会选到前一句。

- **依据**　[`fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart:1676-1698`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/reader_fushi/navigation.part.dart#L1676-L1698)、[`fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart:4437-4446`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart#L4437-L4446)、[`fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart:4775-4789`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/reader_fushi/chrome.part.dart#L4775-L4789)、[`fushi/lib/src/media/audiobook/audiobook_controller.dart:1866-1876`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/audiobook/audiobook_controller.dart#L1866-L1876)
- **建议**　把各音频片段映射成学习区间，再统一进行包含与最近句判断。
- **验证**　按夹具切出两句，在第二句存书签和收藏后分别回跳，确认播放第二句。

### 视频播放与漫画进度

#### HBK-AUDIT-231 · 本地视频合集点上一集或自动连播时可能从历史断点起播

P2 · open · [反馈 `0u8mZrHS82`](https://rank.fushi.moe/dev/f/0u8mZrHS82)

开启全部续播，给目标集留中段断点。上一集和自动连播按策略应从头开始，但本地换页未传递切换意图，新页按首次打开加载旧断点。

- **依据**　[`fushi/lib/src/pages/implementations/video_fushi/episode.part.dart:196-229`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi/episode.part.dart#L196-L229)、[`fushi/lib/src/pages/implementations/video_fushi/playback_driver.part.dart:729-732`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi/playback_driver.part.dart#L729-L732)、[`fushi/lib/src/pages/implementations/video_fushi/episode.part.dart:304-320`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi/episode.part.dart#L304-L320)、[`fushi/lib/src/pages/implementations/video_fushi_page.dart:7073-7081`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi_page.dart#L7073-L7081)、[`fushi/lib/src/media/video/video_episode_start_policy.dart:31-47`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/video/video_episode_start_policy.dart#L31-L47)
- **建议**　跨页保留起播意图，显式片段定位仍优先。
- **验证**　用两集各留 8 分钟断点，检查上一集和自动连播从头，手动下一集、列表选集沿用原策略。

#### HBK-AUDIT-232 · 自动连播可能替换前台待制卡弹窗，退出下一集又返回旧集

P2 · open · [反馈 `xurjx8MAIW`](https://rank.fushi.moe/dev/f/xurjx8MAIW)

非全屏本地视频与弹窗共用根导航，打开待制卡弹窗后视频继续播放。倒计时结束仅检查页面仍挂载，替换的是栈顶弹窗，旧集仍留在下一集下方。

- **依据**　[`fushi/lib/src/pages/implementations/video_fushi/mine_queue.part.dart:95-108`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi/mine_queue.part.dart#L95-L108)、[`fushi/lib/src/media/video/video_mine_queue_dialog.dart:36`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/video/video_mine_queue_dialog.dart#L36)、[`fushi/lib/src/pages/implementations/video_fushi/episode.part.dart:158-199`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi/episode.part.dart#L158-L199)、[`fushi/lib/src/pages/implementations/video_fushi/episode.part.dart:302-323`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi/episode.part.dart#L302-L323)
- **建议**　把切换绑定到当前视频路由，等待暂停前后核对路由归属，前台有弹窗时挂起连播。
- **验证**　用导航观察器记录弹窗覆盖片尾超过倒计时及暂停期间打开弹窗两种场景，核对返回栈。

#### HBK-AUDIT-233 · 快速翻入最后一话时，旧章定时器可能把整部漫画记为读完

P1 · open · [反馈 `6qdgP5s5li`](https://rank.fushi.moe/dev/f/6qdgP5s5li)

倒数第二话末页排入 600 毫秒防抖，随即进入末话。新章号已生效但页表尚未返回，旧任务按旧页数判定末页，再按新章身份触发整书完成，即使该章会话拒绝写进度也仍会判定。

- **依据**　[`fushi/lib/src/media/manga/reader/page/manga_reader_navigator.dart:563-579`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/manga/reader/page/manga_reader_navigator.dart#L563-L579)、[`fushi/lib/src/media/manga/reader/page/manga_chapter_loader.dart:691-730`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/manga/reader/page/manga_chapter_loader.dart#L691-L730)、[`fushi/lib/src/media/manga/reader/page/manga_progress_recorder.dart:207-239`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/manga/reader/page/manga_progress_recorder.dart#L207-L239)、[`fushi/lib/src/media/manga/reader/manga_fushi_page.dart:556-582`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/manga/reader/manga_fushi_page.dart#L556-L582)
- **建议**　进度任务绑定章会话与页表，切章结清旧任务，确认同一会话保存成功后才派生读完状态。
- **验证**　假时钟阻塞末话取页一秒，快速换章，断言仅上一话读完且整书完成时间为空。

#### HBK-AUDIT-234 · 章节式条漫续读丢失页内进度，可能把已存偏移覆盖为零

P2 · open · [反馈 `u6-zA2Je6A`](https://rank.fushi.moe/dev/f/u6-zA2Je6A)

存储包含页内比例，但章节续读只传整数页。初始页非空时恢复逻辑跳过比例读取，长图从页头打开并可能再次记为零。

- **依据**　[`packages/fushi_engine/lib/media/manga/manga_progress_store.dart:575-580`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/manga/manga_progress_store.dart#L575-L580)、[`fushi/lib/src/media/manga/library/manga_resume_point.dart:160-171`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/manga/library/manga_resume_point.dart#L160-L171)、[`fushi/lib/src/media/manga/reader/page/manga_chapter_loader.dart:747-755`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/manga/reader/page/manga_chapter_loader.dart#L747-L755)、[`fushi/lib/src/media/manga/reader/page/manga_chapter_loader.dart:528-558`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/manga/reader/page/manga_chapter_loader.dart#L528-L558)
- **建议**　将页号和页内比例一起传递，区分续读、指定页与重读。
- **验证**　已下载章和直读章分别在第 1、3 页滚到 65%，重开等待保存后检查仍为 650。

### 浏览器与在线源

#### HBK-AUDIT-235 · Windows 浏览器弹出标签被回收后，切回可能只剩空白页

P2 · open · [反馈 `3-qm43fabc`](https://rank.fushi.moe/dev/f/3-qm43fabc)

网页弹出有 URL 的新标签，加载后再打开四个前台标签使该视图被回收。重建时再次使用已消费的窗口 ID，且没有传初始 URL。原生侧首次认领时已移除窗口。

- **依据**　[`fushi/lib/src/web_browser/tabs/web_browser_tabs_controller.dart:254-259`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/web_browser/tabs/web_browser_tabs_controller.dart#L254-L259)、[`fushi/lib/src/web_browser/tabs/web_browser_tab.dart:39`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/web_browser/tabs/web_browser_tab.dart#L39)、[`fushi/lib/src/web_browser/tab_view/web_browser_tab_view.dart:1378-1390`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/web_browser/tab_view/web_browser_tab_view.dart#L1378-L1390)、[`packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview_manager.cpp:237-250`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/flutter_inappwebview_windows/windows/in_app_webview/in_app_webview_manager.cpp#L237-L250)
- **建议**　让长期标签记录窗口认领状态，首次成功后消费，重建时使用最后有效地址。
- **验证**　打开弹出页并触发视图回收，再切回检查 URL 和页面内容。

#### HBK-AUDIT-236 · 网页弹窗自行关闭后，菜单中的关闭其他可能误关全部标签

P2 · open · [反馈 `6WiEjjl5mr`](https://rank.fushi.moe/dev/f/6WiEjjl5mr)

A、B、弹窗 C 同时打开。右键 C 后网页自行关掉 C，菜单仍持有旧对象。此时点关闭其他，控制器先关掉全部非 C 标签才发现 C 已不存在，导致 A、B 也关闭。

- **依据**　[`fushi/lib/src/pages/implementations/fushi_web_browser_page.dart:2069-2073`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/fushi_web_browser_page.dart#L2069-L2073)、[`fushi/lib/src/pages/implementations/web_browser/web_browser_menus.dart:107-116`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/web_browser/web_browser_menus.dart#L107-L116)、[`fushi/lib/src/web_browser/tabs/web_browser_tabs_controller.dart:212-227`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/web_browser/tabs/web_browser_tabs_controller.dart#L212-L227)
- **建议**　批量变更前检查保留对象仍在当前标签列表，失效菜单不再执行。
- **验证**　先关闭 C 再执行针对 C 的关闭其他，核对 A、B、活动项及最近关闭记录均不变。

#### HBK-AUDIT-237 · 在线源分页读取未提交的搜索词，可能把不同查询结果混在一起

P2 · open · [反馈 `-Gt_2ME6xp`](https://rank.fushi.moe/dev/f/-Gt_2ME6xp)

提交 A 后把输入框改成 B 但不提交，加载更多会取 B 的第二页追加到 A。若提交 B 后首页失败，登录或验证后重试还会沿用旧页码，跳过首页或直接返回。

- **依据**　[`fushi/lib/src/media/online/online_source_browse_page.dart:229-260`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/online/online_source_browse_page.dart#L229-L260)、[`fushi/lib/src/media/online/online_source_browse_page.dart:270-283`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/online/online_source_browse_page.dart#L270-L283)、[`fushi/lib/src/media/online/online_source_browse_page.dart:362-375`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/online/online_source_browse_page.dart#L362-L375)、[`fushi/lib/src/media/online/online_source_browse_page.dart:408-413`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/online/online_source_browse_page.dart#L408-L413)
- **建议**　将提交的查询和筛选快照与结果、页码绑定，隔离草稿，重试复用原失败请求。
- **验证**　对漫画、小说、视频的共用浏览页验证改草稿后翻页及新查询首页失败后重试。

#### HBK-AUDIT-238 · 在线小说源清除数据后，旧请求可能写回已清除的插件存储

P2 · open · [反馈 `FH7M125X4Q`](https://rank.fushi.moe/dev/f/FH7M125X4Q)

插件搜索未完成时退出并清除数据。移除插件登记不会使旧存储闭包失效，若旧回调再写任一缓存键，包含先前登录状态的完整快照可能按同一插件 ID 写回。

- **依据**　[`fushi/lib/src/media/novel/online/lnreader_manager.dart:770-775`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/novel/online/lnreader_manager.dart#L770-L775)、[`fushi/assets/lnreader/lnreader_host.js:190-205`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/assets/lnreader/lnreader_host.js#L190-L205)、[`fushi/assets/lnreader/lnreader_host.js:498-500`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/assets/lnreader/lnreader_host.js#L498-L500)、[`fushi/lib/src/media/novel/online/lnreader_runtime.dart:244-255`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/novel/online/lnreader_runtime.dart#L244-L255)、[`fushi/lib/src/media/novel/online/lnreader_state_store.dart:290-300`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/media/novel/online/lnreader_state_store.dart#L290-L300)
- **建议**　按装载代次隔离写入，清除时先使旧代失效并排空在途写入，再删除持久化数据。
- **验证**　暂扣搜索回调，清除并重载插件后放行，检查旧键不再出现且新值不被覆盖。

### 启动、排行榜与统计

#### HBK-AUDIT-239 · Windows 首帧尚未显示，启动看门狗就可能提前解除

P2 · open · [反馈 `1GglArry01`](https://rank.fushi.moe/dev/f/1GglArry01)

初始化先结束时，同一轮构建只登记稍后放行首帧，却已撤销监视并清除重启标记。若首帧光栅化随后卡住，原定超时取证和一次性重启无法触发。未将其归因于具体设备报告。

- **依据**　[`fushi/lib/main.dart:1455-1461`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/main.dart#L1455-L1461)、[`fushi/lib/main.dart:3080-3102`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/main.dart#L3080-L3102)、[`fushi/lib/main.dart:2920-2933`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/main.dart#L2920-L2933)、[`fushi/lib/src/utils/misc/present_watchdog.dart:50-63`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/utils/misc/present_watchdog.dart#L50-L63)
- **建议**　按首次光栅化成功信号解除看门狗并清标记，独立处理业务初始化结果。
- **验证**　假时钟覆盖初始化成功后一直不出画和正常出画，分别检查仅重启一次与不重启。

#### HBK-AUDIT-240 · 启动前置任务失败或过慢时，加载页重试会跳过必要初始化

P1 · open · [反馈 `-R-MiyCF4Q`](https://rank.fushi.moe/dev/f/-R-MiyCF4Q)

界面已挂载但日志目录创建失败或耗时过长时，20 秒后的重试直接初始化模型，未重新执行阅读器脚本预载和 Anki 委托装配。若原流程只是延迟，恢复后还可能再次开库。

- **依据**　[`fushi/lib/main.dart:759-769`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/main.dart#L759-L769)、[`fushi/lib/main.dart:827-834`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/main.dart#L827-L834)、[`fushi/lib/main.dart:1012-1015`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/main.dart#L1012-L1015)、[`fushi/lib/main.dart:3533-3569`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/main.dart#L3533-L3569)、[`fushi/lib/src/models/app_model.dart:2503-2507`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/models/app_model.dart#L2503-L2507)、[`fushi/lib/src/reader/reader_engine_bundle.dart:66-84`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/reader/reader_engine_bundle.dart#L66-L84)
- **建议**　把前置装配和模型就绪纳入同一个可重入启动任务，失败明确落屏并失效失败缓存。
- **验证**　注入目录失败后恢复及前置阻塞超过 20 秒两种情形，重试后检查脚本和委托就绪且只开库一次。

#### HBK-AUDIT-241 · 排行榜旧书架较大时，换机接管可能每天都被限流拒绝

P1 · open · [反馈 `VevB7cXmt1`](https://rank.fushi.moe/dev/f/VevB7cXmt1)

接管首批要求重置，全量旧行一次计入预算。旧架 3000 部，即使全未读，用最低估价也需 3000 × 7 + 16 = 21016，已超过默认日额度 20000。请求在提交前被拒，次日相同请求仍无法前进。

- **依据**　[`packages/fushi_engine/lib/leaderboard/leaderboard_sync.dart:733-754`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/leaderboard/leaderboard_sync.dart#L733-L754)、[`services/leaderboard/src/shelf.js:469-471`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/services/leaderboard/src/shelf.js#L469-L471)、[`services/leaderboard/src/shelf.js:513-546`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/services/leaderboard/src/shelf.js#L513-L546)、[`services/leaderboard/src/ratelimit.js:18-39`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/services/leaderboard/src/ratelimit.js#L18-L39)
- **建议**　把重置对账拆成可续传批次，完成前维持旧书架和接管权一致。
- **验证**　用默认预算构造 3000 条旧架，跨日换机接管并重试，核对最终作品和计分完整。

#### HBK-AUDIT-242 · 排行榜同作品跨条目补发失败后，已读和时长可能长期漏算

P2 · open · [反馈 `GdC-qj2bPS`](https://rank.fushi.moe/dev/f/GdC-qj2bPS)

已同步的已读 A 和新增未读 B 匹配同一作品。B 单独上传会覆盖该作品，客户端已记成功哈希，随后整组补发若断网，会跳过标脏逻辑。下次批次号丢失，哈希均匹配且作品数不变，不再补发。

- **依据**　[`services/leaderboard/src/shelf.js:270-276`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/services/leaderboard/src/shelf.js#L270-L276)、[`packages/fushi_engine/lib/leaderboard/leaderboard_sync.dart:815-817`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/leaderboard/leaderboard_sync.dart#L815-L817)、[`packages/fushi_engine/lib/leaderboard/leaderboard_sync.dart:854-891`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/leaderboard/leaderboard_sync.dart#L854-L891)、[`fushi/lib/src/leaderboard/leaderboard_service.dart:648-659`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/leaderboard/leaderboard_service.dart#L648-L659)
- **建议**　记录单批成功时同步持久化待补发作品，整组确认成功才清除。
- **验证**　让同作品的第二次上传失败，序列化部分结果并重启，确认重新发送 A 和 B，读完标志与时长恢复。

#### HBK-AUDIT-243 · 统计中心只改字数，也会把历史学习时长挪到另一天

P2 · open · [反馈 `hqirRtNie_`](https://rank.fushi.moe/dev/f/hqirRtNie_)

日界原为零点，10 日凌晨 2 点阅读 15 分钟。把日界改为 4 点后，只将 100 字改为 101 字，即使日期未动仍按当前时区和日界重算历史日期，时长和字数都会改记到 9 日。

- **依据**　[`fushi/lib/src/pages/implementations/stat_session_edit_dialog.dart:95-100`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/stat_session_edit_dialog.dart#L95-L100)、[`packages/fushi_engine/lib/stats/study_sessions.dart:116-149`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/stats/study_sessions.dart#L116-L149)、[`packages/fushi_core/lib/src/database/database_content_misc.part.dart:1067-1093`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/database/database_content_misc.part.dart#L1067-L1093)、[`docs/agent/statistics.md:31`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/docs/agent/statistics.md#L31)
- **建议**　仅改字数时保留原日期和小时，只有明确编辑时间才重新计算时间字段。
- **验证**　用上述日界变化及另一时区同步来的记录验证，编辑后总字数改变，历史分日时长保持不变。

#### HBK-AUDIT-244 · 全部会话中连续编辑纯时长游戏记录，字数会重复累加

P2 · open · [反馈 `Ff9DkueKwp`](https://rank.fushi.moe/dev/f/Ff9DkueKwp)

从统计中心打开全部会话，把没有字数段的游戏会话填成 100 字，不关弹层再改成 200。首次创建的段 ID 没有进入弹层副本，二次又插入一段，合计可能为 300。直接删除也可能遗漏新段。

- **依据**　[`fushi/lib/src/pages/implementations/stat_session_list.dart:385-397`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/stat_session_list.dart#L385-L397)、[`fushi/lib/src/pages/implementations/stat_session_list.dart:483-490`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/stat_session_list.dart#L483-L490)、[`packages/fushi_engine/lib/stats/study_sessions.dart:156-174`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/stats/study_sessions.dart#L156-L174)、[`packages/fushi_engine/lib/stats/study_sessions.dart:243-261`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/stats/study_sessions.dart#L243-L261)、[`native/fushi_compute/src/stats.rs:546-559`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/native/fushi_compute/src/stats.rs#L546-L559)
- **建议**　编辑和删除后用重聚合的会话及真实段 ID 刷新列表。
- **验证**　准备至少九条会话，在同一弹层连续编辑并重开核对总计 200，另测首次编辑后删除无残留。

### 视频清单与命令行

#### HBK-AUDIT-245 · 视频清单重扫按基名去重，跨目录同名分集无法正确增删

P2 · open · [反馈 `xhstFhaioq`](https://rank.fushi.moe/dev/f/xhstFhaioq)

M3U 首次只有 S1/01.mkv，再加入 S2/01.mkv。首次准入可区分路径碰撞，重扫却用去目录和扩展名的集合比较，新增集被跳过。首导含两集后移除其中一集也可能不解绑。

- **依据**　[`packages/fushi_server/lib/src/library_scanner.dart:239`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_server/lib/src/library_scanner.dart#L239)、[`packages/fushi_engine/lib/media/video/video_library_intake.dart:461-488`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/video_library_intake.dart#L461-L488)、[`packages/fushi_engine/lib/media/video/video_library_intake.dart:507-517`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/video/video_library_intake.dart#L507-L517)、[`packages/fushi_core/lib/src/utils/video_book_uid.dart:35-49`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_core/lib/src/utils/video_book_uid.dart#L35-L49)
- **建议**　优先按规范路径及实际 UID 一对一匹配，只有无歧义搬迁才复用身份。
- **验证**　两个目录使用不同内容的同名视频，分别增、删和移动后重扫，检查合集成员及原视频保留。

#### HBK-AUDIT-246 · 一个视频清单不可读会中断后续清单和光盘导入，并漏报已完成项

P2 · open · [反馈 `uU965mwm9V`](https://rank.fushi.moe/dev/f/uU965mwm9V)

枚举后中间一份 M3U 被移走或无法读取，异常跳出整个清单循环。后续清单和光盘任务跳过，先前入库的清单因函数未返回也没有累计进报告。

- **依据**　[`packages/fushi_server/lib/src/library_scanner.dart:239`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_server/lib/src/library_scanner.dart#L239)、[`packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart:2429-2459`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart#L2429-L2459)、[`packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart:4355-4369`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart#L4355-L4369)、[`packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart:4440-4458`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart#L4440-L4458)、[`packages/fushi_audio/lib/src/parsers/text_file_io.dart:300-302`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_audio/lib/src/parsers/text_file_io.dart#L300-L302)
- **建议**　每个清单单独记录结果和错误路径，保留取消传播，逐项汇总已完成数量。
- **验证**　按有效、缺失、有效排列三份清单，另放光盘目录，断言两份入库，光盘仍处理，错误仅指向缺失项。

#### HBK-AUDIT-247 · CLI 按视频 UID 拆分作品配置，会把 EPUB 的值写入视频

P2 · open · [反馈 `fjpcbAnTKv`](https://rank.fushi.moe/dev/f/fjpcbAnTKv)

视频和 EPUB 层使用不同字幕样式。combo work 和 work-split 只按书籍上下文查，纯视频回退到 EPUB 且缺语言。拆分字幕节点会把错误层的值持久化，覆盖视频本来生效的样式。

- **依据**　[`packages/fushi_cli/lib/src/ops/specs/profile_combo_ops.dart:37-43`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_cli/lib/src/ops/specs/profile_combo_ops.dart#L37-L43)、[`fushi/lib/src/ops/ctl_profile_combo_routes.dart:95-116`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/ops/ctl_profile_combo_routes.dart#L95-L116)、[`fushi/lib/src/profile/book_profile_context.dart:26-41`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/profile/book_profile_context.dart#L26-L41)、[`fushi/lib/src/pages/implementations/video_fushi_page.dart:4833-4844`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/pages/implementations/video_fushi_page.dart#L4833-L4844)、[`fushi/lib/src/profile/profile_repository.dart:1754-1785`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/profile/profile_repository.dart#L1754-L1785)
- **建议**　统一按作品身份解析媒体类型和语言，查询和拆分与播放页共用。
- **验证**　对真实视频行查来源，拆分 appearance.subtitles 后重开，确认样式不变，恢复继承仍正确。

#### HBK-AUDIT-248 · CLI 的 combo show 和 work 默认文本缺少承诺的生效值

P3 · open · [反馈 `IfsU7uvpdb`](https://rank.fushi.moe/dev/f/IfsU7uvpdb)

命令说明包含生效值，接口也返回脱敏后的 values，但默认输出只显示状态或来源。保持来源不变而修改设置值，两次文本结果相同，只有 JSON 能看出变化。

- **依据**　[`packages/fushi_cli/README.md:29`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_cli/README.md#L29)、[`fushi/lib/src/ops/ctl_profile_combo_routes.dart:313-322`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/fushi/lib/src/ops/ctl_profile_combo_routes.dart#L313-L322)、[`packages/fushi_cli/lib/src/commands/combo_commands.dart:85-116`](https://github.com/hajisensai/Fushi/blob/784cfdee422b14dc361c367f064f004f0a7f8a54/packages/fushi_cli/lib/src/commands/combo_commands.dart#L85-L116)
- **建议**　两个文本渲染器复用脱敏后的值格式化逻辑，遵循接口现有脱敏结果。
- **验证**　比较同来源两个不同值、空值和已脱敏值的默认文本与 JSON，确认展示一致且不还原隐私值。

## Next Scope

1. 在隔离库中复现 201–207 的中断、跨进程切换、迟到和重复删除，分别核对数据、文件与重启状态。
2. 用临时文件和假后端复现 213、215、217–218、221–223，验证旧资源保留及后台任务状态。
3. 在设备上验证 227–239 的播放、定位、翻页、弹窗和首帧时序。小说阅读覆盖分页、连续、VN 三种模式。
