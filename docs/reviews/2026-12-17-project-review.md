# Fushi 项目审查 · 2026-12-17

## Scope

审查区间为 develop 的 `59937c33f5`（2026-11-17）到 `2503d1790d`（2026-12-18），约 7000 个非合并提交。重点是上次审查点 `784cfdee42`（[2026-12-12 报告](2026-12-12-project-review.md)）之后的 820 个提交，其次是本月新建的大块子系统。按 9 个范围各读两遍，第二遍只补第一遍没覆盖的路径：

| 范围 | 主要路径 |
| --- | --- |
| 视频与媒体库 | `fushi/lib/src/media/video`、`packages/fushi_engine/lib/media/video`、`library_curate`、合集详情页、刮削门面、YouTube 订阅 |
| 制卡与复习界面 | `fushi/lib/src/anki`、`fushi/lib/src/srs`（捐赠、待发队列、后台制卡）、`fushi/lib/src/mining`、`packages/fushi_anki`、复习页媒体菜单 |
| AI、操作目录与服务端 | `packages/fushi_engine/lib/ai`（流式 wire）、`fushi/lib/src/ops` 的撤销实现、`packages/fushi_cli`、`packages/fushi_server` 的 admin / ctl、`services/leaderboard` |
| 有声书与 TTS | `packages/fushi_engine/lib/tts`、`fushi/lib/src/media/audiobook/tts`、漫画有声（逐句合成、广播剧、导出 / 导入包） |
| 同步与备份 | 自动备份与还原点、服务端整机备份、删除推送账本、加密音乐备份、备份合并引擎、备份文件夹平台层 |
| 阅读器与漫画 | 漫画进度 / 导入 / OCR / 制卡例句、Mihon 与 LNReader 宿主、数据根迁移、存储清理、阅读器 JS 的本月改动 |
| 查词与平台 | `fushi/assets/popup`（目录、内容内搜索、复制当前句）、词典翻阅、`native/fushidicts`、Android / Windows / Linux runner、浏览器扩展 |
| 音乐 | `fushi/lib/src/media/music`（会话、上锁来源、歌词、可视化、AI 主题）、`native/fushi_compute` 的音乐分析与解档入口 |
| 复习内核与数据库 | `native/fushi_fsrs` gen4（查词清除、同步收段、撤销、多重上限）、`packages/fushi_core` 数据库与还原点 |

25 条发现已逐条写成 `docs/bugs/` 下的 BUG 文件（BUG-6244～BUG-6268，见各条链接）。另有 3 条与互联信任边界有关的发现已单独发给维护者，不写进本报告。

**证据边界**　全部为静态审查：沿代码路径读通，未运行应用、测试或故障注入。每条在写入前都另做了一轮独立复核，对照 `2503d1790d` 的代码核过 `file:line`。条目标「部分推测」的，在对应 BUG 文件「真实性」里写明了哪一步没证实。本文是 `2503d1790d` 时点的快照，各条的 open 是该时点的状态，不随修复更新；修复进度以 BUG 文件的勾选为准。

## Findings

| 范围 | 审查编号 | P1 | P2 | P3 |
| --- | --- | ---: | ---: | ---: |
| 视频与媒体库 | 249、255、256、268、271 | 1 | 2 | 2 |
| 制卡与复习界面 | 250、251、272、273 | 0 | 2 | 2 |
| AI、操作目录与服务端 | 252–254 | 0 | 3 | 0 |
| 有声书与 TTS | 257–259、265 | 0 | 3 | 1 |
| 同步与备份 | 260 | 0 | 1 | 0 |
| 阅读器与漫画 | 261、267 | 0 | 1 | 1 |
| 查词与平台 | 262、269、270 | 0 | 1 | 2 |
| 音乐 | 263、264 | 0 | 2 | 0 |
| 复习内核与数据库 | 266 | 0 | 0 | 1 |
| **总计** | **25 条** | **1** | **15** | **9** |

P1 是用户原有数据被删。P2 是数据丢失或错配、隐私选择不生效、核心流程阻断、错误结果被当成功。P3 是入口失效、撤销不完整、文案混语言这类可感知但不伤数据的问题。分级依据潜在影响，发生频率未经测量。

优先处理 249：确认框写「原片不受影响」，实际删的是用户来源目录里的原件。其次是会静默丢数据或让用户选择失效的 250、251、255、257、258。

### P1

#### HBK-AUDIT-249 · 合集详情页「删除本机副本」会删掉用户自己导入的原片

P1 · open · [BUG-6244](../bugs/BUG-6244-collection-delete-local-copy-deletes-own-original.md)

「哪些本机成员是互联下载来的副本」只看 id 是否在对端清单里，而本地导入的 id 只由文件名决定。两台设备各自导入同名视频（或挂同一个 NAS 目录）时，用户自己的原片也会被列为副本；删除链只排除「本机还有别的行引用」的文件，不要求路径在受管下载根内，于是来源目录里的原件和外挂字幕被删掉。引入于 2026-10-23（BUG-3698 的修复），早于本月，因后果严重一并登记。

- **依据**　`packages/fushi_engine/lib/media/video/video_library_import.dart:44-49`、`packages/fushi_engine/lib/sync/local_library_host_service/videos.part.dart:323`、`fushi/lib/src/pages/implementations/media_collection_detail_page.dart:481-511`、`fushi/lib/src/pages/implementations/home_video_page.dart:11956-11980`、`packages/fushi_engine/lib/media/video/video_local_files.dart:239-256`
- **建议**　「是不是下载副本」用落盘事实判（下载登记时打来源标记，或路径落在受管下载根内），删除前再校验路径在受管下载根内，不在就拒删。
- **验证**　本机行 `video/ep01` 指向临时来源目录，对端清单也返回 `video/ep01`；断言菜单不出现「删除本机副本」，直接调删除入口后文件仍在。

### P2

#### HBK-AUDIT-250 · 取消「词与查词数据」捐赠时离开页面，服务端已删但偏好仍是「包含」

P2 · open · [BUG-6245](../bugs/BUG-6245-donation-content-off-pop-loses-exclude.md)

关掉开关后、删除请求返回前离开捐赠页，之后的 `ref.read` 抛 `StateError`，「不包含」的偏好没写上。下次更新捐赠会照「包含」重新上传词与查词数据，用户的退出被悄悄撤销。与未修的 BUG-5599 同类（await 之后用 `ref`），位置不同、后果更重且不会自愈。

- **依据**　`fushi/lib/src/srs/donation/srs_donation_page.dart:201-244`、`:165`
- **建议**　把「删内容 → 写服务端状态 → 记偏好」移进不依赖页面生命周期的控制器，与 BUG-5599 一并处理。
- **验证**　挂起 `DELETE …/content`，pop 页面后放行，断言偏好为「不包含」、下一次捐赠计划不带内容。

#### HBK-AUDIT-251 · 待定去向的卡放行时开着后台制卡，落盘行先被删，写入失败或进程退出就丢卡

P2 · open · [BUG-6246](../bugs/BUG-6246-pending-destination-release-background-mine-loses-card.md)

放行冻结卡时，复习层的后台制卡只把任务排进内存队列就回 `queued`，待发层把 `queued` 当成「已另存一份」立即删掉落盘行。写入失败或进程在此时退出，卡彻底丢失，待发页也看不到。

- **依据**　`fushi/lib/src/anki/pending_mining/pending_mining_anki_repository.dart:286-310`、`fushi/lib/src/srs/srs_mining.dart:247`、`:396`、`:445-448`，入口 `fushi/lib/main.dart:1762`
- **建议**　遇到带 `landed` 的 `queued` 先等落地结局再决定删行；按类区分下一层是持久队列还是内存队列。
- **验证**　复习层回 `queued(landed: failure)` 或永不完成的 `landed`，断言待定去向行仍在。

#### HBK-AUDIT-252 · 流式 AI 应答没收到结束标记就正常结束时，半截回复被当成完整结果

P2 · open · [BUG-6247](../bugs/BUG-6247-ai-stream-clean-eof-treated-complete.md)

改成流式后，流结束时不论是否见过 `[DONE]` / `message_stop` / `finishReason` 都交出拼好的消息。半截解释、翻译被当成正常回复；Anthropic 协议下未收到 `content_block_stop` 的 tool_use 以 `{}` 参数被执行。部分推测：「上游干净结束但没写结束事件」这一触发条件未实测。

- **依据**　`packages/fushi_engine/lib/ai/ai_chat_client.dart:1112-1115`、`:222-234`、`packages/fushi_engine/lib/ai/wire/anthropic_wire_adapter.dart:383-411`、`:489`、`packages/fushi_engine/lib/ai/wire/openai_wire_adapter.dart:378-410`、`packages/fushi_engine/lib/ai/wire/ai_wire_stream.dart:149`
- **建议**　把「流是否完整结束」收进拼装器契约，未见终止信号时抛可重试失败；删掉 `ai_text_completer` 里的特例判据。
- **验证**　三协议各写一个无结束事件、正常关闭的假应答，断言抛 `network_error`、不返回文本和工具调用。

#### HBK-AUDIT-253 · 写操作部分或全部失败时 CLI 仍以退出码 0 结束

P2 · open · [BUG-6248](../bugs/BUG-6248-cli-partial-failure-exit-zero.md)

CLI 只按回包顶层 `ok == false` 判退出码，而视频整理 / 搬移、Anki 重排、补发待发卡等写路由把逐项失败放进计数，不写 `ok`。全部失败也退出 0，脚本和 AI 代理会当成功继续。

- **依据**　`packages/fushi_cli/lib/src/ctl_dispatch.dart:104`、`fushi/lib/src/ops/ctl_video_organize_routes.dart:1244-1258`；同类 `ctl_settings_body_anki.dart:1194/1218`、`ctl_video_player_routes.dart:460`、`ctl_online_routes.dart:494/643`、`ctl_dictionary_json.dart:411`、`ctl_music_import_routes.dart:426`
- **建议**　由统一的结局类型同时产出失败计数与 `ok`，加守卫扫带失败计数却不经该类型的写路由。
- **验证**　假传输回 `{'renamed': 0, 'failed': 1}`，断言 `video move` 退出码非 0。

#### HBK-AUDIT-254 · fushi_server ctl 的几条不可逆删除不要 --yes

P2 · open · [BUG-6249](../bugs/BUG-6249-server-ctl-irreversible-delete-no-yes.md)

`libraries contents rm` 会写同步删除墓碑、让所有配对设备跟着删，命令行却不要确认；删一条下次同步会重建的进度记录反而要 `--yes`。原因是只有声明了表态参数的端点才要 `--yes`，而不进操作目录的危险端点不声明表态参数。`backup rm`、`profile rm`、`libraries rm --purge` 同类。

- **依据**　`packages/fushi_server/lib/src/ctl/ctl_admin_commands.dart:123-129`、`:819-831`、`:855`、`:866`、`:1040-1072`、`packages/fushi_server/lib/src/admin/admin_endpoints.dart:471`、`packages/fushi_server/lib/src/admin/web_ui.dart:842`
- **建议**　在端点声明上标 `risk: irreversible`，由命令层统一要求 `--yes`，删掉各命令手写的确认分支。
- **验证**　表驱动：每个不可逆端点的命令不带 `--yes` 时退出 64、不发请求，表从命令注册表派生。

#### HBK-AUDIT-255 · 库管家在跑时撤销另一趟，撤销被整份覆盖，撤掉的认领又被做回来

P2 · open · [BUG-6250](../bugs/BUG-6250-curate-undo-overwritten-by-running-run.md)

`undoRun` 在另一趟自动跑进行中照常写状态，而在跑的那一趟开跑时把整份状态读进内存，每阶段和收尾都整份写回，撤销写进去的抑制与「已撤销」标记被盖掉。之后每趟自动跑都把用户刚撤掉的 AI 误归并重新做一遍。`resumeAuto` 已为同一问题做了合并，`undoRun` 没跟上。

- **依据**　`packages/fushi_engine/lib/media/library_curate/library_curator.dart:2416-2453`、`:460-470`、`:491`、`:567`、`:600`、`packages/fushi_engine/lib/media/library_curate/library_curate_run.dart:742`
- **建议**　状态只留一个写者：撤销在有趟在跑时挂成待合并项，或 save 改成按键合并的读-改-写并串行化。
- **验证**　让第 N+1 趟挂在中途，期间撤销第 N 趟再放行，断言 `undoneAt` 与抑制都在，被撤作品没被重新认领。

#### HBK-AUDIT-256 · 远端视频导入同名的主 / 副字幕互相覆盖受管副本

P2 · open · [BUG-6251](../bugs/BUG-6251-remote-subtitle-same-name-overwrite.md)

受管字幕副本按「视频键 + 原名」发布、同名原位替换。远端会话的主、副字幕共用一个视频键，同名副字幕会覆盖主字幕的副本；远端单条目多集各集也共用同一个键。重开后主字幕显示副字幕或另一集的台词，是 BUG-6069 修复后新引入的同类问题。

- **依据**　`fushi/lib/src/pages/implementations/video_fushi/subtitle.part.dart:2040`、`:2595`、`:2608-2615`、`fushi/lib/src/media/video/video_subtitle_attach.dart:184-207`、`fushi/lib/src/pages/implementations/video_fushi_page.dart:3329`
- **建议**　副本按内容寻址，原位替换只留给「重拉当前绑定的同一档案」；远端视频键带集序号。
- **验证**　同一视频先后发布两份同名不同内容的字幕，断言路径不同、第一份不变；同一远端条目不同集的路径互不相同。

#### HBK-AUDIT-257 · 重跑广播剧匹配中途取消或失败后，播新音频配旧台词

P2 · open · [BUG-6252](../bugs/BUG-6252-manga-drama-rerun-cancel-mismatch.md)

广播剧剪段逐段原地覆盖旧清单引用的音频文件，取消检查又放在不可逆的落盘之后。取消或某段失败时，库里仍是旧登记，但部分音频已换成新分段、后段文件可能已删，播放时声音与文字、页码错位或中途出错。同类：漫画有声登记分几个事务写，中途被杀时音频列表与 cue 不一致（这一支为部分推测）。

- **依据**　`packages/fushi_engine/lib/tts/manga_audio/manga_drama_track.dart:668-701`、`:714`、`fushi/lib/src/media/manga/audio/manga_drama_track_service.dart:278-282`、`fushi/lib/src/media/manga/audio/manga_audio_library.dart:83-100`
- **建议**　与逐句合成共用「暂存 → 整批发布 → 存清单 → 登记」的提交单元；登记包进一个数据库事务。
- **验证**　第二次匹配在第 2 段抛取消，断言第一段文件仍是旧清单的内容；`saveCues` 抛错时 alignment 与 audio 都不变。

#### HBK-AUDIT-258 · 小说「补回未配音」与制作任务 / AI 标注并行时互相覆盖选角表与账本

P2 · open · [BUG-6253](../bugs/BUG-6253-tts-backfill-concurrent-ledger-overwrite.md)

补回、制作任务、AI 标注都在开头整份读选角表或未配音账本，结束时整份写回，存储没有锁也没有修订号。后写的一方抹掉前一方的改动：新失败的句子从账本里消失（成品里是静音却不再提示），或补回改好的声音被冲掉。

- **依据**　`fushi/lib/src/media/audiobook/tts/studio/tts_unvoiced_backfill.dart:272`、`:301`、`:391-392`、`tts_render_runner.dart:202`、`:348-360`、`tts_cast_annotator.dart:79`、`:134`、`tts_studio_page.dart:2437`
- **建议**　按书串行化选角表与账本的读-改-写，长时间写者只在锁内「重读 → 应用增量 → 写回」。
- **验证**　补回挂在合成里时对同一本书写入新失败 F，放行后断言账本同时含 F 且补回行已销。

#### HBK-AUDIT-259 · 导出有声漫画包期间同卷还能写入，包内容与摘要不一致仍报成功

P2 · open · [BUG-6254](../bugs/BUG-6254-manga-audio-export-concurrent-write.md)

导出先算摘要、再写 zip，两遍都按路径读，期间不持卷锁，导出也不算进「卷忙」。导出中途保留候选或补回会改写清单和句文件，导出的包与 `package.json` 摘要不一致却报成功。导入端因此整卷拒收是按校验代码推断，未实测。

- **依据**　`fushi/lib/src/media/manga/audio/manga_audio_package_export.dart:441`、`:484-560`、`fushi/lib/src/media/manga/audio/manga_audio_volume_busy.dart:54-61`、`fushi/lib/src/media/manga/audio/manga_audio_package_import.dart:493`
- **建议**　导出在所涉各卷的写锁下读（导入已是这样），摘要改为写包时边读边算。
- **验证**　写包阶段改写一个条目文件，断言导出失败或导出的包能通过导入校验。

#### HBK-AUDIT-260 · 上锁音乐加密备份遇到合法 POSIX 文件名或符号链接整份失败

P2 · open · [BUG-6255](../bugs/BUG-6255-locked-music-backup-posix-names-fail.md)

给还原一侧防穿越、防 Windows 特殊名的校验被原样用在创建一侧。macOS / Linux / Android 上，上锁文件夹里只要有 `Who Are You?.flac`、末尾带点的目录或一个符号链接，加密备份就整份失败，只提示「备份失败」。这是上锁来源唯一的备份手段。

- **依据**　`packages/fushi_engine/lib/sync/locked_music_backup.dart:111-121`、`:147`、`:153-174`、`fushi/lib/src/media/privacy/media_backup_dialog.dart:125`、`:163-164`
- **建议**　包内名字可逆编码，读取时按目标平台校验或映射；符号链接定明确策略；失败结果带上是哪个文件。
- **验证**　POSIX 上建 `a?b.flac`、`x:y.mp3`、`Vol. 1./t.mp3` 与一个符号链接，断言备份成功、还原内容一致。

#### HBK-AUDIT-261 · Mihon 仓库刷新期间删除 / 改地址的仓库被刷新写回

P2 · open · [BUG-6256](../bugs/BUG-6256-mihon-refresh-resurrects-removed-store.md)

刷新不进写闸，按开始时的快照逐行 upsert 并整份覆盖可装目录。刷新联网期间删掉的仓库几秒后重新出现，改地址会留下新旧两行，新加的仓库在下次刷新前不显示。LNReader 一侧已用代际 + 按当前表合并修掉同一类问题。

- **依据**　`fushi/lib/src/media/manga/mihon/mihon_manager.dart:427-436`、`:495`、`:519`、`:539`、`:624-625`、`fushi/lib/src/media/online/host/online_extensions_section.dart:698-709`
- **建议**　把 LNReader 的机制收进 `OnlineSourceHost` 层两宿主共用；刷新结果按当前表合并，落库与删改走同一把闸。
- **验证**　挂起某仓库的刷新请求，期间删除它再放行，断言库里和可装目录里都没有它。

#### HBK-AUDIT-262 · 弹窗内容内搜索退回 mark 时同一文本节点第二处命中越界，搜索全部失效

P2 · open · [BUG-6257](../bugs/BUG-6257-popup-find-mark-splittext-out-of-range.md)

不支持 CSS Custom Highlight API 的 WebView（iOS 17.0 / 17.1、旧 Android WebView）或 `user-select:none` 的区块里，搜索退回 `<mark>` 包裹。命中按从前往后切分，同一文本节点第二处命中的偏移已超出被截短的节点，抛 `IndexSizeError`，计数、高亮、跳转、小地图都不再更新。测试里的假 `splitText` 越界不抛，把问题掩盖了。

- **依据**　`fushi/assets/popup/popup.js:15207`、`:15468-15475`、`:15507-15513`、`:15709`、`:15758`、`fushi/test/dictionary/popup_toc_search_test.js:21-25`
- **建议**　跨命中收齐片段，同节点内从后往前切，与 `popup.js:2294` 的选区标记收成一个 helper；三份镜像一起改。
- **验证**　假 `splitText` 改成越界即抛，现有用例应先变红；修后断言每个 mark 的文本都是查询词、计数已更新。

#### HBK-AUDIT-263 · AI 歌词主题遇到非 AiChatFailure 异常时面板永远停在「生成中」

P2 · open · [BUG-6258](../bugs/BUG-6258-ai-lyric-theme-stuck-generating.md)

模型把 `animationIntensity` 回成数字时，解析处 `as String?` 抛 `TypeError`；控制器只接 `AiChatFailure`，状态停在「生成中」、按钮置灰，没有失败提示也不能重试。主题落盘失败同理。

- **依据**　`fushi/lib/src/ai/ai_music_visualizer_theme_assistant.dart:432-434`、`fushi/lib/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart:209-238`、`lyric_visualizer_ai_theme_sheet.dart:135`
- **建议**　不可信输出一律按 `Object?` 收；控制器把任何异常都落到 `failed`，save 包进同一个 try。
- **验证**　强度给数字时校验不抛；generator 抛 `StateError`、store 抛 `FileSystemException` 时状态为 `failed` 且可再次生成。

#### HBK-AUDIT-264 · 切歌时 AI 歌词主题自动生成在歌词载入前发出，按无歌词生成且不再重生成

P2 · open · [BUG-6259](../bugs/BUG-6259-ai-lyric-theme-auto-before-lyrics.md)

换曲时宿主先把歌词置空再异步解析，控制器拿到新 uid、读完空缓存就自动生成，此时 timeline 为 null，提示词按纯音乐发出。结果落盘后，歌词到达也不会重生成。时序为推断，未实测。

- **依据**　`fushi/lib/src/pages/implementations/music/music_lyrics_page.dart:889`、`:923-955`、`music_lyric_visualizer_view.dart:257`、`fushi/lib/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart:168-193`
- **建议**　把「歌词解析已有结论」作为自动生成的前提，传进控制器的曲目信息。
- **验证**　先以未结论 attach，断言不调 generator；再以已结论带歌词 attach，断言只调一次且歌词片段非空。

### P3

#### HBK-AUDIT-265 · 撤销「设为默认声音 / 添加声音」把自动兜底声音记成手选

P3 · open · [BUG-6260](../bugs/BUG-6260-tts-voice-undo-marks-fallback-selected.md)

撤销只恢复「使用中」的声音，写入口默认 `selected: true`，于是兜底声音被记成手选。之后未声明语言的英文游戏、小说、漫画又用日语声音朗读，正是 12-16 修过的现象。

- **依据**　`fushi/lib/src/ops/op_descriptions_settings_more.dart:1443`、`:1591`、`packages/fushi_engine/lib/tts/tts_voice_preset.dart:149-167`、`fushi/lib/src/media/audiobook/tts/tts_services.dart:176`
- **建议**　「使用中 + 手选」作为一个值读写，撤销记录并恢复旧的手选标记；去掉 `selected` 默认值。
- **验证**　初始化 → 执行 → 撤销后断言 `hasSelectedVoice == false`。

#### HBK-AUDIT-266 · 「按词清除查词记录」只按原串精确匹配

P3 · open · [BUG-6261](../bugs/BUG-6261-srs-purge-lookup-word-exact-match.md)

UI、Dart 存储层、Rust 内核都只判空不规整，内核逐字节比较。输入末尾带空格或全半角不同就清 0 条，查词仍会进同步和捐赠。用户实际输入这类写法的频率为推测。

- **依据**　`fushi/lib/src/pages/implementations/srs/srs_history_page.dart:340-347`、`packages/fushi_engine/lib/srs/srs_db_store.dart:2902-2910`、`native/fushi_fsrs/src/store/gen4/cmd/lookups.rs:344`、`:364`
- **建议**　按与捐赠排除同口径的折叠词键匹配（规则搬进 Rust 单一实现），或改为从已有词头里选。
- **验证**　记 `食べる`，用 `食べる `（带空格）清除，断言清掉 1 条。

#### HBK-AUDIT-267 · 漫画制卡「只取含被点字的那一句」遇半角 ! ? 把后一句也带上

P3 · open · [BUG-6262](../bugs/BUG-6262-manga-mining-sentence-halfwidth-bang.md)

调用方把扫描窗口长度当成被点词长度传给句界计算，而扫描终止表不含半角 `!?`、句子分隔表含，句尾落在第二句。英文 OCR 文本必然触发，日文只在 OCR 输出半角标点时触发（频率未证实）。

- **依据**　`fushi/assets/reader_engine/selection.js:1587`、`:3609`、`fushi/lib/src/media/manga/reader/page/manga_lookup_mining_controller.dart:294-299`、`fushi/lib/src/media/manga/reader/page/manga_mining_sentence.dart:51-52`、`fushi/lib/src/lookup/sentence_extraction.dart:87`
- **建议**　句界只用被点位置，函数签名收窄到只收 `tapOffset`；两张分隔表的关系写成守卫。
- **验证**　`Wait! Don't go!` 点 `Wait`，断言当前句为 `Wait!`。

#### HBK-AUDIT-268 · YouTube 订阅连点两次添加，后到的请求让刚退订的频道又出现

P3 · open · [BUG-6263](../bugs/BUG-6263-youtube-subscribe-double-add-resubscribes.md)

防迟到回写的代号随退订一起删除，两次添加都在写入前开始时，第二次返回比较的是 null 与 null，判为同一代后把频道写回。

- **依据**　`fushi/lib/src/media/video/youtube_subscriptions.dart:116`、`:183-191`
- **建议**　代号改为单调递增的代数，退订不删除；`_fetch` 同法修。
- **验证**　两次添加并发挂起 → 完成第一次 → 退订 → 完成第二次，断言第二次抛错、订阅为空。

#### HBK-AUDIT-269 · 「复制当前句」在首页查词浮层 / 网页视频 / 桌面歌词查词宿主永远提示没有句子

P3 · open · [BUG-6264](../bugs/BUG-6264-copy-sentence-dead-on-mixin-hosts.md)

mixin 车道把宿主级句子接给每一层浮层，而这些宿主的宿主级句子有意为 null（句子按层给出），按钮照样渲染、点了只提示没有句子；同一层制卡却有句子。

- **依据**　`fushi/lib/src/pages/implementations/dictionary_page_mixin.dart:1172-1173`、`:1208`、`:1718`、`fushi/lib/src/pages/implementations/dictionary_popup_webview.dart:2939`、`fushi/lib/src/pages/implementations/home_dictionary_page.dart:2889-2893`、`:2969`
- **建议**　按层取句子收成一个来源，制卡与复制都从它取；给不出句子的宿主传 null 关掉按钮。
- **验证**　首页查词浮层第 1 层带语境句时复制回调返回该句；复习卡查词宿主不渲染按钮。

#### HBK-AUDIT-270 · 词典翻阅打开词条失败后重试，后退记录丢失或残留

P3 · open · [BUG-6265](../bugs/BUG-6265-dict-browse-retry-loses-history.md)

失败时只记位置不记历史意图，重试一律按「不动历史」重放：点链接失败重试后回不去原词条，后退失败重试后栈顶残留当前词条。

- **依据**　`fushi/lib/src/pages/implementations/dict_browse/dict_browse_controller.dart:889-893`、`:973-1012`
- **建议**　失败时记下 location + history，重试按原 history 重放。
- **验证**　A → 打开 B 失败 → 重试，断言后退回到 A；A→B 后后退失败 → 重试，断言后退栈为空。

#### HBK-AUDIT-271 · book.scrape.apply 替换已有横版背景后撤销不还原原图

P3 · open · [BUG-6266](../bugs/BUG-6266-book-scrape-undo-keeps-wrong-backdrop.md)

写横幅前没有备份原图，撤销遇到「原本就有横幅」直接什么都不做。AI 选错作品后撤销，资料复原了，横幅仍是错的那部作品，原系列横幅丢失。存储层已有可用的备份 / 条件还原原语，这个门面没用上。

- **依据**　`fushi/lib/src/media/metadata/book_metadata_scrape_facade.dart:567-575`、`:639`、`:802`、`packages/fushi_engine/lib/media/item_scrape/item_scrape_store.dart:324-400`
- **建议**　写横幅前 `backupImage`，撤销用 `restoreImageIfCurrent`；删掉「无从恢复」分支。
- **验证**　先贴共用系列横幅 → apply 带 `backdropUrl` 的候选 → undo，断言横幅回到原图。

#### HBK-AUDIT-272 · app 内浏览器带媒体制卡失败的提示嵌着写死的中文句子

P3 · open · [BUG-6267](../bugs/BUG-6267-immersion-mine-failure-hardcoded-chinese.md)

失败原因是写死的中文字面量，没带 errorCode，本地化外壳把它原样嵌进去，英文界面出现中英混排提示。

- **依据**　`fushi/lib/src/mining/immersion_payload_mining.dart:115`、`:161`、`:186`、`:281`、`:320-322`、`:382`、`:453`、`:483`、`fushi/lib/src/sync/remote_mine_result.dart:79`、`fushi/lib/src/utils/misc/error_log_service.dart:849-861`
- **建议**　失败带稳定分类，本机路径映射成 errorCode 本地化；加守卫禁止 `mining/` 下给用户看的 CJK 字面量。
- **验证**　时间窗无效时断言 errorCode 为约定码，英文 locale 下提示不含 CJK 字符。

#### HBK-AUDIT-273 · 平板接鼠标时复习卡视频右键菜单的「保存视频」必然失败

P3 · open · [BUG-6268](../bugs/BUG-6268-srs-video-save-fails-on-mobile.md)

右键菜单不限平台，「保存视频」调用不带 `bytes` 的 `saveFile`，file_picker 在 Android / iOS 上必然抛错，只提示「操作失败」。同类调用点都有平台保护，只有这一处没有。

- **依据**　`fushi/lib/src/pages/implementations/srs/srs_card_video_clip.dart:805-821`、`fushi/lib/src/pages/implementations/srs/srs_media_actions.dart:199`、`:228`、`:270`
- **建议**　「保存媒体文件」收成按平台分流的公共入口；加守卫：不带 `bytes:` 的 `saveFile` 必须在桌面门控内。
- **验证**　平台设为 android，断言菜单无保存项或走移动端保存实现。

## 待拍板

以下不是 bug，需要维护者定。

- **a. 捐赠排除名单不撤回已上传内容**　「排除的牌组 / 卡片」只影响以后的导出，服务端已有的内容文件不删也不重传；界面文案却写「选中的牌组及其子牌组里的单词不会离开本机」（`srs_donation_content_excluded_decks_hint`），没说只对以后的捐赠生效。可选：排除名单一变就删服务端内容文件并提示下次按新名单重传，或当场整份重传；文案补上时效说明。依据 `fushi/lib/src/srs/donation/srs_donation_page.dart` 的 `_pickExcludedDecks`、`srs_browse_page.dart` 的逐卡排除。
- **b. AI 歌词主题与受保护曲目**　自动生成会把上锁专辑 / 上锁插件 / 临时授权曲目的歌名与歌词发给 AI 提供商，临时授权曲目还在本机落一份主题文件（按 uid 索引）。12-16 的上锁改动已让歌词在线查询、刮削排除这些曲目。要定 AI 提供商算不算「外部服务」；若算，把「能不能自动交给外部服务 / 能不能在本机留痕」收成一个判据，四处消费端共用。依据 `fushi/lib/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart:187-238`、`fushi/lib/src/media/music/lyrics/music_lyrics_service.dart` 的上锁判定。
- **c. 新 key 带着英文出货**　`i18n_sync --add` 给 zh-HK 与其余 15 种语言填英文原文，本月新增约 1000 条在各语言里仍是英文。zh-HK 与 ja 已在文案 PR #5375 里补齐，其余 13 种语言未动。机制上需要定「新 key 怎样不带着英文出货」（例如 `--add` 必须给全部语言、或 CI 守卫统计未翻译条目、或出货前批量翻译）。
- **d. 桌面 CLI 的复习写操作不留撤销**　`srs merge` / `conflict-delete` / `not-duplicate` 直接打路由、不留撤销记录，只有经操作目录的 `card-type` / `set-field` / `find-replace` 记撤销。要定「CLI 写操作是否一律经操作目录留撤销」。依据 `packages/fushi_cli/lib/src/commands/srs_commands.dart`。
- **e. 自动备份副本「先修剪再上传」**　新副本比上限还大时，上传前先删掉远端本机的旧副本，上传失败远端就一份都没有。spec 以「先删才不被 507 拒收」为理由拍过板，但对服务器目标，客户端上限 1 GiB 远小于 host 配额 5 GiB，这条理由不成立；另 `fushi/lib/src/sync/auto_backup/cloud_backup_mirror.dart:68` 注释写「5 GB」，与实际用的 1 GiB 不符。依据 `fushi/lib/src/sync/auto_backup/auto_backup_controller.dart:911-934`、`docs/specs/2026-11-25-auto-backup-restore-points.md:111-114`。
- **f. 「host / 对端 / 主机」三种说法并存**　面向用户的中文文案里同一概念有三种叫法，是否统一、统一成哪个。
- **g. 数据根迁移中断丢书库**　[BUG-2071](../bugs/BUG-2071-data-root-rollback-skips-mixed-deferred-plan.md) 与 [BUG-2072](../bugs/BUG-2072-data-root-rollback-misses-inflight-plan.md) 已挂约三个月仍未修（`data_root_migrator.dart` 相关行在 `2503d1790d` 上未变），后果是书库丢失，提请排期。

## 线索

查到但没立项的，留给后续：

- 库管家 `structure.ai:*` 键前缀与阶段名 `video.structure` 对不上，`pruneHeld` 剪不到，单元删掉后键残留在 `aiWaiting` 里；只造成状态膨胀。
- `ItemScrapeStore.writeMeta` 是事务外的读-改-写，理论上与并发的手填字段竞争，没构造出实际路径。
- AnkiDroid 的 `updateMinedNote` 没有 AnkiConnect 那样的「笔记类型不符就拒写」守卫（`packages/fushi_anki/lib/src/ankidroid/anki_repository.dart:560-704`），本月入口都走过，没找到能送进另一种类型句柄的路径。
- 存储清理 `clearStorageCache` 在 POSIX 上可以删掉 `import_staging`、`manga_stream_cache`、`updates` 等区域里的在途文件，消费方失败后的表现没逐条验证（都是可重来的暂存 / 缓存）。
- 连续模式 `tryScrollAlongAxis` 的移动判据从 `>1px` 改成 `!==`，章末残余 1px 时要多按一次才换章。
- 备份合并引擎里 epub uid 撞号后重新生成，随书带来的书签 / CSS 可能按旧 uid 挂到本机撞号的那本书上（2026-08 存量代码，未展开核实）。
- 备份合并时匿名组合映射到一本这次没合进来的书，会留下挂在不存在的书上的组合。
- Dropbox 的 `Dropbox-API-Arg` 头用 `jsonEncode`，没对非 ASCII 字符转义（存量写法，文件名能否含非 ASCII 未核实）。
- Windows runner 的 captureContext 工作线程在 PostMessage 失败时于非平台线程调 `result->Success`（2026-07 旧代码）。
- `native/fushi_compute` 的 RAR / 7z 依赖是否按声明的字典大小一次性分配内存（上限 2 GiB，移动端可能 OOM 中止进程），未核实。
- 服务端整机备份在 DST 回拨那一小时按本地时间命名，文件名会排错序。

## 文案

en / zh-CN 通读 3844 条、改 92 条；zh-HK 补 1112 条、ja 补 1253 条，另随改 zh-HK 48 条、ja 26 条。见文案 PR [#5375](https://github.com/hajisensai/Fushi/pull/5375)。

## Next Scope

1. `backup_merge_engine.dart` 其余约 2000 行的逐表合并 SQL（统计 / 音乐 / 偏好），以及窗口内约 4800 行的 `interconnect_sync_backend/*`、`sync_orchestrator/*` 重构。
2. `fushi/lib/src/models/app_model.dart` 本月约 15k 行改动（自动备份云端镜像、漫画导入自动 OCR、词典安装恢复接线等调用链）。
3. 操作目录撤销实现里最大的几块：`op_descriptions_library.dart`（37 处撤销）、`op_descriptions_settings_more.dart`、`op_descriptions_video.dart`、`ctl_online_routes.dart` 主体、TTS 批处理 / 制作台 / 包路由。
4. `native/fushi_fsrs` gen4 未读的大块：`alias.rs`、`class.rs`、`dryrun.rs`、`heritage.rs`、`legacy3`、`migrate.rs` 的 `run`、`cmd/sync.rs` 的 `plan` / `ingest`。
5. 数据根 / 下载根迁移（`data_root_migrator.dart`、`download_root_migrator.dart`）在 BUG-2071 / 2072 之外的中断路径。
6. 视频下载管线的大部分阶段、库管家的 `_scrape` / `_scrapeBooks` / `_scrapeGames` / `_links` / `_music` / `_works`，以及刮削主体（先读 `docs/agent/anime-scraping.md`）。
7. `fushi_server` 的 `ctl_admin_commands.dart` / `ctl_host_commands.dart` 重构细节、`packages/fushi_cli/lib/src/commands/srs_commands.dart`（1548 行改动）与 tts / data / library 命令。
8. 阅读器三种 view mode（paginated / continuous / vn）下注音与高亮锚点，以及本月从 Dart 字符串迁成资产的 `mode_continuous.js` / `mode_vn.js` / `part_seamless_chapters.js` 存量主体。
9. `utils/components/**`、`utils/adaptive/**` 的双设计系统缺口与焦点 / 无障碍；settings 其余 schema 的显示值与生效值、profile 切换后的旧值。
10. 漫画有声的各 UI 页（studio / workbench / review / script / package）、ASR 转写页、导入对话框，`tts_render_encode.dart` / `tts_render_mix.dart`。
11. `srs_card_face.dart`（本月 +1130 行）其余部分、`srs_deck_settings_page.dart` 上限以外的新卡计划与继承冲突、`gal_hook_*` 会话与叠字控制器的本月改动。
